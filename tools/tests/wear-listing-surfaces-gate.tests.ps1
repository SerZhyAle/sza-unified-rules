# Tests for CANONR-0382: tools/check-wear-listing-surfaces.ps1 static Wear OS listing-surfaces release gate.
#
# Cases:
#   1. Clean watch app declaring tile + complication mentioned across 6 languages (en/ru/uk/de/zh-Hans/ar) -> exit 0 (PASS).
#   2. Filler ZLFS regression: tile declared, mentioned only in ## What's new and omitted from ## Full description -> exit 1 (missing-surface:tile).
#   3. Quick Settings tile false-positive guard: tile declared, listing mentions only "quick settings tile" outside watch context -> exit 1.
#   4. Dashboard UI tile false-positive guard: tile + complication declared, listing has "compass hero tile" in Dashboard section -> exit 1 (both missing).
#   5. Multilingual partial coverage: play/listing/<locale>/full_description.txt passes en-US/ru-RU/uk-UA and fails de-DE -> exit 1 naming de-DE only.
#   6. Over-claim tile: no tile declared, watch section claims "Wear OS tile" -> exit 1 (over-claim:tile).
#   7. Over-claim complication: no complication declared, watch section claims "complications" -> exit 1 (over-claim:complication).
#   8. Over-claim watchface vs separate-package & complication-modifier exemptions:
#      (a) "separate package" + "усложнения циферблата" + Play URL with ".watchface" -> exit 0;
#      (b) "Includes a built-in watch face" -> exit 1 (over-claim:watchface).
#   9. Standalone Watch Face Format (no LAUNCHER) with PLAY_LISTING_WATCHFACE*.md and <ComplicationSlot> in res/raw -> exit 0 when named, exit 1 when omitted.
#  10. Embedded multi-locale docs/play/PLAY_LISTING.md (## Language (code) + **Full description:**) with no declared surfaces -> exit 0.
#  11. Explicit -ManifestPath (merged store manifest), tools:node="remove", android:enabled="false", and ignored sideload flavor -> exit 0.
#  12. Non-Wear repo -> exit 0 (N/A), malformed XML -> exit 2, -Help -> exit 0, and -Json output shape check.
#  13. CANONR-0385: Play Store app link alone exempts companion watch face (trailing period isolates next sentence; non-Play URL still fails over-claim:watchface).
#  14. CANONR-0385: Arabic definite article and proclitics ("المربعات", "البطاقات", "والمربعات") satisfy TilePatterns.ar while "مربع الحوار" does not.
#  15. CANONR-0443: publishing/play/listing/<locale>/listing.json is found without -ListingPath -> exit 0 with every locale;
#      a tile named only in shortDescription fails that locale alone, discovered or passed with -ListingPath.
#  16. CANONR-0443: listing.json that does not parse or has no fullDescription -> exit 2 naming the file.
#  17. CANONR-0498: -Live auto-resolves channels.json for wear + watchface, runs edits.insert -> edits.listings.list -> edits.delete, frees Play app lock, exits 0.
#  18. CANONR-0498: TOURST-0213 regression - local listing passes while Play live listing omits complication -> -Live exits 1 with missing-surface:complication.
#  19. CANONR-0498: -Live with empty Play listings -> exits 1 (missing-listing), deletes edit and frees lock.
#  20. CANONR-0498: -Live when Play app lock is held with FileShare.None -> exits 2 without calling edits.insert.
#  21. CANONR-0498: -Live when edits.listings.list throws -> exits 2, still calls edits.delete and frees lock.
#  22. CANONR-0498: -Live guards - missing key file, invalid -ApplicationId, -Live + -ListingPath, ambiguous -ApplicationId across app+watchface -> exit 2.
#  23. CANONR-0576: auto-discovery separates PLAY_LISTING_WATCHFACE*.md from PLAY_LISTING{,-*}.md inside publishing/play/listing and play/listing (locales=3 each -> exit 0).
#
# Touches: throwaway repositories under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gateScript = Join-Path $repoRoot 'tools\check-wear-listing-surfaces.ps1'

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

function New-WearManifestXml {
    param(
        [bool]$HasTile = $false,
        [bool]$HasComplication = $false,
        [bool]$HasWatchFaceFormat = $false,
        [bool]$HasLauncher = $true
    )
    $launcherBlock = if ($HasLauncher) {
@"
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
"@
    } else { '' }

    $tileBlock = if ($HasTile) {
@"
        <service android:name=".tile.AppTileService" android:exported="true" android:permission="com.google.android.wearable.permission.BIND_TILE_PROVIDER">
            <intent-filter>
                <action android:name="androidx.wear.tiles.action.BIND_TILE_PROVIDER" />
            </intent-filter>
        </service>
"@
    } else { '' }

    $compBlock = if ($HasComplication) {
@"
        <service android:name=".complication.AppComplicationService" android:exported="true" android:permission="com.google.android.wearable.permission.BIND_COMPLICATION_PROVIDER">
            <intent-filter>
                <action android:name="android.support.wearable.complications.ACTION_COMPLICATION_UPDATE_REQUEST" />
            </intent-filter>
        </service>
"@
    } else { '' }

    $wfProp = if ($HasWatchFaceFormat) {
        '        <property android:name="com.google.wear.watchface.format.version" android:value="4" />'
    } else { '' }

    return @"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-feature android:name="android.hardware.type.watch" />
    <application android:icon="@mipmap/ic_launcher">
$launcherBlock
$tileBlock
$compBlock
$wfProp
    </application>
</manifest>
"@
}

function New-ListingMd {
    param(
        [string]$Title = 'Test App',
        [string]$Short = 'Test short description',
        [Parameter(Mandatory)][string]$Full,
        [string]$WhatsNew = ''
    )
    $wn = if ($WhatsNew) { "`n## What's new`n`n$WhatsNew`n" } else { '' }
    return @"
# Play listing

## Title

$Title

## Short description

$Short

## Full description

$Full
$wn
"@
}

function Invoke-Gate {
    param(
        [string]$Root = '',
        [string[]]$ManifestPath = @(),
        [string[]]$ListingPath = @(),
        [string]$Target = 'auto',
        [switch]$Live,
        [string]$ApplicationId = '',
        [string]$ServiceAccountKey = ''
    )
    $global:LASTEXITCODE = 0
    $params = @{ Target = $Target; Json = $true }
    if ($Root) { $params.RepoRoot = $Root }
    if ($ManifestPath.Count -gt 0) { $params.ManifestPath = $ManifestPath }
    if ($ListingPath.Count -gt 0) { $params.ListingPath = $ListingPath }
    if ($Live) { $params.Live = $true }
    if ($ApplicationId) { $params.ApplicationId = $ApplicationId }
    if ($ServiceAccountKey) { $params.ServiceAccountKey = $ServiceAccountKey }
    $jsonOut = & $gateScript @params 2>$null
    $ec = $LASTEXITCODE
    $parsed = ($jsonOut -join "`n") | ConvertFrom-Json
    return [pscustomobject]@{ ExitCode = $ec; Data = $parsed }
}

$scratchRoot = Join-Path ([IO.Path]::GetTempPath()) ("sza-wear-listing-surfaces-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $scratchRoot -Force)

try {
    # 1. Clean 6-language watch app with tile + complication in Watch sections -> PASS
    $c1 = Join-Path $scratchRoot 'case1'
    Write-RepoFile $c1 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
    Write-RepoFile $c1 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nThe Wear OS app includes a Wear OS tile and complications.")
    Write-RepoFile $c1 'docs/play/PLAY_LISTING-ru.md' (New-ListingMd -Full "На часах`nПриложение Wear OS добавляет плитку и усложнения.")
    Write-RepoFile $c1 'docs/play/PLAY_LISTING-uk.md' (New-ListingMd -Full "На годиннику`nЗастосунок Wear OS має плитку та ускладнення.")
    Write-RepoFile $c1 'docs/play/PLAY_LISTING-de.md' (New-ListingMd -Full "Auf Ihrer Uhr`nDie Wear OS App bietet eine Kachel und Komplikationen.")
    Write-RepoFile $c1 'docs/play/PLAY_LISTING-zh-Hans.md' (New-ListingMd -Full "在手表上`nWear OS 应用提供功能块和复杂功能。")
    Write-RepoFile $c1 'docs/play/PLAY_LISTING-ar.md' (New-ListingMd -Full "على ساعتك`nيوفر تطبيق Wear OS مربعاً ومضاعفات للساعة.")
    $r1 = Invoke-Gate -Root $c1
    Assert-True ($r1.ExitCode -eq 0 -and $r1.Data.status -eq 'PASS') 'Case 1: 6-language watch app with tile + complication passes' "exit=$($r1.ExitCode) status=$($r1.Data.status)"

    # 2. Filler ZLFS regression: tile mentioned only in What's new, omitted from Full description -> FAIL
    $c2 = Join-Path $scratchRoot 'case2'
    Write-RepoFile $c2 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c2 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "Any device, and the watch`nWorks on phones and on Wear OS watches." -WhatsNew "The watch app adds a quick-access tile.")
    $r2 = Invoke-Gate -Root $c2
    Assert-True ($r2.ExitCode -eq 1 -and @($r2.Data.targets[0].Violations | Where-Object { $_.Rule -eq 'missing-surface' -and $_.Surface -eq 'tile' }).Count -eq 1) 'Case 2: tile only in Whats new fails missing-surface:tile' "exit=$($r2.ExitCode)"

    # 3. Quick Settings tile false-positive guard -> FAIL missing tile
    $c3 = Join-Path $scratchRoot 'case3'
    Write-RepoFile $c3 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c3 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "Quick settings`nAdd a quick settings tile on your phone.`n`nOn your watch`nWear OS companion view.")
    $r3 = Invoke-Gate -Root $c3
    Assert-True ($r3.ExitCode -eq 1 -and $r3.Data.targets[0].Violations[0].Rule -eq 'missing-surface') 'Case 3: Quick Settings tile does not satisfy Wear OS tile' "exit=$($r3.ExitCode)"

    # 4. Phone Dashboard tile + Arabic stopwatch false-positive guard -> FAIL missing both tile & complication
    $c4 = Join-Path $scratchRoot 'case4'
    Write-RepoFile $c4 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
    Write-RepoFile $c4 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "Dashboard`nA compass hero tile and magnetic-field tile.`n`nOn your watch`nWear OS app on your wrist.")
    Write-RepoFile $c4 'docs/play/PLAY_LISTING-ar.md' (New-ListingMd -Full "اللوحة`nبطاقة بوصلة رئيسية وساعة الإيقاف.`n`nعلى الساعة`nتطبيق Wear OS على معصمك.")
    $r4 = Invoke-Gate -Root $c4
    $c4Missing = @($r4.Data.targets[0].Violations | Where-Object { $_.Rule -eq 'missing-surface' })
    Assert-True ($r4.ExitCode -eq 1 -and $c4Missing.Count -eq 4) 'Case 4: phone dashboard tiles and Arabic stopwatch do not satisfy Wear surfaces' "exit=$($r4.ExitCode) missing=$($c4Missing.Count)"

    # 5. Multilingual partial coverage in play/listing/<locale>/full_description.txt -> only de-DE fails
    $c5 = Join-Path $scratchRoot 'case5'
    Write-RepoFile $c5 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
    Write-RepoFile $c5 'play/listing/en-US/full_description.txt' "On your watch:`nWear OS tiles and complications."
    Write-RepoFile $c5 'play/listing/ru-RU/full_description.txt' "На часах:`nПлитки Wear OS и усложнения циферблата."
    Write-RepoFile $c5 'play/listing/uk-UA/full_description.txt' "На годиннику:`nПлитки Wear OS та ускладнення циферблата."
    Write-RepoFile $c5 'play/listing/de-DE/full_description.txt' "Auf Ihrer Uhr:`nWear OS Begleit-App ohne weitere Extras."
    $r5 = Invoke-Gate -Root $c5
    $c5FailingLocales = @($r5.Data.targets[0].Violations | Select-Object -ExpandProperty Locale -Unique)
    Assert-True ($r5.ExitCode -eq 1 -and $c5FailingLocales.Count -eq 1 -and $c5FailingLocales[0] -eq 'de-DE') 'Case 5: play/listing passes en/ru/uk and fails only de-DE' "locales=$($c5FailingLocales -join ',')"

    # 6. Over-claim tile -> FAIL over-claim:tile
    $c6 = Join-Path $scratchRoot 'case6'
    Write-RepoFile $c6 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c6 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nIncludes a Wear OS tile for instant start.")
    $r6 = Invoke-Gate -Root $c6
    Assert-True ($r6.ExitCode -eq 1 -and $r6.Data.targets[0].Violations[0].Rule -eq 'over-claim' -and $r6.Data.targets[0].Violations[0].Surface -eq 'tile') 'Case 6: unshipped Wear OS tile claim fails over-claim:tile' "exit=$($r6.ExitCode)"

    # 7. Over-claim complication -> FAIL over-claim:complication
    $c7 = Join-Path $scratchRoot 'case7'
    Write-RepoFile $c7 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c7 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nProvides Wear OS complications for your dial.")
    $r7 = Invoke-Gate -Root $c7
    Assert-True ($r7.ExitCode -eq 1 -and $r7.Data.targets[0].Violations[0].Rule -eq 'over-claim' -and $r7.Data.targets[0].Violations[0].Surface -eq 'complication') 'Case 7: unshipped complication claim fails over-claim:complication' "exit=$($r7.ExitCode)"

    # 8. Watchface over-claim vs separate-package + complication-modifier exemptions
    $c8a = Join-Path $scratchRoot 'case8a'
    Write-RepoFile $c8a 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasComplication $true)
    Write-RepoFile $c8a 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nWatch face complications for your watch. A separate free watch face is on Google Play: https://play.google.com/store/apps/details?id=com.example.watchface")
    Write-RepoFile $c8a 'docs/play/PLAY_LISTING-ru.md' (New-ListingMd -Full "На часах`nУсложнения циферблата. Бесплатный циферблат в Google Play: https://play.google.com/store/apps/details?id=com.example.watchface")
    $r8a = Invoke-Gate -Root $c8a
    $c8b = Join-Path $scratchRoot 'case8b'
    Write-RepoFile $c8b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c8b 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nIncludes a built-in watch face for Wear OS.")
    $r8b = Invoke-Gate -Root $c8b
    Assert-True ($r8a.ExitCode -eq 0 -and $r8b.ExitCode -eq 1 -and $r8b.Data.targets[0].Violations[0].Rule -eq 'over-claim' -and $r8b.Data.targets[0].Violations[0].Surface -eq 'watchface') 'Case 8: separate watch-face reference passes while built-in claim fails over-claim:watchface' "a=$($r8a.ExitCode) b=$($r8b.ExitCode)"

    # 9. Standalone Watch Face Format with PLAY_LISTING_WATCHFACE*.md and <ComplicationSlot>
    $c9a = Join-Path $scratchRoot 'case9a'
    Write-RepoFile $c9a 'watchface/src/main/AndroidManifest.xml' (New-WearManifestXml -HasWatchFaceFormat $true -HasLauncher $false)
    Write-RepoFile $c9a 'watchface/src/main/res/raw/watchface.xml' '<WatchFace><Scene><ComplicationSlot slotId="0" /></Scene></WatchFace>'
    Write-RepoFile $c9a 'docs/play/PLAY_LISTING_WATCHFACE.md' (New-ListingMd -Full "A digital watch face for Wear OS 6 with six complication slots.")
    $r9a = Invoke-Gate -Root $c9a -Target watchface
    $c9b = Join-Path $scratchRoot 'case9b'
    Write-RepoFile $c9b 'watchface/src/main/AndroidManifest.xml' (New-WearManifestXml -HasWatchFaceFormat $true -HasLauncher $false)
    Write-RepoFile $c9b 'docs/play/PLAY_LISTING_WATCHFACE.md' (New-ListingMd -Full "Shows large digits and moving waves on Wear OS.")
    $r9b = Invoke-Gate -Root $c9b -Target watchface
    Assert-True ($r9a.ExitCode -eq 0 -and $r9b.ExitCode -eq 1 -and $r9b.Data.targets[0].Violations[0].Surface -eq 'watchface') 'Case 9: standalone Watch Face Format passes with mention+ComplicationSlot and fails when omitted' "a=$($r9a.ExitCode) b=$($r9b.ExitCode)"

    # 10. Embedded multi-locale PLAY_LISTING.md (## Language (code) + **Full description:**)
    $c10 = Join-Path $scratchRoot 'case10'
    Write-RepoFile $c10 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    $embedded = @"
# Play listing

## English (en-US)

**Title:** Demo
**Short description:** Short
**Full description:**

Plain Wear OS companion app on your wrist.

## Russian (ru-RU)

**Название:** Demo
**Краткое описание:** Кратко
**Полное описание:**

Простое приложение на часах Wear OS.

## Ukrainian (uk)

**Назва:** Demo
**Короткий опис:** Коротко
**Повний опис:**

Простий застосунок на годиннику Wear OS.
"@
    Write-RepoFile $c10 'docs/play/PLAY_LISTING.md' $embedded
    $r10 = Invoke-Gate -Root $c10
    Assert-True ($r10.ExitCode -eq 0 -and $r10.Data.targets[0].LocaleCount -eq 3) 'Case 10: embedded multi-locale PLAY_LISTING.md parses all 3 locales' "exit=$($r10.ExitCode) locales=$($r10.Data.targets[0].LocaleCount)"

    # 11. Explicit -ManifestPath, tools:node="remove", android:enabled="false", and ignored sideload flavor
    $c11 = Join-Path $scratchRoot 'case11'
    Write-RepoFile $c11 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
    $storeRemove = @"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <application>
        <service android:name=".tile.AppTileService" tools:node="remove" />
        <service android:name=".complication.AppComplicationService" android:enabled="false" />
    </application>
</manifest>
"@
    Write-RepoFile $c11 'wear/src/store/AndroidManifest.xml' $storeRemove
    Write-RepoFile $c11 'wear/src/noLegal/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c11 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nWear OS companion view.")
    $r11a = Invoke-Gate -Root $c11
    $mergedPath = Join-Path $c11 'merged-store.xml'
    [IO.File]::WriteAllText($mergedPath, (New-WearManifestXml -HasTile $false -HasComplication $false), [Text.UTF8Encoding]::new($false))
    $r11b = Invoke-Gate -Root $c11 -ManifestPath @($mergedPath)
    Assert-True ($r11a.ExitCode -eq 0 -and $r11b.ExitCode -eq 0) 'Case 11: tools:node=remove, enabled=false, noLegal skip, and explicit -ManifestPath pass' "a=$($r11a.ExitCode) b=$($r11b.ExitCode)"

    # 12. Non-Wear repo -> N/A (exit 0); malformed XML -> exit 2; -Help -> exit 0
    $c12a = Join-Path $scratchRoot 'case12a'
    Write-RepoFile $c12a 'phone/src/main/AndroidManifest.xml' '<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application /></manifest>'
    $r12a = Invoke-Gate -Root $c12a
    $c12b = Join-Path $scratchRoot 'case12b'
    Write-RepoFile $c12b 'wear/src/main/AndroidManifest.xml' '<manifest><broken'
    $r12b = Invoke-Gate -Root $c12b
    $global:LASTEXITCODE = 0
    $null = & $gateScript -Help
    $helpEc = $LASTEXITCODE
    Assert-True ($r12a.ExitCode -eq 0 -and $r12a.Data.status -eq 'N/A' -and $r12b.ExitCode -eq 2 -and $r12b.Data.status -eq 'COULD_NOT_VERIFY' -and $helpEc -eq 0) 'Case 12: N/A (exit 0), malformed XML (exit 2), and -Help (exit 0)' "na=$($r12a.ExitCode)/$($r12a.Data.status) bad=$($r12b.ExitCode)/$($r12b.Data.status) help=$helpEc"

    # 13. CANONR-0385: Play Store link alone exempts watch-face mention; trailing period does not swallow next sentence; non-Play URL still fails
    $c13a = Join-Path $scratchRoot 'case13a'
    Write-RepoFile $c13a 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c13a 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nFree watch face for Wear OS 6 and newer: https://play.google.com/store/apps/details?id=com.sza.fastmediasorter.watchface")
    $r13a = Invoke-Gate -Root $c13a
    $c13b = Join-Path $scratchRoot 'case13b'
    Write-RepoFile $c13b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c13b 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nFree watch face: https://play.google.com/store/apps/details?id=com.sza.fastmediasorter.watchface. Includes a built-in watch face.")
    $r13b = Invoke-Gate -Root $c13b
    $c13c = Join-Path $scratchRoot 'case13c'
    Write-RepoFile $c13c 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml)
    Write-RepoFile $c13c 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nFree watch face: https://example.com/watchface")
    $r13c = Invoke-Gate -Root $c13c
    Assert-True ($r13a.ExitCode -eq 0 -and $r13b.ExitCode -eq 1 -and $r13b.Data.targets[0].Violations[0].Rule -eq 'over-claim' -and $r13c.ExitCode -eq 1 -and $r13c.Data.targets[0].Violations[0].Rule -eq 'over-claim') 'Case 13: Play Store link alone exempts companion watch face while trailing claim and non-Play URL fail' "a=$($r13a.ExitCode) b=$($r13b.ExitCode) c=$($r13c.ExitCode)"

    # 14. CANONR-0385: Arabic definite article and proclitics satisfy TilePatterns.ar while dialog phrase does not
    $c14a = Join-Path $scratchRoot 'case14a'
    Write-RepoFile $c14a 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c14a 'docs/play/PLAY_LISTING-ar.md' (New-ListingMd -Full "على ساعتك`nيدعم تطبيق Wear OS المربعات للوصول السريع.")
    $r14a = Invoke-Gate -Root $c14a
    $c14b = Join-Path $scratchRoot 'case14b'
    Write-RepoFile $c14b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c14b 'docs/play/PLAY_LISTING-ar.md' (New-ListingMd -Full "على ساعتك`nيوفر تطبيق Wear OS البطاقات والمربعات.")
    $r14b = Invoke-Gate -Root $c14b
    $c14c = Join-Path $scratchRoot 'case14c'
    Write-RepoFile $c14c 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c14c 'docs/play/PLAY_LISTING-ar.md' (New-ListingMd -Full "على ساعتك`nيعرض تطبيق Wear OS مربع الحوار فقط.")
    $r14c = Invoke-Gate -Root $c14c
    Assert-True ($r14a.ExitCode -eq 0 -and $r14b.ExitCode -eq 0 -and $r14c.ExitCode -eq 1 -and $r14c.Data.targets[0].Violations[0].Rule -eq 'missing-surface') 'Case 14: Arabic definite article and proclitics match tile while dialog phrase does not' "a=$($r14a.ExitCode) b=$($r14b.ExitCode) c=$($r14c.ExitCode)"

    # 15. CANONR-0443: publishing/play/listing/<locale>/listing.json is discovered, and only fullDescription is judged
    $newListingJson = {
        param([string]$Short, [string]$Full)
        [ordered]@{ title = 'Demo'; shortDescription = $Short; fullDescription = $Full } | ConvertTo-Json
    }
    $c15a = Join-Path $scratchRoot 'case15a'
    Write-RepoFile $c15a 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c15a 'publishing/play/listing/en-US/listing.json' (& $newListingJson 'A game.' "A puzzle game.`n`nFeatures:`n- Optional Wear OS tile.")
    Write-RepoFile $c15a 'publishing/play/listing/ru-RU/listing.json' (& $newListingJson 'Игра.' "Логическая игра.`n`nВозможности:`n- Плитка для Wear OS.")
    Write-RepoFile $c15a 'publishing/play/listing/uk/listing.json' (& $newListingJson 'Гра.' "Логічна гра.`n`nМожливості:`n- Плитка для Wear OS.")
    $r15a = Invoke-Gate -Root $c15a
    $c15b = Join-Path $scratchRoot 'case15b'
    Write-RepoFile $c15b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c15b 'publishing/play/listing/en-US/listing.json' (& $newListingJson 'A game.' 'A puzzle game with a Wear OS tile.')
    Write-RepoFile $c15b 'publishing/play/listing/de-DE/listing.json' (& $newListingJson 'Spiel mit Wear OS Kachel.' 'Ein Denkspiel.')
    $r15b = Invoke-Gate -Root $c15b
    $r15c = Invoke-Gate -Root $c15b -ListingPath @((Join-Path $c15b 'publishing/play/listing/de-DE/listing.json'))
    $c15bLocales = @($r15b.Data.targets[0].Violations | Select-Object -ExpandProperty Locale -Unique)
    Assert-True ($r15a.ExitCode -eq 0 -and $r15a.Data.targets[0].LocaleCount -eq 3 -and $r15b.ExitCode -eq 1 -and ($c15bLocales -join ',') -eq 'de-DE' -and $r15c.ExitCode -eq 1 -and $r15c.Data.targets[0].Violations[0].Rule -eq 'missing-surface') 'Case 15: publishing/play/listing listing.json is discovered and judged by fullDescription only' "a=$($r15a.ExitCode)/$($r15a.Data.targets[0].LocaleCount) b=$($r15b.ExitCode)/$($c15bLocales -join ',') c=$($r15c.ExitCode)"

    # 16. CANONR-0443: an unreadable listing.json is COULD NOT VERIFY, never a skipped language
    $c16a = Join-Path $scratchRoot 'case16a'
    Write-RepoFile $c16a 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c16a 'publishing/play/listing/en-US/listing.json' (& $newListingJson 'A game.' 'A puzzle game with a Wear OS tile.')
    Write-RepoFile $c16a 'publishing/play/listing/uk/listing.json' '{ "fullDescription": '
    $r16a = Invoke-Gate -Root $c16a
    $c16b = Join-Path $scratchRoot 'case16b'
    Write-RepoFile $c16b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
    Write-RepoFile $c16b 'publishing/play/listing/uk/listing.json' '{ "title": "Demo" }'
    $r16b = Invoke-Gate -Root $c16b
    Assert-True ($r16a.ExitCode -eq 2 -and $r16a.Data.error -match 'Malformed JSON.*listing\.json' -and $r16b.ExitCode -eq 2 -and $r16b.Data.error -match 'listing\.json.*fullDescription') 'Case 16: malformed or incomplete listing.json gives exit 2 naming the file' "a=$($r16a.ExitCode) b=$($r16b.ExitCode)"

    # --- Live Play API read-back tests (CANONR-0498, stubbed HTTP + ephemeral RSA key) ---
    $savedPlayKey = $env:SZA_PLAY_SERVICE_ACCOUNT_JSON
    $savedPlayLockDir = $env:SZA_PLAY_LOCK_DIR
    $liveLockDir = Join-Path $scratchRoot 'play-locks'
    [void](New-Item -ItemType Directory -Path $liveLockDir -Force)
    $saKeyPath = Join-Path $scratchRoot 'sa-key.json'
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    try {
        $pem = $rsa.ExportRSAPrivateKeyPem()
    }
    finally {
        $rsa.Dispose()
    }
    $saJson = [ordered]@{
        client_email = 'play-check@example.iam.gserviceaccount.com'
        private_key  = $pem
    } | ConvertTo-Json
    [IO.File]::WriteAllText($saKeyPath, $saJson, [Text.UTF8Encoding]::new($false))

    $global:__WearListingLiveMock = [pscustomobject]@{
        Calls            = [System.Collections.Generic.List[string]]::new()
        ListingsByApp    = @{}
        FailListingsGet  = $false
        EditCounter      = 0
    }

    function Invoke-RestMethod {
        param([string]$Method, [string]$Uri, $Headers, $ContentType, $Body, [int]$TimeoutSec)
        $m = $global:__WearListingLiveMock
        if ($Uri -eq 'https://oauth2.googleapis.com/token') {
            $m.Calls.Add("POST token")
            return [pscustomobject]@{ access_token = 'mock-access-token' }
        }
        if ($Uri -match '^https://androidpublisher\.googleapis\.com/androidpublisher/v3/applications/([^/]+)/edits$') {
            $appId = $Matches[1]
            $m.Calls.Add("$Method $appId/edits")
            $m.EditCounter++
            return [pscustomobject]@{ id = "edit-$($m.EditCounter)" }
        }
        if ($Uri -match '^https://androidpublisher\.googleapis\.com/androidpublisher/v3/applications/([^/]+)/edits/([^/]+)/listings$') {
            $appId = $Matches[1]
            $editId = $Matches[2]
            $m.Calls.Add("$Method $appId/edits/$editId/listings")
            if ($m.FailListingsGet) {
                throw 'simulated Play listings GET failure'
            }
            $rows = if ($m.ListingsByApp.ContainsKey($appId)) { @($m.ListingsByApp[$appId]) } else { @() }
            return [pscustomobject]@{ listings = $rows }
        }
        if ($Uri -match '^https://androidpublisher\.googleapis\.com/androidpublisher/v3/applications/([^/]+)/edits/([^/]+)$' -and $Method -eq 'Delete') {
            $appId = $Matches[1]
            $editId = $Matches[2]
            $m.Calls.Add("DELETE $appId/edits/$editId")
            return $null
        }
        throw "Unexpected HTTP call in mock: $Method $Uri"
    }

    try {
        $env:SZA_PLAY_SERVICE_ACCOUNT_JSON = $saKeyPath
        $env:SZA_PLAY_LOCK_DIR = $liveLockDir
        $mock = $global:__WearListingLiveMock

        # 17. -Live auto-resolves channels.json for wear + watchface -> PASS, transient edit deleted, lock freed
        $c17 = Join-Path $scratchRoot 'case17'
        Write-RepoFile $c17 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
        Write-RepoFile $c17 'watchface/src/main/AndroidManifest.xml' (New-WearManifestXml -HasLauncher $false -HasWatchFaceFormat $true)
        Write-RepoFile $c17 'dev/releases/channels.json' (@{
            channels = @(
                @{ key = 'play-wear'; channel = 'play'; package = 'wear'; id = 'com.example.wearapp'; track = 'wear:production' }
                @{ key = 'play-face'; channel = 'play'; package = 'watchface'; id = 'com.example.wearapp.watchface'; track = 'wear:production' }
            )
        } | ConvertTo-Json -Depth 4)
        $mock.Calls.Clear()
        $mock.FailListingsGet = $false
        $mock.EditCounter = 0
        $mock.ListingsByApp = @{
            'com.example.wearapp' = @(
                [pscustomobject]@{ language = 'en-US'; fullDescription = 'App with Wear OS tile and complication data.' }
                [pscustomobject]@{ language = 'ru-RU'; fullDescription = 'Приложение для Wear OS: плитка и усложнения.' }
            )
            'com.example.wearapp.watchface' = @(
                [pscustomobject]@{ language = 'en-US'; fullDescription = 'Standalone Wear OS watch face.' }
            )
        }
        $r17 = Invoke-Gate -Root $c17 -Live
        $lockFile17 = Join-Path $liveLockDir 'com.example.wearapp.lock'
        $lockFree17 = $true
        try {
            $fs17 = [IO.File]::Open($lockFile17, 'OpenOrCreate', 'ReadWrite', 'None')
            $fs17.Dispose()
        }
        catch { $lockFree17 = $false }
        $calls17 = $mock.Calls -join '|'
        $expected17 = 'POST token|Post com.example.wearapp.watchface/edits|Get com.example.wearapp.watchface/edits/edit-1/listings|DELETE com.example.wearapp.watchface/edits/edit-1|Post com.example.wearapp/edits|Get com.example.wearapp/edits/edit-2/listings|DELETE com.example.wearapp/edits/edit-2'
        Assert-True ($r17.ExitCode -eq 0 -and $r17.Data.targets.Count -eq 2 -and $r17.Data.targets[0].Source -eq 'play-live' -and $lockFree17 -and $calls17 -eq $expected17) 'Case 17: -Live resolves channels.json for wear + watchface, deletes edits, frees lock' "ec=$($r17.ExitCode) lock=$lockFree17 calls=$calls17"

        # 18. TOURST-0213 regression: local listing passes while live Play listing lacks complication -> -Live exits 1
        $c18 = Join-Path $scratchRoot 'case18'
        Write-RepoFile $c18 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
        Write-RepoFile $c18 'docs/play/PLAY_LISTING.md' (New-ListingMd -Full 'Wear OS companion app with tile and watch face complications.')
        Write-RepoFile $c18 'dev/releases/channels.json' (@{
            channels = @(
                @{ key = 'play-wear'; channel = 'play'; package = 'wear'; id = 'com.example.stale'; track = 'wear:production' }
            )
        } | ConvertTo-Json -Depth 4)
        $r18Local = Invoke-Gate -Root $c18
        $mock.Calls.Clear()
        $mock.ListingsByApp = @{
            'com.example.stale' = @(
                [pscustomobject]@{ language = 'en-US'; fullDescription = 'Wear OS companion app with tile support.' }
                [pscustomobject]@{ language = 'uk'; fullDescription = 'Додаток Wear OS з плиткою.' }
            )
        }
        $r18Live = Invoke-Gate -Root $c18 -Live
        $v18 = if ($r18Live.Data.PSObject.Properties['targets']) { @($r18Live.Data.targets[0].Violations) } else { @() }
        Assert-True ($r18Local.ExitCode -eq 0 -and $r18Live.ExitCode -eq 1 -and $v18.Count -eq 2 -and $v18[0].Rule -eq 'missing-surface' -and $v18[0].Surface -eq 'complication' -and $v18[1].Surface -eq 'complication') 'Case 18: local passes while -Live catches stale Play listing omitting complications' "local=$($r18Local.ExitCode) live=$($r18Live.ExitCode) v=$($v18.Count)"

        # 19. -Live with empty Play listings -> exit 1 (missing-listing), edit deleted
        $mock.Calls.Clear()
        $mock.ListingsByApp = @{ 'com.example.stale' = @() }
        $r19 = Invoke-Gate -Root $c18 -Live
        Assert-True ($r19.ExitCode -eq 1 -and $r19.Data.targets[0].Violations[0].Rule -eq 'missing-listing' -and ($mock.Calls -join '|') -match 'DELETE com\.example\.stale/edits/') 'Case 19: -Live with empty Play listings returns exit 1 missing-listing and cleans up edit' "ec=$($r19.ExitCode)"

        # 20. -Live when Play app lock is held with FileShare.None -> exit 2 without opening edit
        $mock.Calls.Clear()
        $lockPath20 = Join-Path $liveLockDir 'com.example.stale.lock'
        $heldLock = [IO.File]::Open($lockPath20, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $r20 = Invoke-Gate -Root $c18 -Live
        }
        finally {
            $heldLock.Dispose()
        }
        $noEditsOpened = (@($mock.Calls | Where-Object { $_ -like '*edits*' }).Count -eq 0)
        Assert-True ($r20.ExitCode -eq 2 -and $r20.Data.error -match 'Play app lock.*held' -and $noEditsOpened) 'Case 20: -Live refuses to open edit when Play app lock is held' "ec=$($r20.ExitCode) calls=$($mock.Calls -join '|')"

        # 21. -Live when GET listings throws -> exit 2, DELETE edit still runs and lock is freed
        $mock.Calls.Clear()
        $mock.FailListingsGet = $true
        $r21 = Invoke-Gate -Root $c18 -Live
        $mock.FailListingsGet = $false
        $lockFree21 = $true
        try {
            $fs21 = [IO.File]::Open($lockPath20, 'OpenOrCreate', 'ReadWrite', 'None')
            $fs21.Dispose()
        }
        catch { $lockFree21 = $false }
        $deleted21 = (@($mock.Calls | Where-Object { $_ -like 'DELETE com.example.stale/edits/*' }).Count -eq 1)
        Assert-True ($r21.ExitCode -eq 2 -and $deleted21 -and $lockFree21) 'Case 21: -Live deletes edit and releases lock even when listings GET throws' "ec=$($r21.ExitCode) del=$deleted21 lock=$lockFree21"

        # 22. -Live error guards
        $env:SZA_PLAY_SERVICE_ACCOUNT_JSON = Join-Path $scratchRoot 'missing-sa.json'
        $r22a = Invoke-Gate -Root $c18 -Live
        $env:SZA_PLAY_SERVICE_ACCOUNT_JSON = $saKeyPath
        $r22b = Invoke-Gate -Root $c18 -Live -ApplicationId '..\bad'
        $r22c = Invoke-Gate -Root $c18 -Live -ListingPath @((Join-Path $c18 'docs/play/PLAY_LISTING.md'))
        $r22d = Invoke-Gate -Root $c17 -Live -ApplicationId 'com.example.onlyone'
        Assert-True ($r22a.ExitCode -eq 2 -and $r22b.ExitCode -eq 2 -and $r22c.ExitCode -eq 2 -and $r22d.ExitCode -eq 2) 'Case 22: -Live rejects missing key, invalid ApplicationId, -ListingPath conflict, and ambiguous multi-target ApplicationId' "a=$($r22a.ExitCode) b=$($r22b.ExitCode) c=$($r22c.ExitCode) d=$($r22d.ExitCode)"

        # 23. CANONR-0576: publishing/play/listing and play/listing separate PLAY_LISTING_WATCHFACE*.md from PLAY_LISTING{,-*}.md
        $c23 = Join-Path $scratchRoot 'case23'
        Write-RepoFile $c23 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true -HasComplication $true)
        Write-RepoFile $c23 'watchface/src/main/AndroidManifest.xml' (New-WearManifestXml -HasWatchFaceFormat $true -HasLauncher $false)
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nWear OS tile and complications.")
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING-ru.md' (New-ListingMd -Full "На часах`nПлитка и усложнения Wear OS.")
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING-uk.md' (New-ListingMd -Full "На годиннику`nПлитка та ускладнення Wear OS.")
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING_WATCHFACE.md' (New-ListingMd -Full "Standalone digital watch face for Wear OS.")
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING_WATCHFACE-ru.md' (New-ListingMd -Full "Отдельный цифровой циферблат для Wear OS.")
        Write-RepoFile $c23 'publishing/play/listing/PLAY_LISTING_WATCHFACE-uk.md' (New-ListingMd -Full "Окремий цифровий циферблат для Wear OS.")
        $r23 = Invoke-Gate -Root $c23
        $t23App = @($r23.Data.targets | Where-Object { $_.TargetKind -eq 'app' })
        $t23Wf = @($r23.Data.targets | Where-Object { $_.TargetKind -eq 'watchface' })
        $c23b = Join-Path $scratchRoot 'case23b'
        Write-RepoFile $c23b 'wear/src/main/AndroidManifest.xml' (New-WearManifestXml -HasTile $true)
        Write-RepoFile $c23b 'watchface/src/main/AndroidManifest.xml' (New-WearManifestXml -HasWatchFaceFormat $true -HasLauncher $false)
        Write-RepoFile $c23b 'play/listing/PLAY_LISTING.md' (New-ListingMd -Full "On your watch`nWear OS tile.")
        Write-RepoFile $c23b 'play/listing/PLAY_LISTING_WATCHFACE.md' (New-ListingMd -Full "Standalone digital watch face for Wear OS.")
        $r23b = Invoke-Gate -Root $c23b
        $t23bApp = @($r23b.Data.targets | Where-Object { $_.TargetKind -eq 'app' })
        $t23bWf = @($r23b.Data.targets | Where-Object { $_.TargetKind -eq 'watchface' })
        Assert-True ($r23.ExitCode -eq 0 -and $t23App.Count -eq 1 -and $t23App[0].LocaleCount -eq 3 -and $t23Wf.Count -eq 1 -and $t23Wf[0].LocaleCount -eq 3 -and $r23b.ExitCode -eq 0 -and $t23bApp[0].LocaleCount -eq 1 -and $t23bWf[0].LocaleCount -eq 1) 'Case 23: auto-discovery separates PLAY_LISTING_WATCHFACE*.md in publishing/play/listing and play/listing' "a=$($r23.ExitCode)/app=$($t23App[0].LocaleCount)/wf=$($t23Wf[0].LocaleCount) b=$($r23b.ExitCode)"
    }
    finally {
        $env:SZA_PLAY_SERVICE_ACCOUNT_JSON = $savedPlayKey
        $env:SZA_PLAY_LOCK_DIR = $savedPlayLockDir
        Remove-Variable -Name __WearListingLiveMock -Scope Global -ErrorAction SilentlyContinue
        Remove-Item Function:\Invoke-RestMethod -ErrorAction SilentlyContinue
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratchRoot)) {
        Remove-Item -LiteralPath $scratchRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ("wear-listing-surfaces-gate: run={0} passed={1} failed={2}" -f ($script:Passed + $script:Failed), $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0
