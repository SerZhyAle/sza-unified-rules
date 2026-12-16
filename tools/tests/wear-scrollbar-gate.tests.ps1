# Tests for CANONR-0498: tools/check-wear-scrollbar.ps1 static Wear OS scrollbar release gate.
#
# Cases:
#   1. Direct verticalScroll(scrollState) + PositionIndicator(scrollState) -> exit 0 (PASS).
#   2. TOURST-0213 regression: verticalScroll(scrollState) with no PositionIndicator -> exit 1 (missing-scrollbar).
#   3. Inline .verticalScroll(rememberScrollState()) alongside an existing PositionIndicator -> exit 1 (unreferenced-scroll-state).
#   4. ScalingLazyColumn with PositionIndicator passes; without PositionIndicator fails.
#   5. Multi-hop state-hoisting wrappers (WearActionCloud -> WearActionSquare -> verticalScroll; WearDialogListColumn -> WearListColumn -> ScalingLazyColumn) pass when called with PositionIndicator and fail without.
#   6. Non-@Composable indicator factory helper (private fun playerPositionIndicator(...): (@Composable () -> Unit)?) satisfies caller.
#   7. Material 3 ScreenScaffold(scrollState = ...) passes; scrollIndicator = null fails; custom WearScreenScaffold without M3 import does not satisfy indicator.
#   8. Custom data-class scroll-state holder (WearScreenScrolls) hoisting passes in wrapper and fails in unindicated caller.
#   9. Visibility isolation (private helpers across files do not collide) and @Preview/@WearPreview* composables skipped.
#  10. XML layouts: WearableRecyclerView with android:scrollbars="vertical" passes; missing -> missing-xml-scrollbar; NestedScrollView with android:scrollbars="none" -> disabled-xml-scrollbar.
#  11. Non-Wear repo -> N/A (exit 0), missing RepoRoot / malformed XML -> exit 2, -Help -> exit 0, -Json shape.
#
# Touches: throwaway repositories under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gateScript = Join-Path $repoRoot 'tools\check-wear-scrollbar.ps1'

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

function New-WearManifest {
    return @'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-feature android:name="android.hardware.type.watch" />
    <application android:icon="@mipmap/ic_launcher">
        <activity android:name=".MainActivity" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
'@
}

function Invoke-Gate {
    param([string]$Root)
    $global:LASTEXITCODE = 0
    $jsonOut = & $gateScript -RepoRoot $Root -Json 2>$null
    $ec = $LASTEXITCODE
    $parsed = ($jsonOut -join "`n") | ConvertFrom-Json
    return [pscustomobject]@{ ExitCode = $ec; Data = $parsed }
}

$scratchRoot = Join-Path ([IO.Path]::GetTempPath()) ("sza-wear-scrollbar-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $scratchRoot -Force)

try {
    # 1. Direct verticalScroll + PositionIndicator -> PASS
    $c1 = Join-Path $scratchRoot 'case1'
    Write-RepoFile $c1 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c1 'wear/src/main/java/com/example/Screen1.kt' @'
package com.example

@Composable
fun GoodScreen() {
    val scrollState = rememberScrollState()
    Box {
        Column(modifier = Modifier.verticalScroll(scrollState)) {
            Text("Hello")
        }
        PositionIndicator(scrollState = scrollState)
    }
}
'@
    $r1 = Invoke-Gate $c1
    Assert-True ($r1.ExitCode -eq 0 -and $r1.Data.status -eq 'PASS') 'Case 1: direct verticalScroll with PositionIndicator passes' "ec=$($r1.ExitCode)"

    # 2. TOURST-0213 regression: verticalScroll without PositionIndicator -> FAIL
    $c2 = Join-Path $scratchRoot 'case2'
    Write-RepoFile $c2 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c2 'wear/src/main/java/com/example/SosScreen.kt' @'
package com.example

@Composable
private fun SosArmingContent() {
    val scrollState = rememberScrollState()
    Box {
        Column(modifier = Modifier.verticalScroll(scrollState)) {
            Text("SOS")
        }
    }
}
'@
    $r2 = Invoke-Gate $c2
    $v2 = if ($r2.Data.PSObject.Properties['modules'] -and $r2.Data.modules[0].Violations.Count -gt 0) { $r2.Data.modules[0].Violations[0] } else { $null }
    Assert-True ($r2.ExitCode -eq 1 -and $null -ne $v2 -and $v2.Rule -eq 'missing-scrollbar' -and $v2.Composable -eq 'SosArmingContent') 'Case 2: verticalScroll without PositionIndicator fails missing-scrollbar' "ec=$($r2.ExitCode)"

    # 3. Inline rememberScrollState() alongside an unrelated PositionIndicator -> FAIL (unreferenced-scroll-state)
    $c3 = Join-Path $scratchRoot 'case3'
    Write-RepoFile $c3 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c3 'wear/src/main/java/com/example/MixedScreen.kt' @'
package com.example

@Composable
fun MixedScreen() {
    val listState = rememberScalingLazyListState()
    WearScreenScaffold(positionIndicator = { PositionIndicator(scalingLazyListState = listState) }) {
        Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
            Text("Unindicated")
        }
    }
}
'@
    $r3 = Invoke-Gate $c3
    $v3 = if ($r3.Data.PSObject.Properties['modules'] -and $r3.Data.modules[0].Violations.Count -gt 0) { $r3.Data.modules[0].Violations[0] } else { $null }
    Assert-True ($r3.ExitCode -eq 1 -and $null -ne $v3 -and $v3.Rule -eq 'unreferenced-scroll-state') 'Case 3: inline rememberScrollState() fails unreferenced-scroll-state even with another PositionIndicator' "ec=$($r3.ExitCode)"

    # 4. ScalingLazyColumn with vs without PositionIndicator
    $c4a = Join-Path $scratchRoot 'case4a'
    Write-RepoFile $c4a 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c4a 'wear/src/main/java/com/example/ListOk.kt' @'
package com.example

@Composable
fun ListOk() {
    val listState = rememberScalingLazyListState()
    WearScreenScaffold(positionIndicator = { PositionIndicator(scalingLazyListState = listState) }) {
        ScalingLazyColumn(state = listState) { item { Text("Row") } }
    }
}
'@
    $r4a = Invoke-Gate $c4a
    $c4b = Join-Path $scratchRoot 'case4b'
    Write-RepoFile $c4b 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c4b 'wear/src/main/java/com/example/ListBad.kt' @'
package com.example

@Composable
fun ListBad() {
    val listState = rememberScalingLazyListState()
    WearScreenScaffold {
        ScalingLazyColumn(state = listState) { item { Text("Row") } }
    }
}
'@
    $r4b = Invoke-Gate $c4b
    Assert-True ($r4a.ExitCode -eq 0 -and $r4b.ExitCode -eq 1 -and $r4b.Data.modules[0].Violations[0].Rule -eq 'missing-scrollbar') 'Case 4: ScalingLazyColumn passes with PositionIndicator and fails without' "a=$($r4a.ExitCode) b=$($r4b.ExitCode)"

    # 5. Multi-hop wrappers
    $c5a = Join-Path $scratchRoot 'case5a'
    Write-RepoFile $c5a 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    $wrappersKt = @'
package com.example

@Composable
fun WearActionSquare(scrollState: ScrollState = rememberScrollState(), content: @Composable () -> Unit) {
    Box(modifier = Modifier.verticalScroll(scrollState)) { content() }
}

@Composable
fun WearActionCloud(scrollState: ScrollState = rememberScrollState()) {
    WearActionSquare(scrollState = scrollState) { Text("Action") }
}

@Composable
fun WearListColumn(state: ScalingLazyListState) {
    ScalingLazyColumn(state = state) { item { Text("Item") } }
}

@Composable
fun WearDialogListColumn(state: ScalingLazyListState) {
    WearListColumn(state = state)
}
'@
    Write-RepoFile $c5a 'wear/src/main/java/com/example/Wrappers.kt' $wrappersKt
    Write-RepoFile $c5a 'wear/src/main/java/com/example/HostOk.kt' @'
package com.example

@Composable
fun HostOk() {
    val scroll = rememberScrollState()
    val list = rememberScalingLazyListState()
    Box {
        WearActionCloud(scrollState = scroll)
        PositionIndicator(scrollState = scroll)
    }
    Box {
        WearDialogListColumn(state = list)
        PositionIndicator(scalingLazyListState = list)
    }
}
'@
    $r5a = Invoke-Gate $c5a
    $c5b = Join-Path $scratchRoot 'case5b'
    Write-RepoFile $c5b 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c5b 'wear/src/main/java/com/example/Wrappers.kt' $wrappersKt
    Write-RepoFile $c5b 'wear/src/main/java/com/example/HostBad.kt' @'
package com.example

@Composable
fun HostBad() {
    val list = rememberScalingLazyListState()
    WearDialogListColumn(state = list)
}
'@
    $r5b = Invoke-Gate $c5b
    Assert-True ($r5a.ExitCode -eq 0 -and $r5b.ExitCode -eq 1 -and $r5b.Data.modules[0].Violations[0].Composable -eq 'HostBad') 'Case 5: multi-hop wrappers pass with caller indicator and fail without' "a=$($r5a.ExitCode) b=$($r5b.ExitCode)"

    # 6. Non-@Composable indicator factory helper
    $c6 = Join-Path $scratchRoot 'case6'
    Write-RepoFile $c6 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c6 'wear/src/main/java/com/example/AudioScreen.kt' @'
package com.example

@Composable
fun AudioScreen() {
    val listState = rememberScalingLazyListState()
    WearScreenScaffold(positionIndicator = playerPositionIndicator(listState)) {
        ScalingLazyColumn(state = listState) { item { Text("Track") } }
    }
}

private fun playerPositionIndicator(listState: ScalingLazyListState): (@Composable () -> Unit)? = {
    PositionIndicator(scalingLazyListState = listState)
}
'@
    $r6 = Invoke-Gate $c6
    Assert-True ($r6.ExitCode -eq 0) 'Case 6: non-@Composable PositionIndicator factory satisfies caller' "ec=$($r6.ExitCode)"

    # 7. Material 3 ScreenScaffold vs custom WearScreenScaffold
    $c7a = Join-Path $scratchRoot 'case7a'
    Write-RepoFile $c7a 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c7a 'wear/src/main/java/com/example/M3Ok.kt' @'
package com.example
import androidx.wear.compose.material3.ScreenScaffold

@Composable
fun M3Ok() {
    val state = rememberTransformingLazyColumnState()
    ScreenScaffold(scrollState = state) {
        TransformingLazyColumn(state = state) { item { Text("M3") } }
    }
}
'@
    $r7a = Invoke-Gate $c7a
    $c7b = Join-Path $scratchRoot 'case7b'
    Write-RepoFile $c7b 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c7b 'wear/src/main/java/com/example/M3Suppressed.kt' @'
package com.example
import androidx.wear.compose.material3.ScreenScaffold

@Composable
fun M3Suppressed() {
    val state = rememberTransformingLazyColumnState()
    ScreenScaffold(scrollState = state, scrollIndicator = null) {
        TransformingLazyColumn(state = state) { item { Text("M3") } }
    }
}
'@
    $r7b = Invoke-Gate $c7b
    $c7c = Join-Path $scratchRoot 'case7c'
    Write-RepoFile $c7c 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c7c 'wear/src/main/java/com/example/CustomScaffoldNoM3.kt' @'
package com.example

@Composable
fun CustomScaffoldNoM3() {
    val state = rememberScalingLazyListState()
    ScreenScaffold(scrollState = state) {
        ScalingLazyColumn(state = state) { item { Text("Custom") } }
    }
}
'@
    $r7c = Invoke-Gate $c7c
    Assert-True ($r7a.ExitCode -eq 0 -and $r7b.ExitCode -eq 1 -and $r7c.ExitCode -eq 1) 'Case 7: M3 ScreenScaffold(scrollState=...) passes unless scrollIndicator=null; non-M3 ScreenScaffold fails' "a=$($r7a.ExitCode) b=$($r7b.ExitCode) c=$($r7c.ExitCode)"

    # 8. Custom data-class scroll-state holder
    $c8a = Join-Path $scratchRoot 'case8a'
    Write-RepoFile $c8a 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    $holderKt = @'
package com.example

data class WearScreenScrolls(val list: ScalingLazyListState, val stateBlock: ScrollState)

@Composable
fun BrowseBranch(scrolls: WearScreenScrolls) {
    ScalingLazyColumn(state = scrolls.list) { item { Text("Row") } }
}
'@
    Write-RepoFile $c8a 'wear/src/main/java/com/example/Holder.kt' $holderKt
    Write-RepoFile $c8a 'wear/src/main/java/com/example/HolderCallerOk.kt' @'
package com.example

@Composable
fun HolderCallerOk() {
    val scrolls = WearScreenScrolls(rememberScalingLazyListState(), rememberScrollState())
    WearScreenScaffold(positionIndicator = { PositionIndicator(scrolls.list) }) {
        BrowseBranch(scrolls = scrolls)
    }
}
'@
    $r8a = Invoke-Gate $c8a
    $c8b = Join-Path $scratchRoot 'case8b'
    Write-RepoFile $c8b 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c8b 'wear/src/main/java/com/example/Holder.kt' $holderKt
    Write-RepoFile $c8b 'wear/src/main/java/com/example/HolderCallerBad.kt' @'
package com.example

@Composable
fun HolderCallerBad() {
    val scrolls = WearScreenScrolls(rememberScalingLazyListState(), rememberScrollState())
    BrowseBranch(scrolls = scrolls)
}
'@
    $r8b = Invoke-Gate $c8b
    Assert-True ($r8a.ExitCode -eq 0 -and $r8b.ExitCode -eq 1 -and $r8b.Data.modules[0].Violations[0].Composable -eq 'HolderCallerBad') 'Case 8: custom scroll-state holder class propagates through wrappers' "a=$($r8a.ExitCode) b=$($r8b.ExitCode)"

    # 9. Private visibility isolation + @Preview/@WearPreview skip
    $c9 = Join-Path $scratchRoot 'case9'
    Write-RepoFile $c9 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c9 'wear/src/main/java/com/example/FileA.kt' @'
package com.example

@Composable
private fun Content(scrollState: ScrollState) {
    Box(modifier = Modifier.verticalScroll(scrollState)) { Text("A") }
}

@Composable
fun ScreenA() {
    val s = rememberScrollState()
    Box { Content(s); PositionIndicator(s) }
}
'@
    Write-RepoFile $c9 'wear/src/main/java/com/example/FileB.kt' @'
package com.example

@Composable
private fun Content() {
    Text("Non-scrolling private Content in another file")
}

@Preview
@Composable
private fun PreviewScrolling() {
    val s = rememberScrollState()
    Column(modifier = Modifier.verticalScroll(s)) { Text("Preview") }
}

@WearPreviewSmallRound
@Composable
fun WearPreviewScrolling() {
    val s = rememberScrollState()
    Column(modifier = Modifier.verticalScroll(s)) { Text("WearPreview") }
}
'@
    $r9 = Invoke-Gate $c9
    Assert-True ($r9.ExitCode -eq 0) 'Case 9: private wrappers stay file-scoped and @Preview/@WearPreview* are skipped' "ec=$($r9.ExitCode)"

    # 10. XML layouts
    $c10a = Join-Path $scratchRoot 'case10a'
    Write-RepoFile $c10a 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c10a 'wear/src/main/res/layout/list_ok.xml' @'
<?xml version="1.0" encoding="utf-8"?>
<androidx.wear.widget.WearableRecyclerView xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:scrollbars="vertical" />
'@
    $r10a = Invoke-Gate $c10a
    $c10b = Join-Path $scratchRoot 'case10b'
    Write-RepoFile $c10b 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c10b 'wear/src/main/res/layout/list_bad.xml' @'
<?xml version="1.0" encoding="utf-8"?>
<androidx.wear.widget.WearableRecyclerView xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent" />
'@
    Write-RepoFile $c10b 'wear/src/main/res/layout/scroll_bad.xml' @'
<?xml version="1.0" encoding="utf-8"?>
<androidx.core.widget.NestedScrollView xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:scrollbars="none" />
'@
    $r10b = Invoke-Gate $c10b
    $rules10b = @($r10b.Data.modules[0].Violations | ForEach-Object { $_.Rule })
    Assert-True ($r10a.ExitCode -eq 0 -and $r10b.ExitCode -eq 1 -and ($rules10b -contains 'missing-xml-scrollbar') -and ($rules10b -contains 'disabled-xml-scrollbar')) 'Case 10: XML WearableRecyclerView vertical scrollbars pass; missing or scrollbars=none fail' "a=$($r10a.ExitCode) b=$($r10b.ExitCode) rules=$($rules10b -join ',')"

    # 11. Non-Wear repo, missing RepoRoot, malformed XML, -Help, and -Json shape
    $c11a = Join-Path $scratchRoot 'case11a'
    Write-RepoFile $c11a 'app/src/main/AndroidManifest.xml' '<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application /></manifest>'
    $r11a = Invoke-Gate $c11a
    $r11b = Invoke-Gate (Join-Path $scratchRoot 'does-not-exist')
    $c11c = Join-Path $scratchRoot 'case11c'
    Write-RepoFile $c11c 'wear/src/main/AndroidManifest.xml' (New-WearManifest)
    Write-RepoFile $c11c 'wear/src/main/res/layout/broken.xml' '<ScrollView'
    $r11c = Invoke-Gate $c11c
    $global:LASTEXITCODE = 0
    $helpOut = & $gateScript -Help 6>&1 | Out-String
    $helpEc = $LASTEXITCODE
    Assert-True ($r11a.ExitCode -eq 0 -and $r11a.Data.status -eq 'N/A' -and $r11b.ExitCode -eq 2 -and $r11c.ExitCode -eq 2 -and $helpEc -eq 0 -and $helpOut -match 'check-wear-scrollbar') 'Case 11: N/A (exit 0), bad RepoRoot / malformed XML (exit 2), -Help (exit 0), and -Json shape' "a=$($r11a.ExitCode)/$($r11a.Data.status) b=$($r11b.ExitCode) c=$($r11c.ExitCode) h=$helpEc"
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratchRoot)) {
        Remove-Item -LiteralPath $scratchRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ("wear-scrollbar-gate: run={0} passed={1} failed={2}" -f ($script:Passed + $script:Failed), $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0
