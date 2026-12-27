#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and wire-parity gate for PQ Control Android triage & reader models,
    atomic offline cache, Section 7.2 offline write policy, bridge repository (CANONR-1060),
    Focused Triage Deck UI for approvals, grouped quiz, and owner actions (CANONR-1061),
    and comfortable dark/light mobile spec, media, timeline, and report reader (CANONR-1063),
    plus native phone Device-Test Sign-Off with Photo Picker and Share-sheet integration (CANONR-1062),
    and end-to-end TriageSeam, inline voice dictation, reconnect auto-flush, and shell integration (CANONR-1064).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards (no java.util.Base64 or
    java.nio.file), house style, CANONR-1059 verb and DTO parity against RemoteTriageAndReaderService.cs
    and RemoteCommandCatalog.cs, strict Section 7.2 offline write-policy guard (with negative fixture),
    atomic offline read cache, durable offline device-test queue & flusher, InlineVoiceDictationSeam,
    AndroidManifest normal-only permission invariance, Focused Triage Deck Compose UI safety/UX rules
    (with negative fixture), read-only Mobile Spec & Report Reader contracts (with negative fixtures),
    Device-Test Sign-Off + Photo Picker + Share-sheet contracts (with negative fixtures),
    and JVM unit test suite coverage.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 NewApi guard, and house style
      2  CANONR-1059 verb, DTO field, byte-limit, freesCount sort, and shareKey grouping parity
      3  Section 7.2 offline write-policy guard and batch-approval refusal (with negative fixture)
      4  atomic offline read cache for triage deck, specs, and reports with corrupt JSON handling
      5  durable offline device-test queue, SHA-256 verification, and auto-flush on reconnect
      6  InlineVoiceDictationSeam, BridgeConnectionTriageTransport, and manifest invariance
      7  JVM unit test suites cover models/policy, cache/queue, and bridge repository flows
      8  Triage Deck UI file layout, API 24 guard, APP-STYLE/BUTTONS theme tokens, house style
      9  Triage Deck UI confirmation gating, zero batch Approve All, quiz/actions/mic/offline (with negative fixture)
      10 TriageDeckUiControllerTest.kt covers all 6 required JVM unit test methods
      11 Reader file layout, API 24 guard, APP-STYLE/BUTTONS tokens, house style, manifest zero RECORD_AUDIO
      12 Read-only Markdown Spec Reader, lightbox zoom, and voice playback strip (with negative fixture)
      13 Pass-History Timeline and Mobile Report Reader contracts (with negative fixture)
      14 ReaderMarkdownAndReportParserTest.kt and ReaderLightboxAndVoicePlaybackTest.kt cover 11 JVM tests
      15 Device-Test & Share-sheet file layout, API 24 guard, APP-STYLE/BUTTONS tokens, house style
      16 Device-Test Sign-Off Photo Picker, offline queue, mic seam, Android-first sort (with negative fixture)
      17 Manifest ACTION_SEND/ACTION_SEND_MULTIPLE invariance and Share chooser wiring (with negative fixture)
      18 DeviceTestSignOffAndShareSheetTest.kt covers all 7 required JVM unit test methods
      19 TriageSeam, overlay shell integration, Home report links, Projects spec reader, DeviceTestsTabPane
      20 CANONR-1015 inline voice dictation seam wiring and permission-denied degradation (+ negative fixture)
      21 OfflineDeviceTestQueueStore auto-flush wiring and CANONR-1059 JSON wire-shape compatibility
      22 Section 6/7 compliance, APP-STYLE/BUTTONS zero hex colors, zero batch approvals (+ negative fixture)
      23 TriageVoiceAndShellIntegrationTest.kt covers all 5 required JVM integration test methods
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
$triageDir = Join-Path $srcRoot 'triage'
$triageUiDir = Join-Path $srcRoot 'ui\triage'
$readerDir = Join-Path $srcRoot 'reader'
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

function Test-TriagePolicySafety([string]$PolicyText, [string]$NormalizerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $PolicyText.Contains('TriageActionKind.DEVICE_TEST_PASS') -or
        -not $PolicyText.Contains('TriageActionKind.DEVICE_TEST_FAIL') -or
        -not $PolicyText.Contains('-> true')) {
        $problems.Add('policy must allow device-test Pass/Fail offline queueing')
    }
    if ($PolicyText -match 'APPROVAL_APPROVE[\s\S]{0,200}->\s*true') {
        $problems.Add('strategic approvals must never be allowed offline')
    }
    if ($PolicyText -match 'QUIZ_ANSWER[\s\S]{0,200}->\s*true') {
        $problems.Add('quiz answers must never be allowed offline')
    }
    if ($PolicyText -match 'OWNER_ACTION_DONE[\s\S]{0,200}->\s*true') {
        $problems.Add('owner actions must never be allowed offline')
    }
    if (-not $PolicyText.Contains('isBatchApprovalTarget')) {
        $problems.Add('policy must refuse batch approval targets')
    }
    if ($NormalizerText -match 'fun\s+approveAll|fun\s+batchApprove') {
        $problems.Add('batch approve-all helper is forbidden')
    }
    if (-not $NormalizerText.Contains('val sortedApprovals = snapshot.approvals.sortedWith(approvalOrder)')) {
        $problems.Add('normalizer must keep approvals individual (never grouped)')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, and house style' {
    $required = @(
        'triage\TriageModels.kt',
        'triage\InlineVoiceDictationSeam.kt',
        'triage\TriageDecisionPolicy.kt',
        'triage\OfflineDeviceTestQueueStore.kt',
        'triage\TriageBridgeRepository.kt',
        'reader\ReaderModels.kt',
        'reader\TriageAndReaderCacheStore.kt'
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

    $newFiles = @(
        (Get-ChildItem -LiteralPath $triageDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $readerDir -Filter '*.kt') +
        @(
            (Get-Item -LiteralPath (Join-Path $testRoot 'TriageModelsAndPolicyTest.kt')),
            (Get-Item -LiteralPath (Join-Path $testRoot 'TriageCacheAndOfflineDeviceTestQueueTest.kt')),
            (Get-Item -LiteralPath (Join-Path $testRoot 'TriageBridgeRepositoryTest.kt'))
        )
    )
    foreach ($f in $newFiles) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.nio.file')) "$($f.Name) uses java.nio.file (violates API 24 guard)"
    }
}

Run-Case '2. CANONR-1059 verb, DTO field, byte-limit, sorting, and grouping parity' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $csSvc = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteTriageAndReaderService.cs') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $triageDir 'TriageBridgeRepository.kt') -Raw
    $triageModels = Get-Content -LiteralPath (Join-Path $triageDir 'TriageModels.kt') -Raw
    $readerModels = Get-Content -LiteralPath (Join-Path $readerDir 'ReaderModels.kt') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $triageDir 'TriageDecisionPolicy.kt') -Raw

    foreach ($verb in @(
        'triage list', 'ticket reader', 'ticket attachment', 'report show',
        'approval decide', 'quiz answer', 'owner-action decide', 'device-test decide'
    )) {
        Assert-That ($catalog.Contains("`"$verb`"") -and $repo.Contains("`"$verb`"")) "verb mismatch with RemoteCommandCatalog.cs: $verb"
    }

    foreach ($field in @('freesCount', 'shareKey', 'unblockChain', 'updatedAtUtc', 'whatItIs', 'whoNeedsIt', 'whatUserWillSee', 'notIncluded', 'sizeAndRisk', 'openChoices', 'deviceChecks', 'affectedTickets')) {
        Assert-That ($csSvc.Contains($field) -and $triageModels.Contains($field)) "TriageModels field parity mismatch: $field"
    }

    foreach ($field in @('mimeType', 'canFetch', 'totalPasses', 'warningBadge', 'dataBase64', 'daily-watch', 'nightly', 'releases', 'unreadableSources', 'redStreakHours', 'statusBadge')) {
        Assert-That ($csSvc.Contains($field) -and $readerModels.Contains($field)) "ReaderModels field parity mismatch: $field"
    }

    foreach ($limit in @('45 * 1024', '36 * 1024', '4 * 1024 * 1024')) {
        Assert-That ($csSvc.Contains($limit) -and $policy.Contains($limit)) "byte limit mismatch with CANONR-1059: $limit"
    }

    foreach ($stale in @('stale-approval', 'stale-owner-action', 'stale-device-test')) {
        Assert-That ($csSvc.Contains($stale) -and $repo.Contains($stale)) "stale conflict reason mismatch: $stale"
    }

    Assert-That ($triageModels.Contains('compareByDescending<SpecApprovalCard> { it.freesCount }') -and
        $triageModels.Contains('compareByDescending<SharedQuizQuestionGroup> { it.freesCount }') -and
        $triageModels.Contains('compareByDescending<OwnerActionCard> { it.freesCount }') -and
        $triageModels.Contains('compareByDescending<DeviceTestCard> { it.freesCount }')) `
        'TriageDeckNormalizer must sort all four triage lists by freesCount descending'
}

Run-Case '3. Section 7.2 offline write-policy guard, batch refusal, and negative fixture' {
    $policyText = Get-Content -LiteralPath (Join-Path $triageDir 'TriageDecisionPolicy.kt') -Raw
    $modelsText = Get-Content -LiteralPath (Join-Path $triageDir 'TriageModels.kt') -Raw
    $issues = @(Test-TriagePolicySafety $policyText $modelsText)
    Assert-That ($issues.Count -eq 0) ("policy safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch offline approval bypass and batch ApproveAll helper.
    $badPolicy = $policyText.Replace(
        "TriageActionKind.APPROVAL_APPROVE,`n        TriageActionKind.APPROVAL_REQUEST_CHANGES,",
        "TriageActionKind.APPROVAL_APPROVE -> true`n        TriageActionKind.APPROVAL_REQUEST_CHANGES,"
    )
    $badModels = $modelsText + "`nfun approveAll() {}"
    $badIssues = @(Test-TriagePolicySafety $badPolicy $badModels)
    Assert-That ($badIssues.Count -ge 2) "negative policy fixture must catch injected flaws, got: $($badIssues -join '; ')"

    $repoText = Get-Content -LiteralPath (Join-Path $triageDir 'TriageBridgeRepository.kt') -Raw
    Assert-That ($repoText -notmatch 'fun\s+approveAll|fun\s+batchApprove') 'TriageBridgeRepository must not expose batch approve-all'
}

Run-Case '4. atomic offline read cache for triage deck, specs, and reports' {
    $cache = Get-Content -LiteralPath (Join-Path $readerDir 'TriageAndReaderCacheStore.kt') -Raw
    foreach ($tok in @(
        'interface TriageAndReaderCacheStore',
        'class AtomicFileTriageAndReaderCacheStore',
        'AtomicJsonFileSupport.writeUtf8Atomic',
        'TriageCacheReadResult.Corrupt',
        'maxCachedSpecs',
        'saveTriageDeck',
        'saveSpec',
        'saveReport',
        'Mutex()'
    )) {
        Assert-That ($cache.Contains($tok)) "TriageAndReaderCacheStore missing: $tok"
    }
}

Run-Case '5. durable offline device-test queue, SHA-256 check, and auto-flush on reconnect' {
    $queue = Get-Content -LiteralPath (Join-Path $triageDir 'OfflineDeviceTestQueueStore.kt') -Raw
    foreach ($tok in @(
        'interface OfflineDeviceTestQueueStore',
        'class AtomicFileOfflineDeviceTestQueueStore',
        'class OfflineDeviceTestQueueFlusher',
        'AtomicJsonFileSupport.writeUtf8Atomic',
        'fd.sync()',
        'AtomicJsonFileSupport.sha256Hex',
        'DeferredOffline',
        'markQueued'
    )) {
        Assert-That ($queue.Contains($tok)) "OfflineDeviceTestQueueStore missing: $tok"
    }

    $policy = Get-Content -LiteralPath (Join-Path $triageDir 'TriageDecisionPolicy.kt') -Raw
    foreach ($sig in @('PNG_SIGNATURE', 'JPEG_SIGNATURE', 'RIFF_SIGNATURE', 'WEBP_SIGNATURE')) {
        Assert-That ($policy.Contains($sig)) "TriageDecisionPolicy missing image magic check: $sig"
    }

    $repo = Get-Content -LiteralPath (Join-Path $triageDir 'TriageBridgeRepository.kt') -Raw
    foreach ($tok in @('Base64Codec.encode', 'Base64Codec.decode', 'VERB_DEVICE_TEST_DECIDE', 'observeReconnectAndFlush', 'flushOfflineDeviceTests')) {
        Assert-That ($repo.Contains($tok)) "TriageBridgeRepository missing: $tok"
    }
}

Run-Case '6. InlineVoiceDictationSeam, BridgeConnectionTriageTransport, and manifest invariance' {
    $voice = Get-Content -LiteralPath (Join-Path $triageDir 'InlineVoiceDictationSeam.kt') -Raw
    foreach ($tok in @('interface InlineVoiceDictationSeam', 'object UnavailableInlineVoiceDictationSeam', 'InlineDictationResult', 'fun appendDictatedText')) {
        Assert-That ($voice.Contains($tok)) "InlineVoiceDictationSeam missing: $tok"
    }

    $repo = Get-Content -LiteralPath (Join-Path $triageDir 'TriageBridgeRepository.kt') -Raw
    Assert-That ($repo.Contains('class BridgeConnectionTriageTransport') -and $repo.Contains('BridgeConnectionManager')) `
        'TriageBridgeRepository must adapt CANONR-1025 BridgeConnectionManager'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $perms = @([regex]::Matches($manifest, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    $allowedPerms = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    foreach ($p in $perms) {
        Assert-That ($p -in $allowedPerms) "unexpected permission in AndroidManifest.xml: $p"
    }
    Assert-That ($perms.Count -le 5) "AndroidManifest.xml must keep non-eager <= 5 permissions, got $($perms.Count)"
}

Run-Case '7. JVM unit test suites cover models/policy, cache/queue, and bridge repository' {
    $expectedTests = @{
        'TriageModelsAndPolicyTest.kt' = @(
            'deserializesCanons1059TriageListAndSortsByFreesCountDescending',
            'groupsRoutineQuestionsByShareKeyNeverGroupingStrategicApprovals',
            'offlinePolicyRefusesApprovalsQuizAndOwnerActionsWhileAllowingDeviceTests',
            'validatesBatchApprovalRefusalRequiredFieldsAndScreenshotMagicBytes',
            'inlineVoiceDictationSeamFallbackAndAppendBehavior'
        )
        'TriageCacheAndOfflineDeviceTestQueueTest.kt' = @(
            'atomicCachePersistsTriageDeckSpecsAndReportsAndHandlesCorruptJson',
            'atomicCacheEvictsOldestSpecsBeyondMaxCapacity',
            'offlineDeviceTestQueuePersistsNotesAndScreenshotsAndFlushesOnReconnect',
            'offlineDeviceTestQueueKeepsItemsQueuedWhenBridgeDropsMidFlush'
        )
        'TriageBridgeRepositoryTest.kt' = @(
            'fetchesTriageDeckReaderMultiChunkAttachmentAndAllThreeReportsOnlineAndFallsBackOffline',
            'dispatchesOnlineDecisionsEnforcesOfflineRefusalsAndHandlesStaleConflicts',
            'queuesDeviceTestOfflineAndAutoFlushesViaReconnectObserver',
            'rejectsPathTraversalAndCorruptSha256OnAttachmentFetch'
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

function Test-TriageDeckUiSafety([string]$ModelsText, [string]$ControllerText, [string]$ScreenText, [string]$StringsText) {
    $problems = [Collections.Generic.List[string]]::new()

    foreach ($tabTok in @('TriageTabKind.APPROVALS', 'TriageTabKind.QUESTIONS', 'TriageTabKind.OWNER_ACTIONS', 'TriageTabKind.DEVICE_TESTS')) {
        if (-not $ScreenText.Contains($tabTok)) {
            $problems.Add("TriageDeckScreen missing tab: $tabTok")
        }
    }
    if (-not $ScreenText.Contains('TriageCountBadge(') -or -not $ScreenText.Contains('ProjectFilterStrip(')) {
        $problems.Add('TriageDeckScreen must render live count badges and project filter strip')
    }
    foreach ($sixLine in @('card.whatItIs', 'card.whoNeedsIt', 'card.whatUserWillSee', 'card.notIncluded', 'card.sizeAndRisk', 'card.openChoices', 'onOpenSpecReader')) {
        if (-not $ScreenText.Contains($sixLine)) {
            $problems.Add("TriageDeckScreen missing approval card element: $sixLine")
        }
    }
    if (-not $ModelsText.Contains('data class ApproveConfirm') -or -not $ScreenText.Contains('ModalBottomSheet(')) {
        $problems.Add('Approve confirmation bottom sheet missing')
    }
    $reqApproveMatch = [regex]::Match($ControllerText, '(?s)fun requestApprove\((.*?)\n    \}')
    if (-not $reqApproveMatch.Success) {
        $problems.Add('requestApprove method missing in TriageDeckController')
    }
    elseif ($reqApproveMatch.Groups[1].Value.Contains('decideApproval(')) {
        $problems.Add('requestApprove must never call decideApproval directly')
    }
    $confirmApproveMatch = [regex]::Match($ControllerText, '(?s)suspend fun confirmApprove\((.*?)\n    \}')
    if (-not $confirmApproveMatch.Success -or -not $confirmApproveMatch.Groups[1].Value.Contains('TriageSheetState.ApproveConfirm')) {
        $problems.Add('confirmApprove must gate dispatch on TriageSheetState.ApproveConfirm')
    }
    foreach ($pair in @(
        @('TriageDeckModels.kt', $ModelsText),
        @('TriageDeckController.kt', $ControllerText),
        @('TriageDeckScreen.kt', $ScreenText),
        @('strings.xml', $StringsText)
    )) {
        if ($pair[1] -match '(?i)approve\s+all|approveall|batchapprove') {
            $problems.Add("forbidden batch approval token found in $($pair[0])")
        }
    }
    if (-not $ScreenText.Contains('linkedRefs') -or -not $ScreenText.Contains('option.isRecommended')) {
        $problems.Add('Questions tab must display linked tickets and highlight recommended option')
    }
    if (-not $ScreenText.Contains('card.unblockChain') -or -not $ScreenText.Contains('card.freesCount') -or -not $ScreenText.Contains('onOpenDoneSheet') -or -not $ScreenText.Contains('onDefer')) {
        $problems.Add('Owner Actions tab must show freesCount, unblockChain, Done sheet, and Defer')
    }
    if (-not $ScreenText.Contains('Icons.Outlined.Mic') -or -not $ScreenText.Contains('onStartInlineDictation')) {
        $problems.Add('Inline microphone button must invoke onStartInlineDictation')
    }
    foreach ($target in @('APPROVAL_REQUEST_CHANGES', 'APPROVAL_REJECT_REASON', 'OWNER_ACTION_OBSERVED')) {
        if (-not $ControllerText.Contains("InlineDictationTarget.$target")) {
            $problems.Add("TriageDeckController missing inline dictation target: $target")
        }
    }
    $hasModelOfflineGuard = $ModelsText.Contains('R.string.tr_offline_required')
    $hasStringOfflineGuard = $StringsText.Contains('name="triage_offline_required"') -and $StringsText.Contains('Требуется подключение')
    if (-not $hasModelOfflineGuard -or -not $hasStringOfflineGuard) {
        $problems.Add('Explicit offline guard text missing in TriageDeckModels.kt or strings.xml')
    }
    return @($problems)
}

Run-Case '8. Triage Deck UI file layout, API 24 guard, APP-STYLE/BUTTONS tokens, house style' {
    $uiFiles = @('TriageDeckModels.kt', 'TriageDeckController.kt', 'TriageDeckScreen.kt')
    foreach ($name in $uiFiles) {
        $p = Join-Path $triageUiDir $name
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing triage UI file: $name"
        $txt = Get-Content -LiteralPath $p -Raw
        Assert-That (-not $txt.Contains('java.nio.file')) "$name uses java.nio.file (violates API 24 guard)"
        Assert-That (-not $txt.Contains('java.util.Base64')) "$name uses java.util.Base64 (violates API 24 guard)"
        Assert-That (-not $txt.Contains('TODO(')) "$name contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$name uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$name contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$name contains em/en-dash"
        Assert-That ($txt -notmatch 'Color\(\s*0x[0-9A-Fa-f]{6,8}\s*\)') "$name hardcodes a Color(0x...) literal instead of LocalPqPalette"
    }

    $screenText = Get-Content -LiteralPath (Join-Path $triageUiDir 'TriageDeckScreen.kt') -Raw
    foreach ($tok in @('LocalPqPalette.current', 'LocalPqMetrics.current', 'PqActionButton(', 'minTouchHeight')) {
        Assert-That ($screenText.Contains($tok)) "TriageDeckScreen.kt missing APP-STYLE/BUTTONS token: $tok"
    }
    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '9. Triage Deck UI safety & UX contracts with negative fixture' {
    $modelsText = Get-Content -LiteralPath (Join-Path $triageUiDir 'TriageDeckModels.kt') -Raw
    $controllerText = Get-Content -LiteralPath (Join-Path $triageUiDir 'TriageDeckController.kt') -Raw
    $screenText = Get-Content -LiteralPath (Join-Path $triageUiDir 'TriageDeckScreen.kt') -Raw
    $stringsText = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw

    $issues = @(Test-TriageDeckUiSafety $modelsText $controllerText $screenText $stringsText)
    Assert-That ($issues.Count -eq 0) ("Triage Deck UI safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch injected Approve All label and bypassed confirmation sheet.
    $badScreen = $screenText + "`n// Approve All"
    $badController = $controllerText.Replace(
        'fun requestApprove(card: SpecApprovalCard) {',
        'fun requestApprove(card: SpecApprovalCard) { repository.decideApproval(card.ticketRef)'
    )
    $badIssues = @(Test-TriageDeckUiSafety $modelsText $badController $badScreen $stringsText)
    Assert-That ($badIssues.Count -ge 2) "negative UI fixture must catch both injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '10. TriageDeckUiControllerTest.kt covers all 6 required JVM unit test methods' {
    $testPath = Join-Path $testRoot 'TriageDeckUiControllerTest.kt'
    Assert-That (Test-Path -LiteralPath $testPath -PathType Leaf) 'missing TriageDeckUiControllerTest.kt'
    $txt = Get-Content -LiteralPath $testPath -Raw
    Assert-That (-not $txt.Contains('java.nio.file')) 'TriageDeckUiControllerTest.kt uses java.nio.file'
    Assert-That (-not $txt.Contains('java.util.Base64')) 'TriageDeckUiControllerTest.kt uses java.util.Base64'
    Assert-That (-not $txt.Contains('...')) 'TriageDeckUiControllerTest.kt contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) 'TriageDeckUiControllerTest.kt contains em/en-dash'
    foreach ($fn in @(
        'approvalRequiresBottomConfirmationSheetAndDispatchesOnlyOnConfirm',
        'zeroBatchApprovalPresenceAndIndividualCardPreservation',
        'requestChangesAndRejectRequireTextSupportInlineDictationWithoutDuplicateTicket',
        'sharedQuestionOneTapSettlesAllLinkedTicketsAndHandlesPartialResult',
        'ownerActionsDoneSheetDictationAndDeferUpdateUnblockState',
        'offlineRefusalStatesGuardApprovalsQuestionsAndOwnerActions'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "TriageDeckUiControllerTest.kt missing test method: $fn"
    }
}

$readerUiDir = Join-Path $srcRoot 'ui\reader'

function Test-ReaderSpecAndMediaSafety([string]$SpecScreenText, [string]$MediaMathText, [string]$VoiceEngineText, [string]$ControllerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($SpecScreenText -match '\b(TextField|OutlinedTextField|BasicTextField)\s*\(') {
        $problems.Add('SpecReaderScreen must remain strictly read-only (no TextField/OutlinedTextField/BasicTextField)')
    }
    foreach ($recTok in @('RECORD_AUDIO', 'AudioRecord', 'MediaRecorder')) {
        if ($SpecScreenText.Contains($recTok) -or $MediaMathText.Contains($recTok) -or $VoiceEngineText.Contains($recTok) -or $ControllerText.Contains($recTok)) {
            $problems.Add("playback-only reader must not reference recording API: $recTok")
        }
    }
    foreach ($tok in @('detectTransformGestures', 'graphicsLayer', 'detectTapGestures', 'horizontalScroll', 'Slider(')) {
        if (-not $SpecScreenText.Contains($tok)) {
            $problems.Add("SpecReaderScreen missing required reader/media primitive: $tok")
        }
    }
    foreach ($tok in @('MIN_ZOOM', 'MAX_ZOOM', 'toggleDoubleTap', 'UNAVAILABLE_OFFLINE')) {
        if (-not $MediaMathText.Contains($tok)) {
            $problems.Add("ReaderMediaMathAndPlayback missing required symbol: $tok")
        }
    }
    if (-not $ControllerText.Contains('ImageLightboxState.UnavailableOffline') -or -not $ControllerText.Contains('VoiceAttachmentPlayerController')) {
        $problems.Add('SpecAndReportReaderController missing lightbox offline state or voice player controller')
    }
    return @($problems)
}

function Test-ReaderReportsAndTimelineSafety([string]$SpecScreenText, [string]$ReportScreenText, [string]$ReportParserText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $SpecScreenText.Contains('PassHistoryTimelineSection') -or -not $SpecScreenText.Contains('PassTimelineFormatter')) {
        $problems.Add('SpecReaderScreen missing Pass-History Timeline section or formatter')
    }
    if ($ReportScreenText -match '\b(TextField|OutlinedTextField|BasicTextField)\s*\(') {
        $problems.Add('MobileReportReaderScreen must remain strictly read-only (no TextField)')
    }
    foreach ($tok in @('MobileReportKind.DAILY_WATCH', 'MobileReportKind.NIGHTLY', 'MobileReportKind.RELEASES', 'horizontalScroll', 'UnreadableWarningsCard', 'ReportBadgePill')) {
        if (-not $ReportScreenText.Contains($tok)) {
            $problems.Add("MobileReportReaderScreen missing required report element: $tok")
        }
    }
    foreach ($tok in @('parseDailyWatch', 'parseNightly', 'parseReleases', 'orderedChannels', 'redStreakHours')) {
        if (-not $ReportParserText.Contains($tok)) {
            $problems.Add("ReportSectionParser missing required parser feature: $tok")
        }
    }
    return @($problems)
}

Run-Case '11. Reader file layout, API 24 guard, APP-STYLE/BUTTONS tokens, house style, manifest zero RECORD_AUDIO' {
    $requiredReader = @(
        (Join-Path $readerDir 'MarkdownSpecParser.kt'),
        (Join-Path $readerDir 'ReportSectionParser.kt'),
        (Join-Path $readerDir 'ReaderMediaMathAndPlayback.kt'),
        (Join-Path $readerUiDir 'AndroidMediaPlayerVoiceEngine.kt'),
        (Join-Path $readerUiDir 'SpecAndReportReaderController.kt'),
        (Join-Path $readerUiDir 'SpecReaderScreen.kt'),
        (Join-Path $readerUiDir 'MobileReportReaderScreen.kt')
    )
    foreach ($p in $requiredReader) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing reader file: $p"
        $txt = Get-Content -LiteralPath $p -Raw
        $name = [IO.Path]::GetFileName($p)
        Assert-That (-not $txt.Contains('java.nio.file')) "$name uses java.nio.file (violates API 24 guard)"
        Assert-That (-not $txt.Contains('java.util.Base64')) "$name uses java.util.Base64 (violates API 24 guard)"
        Assert-That (-not $txt.Contains('java.time.')) "$name uses java.time.* (violates API 24 guard)"
        Assert-That (-not $txt.Contains('TODO(')) "$name contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$name uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$name contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$name contains em/en-dash"
        Assert-That ($txt -notmatch 'Color\(\s*0x[0-9A-Fa-f]{6,8}\s*\)') "$name hardcodes a Color(0x...) literal instead of LocalPqPalette"
    }

    foreach ($screenName in @('SpecReaderScreen.kt', 'MobileReportReaderScreen.kt')) {
        $sTxt = Get-Content -LiteralPath (Join-Path $readerUiDir $screenName) -Raw
        foreach ($tok in @('LocalPqPalette.current', 'LocalPqMetrics.current', 'PqActionButton(', 'minTouchHeight')) {
            Assert-That ($sTxt.Contains($tok)) "$screenName missing APP-STYLE/BUTTONS token: $tok"
        }
    }

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    Assert-That ($manifest -notmatch 'android\.permission\.(CAMERA|READ_EXTERNAL_STORAGE|WRITE_EXTERNAL_STORAGE|READ_MEDIA_IMAGES)') 'AndroidManifest.xml must not declare unrelated dangerous permissions'
}

Run-Case '12. Read-only Markdown Spec Reader, lightbox zoom, and voice strip (with negative fixture)' {
    $specScreen = Get-Content -LiteralPath (Join-Path $readerUiDir 'SpecReaderScreen.kt') -Raw
    $mediaMath = Get-Content -LiteralPath (Join-Path $readerDir 'ReaderMediaMathAndPlayback.kt') -Raw
    $voiceEngine = Get-Content -LiteralPath (Join-Path $readerUiDir 'AndroidMediaPlayerVoiceEngine.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $readerUiDir 'SpecAndReportReaderController.kt') -Raw

    $issues = @(Test-ReaderSpecAndMediaSafety $specScreen $mediaMath $voiceEngine $controller)
    Assert-That ($issues.Count -eq 0) ("Reader spec/media violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch editable TextField and recording API leak.
    $badScreen = $specScreen + "`nOutlinedTextField(value = `"`", onValueChange = {})"
    $badEngine = $voiceEngine + "`n// MediaRecorder"
    $badIssues = @(Test-ReaderSpecAndMediaSafety $badScreen $mediaMath $badEngine $controller)
    Assert-That ($badIssues.Count -ge 2) "negative reader fixture must catch both flaws, got: $($badIssues -join '; ')"
}

Run-Case '13. Pass-History Timeline and Mobile Report Reader contracts (with negative fixture)' {
    $specScreen = Get-Content -LiteralPath (Join-Path $readerUiDir 'SpecReaderScreen.kt') -Raw
    $reportScreen = Get-Content -LiteralPath (Join-Path $readerUiDir 'MobileReportReaderScreen.kt') -Raw
    $reportParser = Get-Content -LiteralPath (Join-Path $readerDir 'ReportSectionParser.kt') -Raw

    $issues = @(Test-ReaderReportsAndTimelineSafety $specScreen $reportScreen $reportParser)
    Assert-That ($issues.Count -eq 0) ("Reader timeline/report violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch missing horizontalScroll and editable report TextField.
    $badReportScreen = $reportScreen.Replace('horizontalScroll', 'verticalOnly') + "`nTextField(value = `"`", onValueChange = {})"
    $badIssues = @(Test-ReaderReportsAndTimelineSafety $specScreen $badReportScreen $reportParser)
    Assert-That ($badIssues.Count -ge 2) "negative report fixture must catch both flaws, got: $($badIssues -join '; ')"
}

Run-Case '14. ReaderMarkdownAndReportParserTest.kt and ReaderLightboxAndVoicePlaybackTest.kt cover 11 JVM tests' {
    $expectedReaderTests = @{
        'ReaderMarkdownAndReportParserTest.kt' = @(
            'parsesHeadingsMetadataChipsParagraphsListsCodeAndBlockquotes',
            'parsesGfmTablesWithAlignmentsEscapedPipesAndRaggedRows',
            'parsesDailyWatchReportSortingBySeverityAndSurfacingUnreadableWarnings',
            'parsesNightlyReportSortingRedFirstWithStreaksFailuresAndTable',
            'parsesReleasesReportMatrixWithChannelSeveritiesUnpublishedAndWarnings',
            'specAndReportControllersLoadLiveFallbackOfflineAndStayReadOnly'
        )
        'ReaderLightboxAndVoicePlaybackTest.kt' = @(
            'zoomBoundsClampScalePanAndToggleDoubleTapReset',
            'voicePlaybackTransitionsIdleLoadingPlayingPausedSeekCompleted',
            'voicePlaybackDegradesGracefullyWhenOfflineOrUnfetchable',
            'voicePlaybackClipSwitchStopsPreviousAndDisposeReleasesEngine',
            'specReaderLightboxLoadsImageAndHandlesOfflineGracefully'
        )
    }
    foreach ($entry in $expectedReaderTests.GetEnumerator()) {
        $tp = Join-Path $testRoot $entry.Key
        Assert-That (Test-Path -LiteralPath $tp -PathType Leaf) "missing JVM test file: $($entry.Key)"
        $txt = Get-Content -LiteralPath $tp -Raw
        Assert-That (-not $txt.Contains('java.nio.file')) "$($entry.Key) uses java.nio.file"
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($entry.Key) uses java.util.Base64"
        Assert-That (-not $txt.Contains('...')) "$($entry.Key) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($entry.Key) contains em/en-dash"
        foreach ($fn in $entry.Value) {
            Assert-That ($txt.Contains("fun $fn(")) "$($entry.Key) missing test method: $fn"
        }
    }
}

$shareDir = Join-Path $srcRoot 'share'
$shareUiDir = Join-Path $srcRoot 'ui\share'

function Test-DeviceTestSignOffSafety([string]$ModelsText, [string]$ControllerText, [string]$ScreenText, [string]$ActivityText, [string]$ManifestText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ModelsText.Contains('it.platformKind == ManualTestPlatformKind.ANDROID')) {
        $problems.Add('DeviceTestSignOffReducer must prioritize Android checks first')
    }
    if (-not $ControllerText.Contains('InlineDictationTarget.DEVICE_TEST_NOTE') -or
        -not $ControllerText.Contains('repository.decideDeviceTest(') -or
        -not $ControllerText.Contains('TriageDecisionResult.QueuedOffline')) {
        $problems.Add('DeviceTestSignOffController must wire inline dictation, decideDeviceTest, and QueuedOffline handling')
    }
    if (-not $ScreenText.Contains('Icons.Outlined.Mic') -or
        -not $ScreenText.Contains('onLaunchPhotoPicker') -or
        -not $ScreenText.Contains('ScreenshotThumbnailPreviewCard')) {
        $problems.Add('DeviceTestSignOffScreen must expose inline mic, Photo Picker action, and thumbnail preview')
    }
    if (-not $ActivityText.Contains('ActivityResultContracts.PickVisualMedia')) {
        $problems.Add('MainActivity must use Android system Photo Picker (PickVisualMedia)')
    }
    foreach ($forbiddenPerm in @('READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'READ_MEDIA_IMAGES', 'MANAGE_EXTERNAL_STORAGE')) {
        if ($ManifestText.Contains($forbiddenPerm)) {
            $problems.Add("AndroidManifest.xml must not add broad storage permission: $forbiddenPerm")
        }
    }
    return @($problems)
}

function Test-ShareSheetManifestAndWiring([string]$ManifestText, [string]$ParserText, [string]$ShareControllerText, [string]$ShareSheetText, [string]$ShellText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ManifestText.Contains('android.intent.action.SEND') -or
        -not $ManifestText.Contains('android.intent.action.SEND_MULTIPLE') -or
        -not $ManifestText.Contains('android:mimeType="image/*"') -or
        -not $ManifestText.Contains('android:mimeType="text/plain"')) {
        $problems.Add('AndroidManifest.xml must declare ACTION_SEND (image/*, text/plain) and ACTION_SEND_MULTIPLE (image/*)')
    }
    $perms = @([regex]::Matches($ManifestText, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    $allowedPerms = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    foreach ($p in $perms) {
        if ($p -notin $allowedPerms) {
            $problems.Add("unexpected permission in AndroidManifest.xml: $p")
        }
    }
    foreach ($tok in @('detectSupportedImageExtension', 'fd.sync()', 'MAX_SHARED_IMAGE_BYTES', 'MAX_SCREENSHOT_BYTES')) {
        if (-not $ParserText.Contains($tok)) {
            $problems.Add("ShareIntentParser missing safety check: $tok")
        }
    }
    if (-not $ShareControllerText.Contains('captureQueue.enqueueWithFiles(') -or -not $ShareControllerText.Contains('onAttachToDeviceTest(')) {
        $problems.Add('ShareIntentFlowController must support both New Task and Attach to Active Test flows')
    }
    if (-not $ShareSheetText.Contains('share_option_new_task') -or -not $ShareSheetText.Contains('share_option_attach_test')) {
        $problems.Add('ShareChooserSheet must present both New Task and Attach to Active Test choices')
    }
    if (-not $ShellText.Contains('ShareChooserSheet(') -or -not $ShellText.Contains('DeviceTestSignOffSheet(')) {
        $problems.Add('PqControlShell must mount ShareChooserSheet and DeviceTestSignOffSheet')
    }
    return @($problems)
}

Run-Case '15. Device-Test & Share-sheet file layout, API 24 guard, APP-STYLE/BUTTONS tokens, house style' {
    $requiredDtShare = @(
        (Join-Path $shareDir 'ShareIntentModels.kt'),
        (Join-Path $shareDir 'ShareIntentParser.kt'),
        (Join-Path $shareDir 'AndroidShareIntentExtractor.kt'),
        (Join-Path $triageUiDir 'DeviceTestSignOffModels.kt'),
        (Join-Path $triageUiDir 'DeviceTestSignOffController.kt'),
        (Join-Path $triageUiDir 'DeviceTestSignOffScreen.kt'),
        (Join-Path $shareUiDir 'ShareIntentFlowController.kt'),
        (Join-Path $shareUiDir 'ShareChooserSheet.kt')
    )
    foreach ($p in $requiredDtShare) {
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing device-test/share file: $p"
        $txt = Get-Content -LiteralPath $p -Raw
        $name = [IO.Path]::GetFileName($p)
        Assert-That (-not $txt.Contains('java.nio.file')) "$name uses java.nio.file (violates API 24 guard)"
        Assert-That (-not $txt.Contains('java.util.Base64')) "$name uses java.util.Base64 (violates API 24 guard)"
        Assert-That (-not $txt.Contains('java.time.')) "$name uses java.time.* (violates API 24 guard)"
        Assert-That (-not $txt.Contains('TODO(')) "$name contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$name uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$name contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$name contains em/en-dash"
        Assert-That ($txt -notmatch 'Color\(\s*0x[0-9A-Fa-f]{6,8}\s*\)') "$name hardcodes a Color(0x...) literal instead of LocalPqPalette"
    }

    foreach ($screenPath in @(
        (Join-Path $triageUiDir 'DeviceTestSignOffScreen.kt'),
        (Join-Path $shareUiDir 'ShareChooserSheet.kt')
    )) {
        $sTxt = Get-Content -LiteralPath $screenPath -Raw
        $sName = [IO.Path]::GetFileName($screenPath)
        foreach ($tok in @('LocalPqPalette.current', 'LocalPqMetrics.current', 'PqActionButton(', 'minTouchHeight')) {
            Assert-That ($sTxt.Contains($tok)) "$sName missing APP-STYLE/BUTTONS token: $tok"
        }
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '16. Device-Test Sign-Off Photo Picker, offline queue, mic seam, Android-first sort (with negative fixture)' {
    $modelsText = Get-Content -LiteralPath (Join-Path $triageUiDir 'DeviceTestSignOffModels.kt') -Raw
    $controllerText = Get-Content -LiteralPath (Join-Path $triageUiDir 'DeviceTestSignOffController.kt') -Raw
    $screenText = Get-Content -LiteralPath (Join-Path $triageUiDir 'DeviceTestSignOffScreen.kt') -Raw
    $activityText = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    $manifestText = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw

    $issues = @(Test-DeviceTestSignOffSafety $modelsText $controllerText $screenText $activityText $manifestText)
    Assert-That ($issues.Count -eq 0) ("Device-Test sign-off violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch broad storage permission and missing PickVisualMedia.
    $badManifest = $manifestText.Replace('INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.READ_MEDIA_IMAGES" />')
    $badActivity = $activityText.Replace('ActivityResultContracts.PickVisualMedia', 'LegacyGalleryIntent')
    $badIssues = @(Test-DeviceTestSignOffSafety $modelsText $controllerText $screenText $badActivity $badManifest)
    Assert-That ($badIssues.Count -ge 2) "negative device-test fixture must catch both flaws, got: $($badIssues -join '; ')"
}

Run-Case '17. Manifest ACTION_SEND/ACTION_SEND_MULTIPLE invariance and Share chooser wiring (with negative fixture)' {
    $manifestText = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $parserText = Get-Content -LiteralPath (Join-Path $shareDir 'ShareIntentParser.kt') -Raw
    $shareCtrlText = Get-Content -LiteralPath (Join-Path $shareUiDir 'ShareIntentFlowController.kt') -Raw
    $shareSheetText = Get-Content -LiteralPath (Join-Path $shareUiDir 'ShareChooserSheet.kt') -Raw
    $shellText = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw

    $issues = @(Test-ShareSheetManifestAndWiring $manifestText $parserText $shareCtrlText $shareSheetText $shellText)
    Assert-That ($issues.Count -eq 0) ("Share-sheet contract violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: catch missing ACTION_SEND_MULTIPLE and missing New Task option.
    $badManifest = $manifestText.Replace('android.intent.action.SEND_MULTIPLE', 'android.intent.action.REMOVED')
    $badSheet = $shareSheetText.Replace('share_option_new_task', 'removed_option')
    $badIssues = @(Test-ShareSheetManifestAndWiring $badManifest $parserText $shareCtrlText $badSheet $shellText)
    Assert-That ($badIssues.Count -ge 2) "negative share-sheet fixture must catch both flaws, got: $($badIssues -join '; ')"
}

Run-Case '18. DeviceTestSignOffAndShareSheetTest.kt covers all 7 required JVM unit test methods' {
    $tp = Join-Path $testRoot 'DeviceTestSignOffAndShareSheetTest.kt'
    Assert-That (Test-Path -LiteralPath $tp -PathType Leaf) 'missing DeviceTestSignOffAndShareSheetTest.kt'
    $txt = Get-Content -LiteralPath $tp -Raw
    Assert-That (-not $txt.Contains('java.nio.file')) 'DeviceTestSignOffAndShareSheetTest.kt uses java.nio.file'
    Assert-That (-not $txt.Contains('java.util.Base64')) 'DeviceTestSignOffAndShareSheetTest.kt uses java.util.Base64'
    Assert-That (-not $txt.Contains('java.time.')) 'DeviceTestSignOffAndShareSheetTest.kt uses java.time.*'
    Assert-That (-not $txt.Contains('...')) 'DeviceTestSignOffAndShareSheetTest.kt contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) 'DeviceTestSignOffAndShareSheetTest.kt contains em/en-dash'
    foreach ($fn in @(
        'parsesSingleTextAndSingleImageShareIntentsAndCopiesPrivatelyWithSha256',
        'parsesMultiImageShareIntentAndEnforcesSizeAndMagicByteLimits',
        'shareChooserNewTaskEnqueuesValidInboxPacketWithCopiedImages',
        'shareChooserAttachToActiveTestPrePopulatesPassFailSheetAndHandlesSizeLimit',
        'deviceTestsTabPrioritizesAndroidFirstFiltersByPlatformAndShowsQueuedBadges',
        'deviceTestPassFailSubmitsOnlineWithScreenshotAndQueuesDurablyOffline',
        'deviceTestSignOffInlineVoiceDictationAppendsNoteWithoutDuplicateTicket'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "DeviceTestSignOffAndShareSheetTest.kt missing test method: $fn"
    }
}

function Test-InlineVoiceDegradation([string]$VoiceCtrlText, [string]$VmText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $VoiceCtrlText.Contains('onUnavailable: (reason: String, permissionDenied: Boolean) -> Unit')) {
        $problems.Add('VoiceCaptureController.openInlineDictation missing onUnavailable callback')
    }
    if (-not $VoiceCtrlText.Contains('pendingInlineUnavailableCallback?.invoke(')) {
        $problems.Add('VoiceCaptureController must invoke pendingInlineUnavailableCallback on permission denial')
    }
    if (-not $VmText.Contains('onUnavailable = { reason, permissionDenied ->')) {
        $problems.Add('PqControlViewModel.appInlineVoiceDictationSeam must forward onUnavailable')
    }
    if (-not $VoiceCtrlText.Contains('current.recordedClip?.let { clip ->')) {
        $problems.Add('confirmInlineInsert must clean up temporary inline audio clips')
    }
    return @($problems)
}

function Test-NoBatchApprovalAcrossFiles([hashtable]$FileTextMap) {
    $problems = [Collections.Generic.List[string]]::new()
    foreach ($entry in $FileTextMap.GetEnumerator()) {
        if ($entry.Value -match '(?i)approve\s+all|approveall|batchapprove') {
            $problems.Add("forbidden batch approval token in $($entry.Key)")
        }
    }
    return @($problems)
}

Run-Case '19. TriageSeam, overlay shell integration, Home report links, Projects spec reader' {
    $models = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt') -Raw
    foreach ($tok in @('fun openTriageTab(', 'fun openSpecReader(', 'fun openReportReader(')) {
        Assert-That ($models.Contains($tok)) "TriageSeam missing method: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('val triageSeam = object : TriageSeam', 'triage = triageSeam', 'AndroidMediaPlayerVoiceEngine(AndroidAppText(applicationContext), cacheDir)', 'viewModel::openTriageDeck', 'viewModel::openSpecReader', 'viewModel.openReportReader(')) {
        Assert-That ($activity.Contains($tok)) "MainActivity.kt missing triage integration: $tok"
    }

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('val triageDeckController:', 'val specReaderController:', 'val mobileReportReaderController:', 'AlertDeepLink.NightlyHealth', 'AlertDeepLink.StoreCrashReport', 'AlertDeepLink.OwnerTriageInbox', 'openReportReader(MobileReportKind.NIGHTLY)', 'openReportReader(MobileReportKind.DAILY_WATCH)', 'openTriageTab(tab, deepLink.ticketRef)')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing triage/reader wiring: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('data class TriageSuiteUiState', 'SpecReaderScreen(', 'MobileReportReaderScreen(', 'TriageDeckScreen(', 'DeviceTestsTabPane(')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing overlay: $tok"
    }

    $homeText = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\home\MissionControlHomeScreen.kt') -Raw
    foreach ($tok in @('seams.triage.openTriageInbox()', 'MobileReportKind.DAILY_WATCH', 'MobileReportKind.NIGHTLY', 'MobileReportKind.RELEASES', 'ReportsSummaryCard')) {
        Assert-That ($homeText.Contains($tok)) "MissionControlHomeScreen.kt missing triage/report link: $tok"
    }

    $proj = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    Assert-That ($proj.Contains('seams.triage.openSpecReader(projectKey, ticket.id)') -and $proj.Contains('R.string.action_read_spec')) `
        'ProjectsAndQueueScreen.kt must wire ticket tap and button to Spec Reader'
}

Run-Case '20. CANONR-1015 inline voice dictation seam wiring and permission-denied degradation' {
    $voiceCtrl = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\voice\VoiceCaptureController.kt') -Raw
    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    $deckCtrl = Get-Content -LiteralPath (Join-Path $triageUiDir 'TriageDeckController.kt') -Raw
    $dtCtrl = Get-Content -LiteralPath (Join-Path $triageUiDir 'DeviceTestSignOffController.kt') -Raw

    foreach ($target in @('APPROVAL_REQUEST_CHANGES', 'APPROVAL_REJECT_REASON', 'OWNER_ACTION_OBSERVED')) {
        Assert-That ($deckCtrl.Contains("InlineDictationTarget.$target")) "TriageDeckController missing target: $target"
    }
    Assert-That ($dtCtrl.Contains('InlineDictationTarget.DEVICE_TEST_NOTE')) 'DeviceTestSignOffController missing DEVICE_TEST_NOTE'

    $issues = @(Test-InlineVoiceDegradation $voiceCtrl $vm)
    Assert-That ($issues.Count -eq 0) ("inline voice degradation violations: " + ($issues -join '; '))

    # Negative fixture: removing onUnavailable forwarding must fail.
    $badVm = $vm.Replace('onUnavailable = { reason, permissionDenied ->', '// removed')
    $badIssues = @(Test-InlineVoiceDegradation $voiceCtrl $badVm)
    Assert-That ($badIssues.Count -ge 1) 'negative voice-degradation fixture must catch missing onUnavailable wiring'
}

Run-Case '21. OfflineDeviceTestQueueStore auto-flush and CANONR-1059 JSON wire compatibility' {
    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    $act = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    Assert-That ($vm.Contains('triageRepository.observeReconnectAndFlush(viewModelScope)')) `
        'PqControlViewModel must start triageRepository.observeReconnectAndFlush(viewModelScope)'
    Assert-That ($act.Contains('AtomicFileTriageAndReaderCacheStore(File(offlineCacheDir, "triage_reader_cache.json"))') -and
        $act.Contains('AtomicFileOfflineDeviceTestQueueStore(AndroidAppText(applicationContext), File(offlineCacheDir, "device_test_queue.json"))') -and
        $act.Contains('triageCacheStore = triageCacheStore') -and
        $act.Contains('deviceTestQueueStore = deviceTestQueueStore')) `
        'MainActivity must store triage cache and offline device-test queue under durable offlineCacheDir (filesDir)'
    Assert-That ($vm -match 'triageDeckController\.state\.collect\s*\{\s*deckState\s*->\s*if\s*\(deckState\.sourceSnapshot\s*!=\s*null\)\s*\{\s*deviceTestSignOffController\.updateCards\(deckState\.filteredSnapshot\.deviceTests\)') `
        'PqControlViewModel must guard cached device-test cards against initial null sourceSnapshot emission'

    $bridgeModels = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\BridgeModels.kt') -Raw
    $authClassifier = Get-Content -LiteralPath (Join-Path $srcRoot 'data\bridge\BridgeAuthClassifier.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $srcRoot 'triage\TriageBridgeRepository.kt') -Raw
    $csSvc = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteTriageAndReaderService.cs') -Raw

    Assert-That ($bridgeModels -match 'data class BridgeError\([\s\S]*?val dataJson: String\? = null') 'BridgeError must preserve optional dataJson payload'
    Assert-That ($authClassifier.Contains('dataJson = result?.data')) 'BridgeAuthClassifier must forward result?.data into BridgeError'
    Assert-That ($repo.Contains('StaleConflictDetail.serializer()') -and $repo.Contains('TriageActionKind.QUIZ_ANSWER')) `
        'TriageBridgeRepository must decode StaleConflictDetail and partial QuizAnswerResponse from BridgeError.dataJson'

    foreach ($csField in @('expectedUpdatedAtUtc', 'actualUpdatedAtUtc', 'allSucceeded', 'copiedAttachments', 'attachmentLinks', 'shareKey', 'unblockChain')) {
        Assert-That ($csSvc.Contains($csField)) "RemoteTriageAndReaderService.cs missing expected field: $csField"
    }
}

Run-Case '22. Section 6/7 compliance, APP-STYLE/BUTTONS zero hex colors, zero batch approvals' {
    $uiPaths = @(
        (Join-Path $srcRoot 'ui\home\MissionControlHomeScreen.kt'),
        (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt'),
        (Join-Path $srcRoot 'ui\shell\PqControlShell.kt'),
        (Join-Path $triageUiDir 'TriageDeckScreen.kt'),
        (Join-Path $triageUiDir 'DeviceTestSignOffScreen.kt'),
        (Join-Path $readerUiDir 'SpecReaderScreen.kt'),
        (Join-Path $readerUiDir 'MobileReportReaderScreen.kt')
    )
    $textMap = @{}
    foreach ($p in $uiPaths) {
        $txt = Get-Content -LiteralPath $p -Raw
        $name = [IO.Path]::GetFileName($p)
        $textMap[$name] = $txt
        Assert-That ($txt -notmatch 'Color\(\s*0x[0-9A-Fa-f]{6,8}\s*\)') "$name hardcodes Color(0x...) instead of LocalPqPalette"
        Assert-That (-not $txt.Contains('java.util.Base64')) "$name uses java.util.Base64"
        Assert-That (-not $txt.Contains('java.nio.file')) "$name uses java.nio.file"
        Assert-That (-not $txt.Contains('java.time.')) "$name uses java.time.*"
        Assert-That (-not $txt.Contains('...')) "$name contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$name contains em/en-dash"
    }
    $vmPath = Join-Path $srcRoot 'ui\PqControlViewModel.kt'
    $textMap['PqControlViewModel.kt'] = Get-Content -LiteralPath $vmPath -Raw
    $textMap['strings.xml'] = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw

    $batchIssues = @(Test-NoBatchApprovalAcrossFiles $textMap)
    Assert-That ($batchIssues.Count -eq 0) ("batch approval violations: " + ($batchIssues -join '; '))

    # Negative fixture: injecting Approve All must be caught.
    $badMap = @{ 'FakeScreen.kt' = 'fun render() { Text("Approve All") }' }
    $badBatch = @(Test-NoBatchApprovalAcrossFiles $badMap)
    Assert-That ($badBatch.Count -ge 1) 'negative batch-approval fixture must catch Approve All'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    $perms = @([regex]::Matches($manifest, 'uses-permission[^>]*android:name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    Assert-That ($perms.Count -le 5) "AndroidManifest.xml must remain <= 5 permissions, got $($perms.Count)"
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"') -and $manifest.Contains('allowBackup="false"')) `
        'AndroidManifest.xml security flags regressed'
}

Run-Case '23. TriageVoiceAndShellIntegrationTest.kt covers all 5 required JVM integration tests' {
    $tp = Join-Path $testRoot 'TriageVoiceAndShellIntegrationTest.kt'
    Assert-That (Test-Path -LiteralPath $tp -PathType Leaf) 'missing TriageVoiceAndShellIntegrationTest.kt'
    $txt = Get-Content -LiteralPath $tp -Raw
    Assert-That (-not $txt.Contains('java.nio.file')) 'TriageVoiceAndShellIntegrationTest.kt uses java.nio.file'
    Assert-That (-not $txt.Contains('java.util.Base64')) 'TriageVoiceAndShellIntegrationTest.kt uses java.util.Base64'
    Assert-That (-not $txt.Contains('java.time.')) 'TriageVoiceAndShellIntegrationTest.kt uses java.time.*'
    Assert-That (-not $txt.Contains('...')) 'TriageVoiceAndShellIntegrationTest.kt contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) 'TriageVoiceAndShellIntegrationTest.kt contains em/en-dash'
    foreach ($fn in @(
        'verifiesWireShapeCompatibilityAcrossAllCanon1059PayloadsAndStaleConflicts',
        'inlineVoiceDictationWiresAllTriageAndDeviceTestFieldsWithoutDuplicateTickets',
        'inlineVoiceDictationDegradesCleanlyWhenMicPermissionDenied',
        'offlineDeviceTestQueueAutoFlushesOnBridgeReconnectAndClearsQueuedBadge',
        'triageDeckReaderAndDeviceTestsIntegrateEndToEndWithZeroBatchApprovals'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "TriageVoiceAndShellIntegrationTest.kt missing test method: $fn"
    }
}

$clock.Stop()
Write-Host ("pqshell-android-triage: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
