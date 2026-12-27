#requires -Version 7.0
<#
    CANONR-1268: the queue runner starts the adb server before the pass child, over real runner passes with a fake
    adb (SZA_ANDROID_ADB) and a fake child. No real adb is called.
    Cases:
      1. a repository with an `android` block: `start-server` ran before the child, and the log names the server at
         pass start and pass end;
      2. a repository without the block: no adb call and no adb line;
      3. a failing adb does not stop the pass.
    Builds throwaway repositories under %TEMP%.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tools/harness'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pass-adb-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)
$saved = @{}
foreach ($name in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_ANDROID_ADB', 'SZA_ANDROID_SKIP_START_SERVER') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
$failures = 0

function Assert-That([bool]$Condition, [string]$Expectation, [string]$Detail = '') {
    if ($Condition) { Write-Host "PASS $Expectation" }
    else { Write-Host "FAIL $Expectation`n$Detail"; $script:failures++ }
}

# One runner pass in a new repository; the child records whether the fake adb had been called when it started.
function Invoke-Pass([string]$Name, [bool]$Android, [string]$AdbBody) {
    $root = Join-Path $scratch $Name
    [void][IO.Directory]::CreateDirectory($root)
    $env:SZA_PROJECT_ROOT = $root
    & pwsh -NoProfile -File (Join-Path $harness 'scaffold/init-task-flow.ps1') -Root $root | Out-Null
    & pwsh -NoProfile -File (Join-Path $harness 'spec_catalog/capture-draft.ps1') -Slug 'test-task' -Text 'description' | Out-Null

    $profilePath = Join-Path $root '.sza-profile.json'
    $doc = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json -AsHashtable
    $doc.runner = @{
        command        = 'pwsh'
        argsTemplate   = @('-NoProfile', '-File', (Join-Path $root 'fake-child.ps1'), '{prompt}')
        promptTemplate = '/sza:spec-to-audit {id}'
        headlessMatch  = [regex]::Escape($Name)
    }
    $doc.locks = @{ agentProcessNames = @('pwsh.exe', 'pwsh') }
    if ($Android) { $doc.android = @{ packageId = 'x.y' } } else { $doc.Remove('android') }
    $doc | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $profilePath -Encoding utf8

    $calls = Join-Path $root 'adb-calls.txt'
    $seen = Join-Path $root 'seen-by-child.txt'
    $adb = Join-Path $root 'fake-adb.cmd'
    Set-Content -LiteralPath $adb -Value "@echo off`r`n$($AdbBody.Replace('{calls}', $calls))"
    Set-Content -LiteralPath (Join-Path $root 'fake-child.ps1') -Value "Set-Content -LiteralPath '$seen' -Value `"called=`$(Test-Path -LiteralPath '$calls')`""
    $env:SZA_ANDROID_ADB = $adb

    $output = & pwsh -NoProfile -File (Join-Path $harness 'batch/run-spec-queue.ps1') -Ids 'S0001' -TimeoutMinutes 1 -ClaimGraceSeconds 0 2>&1 | Out-String
    return [pscustomobject]@{
        Output = $output
        Calls  = if (Test-Path -LiteralPath $calls) { @(Get-Content -LiteralPath $calls) } else { @() }
        Seen   = if (Test-Path -LiteralPath $seen) { ([string](Get-Content -LiteralPath $seen -Raw)).Trim() } else { '' }
    }
}

try {
    $with = Invoke-Pass -Name 'with-android' -Android $true -AdbBody 'echo %*>>"{calls}"'
    Assert-That ($with.Calls -contains 'start-server' -and $with.Seen -ceq 'called=True') '1a. start-server ran before the pass child' $with.Output
    Assert-That ($with.Output -match 'adb server at pass start: pid' -and $with.Output -match 'adb server at pass end: pid') '1b. the log names the server at start and end' $with.Output

    $without = Invoke-Pass -Name 'without-android' -Android $false -AdbBody 'echo %*>>"{calls}"'
    Assert-That ($without.Calls.Count -eq 0 -and $without.Seen -ceq 'called=False' -and $without.Output -notmatch 'adb server') '2. no android block, no adb call' $without.Output

    $broken = Invoke-Pass -Name 'broken-adb' -Android $true -AdbBody 'exit /b 1'
    Assert-That ($broken.Seen -ceq 'called=False') '3. a failing adb does not stop the pass' $broken.Output
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($failures -gt 0) { Write-Host "FAIL pass-adb-server: $failures case(s)"; exit 1 }
Write-Host 'PASS pass-adb-server'
exit 0
