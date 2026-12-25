#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and wire-parity gate for PQ Control Android remote session models,
    deterministic Chat Stream / raw terminal parser, and catch-up repository (CANONR-1066).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards (no java.util.Base64
    or java.nio.file), house style, wire-protocol parity with CANONR-1065 C# RemoteBridge sources,
    domain model coverage, streaming parser semantics, desktop-hosted persistence and 403/High-Risk
    non-widening invariants (with negative fixture), transport seam and manifest invariance, and
    JVM unit test suite coverage. Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hardcoded hex colors
      2  wire-protocol parity against CANONR-1065 C# RemoteBridge sources
      3  immutable domain models (5 runtimes, WAITING_FOR_INPUT, Chat Stream items, buffer, refusal)
      4  deterministic streaming parser (ANSI semantic colors, bounds, collapsible pills, prompt text)
      5  desktop-hosted persistence, sinceSeq catch-up, and 403/High-Risk guards (with negative fixture)
      6  BridgeConnectionSessionsTransport seam and AndroidManifest normal-only 2-permission invariant
      7  two JVM unit test suites covering parser, catch-up, persistence, keys, and 403/High-Risk mapping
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
$dataDir = Join-Path $srcRoot 'data\sessions'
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

function Test-SessionSafety([string]$ModelsText, [string]$RepoText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ModelsText.Contains('canSelfWiden: Boolean = false')) {
        $problems.Add('HighRiskRefusalInfo must default canSelfWiden to false')
    }
    if ($ModelsText.Contains('canSelfWiden = true') -or $RepoText.Contains('canSelfWiden = true')) {
        $problems.Add('canSelfWiden must never be true')
    }
    if (-not $RepoText.Contains('desktopSessionPreserved = true')) {
        $problems.Add('Offline result must assert desktopSessionPreserved = true')
    }
    $detachMatch = [regex]::Match($RepoText, '(?s)fun detachLocalView\([^)]*\)\s*\{.*?\n    \}')
    if (-not $detachMatch.Success) {
        $problems.Add('detachLocalView missing')
    }
    elseif ($detachMatch.Value -match 'VERB_SESSION_STOP|sendCommand\(') {
        $problems.Add('detachLocalView must never send session stop or bridge commands')
    }
    $offlineMatch = [regex]::Match($RepoText, '(?s)is ConnectionState\.Offline[\s\S]{0,1200}ConnectionState\.AuthRejected')
    if (-not $offlineMatch.Success) {
        $problems.Add('Offline connection state handler missing')
    }
    elseif ($offlineMatch.Value -match 'VERB_SESSION_STOP|stopSession\(') {
        $problems.Add('Offline transition must never stop desktop-hosted sessions')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors' {
    $required = @(
        'domain\sessions\RemoteSessionModels.kt',
        'domain\sessions\SessionOutputStreamParser.kt',
        'data\sessions\RemoteSessionWireDtos.kt',
        'data\sessions\RemoteSessionsTransport.kt',
        'data\sessions\RemoteSessionsRepository.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $newFiles = @(
        (Get-ChildItem -LiteralPath $domainDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $dataDir -Filter '*.kt') +
        @(
            (Get-Item -LiteralPath (Join-Path $testRoot 'RemoteSessionParserTest.kt')),
            (Get-Item -LiteralPath (Join-Path $testRoot 'RemoteSessionsRepositoryTest.kt'))
        )
    )
    foreach ($f in $newFiles) {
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

Run-Case '2. wire-protocol parity with CANONR-1065 C# RemoteBridge sources' {
    $catalog = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandCatalog.cs') -Raw
    $manifest = Get-Content -LiteralPath (Join-Path $repoRoot 'docs\cli-commands.pqshell.json') -Raw
    $dispatcher = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteCommandDispatcher.cs') -Raw
    $hooks = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteSessionLabHooks.cs') -Raw
    $adapters = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteStreamAdapters.cs') -Raw

    $models = Get-Content -LiteralPath (Join-Path $domainDir 'RemoteSessionModels.kt') -Raw
    $dtos = Get-Content -LiteralPath (Join-Path $dataDir 'RemoteSessionWireDtos.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'RemoteSessionsRepository.kt') -Raw

    foreach ($verb in @('sessions list', 'session launch', 'session attach', 'session input', 'session stop')) {
        Assert-That ($catalog.Contains("`"$verb`"") -and $repo.Contains("`"$verb`"")) "verb mismatch with RemoteCommandCatalog.cs: $verb"
    }
    foreach ($key in @('tab', 'ctrl-c', 'esc', 'up', 'down', 'left', 'right', 'enter')) {
        Assert-That ($hooks.Contains("`"$key`"") -and $models.Contains("`"$key`"")) "special key mismatch with RemoteSessionLabHooks.cs: $key"
    }
    foreach ($mode in @('interrupt', 'graceful')) {
        Assert-That ($hooks.Contains("`"$mode`"") -and $models.Contains("`"$mode`"")) "stop mode mismatch with RemoteSessionLabHooks.cs: $mode"
    }
    foreach ($arg in @('project', 'ticket', 'runtime', 'preset', 'prompt')) {
        Assert-That ($manifest.Contains("`"name`": `"$arg`"") -and $models.Contains("put(`"$arg`"")) "session launch arg mismatch: $arg"
    }
    foreach ($field in @('since-seq', 'oldestSequence', 'latestSequence', 'resyncRequired', 'truncated', 'chunks')) {
        Assert-That ($dispatcher.Contains($field) -and ($dtos.Contains($field) -or $repo.Contains($field))) "attach field mismatch: $field"
    }
    foreach ($ev in @('terminal.output', 'terminal.state', 'terminal.snapshot', 'terminal.resized')) {
        Assert-That ($adapters.Contains("`"$ev`"") -and $repo.Contains("`"$ev`"")) "terminal stream event mismatch: $ev"
    }
}

Run-Case '3. immutable domain models cover runtimes, waiting state, chat items, buffer, and refusals' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'RemoteSessionModels.kt') -Raw
    foreach ($sym in @(
        'enum class RemoteAgentRuntime', 'CLAUDE', 'CODEX', 'GEMINI', 'ANTIGRAVITY', 'SINGLE_PASS_ROBOT',
        'enum class DesktopSessionState', 'WAITING_FOR_INPUT', 'isAmberWaiting',
        'data class LiveDesktopSession', 'LiveDesktopSessionOrder',
        'enum class SessionViewMode', 'CHAT_STREAM', 'RAW_TERMINAL',
        'sealed interface SessionChatItem', 'data class AgentMessage', 'data class ToolCallPill',
        'data class ErrorBlock', 'data class QuickPromptChip', 'data class StatusNotice',
        'data class RawTerminalLine', 'data class RawTerminalBufferSnapshot', 'val visibleLines',
        'data class HighRiskRefusalInfo', 'enum class HighRiskGrantStatus', 'sealed interface RemoteSessionOpResult'
    )) {
        Assert-That ($models.Contains($sym)) "RemoteSessionModels.kt missing: $sym"
    }
}

Run-Case '4. deterministic streaming parser handles ANSI, bounds, tool pills, errors, and prompts' {
    $parser = Get-Content -LiteralPath (Join-Path $domainDir 'SessionOutputStreamParser.kt') -Raw
    foreach ($sym in @(
        'class SessionOutputStreamParser',
        'ArrayDeque<RawTerminalLine>()',
        'ArrayDeque<SessionChatItem>()',
        'droppedLineCount',
        'partialLinePlainText',
        'isExpandedByDefault = false',
        'TerminalSemanticColor.DANGER',
        'TerminalSemanticColor.WARNING',
        'extractInlinePromptChips',
        'waitingForInputHint',
        'pendingCarriageReturn',
        'MAX_ESCAPE_SEQUENCE_CHARS',
        'fun reset()'
    )) {
        Assert-That ($parser.Contains($sym)) "SessionOutputStreamParser.kt missing: $sym"
    }
}

Run-Case '5. desktop persistence, catch-up, 403/High-Risk guards, and negative fixture' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'RemoteSessionModels.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'RemoteSessionsRepository.kt') -Raw
    $issues = @(Test-SessionSafety $models $repo)
    Assert-That ($issues.Count -eq 0) ("session safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: must catch self-widening and stop-on-detach.
    $badModels = $models.Replace('canSelfWiden: Boolean = false', 'canSelfWiden = true')
    $badRepo = $repo.Replace('if (_activeSessionId.value == cleanId) {', "sendCommand(VERB_SESSION_STOP)`n            if (_activeSessionId.value == cleanId) {")
    $badIssues = @(Test-SessionSafety $badModels $badRepo)
    Assert-That ($badIssues.Count -ge 2) "negative session fixture must flag injected flaws, got: $($badIssues -join '; ')"

    foreach ($sym in @(
        'since-seq', 'resyncRequired', 'catchUpAfterResume', 'startObserving',
        'SessionSyncStatus.OFFLINE_DESKTOP_ALIVE', 'SessionSyncStatus.RECONNECTING_CATCH_UP',
        'high-risk-grant-required', 'BridgeCommandOutcome.MissingGrant', 'BridgeCommandOutcome.AuthRejected',
        'isSafeSessionId'
    )) {
        Assert-That ($repo.Contains($sym)) "RemoteSessionsRepository.kt missing: $sym"
    }
}

Run-Case '6. transport seam adaptation and AndroidManifest zero-dangerous-permission invariance' {
    $transport = Get-Content -LiteralPath (Join-Path $dataDir 'RemoteSessionsTransport.kt') -Raw
    Assert-That ($transport.Contains('interface RemoteSessionsTransport') -and
        $transport.Contains('class BridgeConnectionSessionsTransport') -and
        $transport.Contains('BridgeConnectionManager')) `
        'RemoteSessionsTransport must adapt CANONR-1025 BridgeConnectionManager'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    foreach ($forbidden in @('CAMERA', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')) {
        Assert-That (-not $manifest.Contains($forbidden)) "AndroidManifest.xml must not request eager dangerous permission: $forbidden"
    }
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"') -and $manifest.Contains('allowBackup="false"')) `
        'AndroidManifest.xml must preserve usesCleartextTraffic=false and allowBackup=false'
}

Run-Case '7. JVM unit test suites cover parser, catch-up, persistence, keys, and 403 mapping' {
    $expectedTests = @{
        'RemoteSessionParserTest.kt' = @(
            'parsesAgentMessagesCollapsibleToolCallPillsAndHighlightedErrorBlocks',
            'preservesExactInteractivePromptTextAcrossChunkBoundariesAndAnsiCodes',
            'enforcesRawTerminalScrollbackBoundsAndTracksDroppedLines',
            'enforcesChatStreamItemBoundsAndDeterministicReset'
        )
        'RemoteSessionsRepositoryTest.kt' = @(
            'listsSessionsWithWaitingForInputAmberPriorityAndLaunchesSelectiveSession',
            'tracksSinceSeqCursorDeduplicatesLiveEventsAndRecoversGapsWithoutDuplication',
            'preservesDesktopSessionsAcrossOfflineDropsAndReplaysMissedOutputOnReconnect',
            'dispatchesSessionInputSpecialKeysAndStopModesWithWildcardGuard',
            'maps403AndHighRiskGrantRefusalsWithoutRetryOrSelfWidening'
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
Write-Host ("pqshell-android-sessions: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })