# Tests for CANONR-0440: tools/check-android-registration.ps1 (package name + signing key pairs of APKs offered outside
# Google Play, against the product's Play record).
#
# Cases:
#    1. The pair stands in the record with colons -> exit 0.
#    2. The pair stands in the record as plain lower-case hex -> exit 0.
#    3. The fingerprint is not in the record -> exit 1, prints the row to add.
#    4. The fingerprint stands only on another package's row -> exit 1.
#    5. The fingerprint stands only on the row of a longer package name -> exit 1.
#    6. The recorded fingerprint is shortened -> exit 1.
#    7. The row says Not verified, In review -> exit 1.
#    8. Two signer certificates, one recorded -> exit 1; the source stamp certificate is not asked for.
#    9. An APK that does not verify -> exit 1.
#   10. A folder of two APKs, both recorded -> exit 0.
#   11. Bad invocations: no -Apk, missing record, folder with no APK, no SDK tools -> exit 2.
#
# Touches: a throwaway folder under $env:TEMP with stub aapt2 and apksigner commands (removed unless -KeepScratch).

[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repoRoot 'tools\check-android-registration.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("android-registration-" + [guid]::NewGuid().ToString('N'))
$script:Failed = 0

$keyA = '8dce52e08b1562cb20413a10b11fbed0b252873f3121a6eb503af081dda136c5'
$keyB = '2516c8bee10859dac45473e2fa022c99c08b7e87a16f1f3ede809925c70c9753'
$stamp = '3257d599a49d2c961a471ca9843f59d341a405884583fc087df4237b733bbd6d'
function Get-Colons([string]$Hex) { (($Hex.ToUpperInvariant() -split '(..)') | Where-Object { $_ }) -join ':' }

# The stubs print what stands in <apk>.pkg and <apk>.sig; a missing .sig is an APK that does not verify.
$tools = Join-Path $scratch 'build-tools'
$apkDir = Join-Path $scratch 'apk'
New-Item -ItemType Directory -Force -Path $tools, $apkDir | Out-Null
Set-Content -LiteralPath (Join-Path $tools 'aapt2.cmd') -Value "@type ""%~3.pkg"""
Set-Content -LiteralPath (Join-Path $tools 'apksigner.cmd') -Value "@if not exist ""%~3.sig"" (echo DOES NOT VERIFY& exit /b 1)`r`n@type ""%~3.sig"""

function New-Apk {
    param([string]$Name, [string]$Package, [string[]]$Certs, [switch]$Stamped, [string]$Dir = $apkDir)
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $p = Join-Path $Dir $Name
    Set-Content -LiteralPath $p -Value 'apk'
    Set-Content -LiteralPath "$p.pkg" -Value $Package
    if ($Certs) {
        $i = 0
        $lines = @(foreach ($c in $Certs) { $i++; "Signer #$i certificate DN: CN=x"; "Signer #$i certificate SHA-256 digest: $c" })
        if ($Stamped) { $lines += "Source Stamp Signer certificate SHA-256 digest: $stamp" }
        Set-Content -LiteralPath "$p.sig" -Value $lines
    }
    return $p
}

function New-Record {
    param([string]$Name, [string[]]$Lines)
    $p = Join-Path $scratch $Name
    Set-Content -LiteralPath $p -Value (@('# Play record', '', '| Application id | SHA-256 | State | Read |', '| --- | --- | --- | --- |') + $Lines)
    return $p
}

function Invoke-Gate {
    param([hashtable]$With)
    $global:LASTEXITCODE = 0
    $out = & $gate @With 6>&1 2>&1 | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out }
}

function Assert-Case {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host "PASS: $Name" } else { Write-Host "FAIL: $Name $Detail"; $script:Failed++ }
}

try {
    $one = New-Apk 'one.apk' 'com.x.app' @($keyA) -Stamped
    $full = New-Record 'full.md' @("| ``com.x.app`` | ``$(Get-Colons $keyA)`` | Verified | 2026-12-14 |")

    $r = Invoke-Gate @{ Apk = $one; Record = $full; BuildTools = $tools }
    Assert-Case 'recorded pair with colons -> 0' ($r.Code -eq 0 -and $r.Out -match 'PASS - 1 APK') "code=$($r.Code) $($r.Out)"

    $plain = New-Record 'plain.md' @("- com.x.app signed by $keyA, Verified 2026-12-14.")
    $r = Invoke-Gate @{ Apk = $one; Record = $plain; BuildTools = $tools }
    Assert-Case 'recorded pair as plain hex -> 0' ($r.Code -eq 0) "code=$($r.Code) $($r.Out)"

    $other = New-Record 'other-key.md' @("| ``com.x.app`` | ``$(Get-Colons $keyB)`` | Verified | 2026-12-14 |")
    $r = Invoke-Gate @{ Apk = $one; Record = $other; BuildTools = $tools }
    Assert-Case 'missing pair -> 1, prints the row' ($r.Code -eq 1 -and $r.Out.Contains("| ``com.x.app`` | ``$(Get-Colons $keyA)`` | Verified |")) "code=$($r.Code) $($r.Out)"

    $foreign = New-Record 'foreign.md' @("| ``com.y.app`` | ``$(Get-Colons $keyA)`` | Verified | 2026-12-14 |", '| `com.x.app` | - | Verified | - |')
    $r = Invoke-Gate @{ Apk = $one; Record = $foreign; BuildTools = $tools }
    Assert-Case 'key on another package row -> 1' ($r.Code -eq 1) "code=$($r.Code)"

    $longer = New-Record 'longer.md' @("| ``com.x.app.photos`` | ``$(Get-Colons $keyA)`` | Verified | 2026-12-14 |")
    $r = Invoke-Gate @{ Apk = $one; Record = $longer; BuildTools = $tools }
    Assert-Case 'key on a longer package name -> 1' ($r.Code -eq 1) "code=$($r.Code)"

    $short = New-Record 'short.md' @('| `com.x.app` | `8D:CE:52:E0:..:A1:36:C5` | Verified | 2026-12-14 |')
    $r = Invoke-Gate @{ Apk = $one; Record = $short; BuildTools = $tools }
    Assert-Case 'shortened fingerprint -> 1' ($r.Code -eq 1) "code=$($r.Code)"

    $review = New-Record 'review.md' @("| ``com.x.app`` | ``$(Get-Colons $keyA)`` | In review | 2026-12-14 |", "| ``com.x.app`` | ``$(Get-Colons $keyA)`` | Not Verified | 2026-12-14 |")
    $r = Invoke-Gate @{ Apk = $one; Record = $review; BuildTools = $tools }
    Assert-Case 'in review or not verified -> 1' ($r.Code -eq 1) "code=$($r.Code)"

    $two = New-Apk 'two.apk' 'com.x.app' @($keyA, $keyB) -Stamped
    $r = Invoke-Gate @{ Apk = $two; Record = $full; BuildTools = $tools }
    Assert-Case 'two signers, one recorded -> 1, no source stamp' ($r.Code -eq 1 -and $r.Out -match 'FAIL - 1 finding' -and $r.Out -notmatch (Get-Colons $stamp)) "code=$($r.Code) $($r.Out)"

    $unsigned = New-Apk 'unsigned.apk' 'com.x.app' @()
    $r = Invoke-Gate @{ Apk = $unsigned; Record = $full; BuildTools = $tools }
    Assert-Case 'APK that does not verify -> 1' ($r.Code -eq 1 -and $r.Out -match 'does not verify') "code=$($r.Code) $($r.Out)"

    $dir = Join-Path $scratch 'release'
    New-Apk 'a.apk' 'com.x.app' @($keyA) -Dir $dir | Out-Null
    New-Apk 'b.apk' 'com.y.app' @($keyB) -Dir $dir | Out-Null
    $both = New-Record 'both.md' @("| ``com.y.app`` | ``$(Get-Colons $keyB)`` | Verified | 2026-12-14 |")
    $r = Invoke-Gate @{ Apk = $dir; Record = "$full,$both"; BuildTools = $tools }
    Assert-Case 'folder of two, two records -> 0' ($r.Code -eq 0 -and $r.Out -match 'PASS - 2 APK') "code=$($r.Code) $($r.Out)"

    $empty = Join-Path $scratch 'empty'; New-Item -ItemType Directory -Force -Path $empty | Out-Null
    $codes = @(
        (Invoke-Gate @{ Record = $full; BuildTools = $tools }).Code
        (Invoke-Gate @{ Apk = $one; Record = (Join-Path $scratch 'absent.md'); BuildTools = $tools }).Code
        (Invoke-Gate @{ Apk = $empty; Record = $full; BuildTools = $tools }).Code
        (Invoke-Gate @{ Apk = $one; Record = $full; BuildTools = $empty }).Code
    )
    Assert-Case 'bad invocations -> 2' (($codes -join ',') -eq '2,2,2,2') "codes=$($codes -join ',')"
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
