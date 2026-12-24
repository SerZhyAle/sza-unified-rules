#requires -Version 7.0
<#
.SYNOPSIS
    Cases for CANONR-0830: a probe scan reads only the files that mention the ticket, and answers the same.

.DESCRIPTION
    Builds a throwaway project root and calls the two probe libraries in-process.

      1. the one-ticket and many-ticket scans read only the files that mention the id.
      2. the acceptance templates for a ticket read only those files and keep the same answer.
      3. without `find-text`, or with an incomplete answer, every file is read.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    try { & $Body; $script:passed++; Write-Host "PASS  $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('probe-candidates-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedRoot = $env:SZA_PROJECT_ROOT; $savedProfile = $env:SZA_PROFILE_PATH
try {
    $src = Join-Path $root 'src'
    New-Item -ItemType Directory -Path (Join-Path $src 'build') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), '{"version":"1","projectName":"probe-candidates-test","envPrefix":"SZA"}')
    [IO.File]::WriteAllLines((Join-Path $src 'A.kt'), [string[]]@('fun a() {', '    Timber.d(', '        "S0001: first")', '}'))
    [IO.File]::WriteAllLines((Join-Path $src 'B.kt'), [string[]]@('fun b() {', '    Timber.d("S0002: second")', '}'))
    [IO.File]::WriteAllLines((Join-Path $src 'C.kt'), [string[]]@('fun c() {', '}'))
    [IO.File]::WriteAllLines((Join-Path $src 'build\D.kt'), [string[]]@('Timber.d("S0001: generated")'))
    $env:SZA_PROJECT_ROOT = $root; $env:SZA_PROFILE_PATH = $null

    . (Join-Path $harness 'spec_catalog\lib\blockneedusertest-probes.ps1')
    . (Join-Path $harness 'spec_catalog\lib\ticket-acceptance-probes.ps1')

    # Counts what the scans read, over the real reader.
    $script:read = [System.Collections.Generic.List[string]]::new()
    $realText = ${function:Get-SzaFileDoText}
    function Get-SzaFileDoText {
        param([string] $Path, [switch] $PreserveEol)
        if ($Path -like '*.kt') { $script:read.Add((Split-Path $Path -Leaf)) }
        & $realText -Path $Path -PreserveEol:$PreserveEol
    }
    function Get-ReadNames { (@($script:read | Sort-Object) -join ',') }
    $hasFindText = Test-SzaFileDoCliOperation 'find-text'
    $expected = if ($hasFindText) { 'A.kt' } else { 'A.kt,B.kt,C.kt' }

    Run-Case 'one-ticket scan reads only the files naming the id' {
        $script:read.Clear()
        $hit = Test-TicketProbeInSource -Id 'S0001' -SourceRoots @($src) -All
        Assert-That ($hit.Found -and @($hit.Hits).Count -eq 1) "hits: $(@($hit.Hits).Count)"
        Assert-That ((Get-ReadNames) -eq $expected) "read: $(Get-ReadNames), expected $expected"
    }

    Run-Case 'many-ticket scan reads only the files naming an id, and an unknown id reads none' {
        $script:read.Clear()
        $many = Find-TicketProbesInSource -Id @('S0001', 'S0002') -SourceRoots @($src)
        Assert-That (@($many['S0001']).Count -eq 1 -and @($many['S0002']).Count -eq 1) 'a probe was lost'
        if ($hasFindText) { Assert-That ((Get-ReadNames) -eq 'A.kt,B.kt') "read: $(Get-ReadNames)" }
        $script:read.Clear()
        Assert-That (-not (Test-TicketProbeInSource -Id 'S0099' -SourceRoots @($src)).Found) 'found a probe that is not there'
        if ($hasFindText) { Assert-That ($script:read.Count -eq 0) "read: $(Get-ReadNames)" }
    }

    Run-Case 'acceptance templates of one ticket read only its files' {
        $script:read.Clear()
        $result = @(Test-TicketAcceptanceProbeNote -Ticket 'S0002' -StatusNote 'Probe literal: S0002: second' -SourceRoots @($src))
        Assert-That ($result.Count -eq 1 -and $result[0].Outcome -eq 'pass') "outcome: $($result[0].Outcome)"
        if ($hasFindText) { Assert-That ((Get-ReadNames) -eq 'B.kt') "read: $(Get-ReadNames)" }
    }

    Run-Case 'an unavailable or incomplete search returns every file' {
        $files = @(Get-ProbeSourceFile -SourceRoots @($src))
        function Test-SzaFileDoCliOperation { param([string] $Name) $false }
        Assert-That (@(Select-SzaProbeCandidateFile -Files $files -Id 'S0001' -SourceRoots @($src)).Count -eq 3) 'no find-text: files were dropped'
        function Test-SzaFileDoCliOperation { param([string] $Name) $true }
        function Invoke-SzaFileDoJson {
            param($Operation, $Arguments, $AllowExitCodes)
            $json = '{"numbers":{"matchedFiles":0,"skippedBinary":0,"skippedEncoding":0,"skippedTooLarge":0,"unreadableCount":1},"data":{"files":null}}'
            [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($json | ConvertFrom-Json) }
        }
        Assert-That (@(Select-SzaProbeCandidateFile -Files $files -Id 'S0001' -SourceRoots @($src)).Count -eq 3) 'unreadable file: files were dropped'
    }
}
finally {
    $env:SZA_PROJECT_ROOT = $savedRoot; $env:SZA_PROFILE_PATH = $savedProfile
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("{0} case(s): {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
