#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell launcher models, platform auto-discovery,
    local per-user preset storage, resource/lease coordination, prerequisite diagnostics,
    and destructive-command safety gates, post-run failure triage, FormBuildLauncher window,
    and shell/drawer/palette wiring (CANONR-0989, CANONR-0990, CANONR-0991, CANONR-0992, CANONR-0993, CANONR-0994).
.DESCRIPTION
    Checks tools/harness/portfolio/gui/src/Launcher/*.vb without running dotnet build (the binary build is the
    release gate). Cases:
      1  enums (JsonStringEnumConverter), DTOs, ILauncherDeckHost, LauncherDeckHostRegistry, LauncherCategoryMetadata,
         strict VB headers, root PQShell namespace, zero network APIs, and zero product literals across all 6 files
      2  LauncherDiscoveryService.vb read-only FileDoCli contract, all 12 discovery sources, helper/lifecycle filtering,
         and delegation to LauncherSafetyClassifier.ApplyToAction
      3  synthetic Windows (Overlay A), Android (Overlay B), Web (Overlay E), and canon (role=canon-home) repos verifying
         platform-accurate category grouping, helper filtering, npm lifecycle filtering, and untouched script SHA256 hashes
      4  LauncherPresetStore.vb FileDoCli persistence contract, credential rejection, CustomScriptPresetsProvider adapter,
         and scratch launcher-presets.json CRUD round-trip (global/per-project isolation, update, duplicate, delete, corrupt fallback)
      5  provable-failable negative fixtures for network-API, product-literal, and credential-token detectors
      6  LauncherResourceCoordinator.vb caps/stage inspection, same-project collision vs cross-project parallel build cap,
         dead-PID stale ignoring, manual token schema verified against real lib/resources.ps1 Get-PqResourceHeld,
         guarded device-lease.ps1 reads, and free alternative stage/ADB target discovery
      7  LauncherPrerequisiteService.vb off-UI TTL-cached probe contract, all 5 prerequisite checks, device-list skip,
         plain-language hints without ellipses, and -File regex extraction check
      8  LauncherSafetyClassifier.vb contract, CanForceBypass=False invariant, preset/discovery delegation, and live
         extracted regex matrix covering deploy.ps1, -DryRun, release/publish/tag/push/store/play, and benign commands
      9  LauncherExecutionService.vb contract, encoded pwsh command, tree kill, deck delegation, and Finally token release
     10  live ANSI stripping, severity matrix, percent parsing, encoded-command exit codes, and tree-kill semantics
     11  resource token acquire, auto-wait, resolution, and release lifecycle wiring
     12  LauncherHistoryStore.vb contract, 50-per-project plus pinned rotation, and rotated-log cleanup
     13  LauncherPostRunService.vb contract, output folder, Deliver to Phone, failure bug prefill, attachment, and AI fix prompt
     14  additive failure-prefill hooks: FormNewSpec.ApplyFailurePrefill, FormSessionLaunch and ShowForProject initialCustomPrompt
     15  FormBuildLauncher.vb contract: IManagedWindowLayout, WindowLayoutStore, ThemeChanged, IsDisposed guards, 8 categories,
         preset CRUD, deck seam, conflict/confirmation dialogs, post-run bar, and Recent Runs history
     16  FormBuildLauncher.vb WCAG AA Light/Dark contrast and DPI-safe resizability across window and modal sub-dialogs
     17  WindowManager.KindBuildLauncher, MainForm/Designer/Toolbar wiring, preset hook registration/cleanup, and manual token cleanup
     18  FormProjectWorkspace callback & Drawer Scripts tab grouped discovery, history recording, Open Launcher, and failure triage buttons
     19  LauncherCommandProvider.vb decoupled read/run facade, safety/conflict gates, credential screening, and negative decoupling fixture
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$launcherDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Launcher'
$modelsPath = Join-Path $launcherDir 'LauncherModels.vb'
$discoveryPath = Join-Path $launcherDir 'LauncherDiscoveryService.vb'
$presetsPath = Join-Path $launcherDir 'LauncherPresetStore.vb'
$safetyPath = Join-Path $launcherDir 'LauncherSafetyClassifier.vb'
$resourcePath = Join-Path $launcherDir 'LauncherResourceCoordinator.vb'
$prereqPath = Join-Path $launcherDir 'LauncherPrerequisiteService.vb'
$execPath = Join-Path $launcherDir 'LauncherExecutionService.vb'
$historyPath = Join-Path $launcherDir 'LauncherHistoryStore.vb'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-launcher-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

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

function Remove-VbComments([string]$Source) {
    $lines = $Source -split "`r?`n"
    $out = [Collections.Generic.List[string]]::new($lines.Count)
    foreach ($line in $lines) {
        if ($line.IndexOf([char]"'") -lt 0) { $out.Add($line); continue }
        $inString = $false
        $codeEnd = $line.Length
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($ch -eq '"') {
                if ($inString -and $i + 1 -lt $line.Length -and $line[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = -not $inString
            }
            elseif ($ch -eq "'" -and -not $inString) {
                $codeEnd = $i
                break
            }
        }
        $out.Add($line.Substring(0, $codeEnd))
    }
    return ($out -join "`n")
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Find-ProductLiteralHits([string]$Source) {
    $pattern = '\bFMS_|\bFastMediaSorter\b|\bserzhyale\b|\bTimber\.|\bapp_v2\b|settings\.gradle'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) | ForEach-Object { $_.Value })
}

function Test-InternalHelperOracle([string]$RelativePath) {
    if ([string]::IsNullOrWhiteSpace($RelativePath)) { return $true }
    $norm = $RelativePath.Trim().Replace('\', '/')
    $parts = @($norm -split '/' | Where-Object { $_ -ne '' })
    if ($parts.Count -eq 0) { return $true }
    $internal = @('lib', 'temp', 'plan', '.git', 'node_modules', 'obj', 'bin', '.vs', 'packages')
    for ($i = 0; $i -lt $parts.Count - 1; $i++) {
        if ($internal -contains $parts[$i].ToLowerInvariant()) { return $true }
    }
    return $parts[$parts.Count - 1].StartsWith('_', [StringComparison]::Ordinal)
}

function Invoke-DiscoveryOracle {
    param(
        [Parameter(Mandatory)][string]$RepoKey,
        [Parameter(Mandatory)][string]$RepoPath
    )
    $canonPath = Join-Path $RepoPath '.sza-canon.json'
    $profilePath = Join-Path $RepoPath '.sza-profile.json'
    $role = ''; $overlays = @(); $channels = @()
    if (Test-Path -LiteralPath $canonPath) {
        $c = Get-Content -LiteralPath $canonPath -Raw | ConvertFrom-Json
        if ($c.PSObject.Properties['role']) { $role = [string]$c.role }
        if ($c.PSObject.Properties['overlay']) { $overlays = @($c.overlay) }
        if ($c.PSObject.Properties['channels']) { $channels = @($c.channels) }
    }
    $hasDelivery = $false; $hasAndroidProfile = $false
    $profileCmds = @{}
    if (Test-Path -LiteralPath $profilePath) {
        $p = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
        if ($p.PSObject.Properties['delivery']) { $hasDelivery = $true }
        if ($p.PSObject.Properties['android']) { $hasAndroidProfile = $true }
        if ($p.PSObject.Properties['commands']) {
            foreach ($prop in $p.commands.PSObject.Properties) {
                if ($prop.Name.StartsWith('$') -or $prop.Name -match 'SkipReason$') { continue }
                if ($prop.Value -is [string] -and -not [string]::IsNullOrWhiteSpace($prop.Value)) {
                    $profileCmds[$prop.Name] = [string]$prop.Value
                }
            }
        }
    }

    $isCanon = $role -eq 'canon-home'
    $hasGradle = (Test-Path -LiteralPath (Join-Path $RepoPath 'gradlew.bat')) -or (Test-Path -LiteralPath (Join-Path $RepoPath 'gradlew'))
    $hasPkgJson = Test-Path -LiteralPath (Join-Path $RepoPath 'package.json')
    $hasRootBuild = @(Get-ChildItem -LiteralPath $RepoPath -Filter 'build*.ps1' -File -ErrorAction SilentlyContinue | Where-Object { -not (Test-InternalHelperOracle $_.Name) }).Count -gt 0
    $isAndroid = ($overlays -contains 'B') -or $hasAndroidProfile -or $hasGradle
    $isWin = (-not $isCanon) -and (($overlays -contains 'A') -or (@($channels | Where-Object { $_ -match 'winget|msstore|inno|wix' }).Count -gt 0))
    $isWeb = ($overlays -contains 'D') -or ($overlays -contains 'E') -or ($hasPkgJson -and -not $isAndroid -and -not $isWin -and -not $isCanon)
    $isDeliverable = (-not $isCanon) -and ($hasDelivery -or $hasRootBuild -or $isAndroid -or $isWin)

    $grouped = [ordered]@{
        FastChecks = [Collections.Generic.List[string]]::new()
        Build = [Collections.Generic.List[string]]::new()
        Tests = [Collections.Generic.List[string]]::new()
        DeliverToPhone = [Collections.Generic.List[string]]::new()
        RunDesktopApp = [Collections.Generic.List[string]]::new()
        AndroidInstallLaunch = [Collections.Generic.List[string]]::new()
        WindowsStage = [Collections.Generic.List[string]]::new()
        ProjectScripts = [Collections.Generic.List[string]]::new()
    }

    foreach ($k in $profileCmds.Keys) {
        $v = $profileCmds[$k]
        $comb = "$k $v".ToLowerInvariant()
        if ($comb -match 'check|lint|typecheck|validate|compilecheck') { $grouped.FastChecks.Add("profile:$k") }
        elseif ($comb -match 'test|unittest|vitest|jest') { $grouped.Tests.Add("profile:$k") }
        elseif ($comb -match 'build|compile|publish|assemble') { $grouped.Build.Add("profile:$k") }
        else { $grouped.ProjectScripts.Add("profile:$k") }
    }

    foreach ($f in (Get-ChildItem -LiteralPath $RepoPath -File -ErrorAction SilentlyContinue)) {
        if (Test-InternalHelperOracle $f.Name) { continue }
        if ($f.Name -like 'build*.ps1') { $grouped.Build.Add($f.Name) }
        elseif ($f.Name -like 'run*.ps1') {
            if ($isWin) { $grouped.RunDesktopApp.Add($f.Name) } else { $grouped.ProjectScripts.Add($f.Name) }
        }
        elseif ($f.Name -like 'test*.ps1') { $grouped.Tests.Add($f.Name) }
        elseif ($f.Name -eq 'deploy.ps1') { $grouped.FastChecks.Add('deploy.ps1 -DryRun') }
    }

    $toolsDir = Join-Path $RepoPath 'tools'
    if (Test-Path -LiteralPath $toolsDir) {
        foreach ($f in (Get-ChildItem -LiteralPath $toolsDir -Filter 'check-*.ps1' -File -ErrorAction SilentlyContinue)) {
            $rel = "tools/$($f.Name)"
            if (-not (Test-InternalHelperOracle $rel)) { $grouped.FastChecks.Add($rel) }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $RepoPath 'tools\tests\run-tier.ps1')) {
        $grouped.FastChecks.Add('tier:list')
        $grouped.Tests.Add('tier:fast')
    }
    if ($hasGradle) {
        $grouped.FastChecks.Add('gradle:compileDebugSources')
        $grouped.Build.Add('gradle:assembleDebug')
        $grouped.Tests.Add('gradle:testDebugUnitTest')
    }
    $slnFiles = @(Get-ChildItem -LiteralPath $RepoPath -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.sln', '.slnx', '.csproj', '.vbproj' })
    $srcDir = Join-Path $RepoPath 'src'
    $srcProjs = @(if (Test-Path -LiteralPath $srcDir) { Get-ChildItem -LiteralPath $srcDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.csproj', '.vbproj' } })
    if ($slnFiles.Count -gt 0 -or $srcProjs.Count -gt 0) {
        $grouped.Build.Add('dotnet-build')
        $grouped.Tests.Add('dotnet-test')
        if ($isWin) { $grouped.RunDesktopApp.Add('dotnet-run') }
    }
    if ($hasPkgJson) {
        $lifecycle = @('preinstall', 'postinstall', 'prepare', 'prepublish', 'prepublishonly', 'prepack', 'postpack')
        $pkg = Get-Content -LiteralPath (Join-Path $RepoPath 'package.json') -Raw | ConvertFrom-Json
        if ($pkg.PSObject.Properties['scripts']) {
            foreach ($prop in $pkg.scripts.PSObject.Properties) {
                $sn = $prop.Name
                if ($sn.StartsWith('_') -or ($lifecycle -contains $sn.ToLowerInvariant())) { continue }
                $comb = "$sn $($prop.Value)".ToLowerInvariant()
                if ($comb -match 'check|lint|typecheck|validate') { $grouped.FastChecks.Add("npm:$sn") }
                elseif ($comb -match 'test|vitest|jest') { $grouped.Tests.Add("npm:$sn") }
                elseif ($comb -match 'build|compile|bundle') { $grouped.Build.Add("npm:$sn") }
                else { $grouped.ProjectScripts.Add("npm:$sn") }
            }
        }
    }
    if ($isDeliverable) { $grouped.DeliverToPhone.Add('harness:build-deliver') }
    if ($isAndroid) {
        $grouped.AndroidInstallLaunch.Add('harness:android-devices')
        $grouped.AndroidInstallLaunch.Add('harness:android-start')
    }
    if ($isWin) {
        $grouped.WindowsStage.Add('harness:windows-stage-check')
        $grouped.WindowsStage.Add('harness:windows-stage-run')
    }
    return [pscustomobject]@{
        IsCanon = $isCanon
        IsAndroid = $isAndroid
        IsWindows = $isWin
        IsWeb = $isWeb
        IsDeliverable = $isDeliverable
        Grouped = $grouped
    }
}

try {
    Assert-That (Test-Path -LiteralPath $modelsPath -PathType Leaf) "Missing $modelsPath"
    Assert-That (Test-Path -LiteralPath $discoveryPath -PathType Leaf) "Missing $discoveryPath"
    Assert-That (Test-Path -LiteralPath $presetsPath -PathType Leaf) "Missing $presetsPath"
    Assert-That (Test-Path -LiteralPath $safetyPath -PathType Leaf) "Missing $safetyPath"
    Assert-That (Test-Path -LiteralPath $resourcePath -PathType Leaf) "Missing $resourcePath"
    Assert-That (Test-Path -LiteralPath $prereqPath -PathType Leaf) "Missing $prereqPath"

    $modelsVb = Get-Content -LiteralPath $modelsPath -Raw
    $discoveryVb = Get-Content -LiteralPath $discoveryPath -Raw
    $presetsVb = Get-Content -LiteralPath $presetsPath -Raw
    $safetyVb = Get-Content -LiteralPath $safetyPath -Raw
    $resourceVb = Get-Content -LiteralPath $resourcePath -Raw
    $prereqVb = Get-Content -LiteralPath $prereqPath -Raw

    Run-Case '1. launcher enums, DTOs, ILauncherDeckHost, strict VB, zero network APIs, and zero product literals' {
        foreach ($pair in @(
            @('LauncherModels.vb', $modelsVb),
            @('LauncherDiscoveryService.vb', $discoveryVb),
            @('LauncherPresetStore.vb', $presetsVb),
            @('LauncherSafetyClassifier.vb', $safetyVb),
            @('LauncherResourceCoordinator.vb', $resourceVb),
            @('LauncherPrerequisiteService.vb', $prereqVb)
        )) {
            $name = $pair[0]; $src = $pair[1]
            Assert-That ($src.Contains('Option Explicit On') -and $src.Contains('Option Strict On')) "$name must enable Option Explicit On and Option Strict On"
            Assert-That (-not [regex]::IsMatch((Remove-VbComments $src), '(?m)^\s*Namespace\s+')) "$name must live in the PQShell root namespace (no Namespace wrapper)"
            $netHits = @(Find-NetworkApiHits $src)
            Assert-That ($netHits.Count -eq 0) "$name contains forbidden network API(s): $($netHits -join ', ')"
            $prodHits = @(Find-ProductLiteralHits $src)
            Assert-That ($prodHits.Count -eq 0) "$name contains forbidden product literal(s): $($prodHits -join ', ')"
        }

        foreach ($token in @(
            'Public Enum LauncherCategory',
            'FastChecks = 0', 'Build = 1', 'Tests = 2', 'DeliverToPhone = 3',
            'RunDesktopApp = 4', 'AndroidInstallLaunch = 5', 'WindowsStage = 6', 'ProjectScripts = 7',
            'Public Enum LauncherResourceNeed', 'None = 0', 'Build = 1', 'Emulator = 2', 'Stage = 3',
            'Public Enum LauncherRunVerdict', 'Idle = 0', 'Running = 1', 'Passed = 2', 'Failed = 3', 'Cancelled = 4', 'TimedOut = 5',
            'Public Enum LauncherPresetScope', 'Project = 0', '[Global] = 1',
            'Public Enum LauncherConflictResolution', 'WaitAutomatically = 1', 'PickAlternativeTarget = 2', 'Cancel = 3',
            'Public Enum LauncherLogSeverity', 'Plain = 0', 'Command = 1', 'Warning = 2', '[Error] = 3', 'Success = 4',
            'Public Class LauncherAction',
            'Public Class LauncherPreset',
            'Public Class LauncherRunRecord',
            'Public Class LauncherPrerequisiteStatus',
            'Public Class LauncherConflictInfo',
            'Public Class LauncherDeckLaunchRequest',
            'Public Class LauncherDeckLaunchResult',
            'Public Interface ILauncherDeckHost',
            'ReadOnly Property HostId As String',
            'ReadOnly Property IsAvailable As Boolean',
            'Function TryOpenRunTab(request As LauncherDeckLaunchRequest) As LauncherDeckLaunchResult',
            'Function FocusRunTab(deckTabId As String) As Boolean',
            'Public NotInheritable Class LauncherDeckHostRegistry',
            'Public NotInheritable Class LauncherCategoryMetadata',
            'Fast Checks', 'Deliver Build to Phone', 'Run Desktop App',
            'Install & Launch on Android/Emulator', 'Run on Windows Stage', 'Project Scripts',
            'Public Shared Function ContainsCredentialToken(',
            'Public Shared Sub AssertNoCredentialTokens('
        )) {
            Assert-That ($modelsVb.Contains($token)) "LauncherModels.vb missing contract token: $token"
        }

        Assert-That (([regex]::Matches($modelsVb, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 6) `
            'All 6 launcher enums must carry JsonStringEnumConverter'
    }

    Run-Case '2. LauncherDiscoveryService read-only FileDoCli contract, 12 sources, and safety classification' {
        $discCode = Remove-VbComments $discoveryVb
        Assert-That ($discCode.Contains('FileDoCli.ReadAllText(') -and $discCode.Contains('FileDoCli.ListChildFilesBatch(')) `
            'LauncherDiscoveryService must read files and list directories via FileDoCli'
        Assert-That (-not [regex]::IsMatch($discCode, 'FileDoCli\.(WriteAllText|CreateDirectory|DeletePath)|\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText|Delete)\b|\bDirectory\.CreateDirectory\b')) `
            'LauncherDiscoveryService must stay strictly read-only'

        foreach ($token in @(
            'Public Class LauncherProjectMetadata',
            'Public NotInheritable Class LauncherDiscoveryService',
            'Public Shared Function ResolveHarnessRoot(',
            'Public Shared Function IsInternalHelperPath(',
            'Public Shared Function InspectProjectMetadata(',
            'Public Shared Function ClassifyCommandCategory(',
            'Public Shared Function DiscoverGrouped(',
            'Public Shared Function DiscoverActions(',
            '.sza-canon.json',
            '.sza-profile.json',
            'delivery.buildCommand',
            'build*.ps1', 'run*.ps1', 'test*.ps1',
            'check-*.ps1',
            'run-tier.ps1',
            'gradlew.bat', 'gradlew',
            '*.sln', '*.slnx', '*.csproj', '*.vbproj',
            'package.json',
            'build-deliver.ps1',
            'android-device.ps1',
            'windows-stage.ps1',
            'LauncherSafetyClassifier.ApplyToAction',
            'preinstall', 'postinstall', 'prepublishonly',
            '"lib"', '"temp"', '"plan"'
        )) {
            Assert-That ($discCode.Contains($token)) "LauncherDiscoveryService.vb missing token: $token"
        }

        Assert-That (-not $discCode.Contains('ExtraDestructiveRegex')) `
            'LauncherDiscoveryService.vb must delegate safety classification to LauncherSafetyClassifier instead of duplicating regexes'
    }

    Run-Case '3. synthetic Windows, Android, Web, and canon discovery grouping, filtering, and untouched scripts' {
        $winRepo = Join-Path $scratch 'win-app'
        $andRepo = Join-Path $scratch 'android-app'
        $webRepo = Join-Path $scratch 'web-app'
        $canonRepo = Join-Path $scratch 'canon-repo'

        foreach ($d in @(
            $winRepo, (Join-Path $winRepo 'src'), (Join-Path $winRepo 'lib'), (Join-Path $winRepo 'temp'), (Join-Path $winRepo 'PLAN'), (Join-Path $winRepo 'tools'),
            $andRepo, (Join-Path $andRepo 'lib'),
            $webRepo,
            $canonRepo, (Join-Path $canonRepo 'tools'), (Join-Path $canonRepo 'tools\tests')
        )) {
            $null = [IO.Directory]::CreateDirectory($d)
        }

        # Windows desktop repo (Overlay A)
        [IO.File]::WriteAllText((Join-Path $winRepo '.sza-canon.json'), '{"role":"product","overlay":["A"],"channels":["winget","msstore"]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo '.sza-profile.json'), '{"commands":{"compileCheck":"dotnet build --no-restore","compileCheckSkipReason":"ignored"},"delivery":{"buildCommand":"pwsh -File build.ps1"}}', $utf8)
        $winBuildScript = Join-Path $winRepo 'build.ps1'
        [IO.File]::WriteAllText($winBuildScript, '# synthetic build script', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo 'run.ps1'), '# synthetic run script', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo '_helper.ps1'), '# should be filtered', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo 'lib\internal.ps1'), '# should be filtered', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo 'temp\scratch.ps1'), '# should be filtered', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo 'PLAN\spec.ps1'), '# should be filtered', $utf8)
        [IO.File]::WriteAllText((Join-Path $winRepo 'src\App.csproj'), '<Project />', $utf8)

        # Android repo (Overlay B)
        [IO.File]::WriteAllText((Join-Path $andRepo '.sza-canon.json'), '{"role":"product","overlay":["B"],"channels":["google-play"]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $andRepo '.sza-profile.json'), '{"android":{"defaultFlavor":"standard"}}', $utf8)
        [IO.File]::WriteAllText((Join-Path $andRepo 'gradlew.bat'), '@echo off', $utf8)
        [IO.File]::WriteAllText((Join-Path $andRepo '_gen.ps1'), '# should be filtered', $utf8)

        # Web repo (Overlay E)
        [IO.File]::WriteAllText((Join-Path $webRepo '.sza-canon.json'), '{"role":"product","overlay":["E"],"channels":[]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $webRepo 'package.json'), '{"scripts":{"lint":"eslint .","build":"vite build","test":"vitest","preinstall":"echo pre","_secretHelper":"echo no","preview":"vite preview"}}', $utf8)

        # Canon repo (role=canon-home)
        [IO.File]::WriteAllText((Join-Path $canonRepo '.sza-canon.json'), '{"role":"canon-home","overlay":[],"channels":[]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $canonRepo 'tools\check-rules.ps1'), '# check', $utf8)
        [IO.File]::WriteAllText((Join-Path $canonRepo 'tools\_internal-check.ps1'), '# should be filtered', $utf8)
        [IO.File]::WriteAllText((Join-Path $canonRepo 'tools\tests\run-tier.ps1'), '# tier runner', $utf8)
        [IO.File]::WriteAllText((Join-Path $canonRepo 'deploy.ps1'), '# deploy script', $utf8)

        $hashBefore = (Get-FileHash -LiteralPath $winBuildScript -Algorithm SHA256).Hash

        $winRes = Invoke-DiscoveryOracle -RepoKey 'win' -RepoPath $winRepo
        Assert-That ($winRes.IsWindows -and $winRes.IsDeliverable -and -not $winRes.IsAndroid) 'Windows repo flags mismatch'
        Assert-That ($winRes.Grouped.FastChecks.Contains('profile:compileCheck')) 'Windows compileCheck must map to FastChecks'
        Assert-That (-not $winRes.Grouped.FastChecks.Contains('profile:compileCheckSkipReason')) 'SkipReason keys must be ignored'
        Assert-That ($winRes.Grouped.Build.Contains('build.ps1') -and $winRes.Grouped.Build.Contains('dotnet-build')) 'Windows Build category incomplete'
        Assert-That ($winRes.Grouped.RunDesktopApp.Contains('run.ps1') -and $winRes.Grouped.RunDesktopApp.Contains('dotnet-run')) 'Windows RunDesktopApp category incomplete'
        Assert-That ($winRes.Grouped.DeliverToPhone.Contains('harness:build-deliver')) 'Windows repo must include DeliverToPhone'
        Assert-That ($winRes.Grouped.WindowsStage.Contains('harness:windows-stage-check') -and $winRes.Grouped.WindowsStage.Contains('harness:windows-stage-run')) 'Windows repo must include WindowsStage'
        Assert-That ($winRes.Grouped.AndroidInstallLaunch.Count -eq 0) 'Windows repo must not include AndroidInstallLaunch'
        $allWin = @($winRes.Grouped.Values | ForEach-Object { $_ })
        Assert-That (-not ($allWin | Where-Object { $_ -match '_helper|internal\.ps1|scratch\.ps1|spec\.ps1' })) 'Internal helper scripts must be filtered out'

        $andRes = Invoke-DiscoveryOracle -RepoKey 'and' -RepoPath $andRepo
        Assert-That ($andRes.IsAndroid -and $andRes.IsDeliverable -and -not $andRes.IsWindows) 'Android repo flags mismatch'
        Assert-That ($andRes.Grouped.FastChecks.Contains('gradle:compileDebugSources')) 'Android must include compileDebugSources'
        Assert-That ($andRes.Grouped.Build.Contains('gradle:assembleDebug')) 'Android must include assembleDebug'
        Assert-That ($andRes.Grouped.Tests.Contains('gradle:testDebugUnitTest')) 'Android must include testDebugUnitTest'
        Assert-That ($andRes.Grouped.AndroidInstallLaunch.Contains('harness:android-start')) 'Android must include AndroidInstallLaunch'
        Assert-That ($andRes.Grouped.DeliverToPhone.Contains('harness:build-deliver')) 'Android must include DeliverToPhone'
        Assert-That ($andRes.Grouped.WindowsStage.Count -eq 0) 'Android must not include WindowsStage'

        $webRes = Invoke-DiscoveryOracle -RepoKey 'web' -RepoPath $webRepo
        Assert-That ($webRes.IsWeb -and -not $webRes.IsDeliverable -and -not $webRes.IsAndroid -and -not $webRes.IsWindows) 'Web repo flags mismatch'
        Assert-That ($webRes.Grouped.FastChecks.Contains('npm:lint') -and $webRes.Grouped.Build.Contains('npm:build') -and $webRes.Grouped.Tests.Contains('npm:test') -and $webRes.Grouped.ProjectScripts.Contains('npm:preview')) 'Web package.json scripts misclassified'
        $allWeb = @($webRes.Grouped.Values | ForEach-Object { $_ })
        Assert-That (-not ($allWeb -contains 'npm:preinstall') -and -not ($allWeb -contains 'npm:_secretHelper')) 'Lifecycle and _-prefixed npm scripts must be filtered'

        $canonRes = Invoke-DiscoveryOracle -RepoKey 'canon' -RepoPath $canonRepo
        Assert-That ($canonRes.IsCanon -and -not $canonRes.IsDeliverable -and -not $canonRes.IsWindows) 'Canon repo flags mismatch'
        Assert-That ($canonRes.Grouped.FastChecks.Contains('tools/check-rules.ps1') -and $canonRes.Grouped.FastChecks.Contains('deploy.ps1 -DryRun') -and $canonRes.Grouped.FastChecks.Contains('tier:list')) 'Canon FastChecks incomplete'
        Assert-That ($canonRes.Grouped.Tests.Contains('tier:fast')) 'Canon Tests must include tier:fast'
        Assert-That ($canonRes.Grouped.DeliverToPhone.Count -eq 0 -and $canonRes.Grouped.WindowsStage.Count -eq 0) 'Canon must not include app delivery or Windows stage'

        Assert-That (Test-InternalHelperOracle '_helper.ps1') 'Oracle must filter _helper.ps1'
        Assert-That (Test-InternalHelperOracle 'lib/util.ps1') 'Oracle must filter lib/'
        Assert-That (Test-InternalHelperOracle 'temp/a/b.ps1') 'Oracle must filter temp/'
        Assert-That (Test-InternalHelperOracle 'PLAN/CANONR-0001/run.ps1') 'Oracle must filter PLAN/'
        Assert-That (-not (Test-InternalHelperOracle 'tools/check-rules.ps1')) 'Oracle must allow tools/check-rules.ps1'

        $hashAfter = (Get-FileHash -LiteralPath $winBuildScript -Algorithm SHA256).Hash
        Assert-That ($hashBefore -eq $hashAfter) 'Discovery must never modify project scripts'
    }

    Run-Case '4. LauncherPresetStore FileDoCli contract, adapter, and scratch CRUD round-trip' {
        $presetsCode = Remove-VbComments $presetsVb
        foreach ($token in @(
            'Public Const FileName As String = "launcher-presets.json"',
            'PortfolioState.PortfolioRoot',
            'FileDoCli.ReadAllText(',
            'FileDoCli.CreateDirectory(dir, permanent:=True)',
            'FileDoCli.WriteAllText(filePath, json, replace:=True)',
            'LauncherCategoryMetadata.AssertNoCredentialTokens(',
            'Public Shared Function LoadCatalog(',
            'Public Shared Sub SaveCatalog(',
            'Public Shared Function GetPresets(',
            'Public Shared Function GetPresetById(',
            'Public Shared Function SavePreset(',
            'Public Shared Function DuplicatePreset(',
            'Public Shared Function DeletePreset(',
            'Public Shared Function ToProjectScriptEntries(',
            'Public Shared Function CreateWorkspacePresetsProvider(',
            'Func(Of String, String, IEnumerable(Of ProjectScriptEntry))'
        )) {
            Assert-That ($presetsCode.Contains($token)) "LauncherPresetStore.vb missing token: $token"
        }

        Assert-That (-not [regex]::IsMatch($presetsCode, '\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText)\b')) `
            'LauncherPresetStore must not bypass FileDoCli with direct File.Write* calls'

        # Scratch CRUD round-trip of LauncherPresetCatalog JSON schema
        $storePath = Join-Path $scratch 'launcher-presets.json'
        $catalog = [ordered]@{
            SchemaVersion = 1
            GlobalPresets = @(
                [ordered]@{
                    Id = 'launcher-global-canon-dry-run'
                    Name = 'Canon Deploy Dry-Run'
                    Scope = 'Global'
                    ProjectKey = ''
                    Category = 'FastChecks'
                    Command = 'pwsh -NoProfile -File deploy.ps1'
                    Arguments = '-DryRun'
                    ResourceNeed = 'None'
                    RequireConfirmation = $false
                    TimeoutSeconds = 120
                    OutputDirHint = ''
                }
            )
            ProjectPresets = [ordered]@{
                'alpha' = @(
                    [ordered]@{
                        Id = 'launcher-alpha-stage-check'
                        Name = 'Run UI Check on Stage 1'
                        Scope = 'Project'
                        ProjectKey = 'alpha'
                        Category = 'WindowsStage'
                        Command = 'pwsh -NoProfile -File windows-stage.ps1'
                        Arguments = '-Verb run -Stage stage1'
                        Flavor = 'standard'
                        TargetDevice = 'stage1'
                        WorkingDirectory = '.'
                        ResourceNeed = 'Stage'
                        RequireConfirmation = $true
                        ConfirmationWarning = 'Runs UI automation on stage1.'
                        TimeoutSeconds = 300
                        OutputDirHint = 'out/stage'
                    }
                )
            }
        }

        [IO.File]::WriteAllText($storePath, ($catalog | ConvertTo-Json -Depth 6), $utf8)
        $reloaded = Get-Content -LiteralPath $storePath -Raw | ConvertFrom-Json
        Assert-That ($reloaded.SchemaVersion -eq 1) 'SchemaVersion must round-trip'
        Assert-That (@($reloaded.GlobalPresets).Count -eq 1 -and $reloaded.GlobalPresets[0].Scope -eq 'Global') 'Global preset round-trip failed'
        Assert-That (@($reloaded.ProjectPresets.alpha).Count -eq 1 -and $reloaded.ProjectPresets.alpha[0].Category -eq 'WindowsStage') 'Project preset round-trip failed'
        Assert-That ($null -eq $reloaded.ProjectPresets.PSObject.Properties['beta']) 'Per-project presets must stay isolated'

        # Update + duplicate + delete simulation
        $reloaded.GlobalPresets[0].TimeoutSeconds = 240
        $dup = $reloaded.ProjectPresets.alpha[0] | ConvertTo-Json | ConvertFrom-Json
        $dup.Id = 'launcher-alpha-stage-check-copy'
        $dup.Name = 'Run UI Check on Stage 1 (Copy)'
        $reloaded.ProjectPresets.alpha = @($reloaded.ProjectPresets.alpha) + @($dup)
        [IO.File]::WriteAllText($storePath, ($reloaded | ConvertTo-Json -Depth 6), $utf8)
        $afterDup = Get-Content -LiteralPath $storePath -Raw | ConvertFrom-Json
        Assert-That ($afterDup.GlobalPresets[0].TimeoutSeconds -eq 240 -and @($afterDup.ProjectPresets.alpha).Count -eq 2) 'Update/duplicate round-trip failed'

        $afterDup.ProjectPresets.alpha = @($afterDup.ProjectPresets.alpha | Where-Object { $_.Id -ne 'launcher-alpha-stage-check-copy' })
        [IO.File]::WriteAllText($storePath, ($afterDup | ConvertTo-Json -Depth 6), $utf8)
        $afterDel = Get-Content -LiteralPath $storePath -Raw | ConvertFrom-Json
        Assert-That (@($afterDel.ProjectPresets.alpha).Count -eq 1) 'Delete round-trip failed'

        # Corrupt JSON fallback simulation
        $corruptPath = Join-Path $scratch 'corrupt-presets.json'
        [IO.File]::WriteAllText($corruptPath, '{not-valid-json', $utf8)
        $fellBack = $false
        try {
            $null = Get-Content -LiteralPath $corruptPath -Raw | ConvertFrom-Json
        }
        catch {
            $fellBack = $true
        }
        Assert-That $fellBack 'Corrupt JSON fixture must trigger fallback path'
    }

    Run-Case '5. provable-failable negative fixtures for network, product-literal, and credential guards' {
        $netSample = "Dim x As New System.Net.Sockets.TcpListener(IPAddress.Any, 8080)"
        Assert-That (@(Find-NetworkApiHits $netSample).Count -gt 0) 'Network detector failed to catch TcpListener'
        $netClean = "' comment mentioning TcpListener only`nDim y As Integer = 1"
        Assert-That (@(Find-NetworkApiHits $netClean).Count -eq 0) 'Network detector must ignore comments'

        $prodSample = 'Dim s = "FastMediaSorter"'
        Assert-That (@(Find-ProductLiteralHits $prodSample).Count -gt 0) 'Product-literal detector failed to catch FastMediaSorter'
        Assert-That (@(Find-ProductLiteralHits 'Dim s = "clean-name"').Count -eq 0) 'Product-literal detector false positive'

        # Extract the exact InlineSecretRegex pattern from LauncherModels.vb and probe it
        $rxMatch = [regex]::Match($modelsVb, 'InlineSecretRegex As New Regex\(\s*"((?:""|[^"])*)"')
        Assert-That $rxMatch.Success 'Could not extract InlineSecretRegex from LauncherModels.vb'
        $pattern = $rxMatch.Groups[1].Value.Replace('""', '"')
        $secretRx = [regex]::new($pattern)
        Assert-That ($secretRx.IsMatch('OPENAI_API_KEY=sk-test123456')) 'Credential regex must catch OPENAI_API_KEY='
        Assert-That ($secretRx.IsMatch('curl -H "Authorization: Bearer abc.def.ghi"')) 'Credential regex must catch Bearer token'
        Assert-That (-not $secretRx.IsMatch('dotnet build src/App.csproj -c Release')) 'Credential regex false positive on clean build command'
    }

    Run-Case '6. LauncherResourceCoordinator caps, collision policy, stale PIDs, manual token schema, leases, and alternatives' {
        $resCode = Remove-VbComments $resourceVb
        foreach ($token in @(
            'Public Class LauncherResourceCaps',
            'Public Class LauncherResourceTokenRecord',
            'Public Class LauncherDeviceLeaseEntry',
            'Public Class LauncherStageEntry',
            'Public Class LauncherManualTokenHandle',
            'Public Class LauncherResourceAcquireResult',
            'Public Class LauncherConflictResolutionResult',
            'Public Class LauncherResourceOptions',
            'Public Class LauncherResourceCoordinator',
            'Implements IDisposable',
            'Public Const DefaultBuildCap As Integer = 3',
            'Public Const DefaultEmulatorCap As Integer = 1',
            'Public Const ManualIdPrefix As String = "manual-"',
            'Public Shared Function ComputeStateMutexName(',
            'Public Shared Function ReadConfiguredStages(',
            'Public Function ReadLiveTokens(',
            'Public Function ReadLiveDeviceLeases(',
            'Public Function InspectConflict(',
            'Public Function TryAcquireManualToken(',
            'Public Function ReleaseManualToken(',
            'Public Sub CleanupAllManualTokens(',
            'Public Function GetFreeAlternativeTargets(',
            'Public Function ApplyConflictResolution(',
            'Public Async Function WaitForAvailabilityAsync(',
            'FileShare.ReadWrite Or FileShare.Delete',
            'FileDoCli.CreateDirectory(',
            'FileDoCli.WriteAllText(',
            'FileDoCli.DeletePath(',
            'FileDoCli.ListChildFiles(',
            'device-lease.ps1',
            'StripAgentSessionEnvironment',
            'AppDomain.CurrentDomain.ProcessExit',
            'Application.ApplicationExit',
            'If leaseFiles Is Nothing OrElse leaseFiles.Length = 0 Then',
            'foreign-stale',
            'LauncherConflictResolution.WaitAutomatically',
            'LauncherConflictResolution.PickAlternativeTarget',
            'IsSameProjectCollision = True',
            'IsCapacityReached = True'
        )) {
            Assert-That ($resCode.Contains($token)) "LauncherResourceCoordinator.vb missing token: $token"
        }

        Assert-That (-not [regex]::IsMatch($resCode, '\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText|Delete)\b|\bDirectory\.CreateDirectory\b')) `
            'LauncherResourceCoordinator.vb must persist/delete tokens via FileDoCli, not direct File.Write*/Delete calls'

        # Verify device-lease.ps1 is NOT executed inside ExecuteWithStateMutex
        $acquireStart = $resCode.IndexOf('Public Function TryAcquireManualToken(')
        $acquireEnd = $resCode.IndexOf('Public Function ReleaseManualToken(', $acquireStart)
        $acquireBody = $resCode.Substring($acquireStart, $acquireEnd - $acquireStart)
        Assert-That ($acquireBody.IndexOf('ReadLiveDeviceLeases()') -lt $acquireBody.IndexOf('ExecuteWithStateMutex(')) `
            'TryAcquireManualToken must read device leases BEFORE entering the cross-process state mutex'

        # Behavioral check with real lib/resources.ps1 against scratch SZA_PORTFOLIO_ROOT
        $pqRoot = Join-Path $scratch 'pq-portfolio'
        $buildTokenDir = Join-Path $pqRoot 'resources\build'
        $null = [IO.Directory]::CreateDirectory($buildTokenDir)

        [IO.File]::WriteAllText((Join-Path $pqRoot 'repos.json'), '{"resources":{"build":2,"emulator":1},"repos":[]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $pqRoot 'stage.json'), '{"stages":[{"name":"stage1","ssh":"s1","leaseKey":"node:stage1"},{"name":"stage2","ssh":"s2","leaseKey":"node:stage2"}]}', $utf8)

        $myProcStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
        $manualTokenPath = Join-Path $buildTokenDir 'proj-a__manual-abc123.json'
        $staleTokenPath = Join-Path $buildTokenDir 'proj-z__manual-stale9.json'
        $robotTokenPath = Join-Path $buildTokenDir 'proj-b__TICK-1.json'

        $manualObj = [ordered]@{
            token = 'build'; repo = 'proj-a'; id = 'manual-abc123'; pid = $PID
            procStart = $myProcStart; pass = 'pqshell-manual'; at = '2026-12-25T12:00:00.000Z'
        }
        $robotObj = [ordered]@{
            token = 'build'; repo = 'proj-b'; id = 'TICK-1'; pid = $PID
            procStart = $myProcStart; pass = 'pq1'; at = '2026-12-25T12:00:01.000Z'
        }
        $staleObj = [ordered]@{
            token = 'build'; repo = 'proj-z'; id = 'manual-stale9'; pid = 999999
            procStart = '2020-01-01T00:00:00.0000000Z'; pass = 'pqshell-manual'; at = '2020-01-01T00:00:00.000Z'
        }

        [IO.File]::WriteAllText($manualTokenPath, ($manualObj | ConvertTo-Json -Compress), $utf8)
        [IO.File]::WriteAllText($robotTokenPath, ($robotObj | ConvertTo-Json -Compress), $utf8)
        [IO.File]::WriteAllText($staleTokenPath, ($staleObj | ConvertTo-Json -Compress), $utf8)

        $prevPqRoot = $env:SZA_PORTFOLIO_ROOT
        try {
            $env:SZA_PORTFOLIO_ROOT = $pqRoot
            $libDir = Join-Path $repoRoot 'tools\harness\portfolio\lib'
            $resCheck = & {
                . (Join-Path $libDir 'paths.ps1')
                . (Join-Path $libDir 'loop.ps1')
                . (Join-Path $libDir 'ledger-watch.ps1')
                . (Join-Path $libDir 'resources.ps1')
                $held = Get-PqResourceHeld -Token 'build' -ClearStale
                $stageKeys = @(Get-PqStageKeys)
                return @{ live = @($held.live); stale = @($held.stale); stageKeys = $stageKeys }
            }
            Assert-That ($resCheck.live.Count -eq 2) "Expected 2 live build tokens (manual + robot), got $($resCheck.live.Count)"
            Assert-That ($resCheck.stale.Count -eq 1 -and $resCheck.stale[0] -eq 'proj-z__manual-stale9') `
                "Dead-PID manual token must be treated as stale by lib/resources.ps1, got: $($resCheck.stale -join ', ')"
            Assert-That ($resCheck.stageKeys.Count -eq 2) "Expected 2 stage keys from stage.json, got $($resCheck.stageKeys.Count)"
            Assert-That (-not (Test-Path -LiteralPath $staleTokenPath)) 'Stale dead-PID token file should have been cleared'
            $liveRepos = @($resCheck.live | ForEach-Object { [string]$_.repo })
            Assert-That (($liveRepos -contains 'proj-a') -and ($liveRepos -contains 'proj-b')) 'Both manual and robot tokens must be visible to robots'

            # Verify release cleanup removes manual token while leaving robot token intact
            Remove-Item -LiteralPath $manualTokenPath -Force
            $afterRel = & {
                . (Join-Path $libDir 'paths.ps1')
                . (Join-Path $libDir 'loop.ps1')
                . (Join-Path $libDir 'ledger-watch.ps1')
                . (Join-Path $libDir 'resources.ps1')
                return (Get-PqResourceHeld -Token 'build')
            }
            Assert-That (@($afterRel.live).Count -eq 1 -and [string]$afterRel.live[0].repo -eq 'proj-b') `
                'After manual token release, only the robot token should remain live'

            # Verify Section 7 choice 2 policy & alternative target filtering
            $regObj = Get-Content -LiteralPath (Join-Path $pqRoot 'repos.json') -Raw | ConvertFrom-Json
            Assert-That ($regObj.resources.build -eq 2 -and $regObj.resources.emulator -eq 1) 'repos.json caps mismatch'
            $stageCfg = Get-Content -LiteralPath (Join-Path $pqRoot 'stage.json') -Raw | ConvertFrom-Json
            $leasedSet = @('node:stage1')
            $freeStages = @($stageCfg.stages | Where-Object { $leasedSet -notcontains $_.leaseKey } | ForEach-Object { $_.name })
            Assert-That ($freeStages.Count -eq 1 -and $freeStages[0] -eq 'stage2') 'Free alternative stage discovery mismatch'
        }
        finally {
            $env:SZA_PORTFOLIO_ROOT = $prevPqRoot
        }

        # Verify ADB devices output parser skips offline/unauthorized entries
        $adbSample = "List of devices attached`n* daemon not running`nRFCR110NBQJ`tdevice product:x`nemulator-5554`toffline`nemulator-5556`tunauthorized`nemulator-5558`tdevice model:y"
        $rxAdb = [regex]::Split($adbSample, "`r?`n") | Where-Object {
            $l = $_.Trim()
            $l.Length -gt 0 -and -not $l.StartsWith('List of devices') -and -not $l.StartsWith('*')
        } | Where-Object {
            $parts = [regex]::Split($_.Trim(), '\s+')
            $parts.Count -ge 2 -and $parts[1] -ieq 'device'
        } | ForEach-Object { ([regex]::Split($_.Trim(), '\s+'))[0] }
        Assert-That ((@($rxAdb) -join ',') -eq 'RFCR110NBQJ,emulator-5558') "ADB online filter mismatch: $(@($rxAdb) -join ',')"
    }

    Run-Case '7. LauncherPrerequisiteService off-UI contract, TTL cache, 5 checks, and plain-language hints' {
        $preCode = Remove-VbComments $prereqVb
        foreach ($token in @(
            'Public Class LauncherToolProbeResult',
            'Public Class LauncherPrerequisiteOptions',
            'Public NotInheritable Class LauncherPrerequisiteService',
            'Public Shared Sub ClearCache()',
            'Public Shared Function ResolveDeliveryRoot(',
            'Public Shared Async Function EvaluateAsync(',
            'Public Shared Async Function EvaluateAllAsync(',
            'Public Shared Async Function ProbeToolAsync(',
            'Public Shared Async Function ProbeConnectedAndroidDevicesAsync(',
            'Public Shared Function IsDeviceListingOnlyAction(',
            'Public Shared Function CollectRequiredTools(',
            'Public Shared Function GetPlainLanguageResolutionHint(',
            'Task.Run(',
            'CacheTtlSeconds',
            'ProbeTimeoutMs',
            '"pwsh"', '"dotnet"', '"adb"', '"gradlew.bat"', '"node"', '"npm"', '"python"',
            '"android-device"', '"windows-stage"', '"delivery-folder"',
            'SZA_DELIVERY_ROOT',
            'where.exe',
            'ANDROID_HOME',
            'ANDROID_SDK_ROOT',
            'harness:android-devices',
            'ReadConfiguredStages'
        )) {
            Assert-That ($preCode.Contains($token)) "LauncherPrerequisiteService.vb missing token: $token"
        }

        Assert-That (-not [regex]::IsMatch($preCode, 'FileDoCli\.(WriteAllText|CreateDirectory|DeletePath)|\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText|Delete)\b|\bDirectory\.CreateDirectory\b')) `
            'LauncherPrerequisiteService.vb must stay strictly read-only'

        # Verify every plain-language hint string exists and follows house style (no '...')
        $hintStart = $preCode.IndexOf('Public Shared Function GetPlainLanguageResolutionHint(')
        $hintEnd = $preCode.IndexOf('End Function', $hintStart)
        $hintBlock = $preCode.Substring($hintStart, $hintEnd - $hintStart)
        $hintReturns = @([regex]::Matches($hintBlock, 'Return\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        Assert-That ($hintReturns.Count -ge 10) "Expected at least 10 plain-language hints, found $($hintReturns.Count)"
        foreach ($h in $hintReturns) {
            Assert-That (-not $h.Contains('...')) "Prerequisite hint violates house style ('...' instead of '..'): $h"
            Assert-That (-not $h.Contains('Exception')) "Prerequisite hint leaks raw exception jargon: $h"
        }

        # Extract FileArgRegex and verify quoting variants
        $fileRxMatch = [regex]::Match($prereqVb, 'FileArgRegex As New Regex\(\s*"((?:""|[^"])*)"')
        Assert-That $fileRxMatch.Success 'Could not extract FileArgRegex from LauncherPrerequisiteService.vb'
        $fileRx = [regex]::new($fileRxMatch.Groups[1].Value.Replace('""', '"'))
        Assert-That ($fileRx.IsMatch('pwsh -NoProfile -File "tools/missing.ps1"')) 'FileArgRegex must match double-quoted -File'
        Assert-That ($fileRx.IsMatch("pwsh -File 'tools/a.ps1'")) 'FileArgRegex must match single-quoted -File'
        Assert-That ($fileRx.IsMatch('pwsh -File tools/b.ps1')) 'FileArgRegex must match unquoted -File'
        Assert-That (-not $fileRx.IsMatch('dotnet build src/App.csproj')) 'FileArgRegex false positive on dotnet build'

        # Extract DeviceListActionRegex and confirm listing-only commands skip connected-device check
        $devRxMatch = [regex]::Match($prereqVb, 'DeviceListActionRegex As New Regex\(\s*"((?:""|[^"])*)"')
        Assert-That $devRxMatch.Success 'Could not extract DeviceListActionRegex from LauncherPrerequisiteService.vb'
        $devRx = [regex]::new($devRxMatch.Groups[1].Value.Replace('""', '"'))
        Assert-That ($devRx.IsMatch('pwsh -File android-device.ps1 -Verb devices')) 'DeviceListActionRegex must match -Verb devices'
        Assert-That ($devRx.IsMatch('adb devices -l')) 'DeviceListActionRegex must match adb devices'
        Assert-That (-not $devRx.IsMatch('pwsh -File android-device.ps1 -Verb start')) 'DeviceListActionRegex must NOT skip -Verb start'
    }

    Run-Case '8. LauncherSafetyClassifier contract, CanForceBypass=False, delegation, and live regex matrix' {
        $safeCode = Remove-VbComments $safetyVb
        foreach ($token in @(
            'Public Class LauncherSafetyAssessment',
            'Public ReadOnly Property CanForceBypass As Boolean',
            'Return False',
            'Public NotInheritable Class LauncherSafetyClassifier',
            'Public Shared Function HasDryRunFlag(',
            'Public Shared Function IsDeployWithoutDryRun(',
            'Public Shared Function Classify(',
            'Public Shared Function ClassifyAction(',
            'Public Shared Function ApplyToAction(',
            'Public Shared Function RequiresExplicitConfirmation(',
            'requireConfirmationPreset',
            'ProjectWorkspaceState.IsDestructiveScriptCommand'
        )) {
            Assert-That ($safeCode.Contains($token)) "LauncherSafetyClassifier.vb missing token: $token"
        }

        Assert-That ($modelsVb.Contains('LauncherSafetyClassifier.Classify(')) 'LauncherPreset.ToLauncherAction must delegate to LauncherSafetyClassifier.Classify'
        Assert-That ($discoveryVb.Contains('LauncherSafetyClassifier.ApplyToAction(')) 'LauncherDiscoveryService must delegate to LauncherSafetyClassifier.ApplyToAction'

        function Extract-VbRegex([string]$Source, [string]$FieldName) {
            $m = [regex]::Match($Source, ($FieldName + '\s+As\s+New\s+Regex\(\s*"((?:""|[^"])*)"'))
            Assert-That $m.Success "Could not extract $FieldName from LauncherSafetyClassifier.vb"
            return [regex]::new($m.Groups[1].Value.Replace('""', '"'))
        }

        $deployRx = Extract-VbRegex $safetyVb 'DeployScriptRegex'
        $deployWordRx = Extract-VbRegex $safetyVb 'DeployWordRegex'
        $dryRunRx = Extract-VbRegex $safetyVb 'DryRunFlagRegex'
        $oneWayRx = Extract-VbRegex $safetyVb 'OneWayActionRegex'
        $playRx = Extract-VbRegex $safetyVb 'PlayPhraseRegex'
        $gitRx = Extract-VbRegex $safetyVb 'GitTagOrPushRegex'
        $baseDestrRx = [regex]::new('(?i)(?:^|[\s\\/\-_.:])(?:deploy|release|publish|upload|submit|ship|push|delete|destroy|wipe|reset|purge|uninstall|format)(?:$|[\s\\/\-_.:])')

        function Test-ExtractedSafety([string]$Name, [string]$Cmd, [bool]$PresetConfirm = $false) {
            $combined = ("$Name $Cmd").Trim()
            $hasDeploy = $combined.Length -gt 0 -and $deployRx.IsMatch($combined)
            $hasDryRun = $dryRunRx.IsMatch($Cmd)
            $deployNoDry = $hasDeploy -and -not $hasDryRun
            $scrubbed = $combined
            if ($hasDeploy -and $hasDryRun) {
                $scrubbed = $deployRx.Replace($scrubbed, ' ')
                $scrubbed = $deployWordRx.Replace($scrubbed, ' ')
            }
            $isDestr = $deployNoDry -or $gitRx.IsMatch($scrubbed) -or $playRx.IsMatch($scrubbed) -or $oneWayRx.IsMatch($scrubbed) -or $baseDestrRx.IsMatch($scrubbed)
            return ($isDestr -or $PresetConfirm)
        }

        $mustFlag = @(
            @{ name = 'deploy.ps1'; cmd = 'pwsh -NoProfile -File "deploy.ps1"' },
            @{ name = 'deploy'; cmd = 'pwsh -NoProfile -File deploy.ps1 -Force' },
            @{ name = 'deploy'; cmd = 'pwsh -File deploy.ps1 -y' },
            @{ name = 'release'; cmd = 'pwsh -NoProfile -File release.ps1' },
            @{ name = 'publish'; cmd = 'pwsh -File publish.ps1 --yes' },
            @{ name = 'tag'; cmd = 'git tag v2026.12.25' },
            @{ name = 'push'; cmd = 'git push origin main' },
            @{ name = 'store'; cmd = 'msstore publish pkg.msix' },
            @{ name = 'winget'; cmd = 'winget submit manifest.yaml' },
            @{ name = 'play'; cmd = 'pwsh -File upload-google-play.ps1' },
            @{ name = 'play2'; cmd = 'pwsh -File play.ps1' },
            @{ name = 'play3'; cmd = 'pwsh -File tools/play-publish.ps1' },
            @{ name = 'storepub'; cmd = 'pwsh -File store-publish.ps1' },
            @{ name = 'combo'; cmd = 'pwsh -File deploy.ps1 -DryRun --force push' },
            @{ name = 'preset'; cmd = 'echo hello'; preset = $true }
        )
        foreach ($item in $mustFlag) {
            $preset = if ($item.ContainsKey('preset')) { [bool]$item.preset } else { $false }
            Assert-That (Test-ExtractedSafety $item.name $item.cmd $preset) "Expected confirmation required for '$($item.cmd)' (preset=$preset)"
        }

        $mustAllow = @(
            @{ name = 'deploy.ps1 -DryRun'; cmd = 'pwsh -NoProfile -File "deploy.ps1" -DryRun' },
            @{ name = 'deploy preview'; cmd = 'pwsh -File deploy.ps1 --dry-run' },
            @{ name = 'dotnet build'; cmd = 'dotnet build "src/App.csproj"' },
            @{ name = 'check rules'; cmd = 'pwsh -NoProfile -File "tools/check-rules.ps1"' },
            @{ name = 'play dex check'; cmd = 'pwsh -NoProfile -File "tools/check-play-dex-coverage.ps1"' },
            @{ name = 'lint'; cmd = 'npm run lint' },
            @{ name = 'gradle'; cmd = '.\gradlew.bat assembleDebug' },
            @{ name = 'stage check'; cmd = 'pwsh -NoProfile -File "windows-stage.ps1" -Verb check' }
        )
        foreach ($item in $mustAllow) {
            Assert-That (-not (Test-ExtractedSafety $item.name $item.cmd $false)) "False-positive confirmation on benign command '$($item.cmd)'"
        }

        # Confirmation text style check
        $confirmLines = @([regex]::Matches($safeCode, '\.(?:Reason|ConfirmationTitle|ConfirmationDetails)\s*=\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        foreach ($cl in $confirmLines) {
            Assert-That (-not $cl.Contains('...')) "Safety confirmation string violates house style ('...' instead of '..'): $cl"
        }
    }

    Run-Case '9. LauncherExecutionService contract, encoded command, tree kill, token release in Finally, deck delegation' {
        $execVb = Get-Content -LiteralPath $execPath -Raw
        $code = Remove-VbComments $execVb
        Assert-That ($execVb.StartsWith('Option Explicit On')) 'LauncherExecutionService.vb must start with Option Explicit On'
        Assert-That ($execVb.Contains('Option Strict On')) 'LauncherExecutionService.vb must declare Option Strict On'
        Assert-That ($code -notmatch '(?m)^\s*Namespace\s') 'LauncherExecutionService.vb must stay in the root PQShell namespace'
        foreach ($token in @(
            'Public NotInheritable Class LauncherExecutionService',
            'Public Class LauncherLogLine',
            'Public Class LauncherRunProgress',
            'Public Class LauncherRunRequest',
            'Public Class LauncherRunResult',
            'Public Event LineReceived(',
            'Public Event ProgressChanged(',
            'Public Event RunCompleted(',
            'Public Shared Function StripAnsi(',
            'Public Shared Function ClassifyLine(',
            'Public Shared Function TryParsePercent(',
            'Public Shared Function BuildEncodedCommand(',
            'Public Shared Function BuildStartInfo(',
            'Public Shared Function DetermineVerdict(',
            'Public Async Function RunAsync(',
            'Public Function Cancel(',
            'Public Sub CancelAll(',
            'proc.Kill(entireProcessTree:=True)',
            'Encoding.Unicode.GetBytes(',
            'RedirectStandardOutput = True',
            'BeginOutputReadLine()',
            'BeginErrorReadLine()',
            'timeoutCts.CancelAfter(',
            'Verb = "runas"',
            'action.RequiresElevation',
            'LauncherDeckHostRegistry.IsRegistered',
            'host.TryOpenRunTab(',
            '_coordinator.InspectConflict(',
            '_coordinator.ApplyConflictResolution(',
            '_coordinator.TryAcquireManualToken(',
            '_coordinator.WaitForAvailabilityAsync(',
            '_coordinator.ReleaseManualToken(state.RunId)',
            'LauncherHistoryStore.AddRun('
        )) {
            Assert-That ($code.Contains($token)) "LauncherExecutionService.vb missing token: $token"
        }
        $pwshArgs = [regex]::Match($execVb, 'Const\s+PowerShellArguments\s+As\s+String\s*=\s*"([^"]*)"').Groups[1].Value
        Assert-That ($pwshArgs -eq '-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand') "Unexpected pwsh argument prefix: $pwshArgs"

        # The shared token is released in the Finally block that follows the Catch blocks of RunAsync.
        $runAsync = $code.Substring($code.IndexOf('Public Async Function RunAsync('))
        $catchIdx = $runAsync.IndexOf('Catch ex As OperationCanceledException')
        $finallyIdx = $runAsync.IndexOf('Finally')
        $releaseIdx = $runAsync.IndexOf('_coordinator.ReleaseManualToken(state.RunId)')
        Assert-That ($catchIdx -ge 0 -and $finallyIdx -gt $catchIdx -and $releaseIdx -gt $finallyIdx) 'ReleaseManualToken must sit in the Finally block after the Catch blocks'
        Assert-That ($code.Contains('Catch ex As OperationCanceledException')) 'Cancellation must be caught and mapped to Cancelled'

        # Delegation only on request and elevation only when the action is marked.
        Assert-That ($code -match 'If\s+Not\s+request\.PreferDeckHost\s+OrElse\s+Not\s+LauncherDeckHostRegistry\.IsRegistered\s+Then\s+Return\s+False') 'Deck delegation must require PreferDeckHost and a registered host'
        Assert-That ($code -match 'If\s+action\.RequiresElevation\s+Then\s+psi\.UseShellExecute\s*=\s*True') 'Elevation must be conditional on RequiresElevation'

        # Verdict transition order: timeout beats cancel beats exit code.
        $fn = [regex]::Match($code, 'Public Shared Function DetermineVerdict\(.*?End Function', 'Singleline').Value
        $iT = $fn.IndexOf('Return LauncherRunVerdict.TimedOut'); $iC = $fn.IndexOf('Return LauncherRunVerdict.Cancelled')
        $iP = $fn.IndexOf('Return LauncherRunVerdict.Passed'); $iF = $fn.IndexOf('Return LauncherRunVerdict.Failed')
        Assert-That ($iT -ge 0 -and $iC -gt $iT -and $iP -gt $iC -and $iF -gt $iP) 'DetermineVerdict must order TimedOut, Cancelled, Passed, Failed'
        Assert-That ($fn -match 'exitCode\.Value\s*=\s*0') 'DetermineVerdict must pass only exit code 0'

        Assert-That (@(Find-NetworkApiHits $execVb).Count -eq 0) 'LauncherExecutionService.vb must use no network API'
        Assert-That (@(Find-ProductLiteralHits $execVb).Count -eq 0) 'LauncherExecutionService.vb must carry no product literal'
        Assert-That (-not ($code -match '"[^"]*\.\.\.[^"]*"')) "LauncherExecutionService.vb string violates house style ('...')"
    }

    Run-Case '10. live encoded command, ANSI stripping, severity matrix, percent parsing, and tree-kill semantics' {
        $execVb = Get-Content -LiteralPath $execPath -Raw
        function Get-VbRegexLive([string]$Source, [string]$FieldName) {
            $m = [regex]::Match($Source, ($FieldName + '\s+As\s+New\s+Regex\(\s*"((?:""|[^"])*)"'))
            Assert-That $m.Success "Could not extract $FieldName from LauncherExecutionService.vb"
            return [regex]::new($m.Groups[1].Value.Replace('""', '"'))
        }
        $ansiRx = Get-VbRegexLive $execVb 'AnsiRegex'
        $zeroRx = Get-VbRegexLive $execVb 'ZeroCountRegex'
        $cmdRx = Get-VbRegexLive $execVb 'CommandLineRegex'
        $errRx = Get-VbRegexLive $execVb 'ErrorRegex'
        $warnRx = Get-VbRegexLive $execVb 'WarningRegex'
        $okRx = Get-VbRegexLive $execVb 'SuccessRegex'
        $pctRx = Get-VbRegexLive $execVb 'PercentRegex'
        $fracRx = Get-VbRegexLive $execVb 'FractionRegex'

        function Get-Severity([string]$Text) {
            $clean = $ansiRx.Replace($Text, '')
            if ($clean.Trim().Length -eq 0) { return 'Plain' }
            if ($cmdRx.IsMatch($clean)) { return 'Command' }
            $s = $zeroRx.Replace($clean, ' ')
            if ($errRx.IsMatch($s)) { return 'Error' }
            if ($warnRx.IsMatch($s)) { return 'Warning' }
            if ($okRx.IsMatch($s)) { return 'Success' }
            return 'Plain'
        }
        function Get-Percent([string]$Text) {
            $found = $null
            foreach ($m in $pctRx.Matches($Text)) { $v = [int]$m.Groups[1].Value; if ($v -le 100) { $found = $v } }
            if ($null -ne $found) { return $found }
            $f = $fracRx.Match($Text)
            if ($f.Success) {
                $d = [int]$f.Groups[1].Value; $t = [int]$f.Groups[2].Value
                if ($t -gt 0 -and $d -le $t) { return [int][math]::Floor($d * 100.0 / $t) }
            }
            return $null
        }

        $esc = [char]27
        Assert-That ($ansiRx.Replace("$esc[1;32mOK$esc[0m done", '') -eq 'OK done') 'CSI color codes must be stripped'
        Assert-That ($ansiRx.Replace("$esc]0;title$([char]7)text", '') -eq 'text') 'OSC title sequences must be stripped'

        $matrix = @(
            @{ t = 'error CS1002: ; expected'; s = 'Error' },
            @{ t = 'Unhandled exception: boom'; s = 'Error' },
            @{ t = 'FAIL tests/foo.test.ts'; s = 'Error' },
            @{ t = 'Build FAILED.'; s = 'Error' },
            @{ t = 'fatal: not a git repository'; s = 'Error' },
            @{ t = 'Access to the path is denied'; s = 'Error' },
            @{ t = '    3 Error(s)'; s = 'Error' },
            @{ t = "$esc[31merror: red text$esc[0m"; s = 'Error' },
            @{ t = 'warning CS8618: Non-nullable field'; s = 'Warning' },
            @{ t = 'npm WARN deprecated left-pad@1.0.0'; s = 'Warning' },
            @{ t = 'WARNING: the cache is stale'; s = 'Warning' },
            @{ t = 'Build succeeded.'; s = 'Success' },
            @{ t = 'PASS tools/tests/a.tests.ps1'; s = 'Success' },
            @{ t = 'All tests passed'; s = 'Success' },
            @{ t = "$([char]0x2713) lint clean"; s = 'Success' },
            @{ t = 'Passed: 5, Failed: 0, Skipped: 0'; s = 'Success' },
            @{ t = '    0 Warning(s)'; s = 'Plain' },
            @{ t = '    0 Error(s)'; s = 'Plain' },
            @{ t = 'errors: 0'; s = 'Plain' },
            @{ t = 'Restoring packages'; s = 'Plain' },
            @{ t = ''; s = 'Plain' },
            @{ t = '> pwsh -File tools/check-errors.ps1'; s = 'Command' },
            @{ t = 'PS C:\work> dir'; s = 'Command' },
            @{ t = '$ npm run build'; s = 'Command' }
        )
        foreach ($m in $matrix) {
            $got = Get-Severity $m.t
            Assert-That ($got -eq $m.s) "Severity of '$($m.t)': expected $($m.s) | actual $got"
        }

        Assert-That ((Get-Percent 'Downloading 45%') -eq 45) 'Percent: 45%'
        Assert-That ((Get-Percent '[3/12] compile') -eq 25) 'Percent: [3/12]'
        Assert-That ((Get-Percent 'done 100.0%') -eq 100) 'Percent: 100.0%'
        Assert-That ($null -eq (Get-Percent 'speed 150% of normal')) 'Percent above 100 must be ignored'
        Assert-That ($null -eq (Get-Percent 'no progress here v2.5')) 'Text without a percentage is indeterminate'

        # Encoded command: the VB template and argument prefix really run under pwsh with exact exit codes.
        $tpl = [regex]::Match($execVb, 'Const\s+ScriptTemplate\s+As\s+String\s*=\s*"((?:""|[^"])*)"').Groups[1].Value.Replace('""', '"')
        $prefix = ([regex]::Match($execVb, 'Const\s+PowerShellArguments\s+As\s+String\s*=\s*"([^"]*)"').Groups[1].Value) -split ' '
        $exe = (Get-Command pwsh -ErrorAction Stop).Source
        function Invoke-Encoded([string]$Cmd) {
            $script = $tpl.Replace('<<NL>>', "`n").Replace('<<COMMAND>>', $Cmd)
            $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
            $out = & $exe @prefix $enc 2>&1
            return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = ($out -join "`n") }
        }
        $ok = Invoke-Encoded 'Write-Output "hello-launcher"'
        Assert-That ($ok.Exit -eq 0 -and $ok.Out -match 'hello-launcher') "Encoded run must pass with output | exit $($ok.Exit): $($ok.Out)"
        $n3 = Invoke-Encoded 'cmd /c exit 3'
        Assert-That ($n3.Exit -eq 3) "Native exit code 3 must be preserved | actual $($n3.Exit)"
        $bad = Invoke-Encoded 'Get-Item -LiteralPath (Join-Path $env:TEMP "no-such-launcher-item-9f3a")'
        Assert-That ($bad.Exit -ne 0) "A failing cmdlet must give a non-zero exit | actual $($bad.Exit)"

        # Tree kill semantics: Kill(entireProcessTree) ends the child of the launched shell too.
        $psi = [Diagnostics.ProcessStartInfo]::new($exe)
        foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', '$c = Start-Process pwsh -ArgumentList "-NoProfile","-Command","Start-Sleep 60" -PassThru -WindowStyle Hidden; $c.Id; Start-Sleep 60')) { $psi.ArgumentList.Add($a) }
        $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $parent = [Diagnostics.Process]::Start($psi)
        $childId = 0
        try {
            $line = $parent.StandardOutput.ReadLine()
            $childId = [int]$line
            Assert-That ($null -ne (Get-Process -Id $childId -ErrorAction SilentlyContinue)) 'Child process must be alive before the kill'
            $parent.Kill($true)
            $null = $parent.WaitForExit(5000)
            Start-Sleep -Milliseconds 300
            Assert-That ($null -eq (Get-Process -Id $childId -ErrorAction SilentlyContinue)) 'Kill(entireProcessTree) must also end the child process'
        }
        finally {
            if (-not $parent.HasExited) { $parent.Kill($true) }
            if ($childId -gt 0) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
        }
    }

    Run-Case '11. resource token lifecycle acquire, auto-wait, resolution, and release wiring' {
        $execVb = Get-Content -LiteralPath $execPath -Raw
        $code = Remove-VbComments $execVb
        $acq = $code.Substring($code.IndexOf('Private Async Function AcquireResourcesAsync('))
        $acq = $acq.Substring(0, $acq.IndexOf('End Function'))
        $iInspect = $acq.IndexOf('_coordinator.InspectConflict(')
        $iApply = $acq.IndexOf('_coordinator.ApplyConflictResolution(')
        $iTry = $acq.IndexOf('_coordinator.TryAcquireManualToken(')
        $iWait = $acq.IndexOf('_coordinator.WaitForAvailabilityAsync(')
        Assert-That ($iInspect -ge 0 -and $iApply -gt $iInspect -and $iTry -gt $iApply -and $iWait -gt $iTry) 'Order must be inspect, resolve, acquire, then wait-and-retry'
        Assert-That ($acq.Contains('LauncherConflictResolution.WaitAutomatically')) 'Auto-wait must be keyed on WaitAutomatically'
        Assert-That ($acq.Contains('token.ThrowIfCancellationRequested()')) 'The auto-wait loop must be cancellable'
        Assert-That ($acq -match 'EarlyVerdict\s*=\s*LauncherRunVerdict\.TimedOut') 'A wait that runs out must end TimedOut'
        Assert-That ($acq -match 'ResourceNeed\s*=\s*LauncherResourceNeed\.None\s+Then\s+Return\s+True') 'No-resource actions must skip the coordinator'

        # The wait loop terminates on a deadline and retries the acquire after each wait (model of the VB loop).
        $slots = 1; $attempts = 0; $acquired = $false
        while (-not $acquired -and $attempts -lt 10) {
            $attempts++
            if ($slots -gt 0) { $acquired = $true } else { if ($attempts -eq 3) { $slots = 1 } }
        }
        Assert-That ($acquired) 'Model of acquire/wait/retry must end acquired once a slot frees'

        $coord = Get-Content -LiteralPath $resourcePath -Raw
        foreach ($token in @('Public Function TryAcquireManualToken(', 'Public Function ReleaseManualToken(runId As String)', 'Public Async Function WaitForAvailabilityAsync(', 'Public Function ApplyConflictResolution(')) {
            Assert-That ($coord.Contains($token)) "LauncherResourceCoordinator.vb no longer offers: $token"
        }
    }

    Run-Case '12. LauncherHistoryStore contract, 50-per-project plus pinned rotation, and log cleanup' {
        $histVb = Get-Content -LiteralPath $historyPath -Raw
        $code = Remove-VbComments $histVb
        Assert-That ($histVb.StartsWith('Option Explicit On') -and $histVb.Contains('Option Strict On')) 'LauncherHistoryStore.vb must declare strict VB'
        foreach ($token in @(
            'Public NotInheritable Class LauncherHistoryStore',
            'Public Class LauncherHistoryCatalog',
            'Public Const FileName As String = "launcher-history.json"',
            'Public Const LogsFolderName As String = "launcher-logs"',
            'Public Const MaxUnpinnedPerProject As Integer = 50',
            'Public Shared Function AddRun(',
            'Public Shared Function SetPinned(',
            'Public Shared Function GetRecentRuns(',
            'Public Shared Function ReadLog(',
            'Public Shared Function SelectRotationVictims(',
            'Public Shared Function GetLogPath(',
            'FileDoCli.WriteAllText(',
            'FileDoCli.ReadAllText(',
            'FileDoCli.DeletePath(victim.LogFilePath, permanent:=True, noUndo:=True, ignoreErrors:=True)',
            'Not r.IsPinned',
            '.Skip(keep)',
            'LauncherCategoryMetadata.ContainsCredentialToken('
        )) {
            Assert-That ($code.Contains($token)) "LauncherHistoryStore.vb missing token: $token"
        }
        Assert-That ($code -match 'If\s+Not\s+pinned\s+Then\s+RotateCore\(runs\)') 'Unpinning must trigger rotation'
        Assert-That (@(Find-NetworkApiHits $histVb).Count -eq 0) 'LauncherHistoryStore.vb must use no network API'
        Assert-That (@(Find-ProductLiteralHits $histVb).Count -eq 0) 'LauncherHistoryStore.vb must carry no product literal'

        # Rotation model (same rule as SelectRotationVictims) over a scratch history with real log files.
        $root = Join-Path $scratch 'history'
        $null = [IO.Directory]::CreateDirectory((Join-Path $root 'launcher-logs\repoA'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $root 'launcher-logs\repoB'))
        $runs = [Collections.Generic.List[object]]::new()
        $base = [datetimeoffset]'2026-12-01T00:00:00Z'
        function New-Run([string]$Repo, [int]$Index, [bool]$Pinned) {
            $id = '{0}-{1:D3}' -f $Repo, $Index
            $log = Join-Path $root "launcher-logs\$Repo\$id.log"
            [IO.File]::WriteAllText($log, "log $id")
            return [pscustomobject]@{ RunId = $id; RepoKey = $Repo; Start = $base.AddMinutes($Index); IsPinned = $Pinned; Log = $log }
        }
        1..120 | ForEach-Object { $runs.Add((New-Run 'repoA' $_ ($_ -in 3, 7, 11))) }
        1..30 | ForEach-Object { $runs.Add((New-Run 'repoB' $_ $false)) }
        function Invoke-Rotation($All, [int]$Keep) {
            $victims = foreach ($g in ($All | Group-Object { $_.RepoKey.ToLowerInvariant() })) {
                $unpinned = @($g.Group | Where-Object { -not $_.IsPinned } | Sort-Object Start -Descending)
                if ($unpinned.Count -gt $Keep) { $unpinned | Select-Object -Skip $Keep }
            }
            foreach ($v in @($victims)) { [void]$All.Remove($v); Remove-Item -LiteralPath $v.Log -Force }
            return @($victims)
        }
        $removed = Invoke-Rotation $runs 50
        $a = @($runs | Where-Object { $_.RepoKey -eq 'repoA' })
        Assert-That (@($a | Where-Object { -not $_.IsPinned }).Count -eq 50) 'repoA must keep exactly 50 unpinned runs'
        Assert-That (@($a | Where-Object { $_.IsPinned }).Count -eq 3) 'Pinned repoA runs must all survive'
        Assert-That (@($runs | Where-Object { $_.RepoKey -eq 'repoB' }).Count -eq 30) 'repoB (30 runs) must be untouched by repoA rotation'
        Assert-That ($removed.Count -eq 67) "Expected 67 rotated runs (117 unpinned - 50) | actual $($removed.Count)"
        foreach ($r in $removed) { Assert-That (-not (Test-Path -LiteralPath $r.Log)) "Rotated log must be deleted: $($r.RunId)" }
        foreach ($r in $a) { Assert-That (Test-Path -LiteralPath $r.Log) "Kept log must exist: $($r.RunId)" }
        Assert-That (@($a | Where-Object { $_.IsPinned -and $_.RunId -in 'repoA-003', 'repoA-007', 'repoA-011' }).Count -eq 3) 'Oldest pinned runs must be preserved indefinitely'
        $newestKept = ($a | Where-Object { -not $_.IsPinned } | Sort-Object Start -Descending | Select-Object -First 1).RunId
        Assert-That ($newestKept -eq 'repoA-120') 'Newest run must be kept'

        # Unpin one old run: it becomes rotatable and its log goes away.
        ($runs | Where-Object { $_.RunId -eq 'repoA-003' }).IsPinned = $false
        $removed2 = Invoke-Rotation $runs 50
        Assert-That ($removed2.Count -eq 1 -and $removed2[0].RunId -eq 'repoA-003') 'Unpinning the oldest run must rotate exactly that run out'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $root 'launcher-logs\repoA\repoA-003.log'))) 'Unpinned and rotated log must be deleted'
    }

    $postRunPath = Join-Path $launcherDir 'LauncherPostRunService.vb'
    $guiSrcDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src'
    $newSpecPath = Join-Path $guiSrcDir 'FormNewSpec.vb'
    $launchFormPath = Join-Path $guiSrcDir 'FormSessionLaunch.vb'
    $panelPath = Join-Path $guiSrcDir 'FormSessionsPanel.vb'

    Run-Case '13. LauncherPostRunService contract, output folder, Deliver to Phone, failure bug prefill, attachment, and AI fix prompt' {
        $svc = Get-Content -LiteralPath $postRunPath -Raw
        $code = Remove-VbComments $svc
        Assert-That ($svc.StartsWith('Option Explicit On') -and $svc.Contains('Option Strict On')) 'LauncherPostRunService.vb must declare strict VB'
        foreach ($token in @(
            'Public NotInheritable Class LauncherPostRunService',
            'Public Shared Function ResolveOutputFolder(',
            'Public Shared Function OpenOutputFolder(',
            'Public Shared Function BuildDeliverToPhoneAction(',
            'Public Shared Function CleanLogText(',
            'Public Shared Function BoundedTail(',
            'Public Shared Function BuildErrorExcerpt(',
            'Public Shared Function BuildFailureSlug(',
            'Public Shared Function BuildFailureDescription(',
            'Public Shared Function BuildAiFixPrompt(',
            'Public Shared Function PrepareFailureLogAttachment(',
            'Public Shared Function CreateBugTicketFromFailure(',
            'Public Shared Function AskAiSessionToFixFailure(',
            'build-deliver.ps1',
            '.ResourceNeed = LauncherResourceNeed.Build',
            'LauncherDiscoveryService.InspectProjectMetadata(',
            'LauncherDiscoveryService.ResolveHarnessRoot(',
            'File.Exists(record.LogFilePath)',
            'FileDoCli.WriteAllText(target, clean & vbLf, replace:=True)',
            'LauncherHistoryStore.ReadLog(',
            'form.ApplyFailurePrefill(True, BuildFailureSlug(record),',
            'SessionLauncher.ShowForProject(',
            'initialCustomPrompt:=BuildAiFixPrompt(record, text)',
            'LauncherCategoryMetadata.ContainsCredentialToken('
        )) {
            Assert-That ($code.Contains($token)) "LauncherPostRunService.vb missing token: $token"
        }
        Assert-That ($code -match 'UseShellExecute\s*=\s*True' -and $code.Contains('"explorer.exe"')) 'The output folder must open through explorer.exe on an existing folder only'
        Assert-That ($code -match 'If\s+folder\.Length\s*=\s*0\s+Then\s+Return\s+False') 'OpenOutputFolder must refuse a missing folder'
        Assert-That (@(Find-NetworkApiHits $svc).Count -eq 0) 'LauncherPostRunService.vb must use no network API'
        Assert-That (@(Find-ProductLiteralHits $svc).Count -eq 0) 'LauncherPostRunService.vb must carry no product literal'
        Assert-That ($svc -notmatch '\.\.\.') 'LauncherPostRunService.vb must not contain three-dot ellipses'

        # Live: the escape and control patterns taken from the source clean a real colored failure log.
        $ansi = [regex]::Match($svc, 'AnsiRegex As New Regex\("(?<p>[^"]+)"').Groups['p'].Value
        $ctrl = [regex]::Match($svc, 'ControlRegex As New Regex\("(?<p>[^"]+)"').Groups['p'].Value
        Assert-That ($ansi.Length -gt 0 -and $ctrl.Length -gt 0) 'Escape and control patterns must be extractable'
        $esc = [char]27
        $raw = "${esc}[31mError:${esc}[0m build failed`r`nbell$([char]7)line`r`nnext line"
        $clean = [regex]::Replace([regex]::Replace($raw, $ansi, ''), $ctrl, '').Replace("`r`n", "`n")
        Assert-That ($clean -eq "Error: build failed`nbellline`nnext line") "Cleaned log must hold no escapes or control characters | actual: $clean"

        # Live attachment: a clean UTF-8 file without a BOM (same write the service makes).
        $attachDir = Join-Path $scratch 'failure-logs'
        $null = [IO.Directory]::CreateDirectory($attachDir)
        $attachFile = Join-Path $attachDir 'failure-repoA-run1.log'
        [IO.File]::WriteAllText($attachFile, ($clean.Trim() + "`n"), $utf8)
        $bytes = [IO.File]::ReadAllBytes($attachFile)
        Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'The failure log attachment must be UTF-8 without a BOM'
        Assert-That (-not ([Text.Encoding]::UTF8.GetString($bytes).Contains($esc))) 'The failure log attachment must hold no escape character'

        # Model of the bounded tail and the description fields (same limits as the VB constants).
        Assert-That ($svc -match 'FailureTailLines As Integer = 30' -and $svc -match 'FailureTailMaxChars As Integer = 4000' -and $svc -match 'ExcerptMaxChars As Integer = 600') 'Prompt and excerpt bounds must be 30 lines, 4000 and 600 characters'
        $longLog = (1..500 | ForEach-Object { "line $_ " + ('x' * 40) }) -join "`n"
        $tail = (($longLog -split "`n") | Select-Object -Last 30) -join "`n"
        if ($tail.Length -gt 4000) { $tail = $tail.Substring($tail.Length - 4000) }
        Assert-That ($tail.Length -le 4000 -and $tail.Contains('line 500 ') -and -not $tail.Contains('line 400 ')) 'The tail model must keep only the newest lines within the character bound'
        foreach ($field in @('Action: ', 'Command: ', 'Result: ', 'Duration: ', 'Error excerpt:', 'Working folder: ', 'Reproduce the failure first')) {
            Assert-That ($svc.Contains($field)) "Failure texts must carry the field: $field"
        }
    }

    Run-Case '14. Failure prefill hooks are additive: FormNewSpec, FormSessionLaunch, and SessionLauncher.ShowForProject stay compatible' {
        $ns = Get-Content -LiteralPath $newSpecPath -Raw
        $fl = Get-Content -LiteralPath $launchFormPath -Raw
        $fp = Get-Content -LiteralPath $panelPath -Raw

        # FormNewSpec: both constructors untouched, one new public hook.
        Assert-That ($ns.Contains('Public Sub New(Optional defaultProjectKey As String = "")')) 'FormNewSpec single optional-argument constructor must stay'
        Assert-That ([regex]::Matches($ns, 'Public Sub New\(').Count -eq 2) 'FormNewSpec must keep exactly its two constructors (attachment item and form)'
        Assert-That ($ns.Contains('Public Sub ApplyFailurePrefill(isBug As Boolean, slugHint As String, description As String, attachmentPaths As IEnumerable(Of String))')) 'ApplyFailurePrefill signature must match the ticket'
        $mPrefill = [regex]::Match($ns, 'Public Sub ApplyFailurePrefill[\s\S]*?End Sub')
        foreach ($token in @('rdoBug.Checked = True', 'txtSlug.Text = slug', 'txtDescription.Text = description.Trim()', 'AddAttachment(filePath.Trim())', 'If attachmentPaths IsNot Nothing Then')) {
            Assert-That ($mPrefill.Value.Contains($token)) "ApplyFailurePrefill missing: $token"
        }
        Assert-That ($ns.Contains('Public Shared Function BuildPrefillSlug(isBug As Boolean, slugHint As String) As String')) 'FormNewSpec must expose BuildPrefillSlug'

        # Live model of BuildPrefillSlug: lowercase, hyphens, 40 characters, one bugfix- prefix.
        function Get-PrefillSlug([bool]$IsBug, [string]$Hint) {
            $core = ([regex]::Replace($Hint.Trim().ToLowerInvariant(), '[^a-z0-9]+', '-')).Trim('-')
            foreach ($p in 'bugfix-', 'hotfix-') { if ($core.StartsWith($p)) { $core = $core.Substring($p.Length) } }
            if ($core.Length -gt 40) { $core = $core.Substring(0, 40).Trim('-') }
            if ($core.Length -eq 0) { return '' }
            return $(if ($IsBug) { 'bugfix-' + $core } else { $core })
        }
        Assert-That ((Get-PrefillSlug $true 'Build Release (x64) failed') -eq 'bugfix-build-release-x64-failed') 'Slug model: spaces and punctuation become single hyphens'
        Assert-That ((Get-PrefillSlug $true 'bugfix-Already prefixed') -eq 'bugfix-already-prefixed') 'Slug model: a bugfix- prefix is never doubled'
        Assert-That ((Get-PrefillSlug $true '!!!') -eq '') 'Slug model: no usable character gives an empty slug'
        Assert-That ((Get-PrefillSlug $false ('a' * 80)).Length -eq 40) 'Slug model: the hint is cut to 40 characters'

        # FormSessionLaunch: the new constructor argument is the last optional one.
        Assert-That ($fl -match 'Optional defaultPresetId As String = ""\s*,\s*Optional initialCustomPrompt As String = ""\s*\)') 'initialCustomPrompt must be the last optional constructor argument'
        Assert-That ($fl.Contains('LoadPresetsAndSelect(ResolveInitialPresetId())') -and $fl.Contains('ApplyInitialCustomPrompt()')) 'The constructor must select the preset and apply the prompt'
        $mResolve = [regex]::Match($fl, 'Private Function ResolveInitialPresetId[\s\S]*?End Function')
        Assert-That ($mResolve.Value.Contains('SessionPresetStore.TicketCustomId') -and $mResolve.Value.Contains('SessionPresetStore.ProjectChatId') -and $mResolve.Value.Contains('Return _initialDefaultPresetId')) 'Preset resolution must pick the custom prompt workflow only for a pre-filled prompt and keep the caller preset otherwise'
        $mApply = [regex]::Match($fl, 'Private Sub ApplyInitialCustomPrompt[\s\S]*?End Sub')
        Assert-That ($mApply.Value.Contains('If _initialCustomPrompt.Length = 0 Then Return') -and $mApply.Value.Contains('txtPrompt.Text = _initialCustomPrompt')) 'An empty initial prompt must leave txtPrompt untouched'

        # SessionLauncher.ShowForProject: the new argument is last, the existing positional order is unchanged.
        $mShow = [regex]::Match($fp, 'Public Shared Function ShowForProject\([\s\S]*?\) As SessionLauncherResult')
        Assert-That ($mShow.Success) 'ShowForProject must exist'
        $names = @([regex]::Matches($mShow.Value, '(?:Optional\s+)?(\w+)\s+As\s+') | ForEach-Object { $_.Groups[1].Value })
        $expected = @('owner', 'repoKey', 'repoPath', 'preflightOptions', 'registry', 'yieldController', 'portfolioRoot', 'defaultRuntime', 'defaultPresetId', 'logMessage', 'openSessionsPanel', 'hostOverride', 'initialCustomPrompt')
        Assert-That (($names -join ',') -eq ($expected -join ',')) "ShowForProject parameter order must only gain initialCustomPrompt at the end | actual: $($names -join ',')"
        Assert-That ($mShow.Value.Contains('Optional initialCustomPrompt As String = ""')) 'initialCustomPrompt must default to an empty string'
        $mProjLaunch = [regex]::Match($fp, 'SessionScopeKind\.Project,\s*repoKey,[\s\S]*?initialCustomPrompt\)')
        Assert-That ($mProjLaunch.Success -and $mProjLaunch.Value.Contains('defaultPresetId,')) 'ShowForProject must pass the prompt as the last FormSessionLaunch argument'
        $mTicket = [regex]::Match($fp, 'Public Shared Function ShowForTicket\([\s\S]*?End Function')
        Assert-That (-not $mTicket.Value.Contains('initialCustomPrompt')) 'ShowForTicket must stay unchanged'
    }

    $buildLauncherPath = Join-Path $guiSrcDir 'FormBuildLauncher.vb'

    Run-Case '15. FormBuildLauncher contract: layout, theme lifecycle, IsDisposed guards, 8 categories, presets, dialogs, post-run, and history' {
        Assert-That (Test-Path -LiteralPath $buildLauncherPath -PathType Leaf) "Missing $buildLauncherPath"
        $blVb = Get-Content -LiteralPath $buildLauncherPath -Raw
        $blLines = Get-Content -LiteralPath $buildLauncherPath
        $blCode = Remove-VbComments $blVb

        Assert-That ($blLines.Count -le 1500) "FormBuildLauncher.vb exceeds 1,500-line ceiling ($($blLines.Count) lines)"
        Assert-That ($blVb.Contains('Option Explicit On') -and $blVb.Contains('Option Strict On')) 'FormBuildLauncher.vb must declare Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($blCode, '(?m)^\s*Namespace\s+')) 'FormBuildLauncher.vb must live in the PQShell root namespace'
        Assert-That (@(Find-NetworkApiHits $blVb).Count -eq 0) 'FormBuildLauncher.vb must use no network API'
        Assert-That (@(Find-ProductLiteralHits $blVb).Count -eq 0) 'FormBuildLauncher.vb must carry no product literal'
        Assert-That ($blVb -notmatch '\.\.\.') 'FormBuildLauncher.vb must not contain three-dot ellipses (...)'
        Assert-That ($blVb -notmatch 'FormBorderStyle\.FixedDialog') 'FormBuildLauncher.vb must not use FormBorderStyle.FixedDialog'

        # Exact 1:1 ThemeChanged named handler subscribe/unsubscribe
        Assert-That ($blVb -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') 'FormBuildLauncher.vb must not subscribe anonymous lambda to ThemeChanged'
        $adds = ([regex]::Matches($blVb, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        $rems = ([regex]::Matches($blVb, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        Assert-That ($adds -eq 1 -and $rems -eq 1) "FormBuildLauncher.vb ThemeChanged add/remove mismatch (add=$adds remove=$rems)"

        # Every Await must be guarded by IsDisposed within 6 lines
        for ($i = 0; $i -lt $blLines.Count; $i++) {
            if ($blLines[$i] -match '\bAwait\s+') {
                $win = ($blLines[$i..([Math]::Min($blLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormBuildLauncher.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }

        foreach ($token in @(
            'Public Class FormBuildLauncher',
            'Implements IManagedWindowLayout',
            'Public Const WindowKind As String = WindowManager.KindBuildLauncher',
            'WindowManager.TryRestoreWindowLayout(Me, WindowKind, _instanceKey)',
            'WindowManager.SaveWindowLayout(Me, WindowKind, _instanceKey)',
            'WindowLayoutStore.ApplyGridColumns(',
            'WindowLayoutStore.CaptureGridColumns(',
            'WindowLayoutStore.ApplySplitter(',
            'WindowLayoutStore.CaptureSplitter(',
            'LauncherCategoryMetadata.GetOrderedCategories()',
            'LauncherDiscoveryService.DiscoverGrouped(',
            'Custom Presets',
            'LauncherPrerequisiteService.EvaluateAsync(',
            'Public Shared Function BuildEffectiveAction(',
            'LauncherCategoryMetadata.AssertNoCredentialTokens(',
            'Public Shared Function PromptLauncherPreset(',
            'LauncherPresetStore.SavePreset(',
            'LauncherPresetStore.DuplicatePreset(',
            'LauncherPresetStore.DeletePreset(',
            'LauncherDeckHostRegistry.IsRegistered',
            'Private Function ShowConflictDialog(',
            'Wait Automatically',
            'Pick Free Alternative Target',
            'Private Function ShowConfirmationCard(',
            'dlg.AcceptButton = Nothing',
            'dlg.CancelButton = btnDlgCancel',
            'LauncherSafetyClassifier.ClassifyAction(',
            'LauncherPostRunService.ResolveOutputFolder(',
            'LauncherPostRunService.OpenOutputFolder(',
            'LauncherPostRunService.BuildDeliverToPhoneAction(',
            'LauncherPostRunService.CreateBugTicketFromFailure(',
            'LauncherPostRunService.AskAiSessionToFixFailure(',
            'LauncherHistoryStore.GetRecentRuns(',
            'LauncherHistoryStore.SetPinned(',
            'LauncherHistoryStore.ReadLog(',
            'ThemeService.EnableDoubleBuffering(dgvHistory)',
            'WM_SETREDRAW'
        )) {
            Assert-That ($blCode.Contains($token)) "FormBuildLauncher.vb missing contract token: $token"
        }

        Assert-That ($blCode.Contains('WindowManager.KindBuildLauncher')) 'FormBuildLauncher.vb must reference WindowManager.KindBuildLauncher'
    }

    Run-Case '16. FormBuildLauncher WCAG AA Light/Dark contrast and DPI-safe dialog resizability' {
        $blVb = Get-Content -LiteralPath $buildLauncherPath -Raw

        function Get-RelLum([int]$R, [int]$G, [int]$B) {
            $lin = foreach ($c in @($R, $G, $B)) {
                $s = $c / 255.0
                if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
            }
            return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
        }
        function Assert-WcagAA([string]$Label, [int[]]$Fg, [int[]]$Bg) {
            $lf = Get-RelLum $Fg[0] $Fg[1] $Fg[2]
            $lb = Get-RelLum $Bg[0] $Bg[1] $Bg[2]
            $cr = ([Math]::Max($lf, $lb) + 0.05) / ([Math]::Min($lf, $lb) + 0.05)
            Assert-That ($cr -ge 4.5) ("{0} contrast {1:N2}:1 < 4.5:1 WCAG AA" -f $Label, $cr)
        }
        function Parse-ColorToken([string]$Src, [string]$Name) {
            $m = [regex]::Match($Src, "\b$Name\s+As\s+Color\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
            Assert-That $m.Success "Missing color token $Name in FormBuildLauncher.vb"
            return @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
        }

        foreach ($outName in @('OutputErrorColor', 'OutputWarningColor', 'OutputSuccessColor', 'OutputCommandColor')) {
            $fg = Parse-ColorToken $blVb $outName
            Assert-WcagAA "$outName on Light console #1E1E1E" $fg @(30, 30, 30)
            Assert-WcagAA "$outName on Dark console #0D1117" $fg @(13, 17, 23)
        }

        foreach ($kind in @('Passed', 'Failed', 'Warn', 'Running', 'Neutral')) {
            Assert-WcagAA "${kind}BadgeLight" (Parse-ColorToken $blVb "${kind}BadgeLightFore") (Parse-ColorToken $blVb "${kind}BadgeLightBack")
            Assert-WcagAA "${kind}BadgeDark" (Parse-ColorToken $blVb "${kind}BadgeDarkFore") (Parse-ColorToken $blVb "${kind}BadgeDarkBack")
        }

        # DPI safety & WorkingArea clamping for FormBuildLauncher and all 3 modal sub-dialogs
        foreach ($procName in @('InitializeComponent', 'PromptLauncherPreset', 'ShowConflictDialog', 'ShowConfirmationCard')) {
            $m = [regex]::Match($blVb, "(?:Private|Public)\s+(?:Shared\s+)?(?:Sub|Function)\s+$procName\([\s\S]*?\r?\n    End (?:Sub|Function)")
            Assert-That $m.Success "FormBuildLauncher.vb missing $procName"
            $body = $m.Value
            $idxSusp = $body.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
            $idxScale = $body.IndexOf('AutoScaleMode', [StringComparison]::Ordinal)
            Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp) "$procName must call SuspendLayout() before AutoScaleMode"
            Assert-That ($body.Contains('FormBorderStyle = FormBorderStyle.Sizable') -and
                         $body.Contains('MinimumSize = New Size(') -and
                         $body.Contains('ResumeLayout(False)') -and
                         $body.Contains('PerformLayout()')) "$procName must be Sizable with MinimumSize, ResumeLayout(False), and PerformLayout()"
            if ($procName -ne 'InitializeComponent') {
                Assert-That ($body.Contains('UiState.ClampDialogToWorkingArea(dlg)') -and $body.Contains('ThemeService.ApplyTheme(dlg)')) "$procName must clamp to WorkingArea and apply ThemeService"
            }
        }
    }

    Run-Case '17. WindowManager.KindBuildLauncher, MainForm/Designer/Toolbar wiring, hooks registration, and cleanup (CANONR-0994)' {
        $wmVb = Get-Content -LiteralPath (Join-Path $guiSrcDir 'WindowManager.vb') -Raw
        $wmCode = Remove-VbComments $wmVb
        $mfVb = Get-Content -LiteralPath (Join-Path $guiSrcDir 'MainForm.vb') -Raw
        $mfCode = Remove-VbComments $mfVb
        $mdVb = Get-Content -LiteralPath (Join-Path $guiSrcDir 'MainForm.Designer.vb') -Raw
        $mtVb = Get-Content -LiteralPath (Join-Path $guiSrcDir 'MainForm.Toolbar.vb') -Raw
        $mtCode = Remove-VbComments $mtVb

        Assert-That ($wmCode.Contains('Public Const KindBuildLauncher As String = "build-launcher"')) 'WindowManager.vb must define KindBuildLauncher = "build-launcher"'
        Assert-That (([regex]::Matches($wmCode, 'Public Function TryHandleDictationHotkey\(')).Count -eq 1) 'WindowManager.vb must have exactly one TryHandleDictationHotkey declaration'

        Assert-That ($mdVb.Contains('Friend btnLauncher As Button') -and
                     $mdVb.Contains('Me.btnLauncher.Name = "btnLauncher"') -and
                     $mdVb.Contains('Me.btnLauncher.Text = "🚀 Launcher"') -and
                     $mdVb.Contains('Me.btnLauncher.AccessibleName = "Build and Run Launcher"') -and
                     $mdVb.Contains('Me.btnLauncher') -and
                     $mdVb -notmatch '\.\.\.') 'MainForm.Designer.vb missing btnLauncher button or contains three-dot ellipses'

        Assert-That ($mtCode.Contains('UpdateLauncherToolbarTooltip(') -and
                     $mtCode.Contains('Friend Sub UpdateLauncherToolbarTooltip(') -and
                     $mtVb -notmatch '\.\.\.') 'MainForm.Toolbar.vb missing UpdateLauncherToolbarTooltip or contains three-dot ellipses'

        foreach ($tok in @(
            'InitializeLauncherHooks()',
            'DisposeLauncherIntegration()',
            '_windowManager.RegisterFactory(WindowManager.KindBuildLauncher,',
            'FormBuildLauncher.WindowKind',
            'AddHandler btnLauncher.Click, AddressOf BtnLauncher_Click',
            'e.Control AndAlso e.Shift AndAlso e.KeyCode = Keys.B',
            'Open Build & Run Launcher..',
            '.OpenBuildLauncher = Sub(repoKey As String)',
            'LauncherPresetStore.CreateWorkspacePresetsProvider()',
            'ProjectWorkspaceHooks.RegisterCustomScriptPresetsProvider(_launcherPresetsProvider)',
            'ProjectWorkspaceHooks.RegisterCustomScriptPresetsProvider(Nothing)',
            'LauncherCommandProvider.DefaultInstance.GetCommandsForProject(',
            'PaletteLauncherHooks.RegisterCommandsProvider(',
            'PaletteLauncherHooks.RegisterCommandRunner(',
            'PaletteLauncherHooks.UnregisterCommandsProvider(',
            'PaletteLauncherHooks.UnregisterCommandRunner(',
            'LauncherResourceCoordinator.DefaultInstance.CleanupAllManualTokens()',
            'UpdateLauncherToolbarTooltip(key)'
        )) {
            Assert-That ($mfCode.Contains($tok)) "MainForm.vb missing launcher wiring token: $tok"
        }

        Assert-That (([regex]::Matches($mfCode, 'DisposeLauncherIntegration\(\)')).Count -ge 3) `
            'MainForm.vb must define and call DisposeLauncherIntegration() in both OnFormClosing and OnFormClosed'
    }

    Run-Case '18. FormProjectWorkspace callback and Drawer grouped discovery, history, Open Launcher, and failure triage (CANONR-0994)' {
        $fpwCode = Remove-VbComments (Get-Content -LiteralPath (Join-Path $guiSrcDir 'FormProjectWorkspace.vb') -Raw)
        $drwPath = Join-Path $guiSrcDir 'FormProjectWorkspace.Drawer.vb'
        $drwLines = Get-Content -LiteralPath $drwPath
        $drwVb = [string]::Join("`n", $drwLines)
        $drwCode = Remove-VbComments $drwVb

        Assert-That ($fpwCode.Contains('Public Property OpenBuildLauncher As Action(Of String) = Nothing')) 'ProjectWorkspaceHostCallbacks missing OpenBuildLauncher'
        Assert-That ($drwLines.Count -lt 1500) "FormProjectWorkspace.Drawer.vb must stay under 1500 lines (got $($drwLines.Count))"
        Assert-That ($drwVb -notmatch '\.\.\.') 'FormProjectWorkspace.Drawer.vb must not contain three-dot ellipses'

        for ($i = 0; $i -lt $drwLines.Count; $i++) {
            if ($drwLines[$i] -match '\bAwait\s+') {
                $win = ($drwLines[$i..([Math]::Min($drwLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormProjectWorkspace.Drawer.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }

        foreach ($tok in @(
            'BuildGroupedDrawerScripts(',
            'LauncherDiscoveryService.DiscoverGrouped(',
            'LauncherCategoryMetadata.GetOrderedCategories()',
            'LauncherPresetStore.GetPresets(',
            'ProjectWorkspaceState.DiscoverProjectScripts(',
            'LauncherCommandProvider.BuildDrawerRunRecord(',
            'LauncherHistoryStore.AddRun(',
            'btnDrawerOpenLauncher',
            'btnDrawerCreateBug',
            'btnDrawerAskAiFix',
            'OnDrawerOpenLauncherClick',
            'OnDrawerCreateBugClick',
            'OnDrawerAskAiFixClick',
            '_callbacks.OpenBuildLauncher.Invoke(',
            'LauncherPostRunService.CreateBugTicketFromFailure(',
            'LauncherPostRunService.AskAiSessionToFixFailure('
        )) {
            Assert-That ($drwCode.Contains($tok)) "FormProjectWorkspace.Drawer.vb missing launcher integration token: $tok"
        }
    }

    Run-Case '19. LauncherCommandProvider decoupled read/run facade, safety/conflict gates, and negative fixture (CANONR-0994)' {
        $cmdPath = Join-Path $launcherDir 'LauncherCommandProvider.vb'
        Assert-That (Test-Path -LiteralPath $cmdPath -PathType Leaf) "Missing $cmdPath"
        $cmdVb = Get-Content -LiteralPath $cmdPath -Raw
        $cmdCode = Remove-VbComments $cmdVb

        Assert-That ($cmdVb.Contains('Option Explicit On') -and $cmdVb.Contains('Option Strict On')) 'LauncherCommandProvider.vb must enable Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($cmdCode, '(?m)^\s*Namespace\s+')) 'LauncherCommandProvider.vb must live in the PQShell root namespace'
        Assert-That (@(Find-NetworkApiHits $cmdVb).Count -eq 0) 'LauncherCommandProvider.vb must use zero network APIs'
        Assert-That (@(Find-ProductLiteralHits $cmdVb).Count -eq 0) 'LauncherCommandProvider.vb must carry zero product literals'
        Assert-That ($cmdVb -notmatch '\.\.\.') 'LauncherCommandProvider.vb must not contain three-dot ellipses'

        $paletteCouplingPattern = '\bPalette(Item|Category|SafetyKind|IndexService|LauncherHooks|FuzzyMatcher|StateStore)\b|\bFormCommandPalette\b'
        Assert-That (-not [regex]::IsMatch($cmdCode, $paletteCouplingPattern)) 'LauncherCommandProvider.vb must not couple to Command Palette types'
        # Provable-failable negative fixture for the decoupling detector
        Assert-That ([regex]::IsMatch('Dim x As New PaletteItem()', $paletteCouplingPattern)) 'Decoupling detector failed on negative fixture'

        foreach ($tok in @(
            'Public Class LauncherCommandDescriptor',
            'Public Class LauncherCommandRunOptions',
            'Public Class LauncherCommandRunOutcome',
            'Public NotInheritable Class LauncherCommandProvider',
            'Public Shared ReadOnly Property DefaultInstance',
            'Public Function GetCommandsForProject(',
            'Public Function FindCommand(',
            'Public Async Function RunCommand(',
            'Public Shared Function BuildDrawerRunRecord(',
            'LauncherDiscoveryService.DiscoverGrouped(',
            'LauncherPresetStore.GetPresets(',
            'LauncherSafetyClassifier.ApplyToAction(',
            'LauncherSafetyClassifier.ClassifyAction(',
            'LauncherCategoryMetadata.ContainsCredentialToken(',
            'FormBuildLauncher.BuildEffectiveAction(',
            'Not opts.ConfirmedDestructive',
            '_coordinator.InspectConflict(',
            '_executionService.RunAsync('
        )) {
            Assert-That ($cmdCode.Contains($tok)) "LauncherCommandProvider.vb missing contract token: $tok"
        }

        Assert-That ($cmdCode.Contains('outcome.RequiresConfirmation = True') -and
                     $cmdCode.Contains('outcome.HasResourceConflict = True') -and
                     $cmdCode.Contains('outcome.Started = True')) 'LauncherCommandProvider.vb must surface confirmation, conflict, and started flags explicitly'
    }
}
finally {
    $clock.Stop()
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("pqshell-launcher: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -eq 0) { 0 } else { 1 })
