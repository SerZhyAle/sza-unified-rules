# Tests for CANONR-0324: tools/check-wear-splash.ps1 static Wear OS splash screen release gate (WO-V15).
#
# Cases:
#   1. Direct theme with inherited values-v31 parent, 48dp layer-list, setTheme before super.onCreate -> exit 0 (PASS).
#   2. Direct theme self-redefined in values-v31, convention-plugin minSdk in gradle/libs.versions.toml -> exit 0 (PASS).
#   3. core-splashscreen (Theme.SplashScreen, postSplashScreenTheme, installSplashScreen before super.onCreate) -> exit 0 (PASS).
#   4. minSdk >= 31 skips pre-31 windowBackground requirement -> exit 0 (PASS).
#   5. Watchface module without LAUNCHER activity and non-Wear repo -> exit 0 (N/A, watchface skipped).
#   6. Missing windowBackground, unset windowSplashScreenAnimatedIcon, missing setTheme -> exit 1 with all 3 violations.
#   7. System theme only (@android:style/Theme.DeviceDefault) -> exit 1.
#   8. windowSplashScreenAnimatedIcon pointing to a vector brand glyph instead of launcher icon -> exit 1.
#   9. Pre-31 windowBackground failing variants: solid black (no icon) and 60dp instead of 48dp -> exit 1 for both.
#  10. Activity onCreate failing variants: setTheme after super.onCreate, commented-out setTheme, self-reapplying launch theme -> exit 1 for all three.
#  11. Later qualifier values-v33 redefining theme without windowSplashScreenAnimatedIcon (drops v31 attribute) -> exit 1.
#  12. -Json output structure, -Help (exit 0), and missing -RepoRoot via child pwsh process (exit 2).
#
# Touches: throwaway repositories under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gateScript = Join-Path $repoRoot 'tools\check-wear-splash.ps1'

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Name,
        [string]$Detail = ''
    )
    if ($Condition) {
        $script:Passed++
        Write-Output "PASS: $Name"
    }
    else {
        $script:Failed++
        Write-Output "FAIL: $Name$(if ($Detail) { " - $Detail" })"
    }
}

function Write-RepoFile {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RelPath,
        [Parameter(Mandatory)][string]$Content
    )
    $full = Join-Path $Root $RelPath
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $dir -Force)
    }
    [IO.File]::WriteAllText($full, $Content, [Text.UTF8Encoding]::new($false))
}

function New-WearRepo {
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Namespace = 'com.example.watchapp.wear',
        [string]$AppTheme = '@android:style/Theme.DeviceDefault',
        [string]$ActivityTheme = '@style/Theme.AppWear.Launch',
        [string]$GradleContent = "android { namespace = `"$Namespace`"; defaultConfig { minSdk = 28 } }",
        [string]$TomlContent = '',
        [string]$ValuesThemes = '',
        [string]$ValuesV31Themes = '',
        [string]$SplashIconXml = '',
        [string]$SplashWindowXml = '',
        [string]$ActivityCode = ''
    )
    if (Test-Path -LiteralPath $Root) { Remove-Item -LiteralPath $Root -Recurse -Force }
    [void](New-Item -ItemType Directory -Path $Root -Force)

    Write-RepoFile -Root $Root -RelPath 'wear/build.gradle.kts' -Content $GradleContent
    if ($TomlContent) {
        Write-RepoFile -Root $Root -RelPath 'gradle/libs.versions.toml' -Content $TomlContent
    }
    $manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-feature android:name="android.hardware.type.watch" />
    <application
        android:icon="@mipmap/ic_launcher"
        android:roundIcon="@mipmap/ic_launcher_round"
        android:theme="$AppTheme">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:theme="$ActivityTheme">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
"@
    Write-RepoFile -Root $Root -RelPath 'wear/src/main/AndroidManifest.xml' -Content $manifest

    if ($ValuesThemes) {
        Write-RepoFile -Root $Root -RelPath 'wear/src/main/res/values/themes.xml' -Content $ValuesThemes
    }
    if ($ValuesV31Themes) {
        Write-RepoFile -Root $Root -RelPath 'wear/src/main/res/values-v31/themes.xml' -Content $ValuesV31Themes
    }
    if ($SplashIconXml) {
        Write-RepoFile -Root $Root -RelPath 'wear/src/main/res/drawable/wear_splash_icon.xml' -Content $SplashIconXml
    }
    if ($SplashWindowXml) {
        Write-RepoFile -Root $Root -RelPath 'wear/src/main/res/drawable/wear_splash_window.xml' -Content $SplashWindowXml
    }
    if ($ActivityCode) {
        Write-RepoFile -Root $Root -RelPath 'wear/src/main/java/com/example/watchapp/wear/MainActivity.kt' -Content $ActivityCode
    }
}

function Invoke-Gate {
    param([Parameter(Mandatory)][string]$Root)
    $global:LASTEXITCODE = 0
    $jsonOut = & $gateScript -RepoRoot $Root -Json 2>$null
    $ec = $LASTEXITCODE
    $parsed = ($jsonOut -join "`n") | ConvertFrom-Json
    return [pscustomobject]@{ ExitCode = $ec; Data = $parsed }
}

$goodSplashIcon = @'
<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:width="48dp" android:height="48dp" android:drawable="@mipmap/ic_launcher" android:gravity="center" />
</layer-list>
'@

$goodSplashWindow = @'
<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@android:color/black" />
    <item android:drawable="@drawable/wear_splash_icon" />
</layer-list>
'@

$goodValuesThemes = @'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar" />
    <style name="Theme.AppWear.Launch" parent="Theme.AppWear">
        <item name="android:windowBackground">@drawable/wear_splash_window</item>
    </style>
</resources>
'@

$goodValuesV31Themes = @'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar">
        <item name="android:windowSplashScreenBackground">@android:color/black</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/wear_splash_icon</item>
    </style>
</resources>
'@

$goodActivity = @'
package com.example.watchapp.wear
import android.app.Activity
import android.os.Bundle
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        setTheme(R.style.Theme_AppWear)
        super.onCreate(savedInstanceState)
    }
}
'@

$scratch = Join-Path $env:TEMP ("wear-splash-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $scratch -Force)

try {
    # Case 1: Direct theme with inherited values-v31 parent -> PASS
    $r1 = Join-Path $scratch 'c1'
    New-WearRepo -Root $r1 -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes `
        -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $goodActivity
    $res1 = Invoke-Gate $r1
    Assert-True ($res1.ExitCode -eq 0 -and $res1.Data.verdict -eq 'PASS' -and $res1.Data.violationCount -eq 0) `
        'Case 1: Direct theme with inherited values-v31 parent passes' "ec=$($res1.ExitCode) v=$($res1.Data.verdict)"

    # Case 2: Self-redefined values-v31 + libs.versions.toml convention-plugin min-sdk-wear -> PASS
    $r2 = Join-Path $scratch 'c2'
    $vThemes2 = @'
<resources>
    <style name="Theme.AppWear.Launch" parent="@android:style/Theme.DeviceDefault">
        <item name="android:windowBackground">@drawable/wear_splash_window</item>
    </style>
</resources>
'@
    $v31Themes2 = @'
<resources>
    <style name="Theme.AppWear.Launch" parent="@android:style/Theme.DeviceDefault">
        <item name="android:windowSplashScreenBackground">#FF000000</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/wear_splash_icon</item>
    </style>
</resources>
'@
    $toml2 = "[versions]`nmin-sdk-wear = `"28`"`n"
    New-WearRepo -Root $r2 -GradleContent 'android { namespace = "com.example.watchapp.wear" }' -TomlContent $toml2 `
        -ValuesThemes $vThemes2 -ValuesV31Themes $v31Themes2 -SplashIconXml $goodSplashIcon `
        -SplashWindowXml $goodSplashWindow -ActivityCode $goodActivity
    $res2 = Invoke-Gate $r2
    Assert-True ($res2.ExitCode -eq 0 -and $res2.Data.modules[0].MinSdk -eq 28) `
        'Case 2: Convention-plugin min-sdk-wear and self-redefined values-v31 pass' "ec=$($res2.ExitCode) minSdk=$($res2.Data.modules[0].MinSdk)"

    # Case 3: core-splashscreen Theme.SplashScreen + installSplashScreen() -> PASS
    $r3 = Join-Path $scratch 'c3'
    $vThemes3 = @'
<resources>
    <style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault" />
    <style name="Theme.AppWear.Launch" parent="Theme.SplashScreen">
        <item name="windowSplashScreenBackground">@android:color/black</item>
        <item name="windowSplashScreenAnimatedIcon">@drawable/wear_splash_icon</item>
        <item name="postSplashScreenTheme">@style/Theme.AppWear</item>
    </style>
</resources>
'@
    $act3 = @'
package com.example.watchapp.wear
import android.app.Activity
import android.os.Bundle
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
    }
}
'@
    New-WearRepo -Root $r3 -ValuesThemes $vThemes3 -SplashIconXml $goodSplashIcon -ActivityCode $act3
    $res3 = Invoke-Gate $r3
    Assert-True ($res3.ExitCode -eq 0 -and $res3.Data.modules[0].Launchers[0].Mechanism -eq 'core-splashscreen') `
        'Case 3: core-splashscreen Theme.SplashScreen + installSplashScreen passes' "ec=$($res3.ExitCode)"

    # Case 4: minSdk = 31 skips pre-31 windowBackground requirement -> PASS
    $r4 = Join-Path $scratch 'c4'
    $vThemes4 = '<resources><style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault" /><style name="Theme.AppWear.Launch" parent="Theme.AppWear" /></resources>'
    New-WearRepo -Root $r4 -GradleContent 'android { namespace = "com.example.watchapp.wear"; defaultConfig { minSdk = 31 } }' `
        -ValuesThemes $vThemes4 -ValuesV31Themes $goodValuesV31Themes -SplashIconXml $goodSplashIcon -ActivityCode $goodActivity
    $res4 = Invoke-Gate $r4
    Assert-True ($res4.ExitCode -eq 0 -and $res4.Data.verdict -eq 'PASS') `
        'Case 4: minSdk 31 skips pre-31 windowBackground check and passes' "ec=$($res4.ExitCode)"

    # Case 5: Watchface module without LAUNCHER activity and non-Wear repo -> PASS (N/A)
    $r5 = Join-Path $scratch 'c5'
    [void](New-Item -ItemType Directory -Path (Join-Path $r5 'watchface/src/main') -Force)
    Write-RepoFile -Root $r5 -RelPath 'watchface/src/main/AndroidManifest.xml' -Content @'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-feature android:name="android.hardware.type.watch" />
    <application android:hasCode="false" />
</manifest>
'@
    Write-RepoFile -Root $r5 -RelPath 'phone/src/main/AndroidManifest.xml' -Content @'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application><activity android:name=".PhoneActivity"><intent-filter><action android:name="android.intent.action.MAIN" /><category android:name="android.intent.category.LAUNCHER" /></intent-filter></activity></application>
</manifest>
'@
    $res5 = Invoke-Gate $r5
    Assert-True ($res5.ExitCode -eq 0 -and $res5.Data.verdict -eq 'N/A' -and $res5.Data.modules[0].Status -eq 'skipped') `
        'Case 5: Watchface module without LAUNCHER and phone module return N/A (exit 0)' "ec=$($res5.ExitCode) v=$($res5.Data.verdict)"

    # Case 6: Pre-fix missing windowBackground, unset windowSplashScreenAnimatedIcon, missing setTheme -> FAIL (3 violations)
    $r6 = Join-Path $scratch 'c6'
    $vThemes6 = '<resources><style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar" /></resources>'
    $v31Themes6 = '<resources><style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar"><item name="android:windowSplashScreenBackground">@android:color/black</item></style></resources>'
    $act6 = 'package com.example.watchapp.wear; class MainActivity : Activity() { override fun onCreate(savedInstanceState: Bundle?) { super.onCreate(savedInstanceState) } }'
    New-WearRepo -Root $r6 -ActivityTheme '@style/Theme.AppWear' -ValuesThemes $vThemes6 -ValuesV31Themes $v31Themes6 -ActivityCode $act6
    $res6 = Invoke-Gate $r6
    $checks6 = @($res6.Data.violations | ForEach-Object { $_.Check })
    Assert-True ($res6.ExitCode -eq 1 -and ($checks6 -contains 'pre31-windowBackground') -and ($checks6 -contains 'v31-splash-icon') -and ($checks6 -contains 'activity-theme-switch')) `
        'Case 6: Missing windowBackground + unset v31 icon + missing setTheme fails with all 3 violations' "checks=$($checks6 -join ',')"

    # Case 7: System theme only -> FAIL
    $r7 = Join-Path $scratch 'c7'
    New-WearRepo -Root $r7 -ActivityTheme '' -ActivityCode $act6
    $res7 = Invoke-Gate $r7
    Assert-True ($res7.ExitCode -eq 1 -and $res7.Data.violationCount -ge 3) `
        'Case 7: System theme only fails WO-V15 gate' "ec=$($res7.ExitCode) count=$($res7.Data.violationCount)"

    # Case 8: windowSplashScreenAnimatedIcon pointing to brand vector mark instead of launcher icon -> FAIL
    $r8 = Join-Path $scratch 'c8'
    $v31Themes8 = @'
<resources>
    <style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar">
        <item name="android:windowSplashScreenBackground">@android:color/black</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/ic_brand_mark</item>
    </style>
</resources>
'@
    New-WearRepo -Root $r8 -ValuesThemes $goodValuesThemes -ValuesV31Themes $v31Themes8 `
        -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $goodActivity
    Write-RepoFile -Root $r8 -RelPath 'wear/src/main/res/drawable/ic_brand_mark.xml' -Content '<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="48dp" android:height="48dp" android:viewportWidth="48" android:viewportHeight="48" />'
    $res8 = Invoke-Gate $r8
    $checks8 = @($res8.Data.violations | ForEach-Object { $_.Check })
    Assert-True ($res8.ExitCode -eq 1 -and ($checks8 -contains 'v31-splash-icon')) `
        'Case 8: Brand vector mark as windowSplashScreenAnimatedIcon fails v31-splash-icon' "checks=$($checks8 -join ',')"

    # Case 9: Pre-31 windowBackground failing variants (solid black no icon; 60dp instead of 48dp) -> FAIL
    $r9a = Join-Path $scratch 'c9a'
    $solidBlackWin = '<layer-list xmlns:android="http://schemas.android.com/apk/res/android"><item android:drawable="@android:color/black" /></layer-list>'
    New-WearRepo -Root $r9a -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes `
        -SplashIconXml $goodSplashIcon -SplashWindowXml $solidBlackWin -ActivityCode $goodActivity
    $res9a = Invoke-Gate $r9a

    $r9b = Join-Path $scratch 'c9b'
    $icon60dp = '<layer-list xmlns:android="http://schemas.android.com/apk/res/android"><item android:width="60dp" android:height="60dp" android:drawable="@mipmap/ic_launcher" android:gravity="center" /></layer-list>'
    New-WearRepo -Root $r9b -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes `
        -SplashIconXml $icon60dp -SplashWindowXml $goodSplashWindow -ActivityCode $goodActivity
    $res9b = Invoke-Gate $r9b
    Assert-True ($res9a.ExitCode -eq 1 -and $res9b.ExitCode -eq 1) `
        'Case 9: Solid black windowBackground and 60dp launcher icon both fail pre31-windowBackground' "ecA=$($res9a.ExitCode) ecB=$($res9b.ExitCode)"

    # Case 10: Activity onCreate failing variants (after super, commented out, self-reapplying launch theme) -> FAIL
    $r10a = Join-Path $scratch 'c10a'
    $actAfter = 'package com.example.watchapp.wear; class MainActivity : Activity() { override fun onCreate(savedInstanceState: Bundle?) { super.onCreate(savedInstanceState); setTheme(R.style.Theme_AppWear) } }'
    New-WearRepo -Root $r10a -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $actAfter
    $res10a = Invoke-Gate $r10a

    $r10b = Join-Path $scratch 'c10b'
    $actComment = "package com.example.watchapp.wear`nclass MainActivity : Activity() { override fun onCreate(savedInstanceState: Bundle?) {`n// setTheme(R.style.Theme_AppWear)`nsuper.onCreate(savedInstanceState) } }"
    New-WearRepo -Root $r10b -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $actComment
    $res10b = Invoke-Gate $r10b

    $r10c = Join-Path $scratch 'c10c'
    $actSelf = 'package com.example.watchapp.wear; class MainActivity : Activity() { override fun onCreate(savedInstanceState: Bundle?) { setTheme(R.style.Theme_AppWear_Launch); super.onCreate(savedInstanceState) } }'
    New-WearRepo -Root $r10c -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $actSelf
    $res10c = Invoke-Gate $r10c
    Assert-True ($res10a.ExitCode -eq 1 -and $res10b.ExitCode -eq 1 -and $res10c.ExitCode -eq 1) `
        'Case 10: Post-super setTheme, commented-out setTheme, and self-launch setTheme all fail' "ec=$($res10a.ExitCode),$($res10b.ExitCode),$($res10c.ExitCode)"

    # Case 11: Later qualifier values-v33 redefines Theme.AppWear without windowSplashScreenAnimatedIcon -> FAIL
    $r11 = Join-Path $scratch 'c11'
    New-WearRepo -Root $r11 -ValuesThemes $goodValuesThemes -ValuesV31Themes $goodValuesV31Themes `
        -SplashIconXml $goodSplashIcon -SplashWindowXml $goodSplashWindow -ActivityCode $goodActivity
    Write-RepoFile -Root $r11 -RelPath 'wear/src/main/res/values-v33/themes.xml' -Content '<resources><style name="Theme.AppWear" parent="@android:style/Theme.DeviceDefault.NoActionBar"><item name="android:windowSplashScreenBackground">@android:color/black</item></style></resources>'
    $res11 = Invoke-Gate $r11
    $checks11 = @($res11.Data.violations | ForEach-Object { $_.Check })
    Assert-True ($res11.ExitCode -eq 1 -and ($checks11 -contains 'v33-splash-icon')) `
        'Case 11: values-v33 redefinition dropping windowSplashScreenAnimatedIcon fails v33-splash-icon' "checks=$($checks11 -join ',')"

    # Case 12: -Json shape, -Help exit 0, and missing -RepoRoot exit 2 via child pwsh
    $missingPath = Join-Path $scratch 'does-not-exist'
    $null = & pwsh -NoProfile -File $gateScript -RepoRoot $missingPath 2>&1
    $missingEc = $LASTEXITCODE
    $null = & pwsh -NoProfile -File $gateScript -Help 2>&1
    $helpEc = $LASTEXITCODE
    $hasJsonFields = ($null -ne $res1.Data.repo) -and ($null -ne $res1.Data.verdict) -and ($null -ne $res1.Data.modules) -and ($null -ne $res1.Data.violations)
    Assert-True ($hasJsonFields -and $helpEc -eq 0 -and $missingEc -eq 2) `
        'Case 12: -Json fields, -Help exit 0, and missing RepoRoot exit 2' "json=$hasJsonFields help=$helpEc missing=$missingEc"
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output "Total: $($script:Passed) passed, $($script:Failed) failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
