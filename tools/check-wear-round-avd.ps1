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

    Wear OS 7 (API 37) has no `dumpsys activity configuration` verb (CANONR-0537), so when
    that query fails or reports neither qualifier, the live check reads `adb shell am
    get-config` (dash-joined qualifiers: ...-sw192dp-...-round-...) instead. The `-Json`
    `source` field says which query gave the verdict (`dumpsys` or `am-get-config`).

    Modes:
      Static AVD check: -AvdName <name> [-AvdRoot <dir>] | -ConfigIni <path>
      Live / injected target check: -Serial <serial> [-AdbPath <exe>] | -ConfigOutput <text> [-GetConfigOutput <text>] [-CircularProp <val>]

    Usage:
      pwsh -NoProfile -File tools/check-wear-round-avd.ps1 -AvdName <name> [-ExpectedDp 192|227] [-Json] [-Help]
      pwsh -NoProfile -File tools/check-wear-round-avd.ps1 -Serial <serial> [-ExpectedDp 192|227] [-RequireEmulatorCircular] [-Json] [-Help]

    Exit codes (CHECK-VERDICT section 2):
      0 = PASS (target is genuinely round and matches ExpectedDp if given)
      1 = FAIL (target is notround / hw.lcd.circular!=true / circular prop != 1 / dp mismatch)
      2 = COULD NOT VERIFY (bad invocation, missing config.ini or adb, neither dumpsys nor am get-config output parseable)
#>
[CmdletBinding()]
param(
    [string]$AvdName = '',
    [string]$AvdRoot = '',
    [string]$ConfigIni = '',
    [string]$Serial = '',
    [string]$AdbPath = '',
    [string]$ConfigOutput = '',
    [string]$GetConfigOutput = '',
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

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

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
        if (Test-SzaFileDoPath -Path $ExplicitPath -PathType Leaf) { return $ExplicitPath }
        return ''
    }
    $onPath = Find-SzaFileDoProgram -Name 'adb'
    if ($onPath) { return $onPath }
    $cands = @(foreach ($rootEnv in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'))) {
            if (-not [string]::IsNullOrWhiteSpace($rootEnv)) { Join-Path $rootEnv 'platform-tools\adb.exe' }
        })
    $isFile = @(Test-SzaFileDoPaths -Path $cands -PathType Leaf)
    for ($i = 0; $i -lt $cands.Count; $i++) {
        if ($isFile[$i]) { return $cands[$i] }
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

function Get-AmConfigBlock {
    # `am get-config` prints "config: mcc310-...-sw192dp-...-round-...-v37 abi: x86_64,arm64-v8a".
    param([Parameter(Mandatory)][string]$RawText)
    if ($RawText -match '(?i)\bconfig:\s*(\S+)') { return $Matches[1] }
    return $RawText
}

function Get-ShapeInfo {
    # Dash- or space-joined qualifiers both work: \b sits between a dash and a letter.
    param([Parameter(Mandatory)][string]$Block)
    $shape = if ($Block -match '\bnotround\b') { 'notround' } elseif ($Block -match '\bround\b') { 'round' } else { 'unknown' }
    $dp = $null
    if ($Block -match '\bsw(\d+)dp\b') { $dp = [int]$Matches[1] }
    elseif ($Block -match '\bw(\d+)dp\b') { $dp = [int]$Matches[1] }
    return [pscustomobject]@{ Shape = $shape; Dp = $dp }
}

try {
    $hasStatic = (-not [string]::IsNullOrWhiteSpace($AvdName)) -or (-not [string]::IsNullOrWhiteSpace($ConfigIni))
    $hasLive = (-not [string]::IsNullOrWhiteSpace($Serial)) -or (-not [string]::IsNullOrWhiteSpace($ConfigOutput)) -or (-not [string]::IsNullOrWhiteSpace($GetConfigOutput))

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
        if (-not (Test-SzaFileDoPath -Path $iniPath -PathType Leaf)) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "config.ini not found: $iniPath" -Extra @{ mode = 'static'; configIni = $iniPath }
        }

        $props = @{}
        foreach ($line in @(Get-SzaFileDoTextLines -Path $iniPath)) {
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
    $amCfg = $GetConfigOutput
    $circProp = $CircularProp
    $injected = (-not [string]::IsNullOrWhiteSpace($ConfigOutput)) -or (-not [string]::IsNullOrWhiteSpace($GetConfigOutput))
    $adb = ''
    $queryErrors = @()
    if (-not $injected) {
        $adb = Resolve-AdbExecutable -ExplicitPath $AdbPath
        if (-not $adb) {
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail 'adb executable not found' -Extra @{ mode = 'live'; serial = $Serial }
        }
        # Wear OS 7 (API 37) has no `dumpsys activity configuration`: a failure here is not final, am get-config may still answer.
        $cfgOut = & $adb -s $Serial shell dumpsys activity configuration 2>&1
        if ($LASTEXITCODE -ne 0) {
            $queryErrors += "adb dumpsys failed (exit $LASTEXITCODE): $($cfgOut -join ' ')"
            $rawCfg = ''
        }
        else {
            $rawCfg = ($cfgOut | ForEach-Object { "$_" }) -join "`n"
        }

        if (-not $PSBoundParameters.ContainsKey('CircularProp')) {
            $propOut = & $adb -s $Serial shell getprop ro.boot.emulator.circular 2>&1
            if ($LASTEXITCODE -ne 0) {
                Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "adb getprop ro.boot.emulator.circular failed (exit $LASTEXITCODE)" -Extra @{ mode = 'live'; serial = $Serial }
            }
            $circProp = (($propOut | ForEach-Object { "$_" }) -join "`n").Trim()
        }
    }
    $circProp = $circProp.Trim()

    $source = 'dumpsys'
    $info = if ([string]::IsNullOrWhiteSpace($rawCfg)) {
        [pscustomobject]@{ Shape = 'unknown'; Dp = $null }
    }
    else {
        Get-ShapeInfo -Block (Get-ActiveConfigBlock -RawText $rawCfg)
    }

    # The dumpsys answer gave neither qualifier (Wear OS 7 and later): read `am get-config` instead.
    if ($info.Shape -eq 'unknown') {
        if (-not $injected) {
            $amOut = & $adb -s $Serial shell am get-config 2>&1
            if ($LASTEXITCODE -ne 0) {
                $queryErrors += "adb am get-config failed (exit $LASTEXITCODE): $($amOut -join ' ')"
            }
            else {
                $amCfg = ($amOut | ForEach-Object { "$_" }) -join "`n"
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($amCfg)) {
            $amInfo = Get-ShapeInfo -Block (Get-AmConfigBlock -RawText $amCfg)
            if ($amInfo.Shape -ne 'unknown') {
                $info = $amInfo
                $source = 'am-get-config'
            }
        }
    }
    $shape = $info.Shape
    $actualDp = $info.Dp

    $liveExtra = @{
        mode             = 'live'
        serial           = $Serial
        shape            = $shape
        source           = $source
        emulatorCircular = $circProp
        actualDp         = $actualDp
    }

    if ($shape -eq 'notround') {
        Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "target reports notround (walks square layout, invalid for Wear round walk; ro.boot.emulator.circular='$circProp')" -Extra $liveExtra
    }
    if ($shape -ne 'round') {
        $why = 'neither dumpsys activity configuration nor am get-config reported round or notround'
        if ($queryErrors.Count -gt 0) { $why = "$why; $($queryErrors -join '; ')" }
        Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail $why -Extra $liveExtra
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
            Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail "could not read sw<N>dp from the target configuration ($source) to verify ${ExpectedDp}dp" -Extra $liveExtra
        }
        if ([math]::Abs($actualDp - $ExpectedDp) -gt 2) {
            Emit-Verdict -Verdict 'FAIL' -ExitCode 1 -Detail "target size ${actualDp}dp does not match expected ${ExpectedDp}dp" -Extra $liveExtra
        }
    }

    $dpText = if ($null -ne $actualDp) { ", ${actualDp}dp" } else { '' }
    $propText = if ($circProp) { ", ro.boot.emulator.circular=$circProp" } else { '' }
    $viaText = if ($source -eq 'am-get-config') { ' (via am get-config)' } else { '' }
    Emit-Verdict -Verdict 'PASS' -ExitCode 0 -Detail "configuration reports round$dpText$propText$viaText" -Extra $liveExtra
}
catch {
    Emit-Verdict -Verdict 'COULD NOT VERIFY' -ExitCode 2 -Detail $_.Exception.Message
}
