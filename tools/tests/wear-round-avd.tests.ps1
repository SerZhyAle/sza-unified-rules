# Tests for CANONR-0395: tools/check-wear-round-avd.ps1 Wear OS round-shape target gate.
#
# Cases:
#   1. Static config.ini hw.lcd.circular=true, 384x384 @ 320 dpi, -ExpectedDp 192 -> exit 0 (PASS).
#   2. Static config.ini hw.lcd.circular=true, 454x454 @ 320 dpi, -ExpectedDp 227 -> exit 0 (PASS).
#   3. Static config.ini hw.lcd.circular=false (even with wearos_large_round) -> exit 1 (FAIL).
#   4. Static config.ini missing hw.lcd.circular -> exit 1 (FAIL).
#   5. Static config.ini 454x454 @ 320 dpi with -ExpectedDp 192 -> exit 1 (FAIL, dp mismatch).
#   6. Live dumpsys configuration with round + sw192dp + CircularProp '1' + -ExpectedDp 192 -> exit 0 (PASS).
#   7. Live dumpsys configuration with notround + CircularProp '0' -> exit 1 (FAIL).
#   8. Live dumpsys configuration with round + CircularProp '0' mismatch -> exit 1 (FAIL).
#   9. Physical watch (round + empty CircularProp) -> exit 0 (PASS); with -RequireEmulatorCircular -> exit 1 (FAIL).
#  10. Unparseable dumpsys / missing config.ini / no target args -> exit 2 (COULD NOT VERIFY); -Json shape, -Help, and subprocess CLI check.
#
# CANONR-0537: Wear OS 7 (API 37) has no `dumpsys activity configuration`; the live path falls back to `am get-config`.
#  11. Wear 7 dumpsys text (Unknown command) + am get-config round sw192dp -> exit 0, source am-get-config, 192dp.
#  12. -GetConfigOutput alone (large round sw227dp, -ExpectedDp 227) -> exit 0.
#  13. am get-config notround (phone string) with unusable dumpsys -> exit 1 (FAIL), shape notround.
#  14. dumpsys that names round wins over a conflicting am get-config -> source dumpsys.
#  15. Both outputs without a qualifier -> exit 2, detail names am get-config.
#  16. am get-config round 227dp against -ExpectedDp 192 -> exit 1 (FAIL).
#  17. Fake adb, Wear 7 (dumpsys verb unknown) -> exit 0 via am get-config; the call log holds dumpsys, am get-config, getprop.
#  18. Fake adb, working dumpsys -> exit 0, source dumpsys, no am get-config call at all.
#  19. Fake adb, dumpsys exits non-zero, am get-config answers -> exit 0; both fail -> exit 2, detail names both queries.
#
# Touches: throwaway AVD config directories and a fake adb script under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gateScript = Join-Path $repoRoot 'tools\check-wear-round-avd.ps1'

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

function New-FakeAvd {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Body
    )
    $dir = Join-Path $Root "$Name.avd"
    $null = New-Item -ItemType Directory -Path $dir -Force
    [IO.File]::WriteAllText((Join-Path $dir 'config.ini'), $Body, [Text.UTF8Encoding]::new($false))
}

function Invoke-Gate {
    param([hashtable]$Params)
    $global:LASTEXITCODE = 0
    $out = & $gateScript @Params 2>$null
    $ec = $LASTEXITCODE
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    $parsed = $null
    if ($Params.ContainsKey('Json') -and $Params['Json']) {
        $parsed = $text | ConvertFrom-Json
    }
    return [pscustomobject]@{ ExitCode = $ec; Text = $text; Data = $parsed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('wear-round-avd-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force

try {
    New-FakeAvd -Root $scratch -Name 'Small_Round' -Body @"
hw.device.name=wearos_small_round
hw.lcd.circular=true
hw.lcd.width=384
hw.lcd.height=384
hw.lcd.density=320
"@
    New-FakeAvd -Root $scratch -Name 'Large_Round' -Body @"
hw.device.name=wearos_large_round
hw.lcd.circular=true
hw.lcd.width=454
hw.lcd.height=454
hw.lcd.density=320
"@
    New-FakeAvd -Root $scratch -Name 'Broken_NotRound' -Body @"
hw.device.name=wearos_large_round
hw.lcd.circular=false
hw.lcd.width=454
hw.lcd.height=454
hw.lcd.density=320
"@
    New-FakeAvd -Root $scratch -Name 'Missing_Circular' -Body @"
hw.device.name=wearos_small_round
hw.lcd.width=384
hw.lcd.height=384
hw.lcd.density=320
"@

    $r1 = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Small_Round'; ExpectedDp = 192; Json = $true }
    Assert-True ($r1.ExitCode -eq 0 -and $r1.Data.verdict -eq 'PASS' -and $r1.Data.dpWidth -eq 192) 'Case 1: Small_Round 192dp passes' "ec=$($r1.ExitCode)"

    $r2 = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Large_Round'; ExpectedDp = 227; Json = $true }
    Assert-True ($r2.ExitCode -eq 0 -and $r2.Data.verdict -eq 'PASS' -and $r2.Data.dpWidth -eq 227) 'Case 2: Large_Round 227dp passes' "ec=$($r2.ExitCode)"

    $r3 = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Broken_NotRound'; Json = $true }
    Assert-True ($r3.ExitCode -eq 1 -and $r3.Data.verdict -eq 'FAIL' -and $r3.Data.detail -match 'notround') 'Case 3: hw.lcd.circular=false fails even on wearos_large_round' "ec=$($r3.ExitCode)"

    $r4 = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Missing_Circular'; Json = $true }
    Assert-True ($r4.ExitCode -eq 1 -and $r4.Data.verdict -eq 'FAIL') 'Case 4: missing hw.lcd.circular fails' "ec=$($r4.ExitCode)"

    $r5 = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Large_Round'; ExpectedDp = 192; Json = $true }
    Assert-True ($r5.ExitCode -eq 1 -and $r5.Data.verdict -eq 'FAIL' -and $r5.Data.detail -match '227dp') 'Case 5: 227dp vs ExpectedDp 192 fails' "ec=$($r5.ExitCode)"

    $dumpsysRound = "Global Configuration:`n  mGlobalConfiguration {1.0 ?mcc?mnc [en_US] ldltr sw192dp w192dp h192dp 320dpi smll shrt round watch finger -keyb/v/h -nav/h}"
    $r6 = Invoke-Gate @{ ConfigOutput = $dumpsysRound; CircularProp = '1'; ExpectedDp = 192; Json = $true }
    Assert-True ($r6.ExitCode -eq 0 -and $r6.Data.verdict -eq 'PASS' -and $r6.Data.shape -eq 'round' -and $r6.Data.actualDp -eq 192) 'Case 6: live dumpsys round + prop=1 + 192dp passes' "ec=$($r6.ExitCode)"

    $dumpsysNotRound = "Global Configuration:`n  mGlobalConfiguration {1.0 ?mcc?mnc [en_US] ldltr sw227dp w227dp h227dp 320dpi smll shrt notround watch finger -keyb/v/h -nav/h}"
    $r7 = Invoke-Gate @{ ConfigOutput = $dumpsysNotRound; CircularProp = '0'; Json = $true }
    Assert-True ($r7.ExitCode -eq 1 -and $r7.Data.verdict -eq 'FAIL' -and $r7.Data.shape -eq 'notround') 'Case 7: live dumpsys notround fails' "ec=$($r7.ExitCode)"

    $r8 = Invoke-Gate @{ ConfigOutput = $dumpsysRound; CircularProp = '0'; Json = $true }
    Assert-True ($r8.ExitCode -eq 1 -and $r8.Data.verdict -eq 'FAIL' -and $r8.Data.detail -match 'ro\.boot\.emulator\.circular') 'Case 8: round config with circular prop=0 fails' "ec=$($r8.ExitCode)"

    $r9a = Invoke-Gate @{ ConfigOutput = $dumpsysRound; ExpectedDp = 192; Json = $true }
    $r9b = Invoke-Gate @{ ConfigOutput = $dumpsysRound; RequireEmulatorCircular = $true; Json = $true }
    Assert-True ($r9a.ExitCode -eq 0 -and $r9b.ExitCode -eq 1) 'Case 9: empty CircularProp passes physical watch, fails with -RequireEmulatorCircular' "a=$($r9a.ExitCode) b=$($r9b.ExitCode)"

    $r10a = Invoke-Gate @{ ConfigOutput = 'garbage output with no qualifiers'; Json = $true }
    $r10b = Invoke-Gate @{ AvdRoot = $scratch; AvdName = 'Does_Not_Exist'; Json = $true }
    $r10c = Invoke-Gate @{ Json = $true }
    Assert-True ($r10a.ExitCode -eq 2 -and $r10b.ExitCode -eq 2 -and $r10c.ExitCode -eq 2) 'Case 10a: unparseable/missing/empty args exit 2' "a=$($r10a.ExitCode) b=$($r10b.ExitCode) c=$($r10c.ExitCode)"

    $subOut = & pwsh -NoProfile -File $gateScript -Help 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0 -and $subOut -match 'Syntax:') 'Case 10b: subprocess -Help exits 0' "ec=$LASTEXITCODE"

    # CANONR-0537: am get-config fallback (strings captured from running Wear OS 7 / API 37 emulators and a phone, 2026-12-17).
    $wear7Dumpsys = "Unknown command: configuration`nBad activity command, or no activities match: configuration`nUse -h for help."
    $amWearSmall = 'config: mcc310-mnc260-en-rUS-ldltr-sw192dp-w192dp-h192dp-small-notlong-round-nowidecg-lowdr-port-watch-notnight-xhdpi-finger-keysexposed-qwerty-navhidden-nonav-384x384-v37 abi: x86_64,arm64-v8a'
    $amWearLarge = 'config: mcc310-mnc260-en-rUS-ldltr-sw227dp-w227dp-h227dp-small-notlong-round-nowidecg-lowdr-port-watch-night-xhdpi-finger-keysexposed-qwerty-navhidden-nonav-454x454-v37 abi: x86_64,arm64-v8a'
    $amPhone = 'config: mcc310-mnc260-en-rUS-ldltr-sw411dp-w411dp-h923dp-normal-long-notround-nowidecg-lowdr-port-notnight-420dpi-finger-keysexposed-qwerty-navexposed-dpad-2424x1080-v35 abi: x86_64,arm64-v8a'

    $r11 = Invoke-Gate @{ ConfigOutput = $wear7Dumpsys; GetConfigOutput = $amWearSmall; CircularProp = '1'; ExpectedDp = 192; Json = $true }
    Assert-True ($r11.ExitCode -eq 0 -and $r11.Data.verdict -eq 'PASS' -and $r11.Data.source -eq 'am-get-config' -and $r11.Data.shape -eq 'round' -and $r11.Data.actualDp -eq 192) 'Case 11: Wear 7 dumpsys unusable, am get-config round sw192dp passes' "ec=$($r11.ExitCode) $($r11.Text)"

    $r12 = Invoke-Gate @{ GetConfigOutput = $amWearLarge; CircularProp = '1'; ExpectedDp = 227; Json = $true }
    Assert-True ($r12.ExitCode -eq 0 -and $r12.Data.source -eq 'am-get-config' -and $r12.Data.actualDp -eq 227) 'Case 12: -GetConfigOutput alone (227dp) passes' "ec=$($r12.ExitCode) $($r12.Text)"

    $r13 = Invoke-Gate @{ ConfigOutput = $wear7Dumpsys; GetConfigOutput = $amPhone; Json = $true }
    Assert-True ($r13.ExitCode -eq 1 -and $r13.Data.verdict -eq 'FAIL' -and $r13.Data.shape -eq 'notround' -and $r13.Data.source -eq 'am-get-config') 'Case 13: am get-config notround fails' "ec=$($r13.ExitCode) $($r13.Text)"

    $r14 = Invoke-Gate @{ ConfigOutput = $dumpsysRound; GetConfigOutput = $amPhone; CircularProp = '1'; Json = $true }
    Assert-True ($r14.ExitCode -eq 0 -and $r14.Data.source -eq 'dumpsys' -and $r14.Data.shape -eq 'round') 'Case 14: dumpsys that names round wins over am get-config' "ec=$($r14.ExitCode) $($r14.Text)"

    $r15 = Invoke-Gate @{ ConfigOutput = $wear7Dumpsys; GetConfigOutput = 'config: nothing useful here'; Json = $true }
    Assert-True ($r15.ExitCode -eq 2 -and $r15.Data.verdict -eq 'COULD NOT VERIFY' -and $r15.Data.detail -match 'am get-config') 'Case 15: neither output names round or notround exits 2' "ec=$($r15.ExitCode) $($r15.Text)"

    $r16 = Invoke-Gate @{ ConfigOutput = $wear7Dumpsys; GetConfigOutput = $amWearLarge; CircularProp = '1'; ExpectedDp = 192; Json = $true }
    Assert-True ($r16.ExitCode -eq 1 -and $r16.Data.verdict -eq 'FAIL' -and $r16.Data.detail -match '227dp') 'Case 16: am get-config 227dp against ExpectedDp 192 fails' "ec=$($r16.ExitCode) $($r16.Text)"

    # The fake adb is a script: `& <script> -s <serial> shell <verb> ...` runs it in-process and its `exit` sets $LASTEXITCODE.
    $fakeAdb = Join-Path $scratch 'fake-adb.ps1'
    $fakeLog = Join-Path $scratch 'fake-adb.log'
    $fakeBody = @'
$log = $env:FAKE_ADB_LOG
if ($log) { Add-Content -LiteralPath $log -Value ($args -join ' ') }
$scenario = $env:FAKE_ADB_SCENARIO
$am = 'config: mcc310-mnc260-en-rUS-ldltr-sw192dp-w192dp-h192dp-small-notlong-round-nowidecg-lowdr-port-watch-notnight-xhdpi-finger-keysexposed-qwerty-navhidden-nonav-384x384-v37 abi: x86_64,arm64-v8a'
switch ($args[3]) {
    'dumpsys' {
        if ($scenario -eq 'dumpsys-ok') {
            'Global Configuration:'
            '  mGlobalConfiguration {1.0 ?mcc?mnc [en_US] ldltr sw192dp w192dp h192dp 320dpi smll shrt round watch finger -keyb/v/h -nav/h}'
            exit 0
        }
        if ($scenario -eq 'wear7') {
            'Unknown command: configuration'
            'Bad activity command, or no activities match: configuration'
            exit 0
        }
        'dumpsys: service died'
        exit 20
    }
    'am' {
        if ($scenario -eq 'both-fail') { 'am: service died'; exit 21 }
        $am
        exit 0
    }
    'getprop' { '1'; exit 0 }
}
exit 1
'@
    [IO.File]::WriteAllText($fakeAdb, $fakeBody, [Text.UTF8Encoding]::new($false))
    $env:FAKE_ADB_LOG = $fakeLog
    try {
        $env:FAKE_ADB_SCENARIO = 'wear7'
        $r17 = Invoke-Gate @{ Serial = 'emulator-5586'; AdbPath = $fakeAdb; ExpectedDp = 192; Json = $true }
        $log17 = if (Test-Path -LiteralPath $fakeLog) { (Get-Content -LiteralPath $fakeLog) -join '|' } else { '' }
        Assert-True ($r17.ExitCode -eq 0 -and $r17.Data.source -eq 'am-get-config' -and $r17.Data.actualDp -eq 192 -and $r17.Data.emulatorCircular -eq '1' -and $log17 -match 'dumpsys activity configuration' -and $log17 -match 'am get-config' -and $log17 -match 'getprop ro\.boot\.emulator\.circular') 'Case 17: fake adb Wear 7 passes via am get-config' "ec=$($r17.ExitCode) log=$log17 $($r17.Text)"

        Remove-Item -LiteralPath $fakeLog -Force -ErrorAction SilentlyContinue
        $env:FAKE_ADB_SCENARIO = 'dumpsys-ok'
        $r18 = Invoke-Gate @{ Serial = 'R5CY0000'; AdbPath = $fakeAdb; Json = $true }
        $log18 = if (Test-Path -LiteralPath $fakeLog) { (Get-Content -LiteralPath $fakeLog) -join '|' } else { '' }
        Assert-True ($r18.ExitCode -eq 0 -and $r18.Data.source -eq 'dumpsys' -and $log18 -notmatch 'get-config') 'Case 18: fake adb with working dumpsys never calls am get-config' "ec=$($r18.ExitCode) log=$log18 $($r18.Text)"

        $env:FAKE_ADB_SCENARIO = 'dumpsys-fails'
        $r19a = Invoke-Gate @{ Serial = 'emulator-5586'; AdbPath = $fakeAdb; Json = $true }
        $env:FAKE_ADB_SCENARIO = 'both-fail'
        $r19b = Invoke-Gate @{ Serial = 'emulator-5586'; AdbPath = $fakeAdb; Json = $true }
        Assert-True ($r19a.ExitCode -eq 0 -and $r19a.Data.source -eq 'am-get-config' -and $r19b.ExitCode -eq 2 -and $r19b.Data.detail -match 'dumpsys failed' -and $r19b.Data.detail -match 'am get-config failed') 'Case 19: failing dumpsys falls back; both failing exits 2 naming both' "a=$($r19a.ExitCode) b=$($r19b.ExitCode) $($r19b.Text)"
    }
    finally {
        Remove-Item Env:\FAKE_ADB_SCENARIO -ErrorAction SilentlyContinue
        Remove-Item Env:\FAKE_ADB_LOG -ErrorAction SilentlyContinue
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
