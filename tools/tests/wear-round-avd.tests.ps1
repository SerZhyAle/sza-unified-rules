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
# Touches: throwaway AVD config directories under $env:TEMP (removed unless -KeepScratch).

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
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
