#requires -Version 7.0
<#
.SYNOPSIS
    Pre-walk Wear OS round-shape target gate (CANONR-0395, GOOGLE-PLAY rule 24 / WO-V16).

.DESCRIPTION
    Verifies that a Wear OS AVD (config.ini) or live target (adb shell dumpsys
    activity configuration + ro.boot.emulator.circular) reports the `round`
    qualifier rather than `notround` before a rule-24 round-shape walk starts.
    Wear AVDs created with hw.lcd.circular=false report `notround` and render the
    square layout, making any round walk on them invalid evidence.

    Modes:
      Static AVD check: -AvdName <name> [-AvdRoot <dir>] | -ConfigIni <path>
      Live / injected target check: -Serial <serial> [-AdbPath <exe>] | -ConfigOutput <text> [-CircularProp <val>]

    Usage:
      pwsh -NoProfile -File tools/check-wear-round-avd.ps1 -AvdName <name> [-ExpectedDp 192|227] [-Json] [-Help]
      pwsh -NoProfile -File tools/check-wear-round-avd.ps1 -Serial <serial> [-ExpectedDp 192|227] [-RequireEmulatorCircular] [-Json] [-Help]

    Exit codes (CHECK-VERDICT section 2):
      0 = PASS (target is genuinely round and matches ExpectedDp if given)
      1 = FAIL (target is notround / hw.lcd.circular!=true / circular prop != 1 / dp mismatch)
      2 = COULD NOT VERIFY (bad invocation, missing config.ini or adb, unparseable dumpsys output)
#>
[CmdletBinding()]
param(
    [string]$AvdName = '',
    [string]$AvdRoot = '',
    [string]$ConfigIni = '',
    [string]$Serial = '',
    [string]$AdbPath = '',
    [string]$ConfigOutput = '',
    [string]$CircularProp = '',
    [switch]$RequireEmulatorCircular,
    [int]$ExpectedDp = 0,
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot 'harness/_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error "check-wear-round-avd: needs PowerShell 7+ (running $($PSVersionTable.PSVersion))" -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Emit-Verdict {
    param(
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'COULD NOT VERIFY')][string]$Verdict,
        [Parameter(Mandatory)][int]$ExitCode,
        [Parameter(Mandatory)][string]$Detail,
        [hashtable]$Extra = @{}
    )
    if ($Json) {
        $obj = [ordered]@{
            verdict    = $Verdict
            exitCode   = $ExitCode
            detail     = $Detail
            expectedDp = if ($ExpectedDp -gt 0) { $ExpectedDp } else { $null }
        }
        foreach ($k in $Extra.Keys) {
            $obj[$k] = $Extra[$k]
        }
        $obj | ConvertTo-Json -Depth 5
    }
    else {
        Write-Output "wear-round-avd: $Verdict ($Detail)"
    }
    exit $ExitCode
}

function Resolve-AdbExecutable {
    param([string]$ExplicitPath)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        if (Test-Path -LiteralPath $ExplicitPath -PathType Leaf) { return $ExplicitPath }
        return ''
    }
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($rootEnv in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'))) {
        if ([string]::IsNullOrWhiteSpace($rootEnv)) { continue }
        $cand = Join-Path $rootEnv 'platform-tools\adb.exe'
        if (Test-Path -LiteralPath $cand -PathType Leaf) { return $cand }
    }
    return ''
}

function Get-ActiveConfigBlock {
    param([Parameter(Mandatory)][string]$RawText)
    $lines = @($RawText -split "\r?\n")
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '(?i)(?:mGlobalConfiguration|Global\s+Configuration)') {
            $chunk = $lines[$i]
            if ($chunk -notmatch '\{.*\}' -and ($i + 1) -lt $lines.Count) {
                $chunk = $chunk + ' ' + $lines[$i + 1]
            }
            if ($chunk -match '\{([^}]+)\}') { return $Matches[1] }
            return $chunk
        }
    }
    foreach ($m in [regex]::Matches($RawText, '\{([^}]+)\}')) {
        $body = $m.Groups[1].Value
        if ($body -match '(?:\b(?:not)?round\b|\bdpi\b|\bsw\d+dp\b)') {
            return $body
        }
    }
    return $RawText
}

try {
    $hasStatic = (-not [string]::IsNullOrWhiteSpace($AvdName)) -or (-not [string]::IsNullOrWhiteSpace($ConfigIni))
    $hasLive = (-not [string]::IsNullOrWhiteSpace($Serial)) -or (-not [string]::IsNullOrWhiteSpace($ConfigOutput))

    if (-not $hasStatic -and -not $hasLive) {
        Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail 'specify -AvdName / -ConfigIni or -Serial / -ConfigOutput'
    }
    if ($hasStatic -and $hasLive) {
        Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail 'choose either static AVD args (-AvdName/-ConfigIni) or live target args (-Serial/-ConfigOutput), not both'
    }

    if ($hasStatic) {
        $iniPath = $ConfigIni
        if ([string]::IsNullOrWhiteSpace($iniPath)) {
            $rootDir = if (-not [string]::IsNullOrWhiteSpace($AvdRoot)) {
                $AvdRoot
            }
            elseif (-not [string]::IsNullOrWhiteSpace($env:ANDROID_AVD_HOME)) {
                $env:ANDROID_AVD_HOME
            }
            else {
                Join-Path $env:USERPROFILE '.android\avd'
            }
            $iniPath = Join-Path (Join-Path $rootDir "$AvdName.avd") 'config.ini'
        }
        if (-not (Test-Path -LiteralPath $iniPath -PathType Leaf)) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "config.ini not found: $iniPath" -Extra @{ mode = 'static'; configIni = $iniPath }
        }

        $props = @{}
        foreach ($line in (Get-Content -LiteralPath $iniPath)) {
            if ($line -match '^\s*([^#=\s]+)\s*=\s*(.*)$') {
                $props[$Matches[1].Trim()] = $Matches[2].Trim()
            }
        }

        $circular = if ($props.ContainsKey('hw.lcd.circular')) { $props['hw.lcd.circular'] } else { '' }
        $devName = if ($props.ContainsKey('hw.device.name')) { $props['hw.device.name'] } else { '' }
        $w = 0; $h = 0; $dens = 0
        $hasW = $props.ContainsKey('hw.lcd.width') -and [int]::TryParse($props['hw.lcd.width'], [ref]$w) -and $w -gt 0
        $hasH = $props.ContainsKey('hw.lcd.height') -and [int]::TryParse($props['hw.lcd.height'], [ref]$h) -and $h -gt 0
        $hasD = $props.ContainsKey('hw.lcd.density') -and [int]::TryParse($props['hw.lcd.density'], [ref]$dens) -and $dens -gt 0
        $dpW = if ($hasW -and $hasD) { [int][math]::Round($w * 160.0 / $dens) } else { $null }
        $dpH = if ($hasH -and $hasD) { [int][math]::Round($h * 160.0 / $dens) } else { $null }

        $extra = @{
            mode        = 'static'
            avdName     = $AvdName
            configIni   = $iniPath
            deviceName  = $devName
            circularRaw = $circular
            dpWidth     = $dpW
            dpHeight    = $dpH
        }

        if ($circular.ToLowerInvariant() -notin @('true', 'yes', '1')) {
            $shown = if ($circular) { $circular } else { '<absent>' }
            Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "hw.lcd.circular=$shown (reports notround and walks square layout, invalid for Wear round walk)" -Extra $extra
        }

        if ($ExpectedDp -gt 0) {
            if ($null -eq $dpW -or $null -eq $dpH) {
                Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "missing hw.lcd.width/height/density to verify ${ExpectedDp}dp" -Extra $extra
            }
            if ($dpW -ne $dpH) {
                Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "non-square display ${dpW}x${dpH}dp (expected ${ExpectedDp}dp round)" -Extra $extra
            }
            if ([math]::Abs($dpW - $ExpectedDp) -gt 2) {
                Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "display size ${dpW}dp does not match expected ${ExpectedDp}dp" -Extra $extra
            }
        }

        $dpInfo = if ($null -ne $dpW) { ", ${dpW}dp" } else { '' }
        $nameInfo = if ($AvdName) { $AvdName } else { $iniPath }
        Emit-Verdict -Verdict 'PASS' -ExitCode 0 -Detail "$nameInfo hw.lcd.circular=$circular$dpInfo" -Extra $extra
    }

    # Live or injected dumpsys target mode
    $rawCfg = $ConfigOutput
    $circProp = $CircularProp
    if ([string]::IsNullOrWhiteSpace($rawCfg)) {
        $adb = Resolve-AdbExecutable -ExplicitPath $AdbPath
        if (-not $adb) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail 'adb executable not found' -Extra @{ mode = 'live'; serial = $Serial }
        }
        $cfgOut = & $adb -s $Serial shell dumpsys activity configuration 2>&1
        if ($LASTEXITCODE -ne 0) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "adb dumpsys failed (exit $LASTEXITCODE): $($cfgOut -join ' ')" -Extra @{ mode = 'live'; serial = $Serial }
        }
        $rawCfg = ($cfgOut | ForEach-Object { "$_" }) -join "`n"

        if (-not $PSBoundParameters.ContainsKey('CircularProp')) {
            $propOut = & $adb -s $Serial shell getprop ro.boot.emulator.circular 2>&1
            if ($LASTEXITCODE -ne 0) {
                Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "adb getprop ro.boot.emulator.circular failed (exit $LASTEXITCODE)" -Extra @{ mode = 'live'; serial = $Serial }
            }
            $circProp = (($propOut | ForEach-Object { "$_" }) -join "`n").Trim()
        }
    }
    $circProp = $circProp.Trim()

    $activeBlock = Get-ActiveConfigBlock -RawText $rawCfg
    $shape = if ($activeBlock -match '\bnotround\b') { 'notround' } elseif ($activeBlock -match '\bround\b') { 'round' } else { 'unknown' }
    $actualDp = $null
    if ($activeBlock -match '\bsw(\d+)dp\b') {
        $actualDp = [int]$Matches[1]
    }
    elseif ($activeBlock -match '\bw(\d+)dp\b') {
        $actualDp = [int]$Matches[1]
    }

    $liveExtra = @{
        mode             = 'live'
        serial           = $Serial
        shape            = $shape
        emulatorCircular = $circProp
        actualDp         = $actualDp
    }

    if ($shape -eq 'notround') {
        Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "target reports notround (walks square layout, invalid for Wear round walk; ro.boot.emulator.circular='$circProp')" -Extra $liveExtra
    }
    if ($shape -ne 'round') {
        Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail 'dumpsys activity configuration reported neither round nor notround' -Extra $liveExtra
    }

    if ($circProp -ne '') {
        if ($circProp -ne '1') {
            Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "ro.boot.emulator.circular='$circProp', expected '1'" -Extra $liveExtra
        }
    }
    elseif ($RequireEmulatorCircular) {
        Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail 'ro.boot.emulator.circular is empty; expected 1' -Extra $liveExtra
    }

    if ($ExpectedDp -gt 0) {
        if ($null -eq $actualDp) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "could not read sw<N>dp from dumpsys configuration to verify ${ExpectedDp}dp" -Extra $liveExtra
        }
        if ([math]::Abs($actualDp - $ExpectedDp) -gt 2) {
            Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "target size ${actualDp}dp does not match expected ${ExpectedDp}dp" -Extra $liveExtra
        }
    }

    $dpText = if ($null -ne $actualDp) { ", ${actualDp}dp" } else { '' }
    $propText = if ($circProp) { ", ro.boot.emulator.circular=$circProp" } else { '' }
    Emit-Verdict -Verdict 'PASS' -ExitCode 0 -Detail "configuration reports round$dpText$propText" -Extra $liveExtra
}
catch {
    Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail $_.Exception.Message
}
