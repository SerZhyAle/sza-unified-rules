#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural gate for the standalone PQ Control Android companion app scaffold (CANONR-1024).
.DESCRIPTION
    Validates project layout, Gradle/AGP/Kotlin/SDK pins, scoped .gitignore exclusions, manifest permissions
    and security flags (with negative fixture), APP-STYLE/BUTTONS palette contrast and sizing, adaptive shell
    destinations and extension seams, offline cache/INBOX-PACKET v2 contracts, JVM unit test presence, and
    build.ps1 AST/DryRun/portability. Runs in-process with zero Gradle execution.
    Cases:
      1  Gradle 9.4.1 / AGP 9.2.1 / Kotlin 2.2.10 / SDK 37-36-24 / desugaring / sideload-only pins
      2  scoped .gitignore entries and zero *token*/*secret* source filenames
      3  AndroidManifest.xml normal-only permissions, security flags, and negative fixture
      4  APP-STYLE / BUTTONS Light+Dark WCAG AA contrast, 4dp/48dp sizing, house style, zero TODO()
      5  adaptive navigation shell (5 destinations, WindowWidthSizeClass two-pane) and extension seams
      6  domain models, offline snapshot cache, honest offline banner, INBOX-PACKET v2, and JVM tests
      7  build.ps1 AST parse, -DryRun commands, Play bundle refusal, and assert-portable.ps1 compliance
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

function Get-RelativeLuminance([string]$Hex) {
    $h = $Hex.TrimStart('#')
    if ($h.Length -eq 8) { $h = $h.Substring(2) }
    $r = [Convert]::ToInt32($h.Substring(0, 2), 16) / 255.0
    $g = [Convert]::ToInt32($h.Substring(2, 2), 16) / 255.0
    $b = [Convert]::ToInt32($h.Substring(4, 2), 16) / 255.0
    $lin = foreach ($s in @($r, $g, $b)) {
        if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
    }
    return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
}

function Get-ContrastRatio([string]$HexA, [string]$HexB) {
    $la = Get-RelativeLuminance $HexA
    $lb = Get-RelativeLuminance $HexB
    $hi = [Math]::Max($la, $lb)
    $lo = [Math]::Min($la, $lb)
    return ($hi + 0.05) / ($lo + 0.05)
}

function Test-ManifestBaseline([string]$XmlText) {
    $problems = [Collections.Generic.List[string]]::new()
    $allowed = @('android.permission.INTERNET', 'android.permission.ACCESS_NETWORK_STATE', 'android.permission.REQUEST_INSTALL_PACKAGES', 'android.permission.POST_NOTIFICATIONS', 'android.permission.RECORD_AUDIO')
    $permMatches = [regex]::Matches($XmlText, 'uses-permission[^>]*android:name="([^"]+)"')
    foreach ($m in $permMatches) {
        $p = $m.Groups[1].Value
        if ($allowed -notcontains $p) { $problems.Add("disallowed permission: $p") }
    }
    if ($XmlText -notmatch 'android:allowBackup="false"') { $problems.Add('allowBackup must be false') }
    if ($XmlText -notmatch 'android:usesCleartextTraffic="false"') { $problems.Add('usesCleartextTraffic must be false') }
    if ($XmlText -notmatch 'android:resizeableActivity="true"') { $problems.Add('resizeableActivity must be true') }
    return @($problems)
}

Run-Case '1. gradle wrapper, toolchain pins, desugaring, and sideload-only guards' {
    foreach ($rel in @('gradlew', 'gradlew.bat', 'gradle\wrapper\gradle-wrapper.jar', 'gradle\wrapper\gradle-wrapper.properties',
        'gradle\libs.versions.toml', 'settings.gradle.kts', 'build.gradle.kts', 'gradle.properties',
        'app\build.gradle.kts', 'app\proguard-rules.pro', 'build.ps1')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $androidRoot $rel) -PathType Leaf) "missing scaffold file: $rel"
    }
    $wrapperProps = Get-Content -LiteralPath (Join-Path $androidRoot 'gradle\wrapper\gradle-wrapper.properties') -Raw
    Assert-That ($wrapperProps.Contains('gradle-9.4.1-bin.zip')) 'gradle wrapper must pin 9.4.1'

    $toml = Get-Content -LiteralPath (Join-Path $androidRoot 'gradle\libs.versions.toml') -Raw
    foreach ($pin in @('agp = "9.2.1"', 'kotlin = "2.2.10"', 'compile-sdk = "37"', 'target-sdk = "36"', 'min-sdk = "24"', 'desugar-jdk-libs')) {
        Assert-That ($toml.Contains($pin)) "libs.versions.toml missing pin: $pin"
    }
    Assert-That (-not $toml.Contains('org.jetbrains.kotlin.android')) 'AGP 9.2.1 has built-in Kotlin; do not declare kotlin.android plugin'
    Assert-That (-not $toml.Contains('window-size-class =')) 'libs.versions.toml must not use Kotlin reserved keyword -class alias'

    $gradleProps = Get-Content -LiteralPath (Join-Path $androidRoot 'gradle.properties') -Raw
    Assert-That ($gradleProps.Contains('pqcontrol.applicationId=com.sza.pqcontrol')) 'gradle.properties missing pqcontrol.applicationId'
    Assert-That ($gradleProps.Contains('org.gradle.configuration-cache=false')) 'configuration-cache must be false for date-time versioning'

    $appGradle = Get-Content -LiteralPath (Join-Path $appRoot 'build.gradle.kts') -Raw
    foreach ($tok in @('namespace = "com.sza.pqcontrol"', 'applicationIdSuffix = ".debug"', 'isCoreLibraryDesugaringEnabled = true',
        'fatal += "NewApi"', 'computeDateTimeVersion', 'bundlerelease')) {
        Assert-That ($appGradle.Contains($tok)) "app/build.gradle.kts missing: $tok"
    }
    Assert-That (-not $appGradle.Contains('.window.size.class')) 'app/build.gradle.kts must not reference reserved .window.size.class accessor'
    foreach ($icon in @('app\src\main\res\mipmap-anydpi\ic_launcher.xml', 'app\src\main\res\mipmap-anydpi\ic_launcher_round.xml')) {
        Assert-That (Test-Path -LiteralPath (Join-Path $androidRoot $icon) -PathType Leaf) "missing API 24 fallback icon: $icon"
    }
}

Run-Case '2. scoped .gitignore rules and no *token*/*secret* filenames' {
    $gi = Get-Content -LiteralPath (Join-Path $repoRoot '.gitignore') -Raw
    foreach ($entry in @(
        'tools/harness/portfolio/android/.gradle/',
        'tools/harness/portfolio/android/**/build/',
        'tools/harness/portfolio/android/local.properties',
        '*.apk',
        '*.aab'
    )) {
        Assert-That ($gi.Contains($entry)) ".gitignore missing scoped rule: $entry"
    }
    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches .gitignore *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))
}

Run-Case '3. manifest normal-only permissions, security baseline, and negative fixture' {
    $manifestPath = Join-Path $mainRoot 'AndroidManifest.xml'
    $manifestXml = Get-Content -LiteralPath $manifestPath -Raw
    $issues = @(Test-ManifestBaseline $manifestXml)
    Assert-That ($issues.Count -eq 0) ("AndroidManifest.xml violations: " + ($issues -join '; '))

    # Provable-failable negative fixture: must catch dangerous permission and cleartext traffic.
    $badXml = $manifestXml.Replace('usesCleartextTraffic="false"', 'usesCleartextTraffic="true"').Replace(
        'INTERNET" />', 'INTERNET" /><uses-permission android:name="android.permission.CAMERA" />'
    )
    $badIssues = @(Test-ManifestBaseline $badXml)
    Assert-That ($badIssues.Count -ge 2) "negative fixture must flag both injected defects, got: $($badIssues -join '; ')"
}

Run-Case '4. APP-STYLE/BUTTONS roles, WCAG AA contrast, sizing, house style, zero TODO()' {
    $themeKt = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\theme\PqThemePalette.kt') -Raw
    $requiredRoles = @(
        'surfaceWindow', 'surfaceRaised', 'surfaceSunken', 'surfaceSelected', 'surfaceAlternate',
        'control', 'controlHover', 'controlPressed', 'border', 'textPrimary', 'textMuted', 'textDisabled',
        'accent', 'accentHover', 'accentInk', 'link', 'info', 'danger', 'dangerInk', 'warning', 'warningInk',
        'success', 'successInk'
    )
    foreach ($role in $requiredRoles) {
        Assert-That ($themeKt.Contains("val $role`: Color")) "PqColorPalette missing role: $role"
    }
    $lightBlock = [regex]::Match($themeKt, '(?s)val PqLightPalette = PqColorPalette\((.*?)\n\)').Groups[1].Value
    $darkBlock = [regex]::Match($themeKt, '(?s)val PqDarkPalette = PqColorPalette\((.*?)\n\)').Groups[1].Value
    Assert-That ($lightBlock.Length -gt 0 -and $darkBlock.Length -gt 0) 'failed to parse Light/Dark palettes'

    function Parse-Palette([string]$Block) {
        $map = @{}
        foreach ($m in [regex]::Matches($Block, '(\w+)\s*=\s*Color\(0x([0-9A-Fa-f]{8})\)')) {
            $map[$m.Groups[1].Value] = '#' + $m.Groups[2].Value
        }
        return $map
    }
    $lp = Parse-Palette $lightBlock
    $dp = Parse-Palette $darkBlock
    $pairs = @(
        @('textPrimary', 'surfaceWindow'), @('textMuted', 'surfaceWindow'),
        @('accentInk', 'accent'), @('dangerInk', 'danger'),
        @('warningInk', 'warning'), @('successInk', 'success')
    )
    foreach ($pair in $pairs) {
        $lr = Get-ContrastRatio $lp[$pair[0]] $lp[$pair[1]]
        $dr = Get-ContrastRatio $dp[$pair[0]] $dp[$pair[1]]
        Assert-That ($lr -ge 4.5) ("Light contrast $($pair[0])/$($pair[1]) is {0:N2} < 4.5" -f $lr)
        Assert-That ($dr -ge 4.5) ("Dark contrast $($pair[0])/$($pair[1]) is {0:N2} < 4.5" -f $dr)
    }

    Assert-That ($themeKt.Contains('minTouchHeight = 48.dp') -and $themeKt.Contains('cornerRadius = 4.dp')) 'BUTTONS baseline 48dp/4dp missing'

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml violates house style (use .. not ...)'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'

    $ktFiles = @(Get-ChildItem -LiteralPath $srcRoot -Recurse -Filter '*.kt')
    Assert-That ($ktFiles.Count -ge 10) "expected >= 10 Kotlin source files, got $($ktFiles.Count)"
    foreach ($f in $ktFiles) {
        $text = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $text.Contains('TODO(')) "$($f.Name) contains TODO() stub"
        Assert-That (-not $text.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not [regex]::IsMatch($text, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
        Assert-That (-not $text.Contains('...')) "$($f.Name) contains ... ellipsis"
    }
}

Run-Case '5. adaptive shell destinations, WindowWidthSizeClass two-pane, and extension seams' {
    $shellModels = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\AdaptiveShellModels.kt') -Raw)
    foreach ($dest in @('"Главная"', '"Проекты"', '"Воркеры"', '"Лимиты"', '"Настройки"')) {
        Assert-That ($shellModels.Contains($dest)) "AdaptiveShellModels missing destination $dest"
    }
    foreach ($seam in @('VoiceCaptureSeam', 'TriageSeam', 'RemoteSessionsSeam', 'RemoteBuildSeam', 'BridgeClientSeam')) {
        Assert-That ($shellModels.Contains("interface $seam")) "missing extension seam: $seam"
    }
    $mainAct = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    Assert-That ($mainAct.Contains('calculateWindowSizeClass') -and $mainAct.Contains('WindowWidthSizeClass.Expanded')) `
        'MainActivity must map WindowWidthSizeClass for adaptive two-pane layout'
    $shellUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    Assert-That ($shellUi.Contains('NavigationBar(') -and $shellUi.Contains('NavigationRail(') -and $shellUi.Contains('ProjectPrivateQueuePane(')) `
        'PqControlShell must implement compact NavigationBar, wide NavigationRail, and two-pane queue view'
}

Run-Case '6. domain models, snapshot cache, offline banner, INBOX-PACKET v2, and JVM tests' {
    $portfolio = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\PortfolioModels.kt') -Raw
    foreach ($sym in @('PortfolioSnapshot', 'ProjectSummary', 'ProjectPrivateQueue', 'ReleasePackageGroup',
        'ActiveWorkerSnapshot', 'ProviderLimitHold', 'NightlyHealthDot', 'InboxApprovalCounts', 'lastSyncedAtEpochMs')) {
        Assert-That ($portfolio.Contains($sym)) "PortfolioModels.kt missing $sym"
    }
    $banner = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\OfflineBannerState.kt') -Raw
    Assert-That ($banner.Contains('R.string.banner_offline_cached')) 'OfflineBannerState missing honest offline banner string resource'

    $cache = Get-Content -LiteralPath (Join-Path $srcRoot 'data\cache\PortfolioSnapshotCache.kt') -Raw
    Assert-That ($cache.Contains('writeUtf8Atomic') -and $cache.Contains('SnapshotCacheReadResult.Corrupt')) `
        'PortfolioSnapshotCache must persist atomically and handle corrupt JSON cleanly'

    $packet = Get-Content -LiteralPath (Join-Path $srcRoot 'domain\model\InboxPacketModels.kt') -Raw
    foreach ($sym in @('SCHEMA_VERSION = 2', 'PAYLOAD_KIND_TICKET = "TICKET"', '209_715_200L', 'MAX_FILES = 50', 'audio/')) {
        Assert-That ($packet.Contains($sym)) "InboxPacketModels.kt missing $sym"
    }
    $queue = Get-Content -LiteralPath (Join-Path $srcRoot 'data\queue\OfflineCaptureQueueStore.kt') -Raw
    $payloadPos = $queue.IndexOf('target.writeBytes(bytes)')
    $manifestPos = $queue.IndexOf('writeUtf8Atomic(File(packetDir, "manifest.json")')
    Assert-That ($payloadPos -gt 0 -and $manifestPos -gt $payloadPos) 'exportPacketFolder must write payload files before manifest.json'

    foreach ($t in @('PortfolioSnapshotCacheTest.kt', 'OfflineBannerAndShellTest.kt', 'OfflineCaptureQueueTest.kt')) {
        $tp = Join-Path $testRoot $t
        Assert-That (Test-Path -LiteralPath $tp -PathType Leaf) "missing JVM test: $t"
        $tt = Get-Content -LiteralPath $tp -Raw
        Assert-That ($tt.Contains('@Test')) "$t has no @Test cases"
    }
}

Run-Case '7. build.ps1 AST parse, -DryRun, Play bundle refusal, and assert-portable.ps1' {
    $buildPs1 = Join-Path $androidRoot 'build.ps1'
    $tokens = $null; $parseErrors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($buildPs1, [ref]$tokens, [ref]$parseErrors)
    Assert-That ($parseErrors.Count -eq 0) ("build.ps1 parse errors: " + ($parseErrors -join '; '))

    foreach ($task in @('compile', 'test', 'assemble-debug')) {
        $out = & $buildPs1 -Task $task -DryRun
        Assert-That ($LASTEXITCODE -eq 0 -and ("$out" -match 'DRYRUN: gradlew\.bat')) "build.ps1 -Task $task -DryRun failed: $out"
    }

    $prevErr = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $refused = & pwsh -NoProfile -File $buildPs1 -Task assemble-debug -GradleArgs 'bundleRelease' 2>&1
        $refusedCode = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevErr }
    Assert-That ($refusedCode -eq 2) "build.ps1 must refuse bundleRelease with exit 2, got $refusedCode ($refused)"

    $portableOut = & (Join-Path $repoRoot 'tools\harness\assert-portable.ps1') -Root $androidRoot
    Assert-That ($LASTEXITCODE -eq 0) "assert-portable.ps1 failed for android/: $portableOut"
}

$clock.Stop()
Write-Host ("pqshell-android-scaffold: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
