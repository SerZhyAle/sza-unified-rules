# Tests for CANONR-0391: tools/check-gson-keep.ps1 (Gson < 2.11 + TypeToken + no R8 keep rule).
#
# Cases:
#   1. Gson 2.10.1 + TypeToken use + no keep rule -> exit 1, names the module.
#   2. The same with a keep rule for TypeToken in the module's proguard file -> exit 0.
#   3. Gson 2.11.0 -> exit 0.
#   4. Gson 2.10.1 without TypeToken use -> exit 0.
#   5. No Gson -> exit 0.
#   6. Missing -Root -> exit 2.
#
# Touches: throwaway repositories under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repoRoot 'tools\check-gson-keep.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("gson-keep-" + [guid]::NewGuid().ToString('N'))
$script:Failed = 0
# Fixtures of a few files: the native name search is faster there, and the filedo one has its cases in
# filedo-cli.tests.ps1 (CANONR-0738).
$savedNoService = $env:FILEDO_CLI_NO_SERVICE
$env:FILEDO_CLI_NO_SERVICE = '1'

function New-Fixture {
    param([string]$Name, [string]$GsonVersion, [bool]$UsesTypeToken, [bool]$Keep)
    $r = Join-Path $scratch $Name
    $src = Join-Path $r 'app\src\main\java\x'
    New-Item -ItemType Directory -Force -Path $src | Out-Null
    $toml = "[versions]`ngson = `"$GsonVersion`"`n[libraries]`ngson = { module = `"com.google.code.gson:gson`", version.ref = `"gson`" }`n"
    if ($GsonVersion) {
        New-Item -ItemType Directory -Force -Path (Join-Path $r 'gradle') | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'gradle\libs.versions.toml') -Value $toml
    }
    Set-Content -LiteralPath (Join-Path $r 'app\build.gradle.kts') -Value 'plugins { id("com.android.application") }'
    $code = if ($UsesTypeToken) { 'val t = object : com.google.gson.reflect.TypeToken<List<String>>() {}' } else { 'val t = 1' }
    Set-Content -LiteralPath (Join-Path $src 'A.kt') -Value $code
    $pro = if ($Keep) { '-keep class * extends com.google.gson.reflect.TypeToken' } else { '# nothing' }
    Set-Content -LiteralPath (Join-Path $r 'app\proguard-rules.pro') -Value $pro
    return $r
}

function Invoke-Gate {
    param([string]$Root)
    $out = & pwsh -NoProfile -File $gate -Root $Root 2>&1 | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out }
}

function Assert-Case {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host "PASS: $Name" } else { Write-Host "FAIL: $Name $Detail"; $script:Failed++ }
}

try {
    $r = Invoke-Gate (New-Fixture 'c1' '2.10.1' $true $false)
    Assert-Case 'old Gson + TypeToken + no keep -> 1, names module' ($r.Code -eq 1 -and $r.Out -match "module 'app'") "code=$($r.Code)"
    $r = Invoke-Gate (New-Fixture 'c2' '2.10.1' $true $true)
    Assert-Case 'keep rule present -> 0' ($r.Code -eq 0) "code=$($r.Code)"
    $r = Invoke-Gate (New-Fixture 'c3' '2.11.0' $true $false)
    Assert-Case 'Gson 2.11.0 -> 0' ($r.Code -eq 0) "code=$($r.Code)"
    $r = Invoke-Gate (New-Fixture 'c4' '2.10.1' $false $false)
    Assert-Case 'no TypeToken use -> 0' ($r.Code -eq 0) "code=$($r.Code)"
    $r = Invoke-Gate (New-Fixture 'c5' '' $true $false)
    Assert-Case 'no Gson -> 0' ($r.Code -eq 0) "code=$($r.Code)"
    $r = Invoke-Gate (Join-Path $scratch 'missing')
    Assert-Case 'bad root -> 2' ($r.Code -eq 2) "code=$($r.Code)"
}
finally {
    $env:FILEDO_CLI_NO_SERVICE = $savedNoService
    if (-not $KeepScratch -and (Test-Path $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
