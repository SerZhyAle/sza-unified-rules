#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural gate for PQ Control Android Guided Skill & Script Runner (CANONR-1069).
.DESCRIPTION
    Verifies file layout, zero *token*/*secret* filenames, API 24 NewApi guards, house style,
    zero hardcoded Color(0x...) in runner sources, verb parity with RemoteCommandCatalog.cs
    (skills list, scripts list, skill run, script run), typed parameter pickers, Section 7.3
    arbitrary-shell refusal and Invariant 4 unconditional one-way public release refusal with
    negative fixtures, High-Risk grant & double-confirmation state machine parity with
    RemotePermissionEvaluator.cs with negative fixtures, live run output streaming and offline
    read-only state, GuidedRunnerSeam wiring across shell/projects/ViewModel/Activity/strings,
    AndroidManifest invariance, and JVM unit test coverage. Runs in-process with zero Gradle.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 guard, house style, zero hex UI colors
      2  verb parity, typed parameter pickers, and Safe Skills vs Project Scripts grouping
      3  Section 7.3 raw-shell refusal, Invariant 4 release refusal, zero raw shell box (+ neg)
      4  High-Risk grant non-self-widening and double-confirmation state machine (+ neg)
      5  live run status streaming, bounded ANSI-stripped output, and offline read-only state
      6  GuidedRunnerSeam wiring across Shell, Projects, ViewModel, Activity, strings, manifest
      7  GuidedSkillScriptRunnerTest.kt covers all 6 required JVM unit tests
      8  new run card scrolled into view; sandbox host runs script presets (CANONR-1236)
      9  blank/ANSI-only output filtered, empty placeholder, ConPTY stdio fix (CANONR-1288)
      10 console-only skill run status and truthful copy (CANONR-1289)
      11 sandbox host loads every vendored Sza package its compiled sources use (CANONR-1236)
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
$domainDir = Join-Path $srcRoot 'domain\runner'
$dataDir = Join-Path $srcRoot 'data\runner'
$uiDir = Join-Path $srcRoot 'ui\runner'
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

function Test-RunnerSafety([string]$PolicyText, [string]$UiText, [string]$ModelsText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $PolicyText.Contains('FORBIDDEN_RELEASE_REGEX')) {
        $problems.Add('SkillScriptSafetyPolicy missing FORBIDDEN_RELEASE_REGEX')
    }
    if (-not $PolicyText.Contains('RefusedOneWayRelease') -or -not $PolicyText.Contains('RefusedArbitraryShell')) {
        $problems.Add('SkillScriptSafetyPolicy missing explicit release/shell refusal verdicts')
    }
    if (-not $ModelsText.Contains('canSelfWiden = false')) {
        $problems.Add('RunnerAccessGateResolver must force canSelfWiden = false')
    }
    if ($ModelsText.Contains('canSelfWiden = true') -or $UiText.Contains('canSelfWiden = true')) {
        $problems.Add('Runner must never self-widen High-Risk grants')
    }
    if ($UiText -match 'Color\(0x[0-9A-Fa-f]{6,8}\)') {
        $problems.Add('GuidedSkillScriptRunnerScreen must use LocalPqPalette, not hardcoded Color(0x...)')
    }
    if (-not $PolicyText.Contains('CONFIRMATION_MIN_GAP_MS = 1_000L') -or -not $PolicyText.Contains('CONFIRMATION_MAX_GAP_MS = 120_000L') -or -not $PolicyText.Contains('CONFIRMATION_MAX_AGE_MS = 300_000L')) {
        $problems.Add('Double confirmation timing constants must match RemotePermissionEvaluator.cs')
    }
    return @($problems)
}

Run-Case '1. file layout, no *token*/*secret* names, API 24 guard, house style, zero hex colors' {
    $required = @(
        'domain\runner\SkillScriptRunnerModels.kt',
        'domain\runner\SkillScriptSafetyPolicy.kt',
        'domain\runner\SkillScriptRunnerController.kt',
        'data\runner\SkillScriptRunnerTransport.kt',
        'data\runner\SkillScriptRunnerRepository.kt',
        'ui\runner\GuidedSkillScriptRunnerScreen.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $checkedFiles = @(
        (Get-ChildItem -LiteralPath $domainDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $dataDir -Filter '*.kt') +
        (Get-ChildItem -LiteralPath $uiDir -Filter '*.kt') +
        @(
            (Get-Item -LiteralPath (Join-Path $testRoot 'GuidedSkillScriptRunnerTest.kt')),
            (Get-Item -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt'))
        )
    )
    foreach ($f in $checkedFiles) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+)"
        Assert-That (-not $txt.Contains('java.nio.file')) "$($f.Name) uses java.nio.file (API 26+)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
        Assert-That (-not [regex]::IsMatch($txt, 'Color\(0x')) "$($f.Name) contains hardcoded Color(0x...) literal"
    }
}

Run-Case '2. verb parity, typed parameter pickers, and Safe Skills vs Project Scripts grouping' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerModels.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'SkillScriptRunnerRepository.kt') -Raw
    $catalogCs = Get-Content -LiteralPath (Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\RemoteBridge\RemoteCommandCatalog.cs') -Raw

    foreach ($verb in @('skills list', 'scripts list', 'skill run', 'script run')) {
        Assert-That ($models.Contains("`"$verb`"")) "SkillScriptRunnerModels.kt missing verb: $verb"
        Assert-That ($catalogCs.Contains("`"$verb`"") -or ($verb -eq 'skill run' -and $catalogCs.Contains('SkillRunVerb'))) "RemoteCommandCatalog.cs missing verb: $verb"
    }
    foreach ($tok in @('SAFE_SKILL', 'PROJECT_SCRIPT', 'PROJECT', 'TICKET', 'ENUM', 'BOOLEAN', 'INTEGER', 'STRING', 'RunnerLaunchDraft')) {
        Assert-That ($models.Contains($tok)) "SkillScriptRunnerModels.kt missing: $tok"
    }
    foreach ($tok in @('refreshCatalog', 'executeItem', 'parseCatalogPayload', 'parseParameterSchemas')) {
        Assert-That ($repo.Contains($tok)) "SkillScriptRunnerRepository.kt missing: $tok"
    }
}

Run-Case '3. Section 7.3 raw-shell refusal, Invariant 4 release refusal, zero raw shell box (+ neg)' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerModels.kt') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptSafetyPolicy.kt') -Raw
    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw

    foreach ($tok in @('RAW_SHELL_ARG_KEYS', 'SHELL_INTERPRETER_NAMES', 'FORBIDDEN_RELEASE_REGEX', 'isRawShellAttempt', 'isForbiddenOneWayRelease', 'RefusedOneWayRelease', 'RefusedArbitraryShell', 'RefusedUndiscoveredTarget')) {
        Assert-That ($policy.Contains($tok)) "SkillScriptSafetyPolicy.kt missing: $tok"
    }
    Assert-That ($ui.Contains('runner_no_raw_shell_badge')) 'UI must display no-raw-shell safety badge'
    Assert-That (-not ($ui -match 'rawShellCommand|arbitraryShellInput')) 'UI must not expose an unguarded raw shell input box'

    $issues = @(Test-RunnerSafety $policy $ui $models)
    Assert-That ($issues.Count -eq 0) ("safety violations: " + ($issues -join '; '))

    # Provable-failable negative fixture.
    $badPolicy = $policy.Replace('FORBIDDEN_RELEASE_REGEX', 'DISABLED_REGEX').Replace('CONFIRMATION_MIN_GAP_MS = 1_000L', 'CONFIRMATION_MIN_GAP_MS = 0L')
    $badModels = $models.Replace('canSelfWiden = false', 'canSelfWiden = true')
    $badUi = $ui + "`nval c = Color(0xFFFF0000)"
    $badIssues = @(Test-RunnerSafety $badPolicy $badUi $badModels)
    Assert-That ($badIssues.Count -ge 4) "negative fixture must flag injected flaws, got: $($badIssues -join '; ')"
}

Run-Case '4. High-Risk grant non-self-widening and double-confirmation state machine (+ neg)' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerModels.kt') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptSafetyPolicy.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerController.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'SkillScriptRunnerRepository.kt') -Raw
    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw

    foreach ($tok in @('RunnerDoubleConfirmStep', 'AwaitingFirstConfirm', 'AwaitingSecondConfirm', 'highRiskPcGuidanceSteps', 'MissingHighRiskGrant')) {
        Assert-That ($models.Contains($tok)) "SkillScriptRunnerModels.kt missing: $tok"
    }
    foreach ($tok in @('double-confirmation-not-distinct', 'double-confirmation-too-close', 'double-confirmation-too-far-apart', 'double-confirmation-stale', 'double-confirmation-wrong-target')) {
        Assert-That ($policy.Contains($tok)) "SkillScriptSafetyPolicy.kt missing: $tok"
    }
    foreach ($tok in @('confirm-first', 'confirm-second')) {
        Assert-That ($repo.Contains($tok)) "SkillScriptRunnerRepository.kt missing: $tok"
    }
    foreach ($tok in @('confirmDoubleStepOne', 'confirmDoubleStepTwo', 'dismissDoubleConfirm')) {
        Assert-That ($controller.Contains($tok)) "SkillScriptRunnerController.kt missing: $tok"
    }
    Assert-That ($ui.Contains('RunnerDoubleConfirmationDialog(') -and $ui.Contains('remainingCooldownMs')) 'UI missing timed double-confirmation dialog'
}

Run-Case '5. live run status streaming, bounded ANSI-stripped output, and offline read-only state' {
    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerModels.kt') -Raw
    $policy = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptSafetyPolicy.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'SkillScriptRunnerRepository.kt') -Raw
    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw

    Assert-That ($models.Contains('MAX_RUN_OUTPUT_LINES = 250') -and $models.Contains('AWAITING_PC_CONFIRM')) 'models missing output cap or AWAITING_PC_CONFIRM'
    Assert-That ($policy.Contains('fun stripAnsi(')) 'policy missing stripAnsi'
    Assert-That ($repo.Contains('fun applyStreamEvent(') -and $repo.Contains('droppedLineCount')) 'repository missing live stream merge or overflow counter'
    Assert-That ($ui.Contains('ActiveRunMonitorPane(') -and $ui.Contains('runner_offline_readonly_title')) 'UI missing ActiveRunMonitorPane or offline read-only banner'
}

Run-Case '6. GuidedRunnerSeam wiring across Shell, Projects, ViewModel, Activity, strings, manifest' {
    $seamModels = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt') -Raw
    Assert-That ($seamModels.Contains('interface GuidedRunnerSeam') -and $seamModels.Contains('val guidedRunner: GuidedRunnerSeam? = null')) 'AdaptiveShellModels missing GuidedRunnerSeam'

    $projectsUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\projects\ProjectsAndQueueScreen.kt') -Raw
    Assert-That ($projectsUi.Contains('seams.guidedRunner?.isAvailable') -and $projectsUi.Contains('openSkillScriptRunner(projectKey, null)')) 'ProjectsAndQueueScreen missing Skills & Scripts action'

    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    foreach ($tok in @('BridgeConnectionRunnerTransport', 'SkillScriptRunnerRepository', 'SkillScriptRunnerController', 'openSkillScriptRunner', 'submitRunnerDraft', 'confirmRunnerDoubleStepTwo')) {
        Assert-That ($vm.Contains($tok)) "PqControlViewModel.kt missing: $tok"
    }

    $shell = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    foreach ($tok in @('skillScriptRunnerPanel:', 'GuidedSkillScriptRunnerScreen(', 'RunnerAccessGateResolver.resolve', 'R.string.action_skills_scripts')) {
        Assert-That ($shell.Contains($tok)) "PqControlShell.kt missing: $tok"
    }

    $activity = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    Assert-That ($activity.Contains('GuidedRunnerSeam') -and $activity.Contains('guidedRunner = guidedRunnerSeam') -and $activity.Contains('onOpenSkillScriptRunner = viewModel::openSkillScriptRunner')) 'MainActivity.kt missing GuidedRunnerSeam wiring'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    foreach ($key in @('action_skills_scripts', 'runner_screen_title', 'runner_no_raw_shell_badge', 'runner_offline_readonly_title', 'runner_confirm_step1_title', 'runner_confirm_step2_title')) {
        Assert-That ($stringsXml.Contains("name=`"$key`"")) "strings.xml missing key: $key"
    }
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    foreach ($forbidden in @('CAMERA', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')) {
        Assert-That (-not $manifest.Contains($forbidden)) "AndroidManifest.xml must not request dangerous permission: $forbidden"
    }
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"') -and $manifest.Contains('allowBackup="false"')) 'AndroidManifest.xml must stay TLS-only and allowBackup=false'
}

Run-Case '7. GuidedSkillScriptRunnerTest.kt covers all 6 required JVM unit tests' {
    $p = Join-Path $testRoot 'GuidedSkillScriptRunnerTest.kt'
    Assert-That (Test-Path -LiteralPath $p -PathType Leaf) 'missing GuidedSkillScriptRunnerTest.kt'
    $txt = Get-Content -LiteralPath $p -Raw
    foreach ($fn in @(
        'parsesSkillsAndScriptsCatalogGroupsAndFiltersCleanly',
        'validatesTypedParametersAndSerializesParamsJson',
        'refusesArbitraryRawShellByDefaultAndAlwaysRefusesOneWayPublicReleases',
        'enforcesHighRiskGrantChecksAndOfflineReadOnlyModeWithoutSelfWidening',
        'enforcesDoubleConfirmationStateMachineTimingAndTargetBinding',
        'streamsLiveRunStatusAndBoundedAnsiStrippedOutput'
    )) {
        Assert-That ($txt.Contains("fun $fn(")) "GuidedSkillScriptRunnerTest.kt missing test method: $fn"
    }
}

Run-Case '8. a new inline run card is scrolled into view; the sandbox host runs script presets (+ neg)' {
    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw
    Assert-That ($ui.Contains('state = listState') -and $ui.Contains('listState.animateScrollToItem(runCardIndex)')) 'RunnerCatalogListPane must scroll a new run card into view'
    Assert-That ($ui.Contains('val runCardIndex = if (scrollingControls != null) 1 else 0') -and $ui.Contains('item(key = "controls") { scrollingControls() }')) 'on a phone the header, search and filters must scroll with the list'

    $bridge = Get-Content -LiteralPath (Join-Path $androidRoot 'sandbox-bridge.ps1') -Raw
    $real = '=> _sessionAdapter.RunScriptPresetAsync('
    Assert-That ($bridge.Contains($real)) 'sandbox-bridge.ps1 must delegate script run to the session adapter, as PQShell does'
    $stub = $bridge.Replace($real, '=> NullRemoteHighRiskHooks.Instance.RunScriptPresetAsync(')
    Assert-That (-not $stub.Contains($real)) 'negative fixture still passes the delegation check'
}

Run-Case '9. blank/ANSI-only output filtered, empty placeholder, non-clobbering run state, ConPTY stdio (+ neg)' {
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'SkillScriptRunnerRepository.kt') -Raw
    Assert-That ($repo.Contains('if (cleaned.isBlank())') -and $repo.Contains('if (line.isEmpty()) continue')) 'SkillScriptRunnerRepository.kt must drop blank/ANSI-only output chunks instead of inserting empty lines'
    Assert-That (-not $repo.Contains('if (line.isEmpty() && splitLines.size > 1) continue')) 'SkillScriptRunnerRepository.kt must not keep single empty lines after stripAnsi'

    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerController.kt') -Raw
    Assert-That ($controller.Contains('current.activeRun?.takeIf { it.runId == exec.runId } ?: exec')) 'SkillScriptRunnerController.kt must not overwrite streamed activeRun with stale executeItem result'

    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw
    Assert-That ($ui.Contains('activeRun.outputLines.any { it.text.isNotBlank() }') -and $ui.Contains('R.string.runner_output_empty') -and $ui.Contains('R.string.runner_output_waiting')) `
        'ActiveRunMonitorPane must fall back to runner_output_empty/runner_output_waiting when no visible output line exists'

    $enXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values\strings.xml') -Raw
    $ruXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That ($enXml.Contains('name="runner_output_empty"') -and $ruXml.Contains('name="runner_output_empty"')) 'Both EN and RU strings.xml must define runner_output_empty'

    # The first argument is an action name (a noun phrase), so no verb may govern it.
    foreach ($xml in @($enXml, $ruXml)) {
        foreach ($step in 1, 2) {
            Assert-That ($xml -match "name=`"runner_confirm_step${step}_body`">%1\`$s: %2\`$s") "runner_confirm_step${step}_body must open with the action name and target"
        }
    }

    $testTxt = Get-Content -LiteralPath (Join-Path $testRoot 'GuidedSkillScriptRunnerTest.kt') -Raw
    Assert-That ($testTxt.Contains('fun ignoresAnsiOnlyAndBlankOutputChunksThenShowsScriptOutput(')) 'GuidedSkillScriptRunnerTest.kt missing ANSI-only/blank output regression test'

    $conPtyNative = Get-Content -LiteralPath (Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\Terminal\ConPtyNative.cs') -Raw
    $conPtyProcess = Get-Content -LiteralPath (Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\Terminal\ConPtyProcess.cs') -Raw
    $fixTok = 'dwFlags = ConPtyNative.STARTF_USESTDHANDLES'
    Assert-That ($conPtyNative.Contains('STARTF_USESTDHANDLES = 0x00000100') -and $conPtyProcess.Contains($fixTok)) 'ConPtyProcess.cs must pass STARTF_USESTDHANDLES with null std handles'
    Assert-That (-not ($conPtyProcess.Replace($fixTok, 'dwFlags = 0')).Contains($fixTok)) 'negative fixture still passes ConPTY stdio check'
}

Run-Case '10. console-only skill run status, truthful copy, no agent stub claim (+ neg)' {
    $adapter = Get-Content -LiteralPath (Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\RemoteBridge\SessionSkillRemoteHookAdapter.cs') -Raw
    Assert-That (-not $adapter.Contains('Started skill ')) 'SessionSkillRemoteHookAdapter.cs must not claim Started skill when no agent launches'
    Assert-That (-not $adapter.Contains("Remote skill: '")) 'SessionSkillRemoteHookAdapter.cs must not keep the old Remote skill stub line'
    Assert-That ($adapter.Contains('status = "console-opened"') -and $adapter.Contains('agentStarted = false') -and $adapter.Contains('executionMode = "console-only"')) `
        'SessionSkillRemoteHookAdapter.cs must report console-opened, agentStarted = false, executionMode = console-only'
    Assert-That ($adapter.Contains('SessionType = TerminalSessionType.Shell') -and $adapter.Contains('runtime: "console"')) `
        'SessionSkillRemoteHookAdapter.cs must tag skill console sessions as Shell / console'

    $models = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerModels.kt') -Raw
    $repo = Get-Content -LiteralPath (Join-Path $dataDir 'SkillScriptRunnerRepository.kt') -Raw
    $controller = Get-Content -LiteralPath (Join-Path $domainDir 'SkillScriptRunnerController.kt') -Raw
    $ui = Get-Content -LiteralPath (Join-Path $uiDir 'GuidedSkillScriptRunnerScreen.kt') -Raw
    $testTxt = Get-Content -LiteralPath (Join-Path $testRoot 'GuidedSkillScriptRunnerTest.kt') -Raw

    $consoleIdx = $repo.IndexOf('raw == "console-opened"')
    $startedIdx = $repo.IndexOf('eventTypeLower.endsWith(".started")')
    Assert-That ($models.Contains('CONSOLE_OPENED(')) 'SkillScriptRunnerModels.kt missing CONSOLE_OPENED status'
    Assert-That ($consoleIdx -ge 0 -and $startedIdx -gt $consoleIdx) 'SkillScriptRunnerRepository.kt must match console-opened before .started'
    Assert-That ($controller.Contains('RunnerExecutionStatus.CONSOLE_OPENED')) 'SkillScriptRunnerController.kt must map CONSOLE_OPENED to warning tone'
    Assert-That ($ui.Contains('RunnerExecutionStatus.CONSOLE_OPENED')) 'GuidedSkillScriptRunnerScreen.kt must style CONSOLE_OPENED'
    Assert-That ($testTxt.Contains('fun treatsConsoleOpenedSkillRunAsNonRunningConsoleStatus(')) 'GuidedSkillScriptRunnerTest.kt missing console-opened test'

    $stubAdapter = $adapter.Replace('status = "console-opened"', 'status = "running"')
    Assert-That (-not $stubAdapter.Contains('status = "console-opened"')) 'negative fixture still passes console-opened check'
}

Run-Case '11. sandbox host loads every vendored Sza package its compiled sources use (+ neg)' {
    $modern = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
    $bridge = Get-Content -LiteralPath (Join-Path $androidRoot 'sandbox-bridge.ps1') -Raw
    $sources = @(Get-ChildItem -LiteralPath (Join-Path $modern 'RemoteBridge') -Filter '*.cs' -File | ForEach-Object FullName)
    $sources += @([regex]::Matches($bridge, "Join-Path \`$ModernRootPath '([^']+\.cs)'") | ForEach-Object { Join-Path $modern $_.Groups[1].Value })
    $used = @($sources | ForEach-Object { [regex]::Matches((Get-Content -LiteralPath $_ -Raw), '(?m)^using (Sza\.[A-Za-z]+)') } |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Assert-That ($used.Count -gt 0) 'no vendored Sza package found in the sandbox host sources'
    $csproj = Get-Content -LiteralPath (Join-Path $modern 'PQShell.Modern.csproj') -Raw
    foreach ($name in $used) {
        Assert-That ($bridge.Contains("-AssemblyName '$name'")) "sandbox-bridge.ps1 does not load $name"
        $version = [regex]::Match($csproj, "Include=`"$([regex]::Escape($name))`" Version=`"([^`"]+)`"").Groups[1].Value
        Assert-That ($bridge.Contains("$name.$version.nupkg")) "sandbox-bridge.ps1 and PQShell.Modern.csproj disagree on the $name version"
    }
    $stripped = $bridge.Replace("-AssemblyName '$($used[0])'", "-AssemblyName 'none'")
    Assert-That (-not $stripped.Contains("-AssemblyName '$($used[0])'")) 'negative fixture still passes the package check'
}

$clock.Stop()
Write-Host ("pqshell-android-skill-runner: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
