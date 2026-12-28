#requires -Version 7.0
<#
.SYNOPSIS
    Fixture suite for tools/harness/libraries/version-lag.ps1.

.DESCRIPTION
    Builds a throwaway dependency-library catalog (with optional projects/*.json), published index
    files (JSON and JSONL), and throwaway .nupkg/.jar/.aar archives under the system temp directory;
    calls version-lag.ps1 in-process and cleans up on exit. Cases: 1 ledger-max fallback labels
    latestSource honestly and excludes non-matching ecosystems (other:*); 2 -PublishedIndex (JSON
    and JSONL) reports exact behind/current/ahead, releasesBehind across date-time YY.MMDD.HHmm and
    legacy 0.x versions, NuGet leading-zero normalization, and no-callers libraries; 3 -PublishedDir
    reads sza-library.json (.nupkg), per-module META-INF/sza-library/<group>_<artifact>.json and
    legacy META-INF/sza-library.json (.jar, .aar), pre-manifest .nuspec, and warns on pre-manifest,
    mismatched, and ambiguous multi-manifest archives without guessing; 4 directOrTransitive enrichment from projects/*.json and
    runtime vs test shippedCallerCount; 5 -OlderThan flags runtime vs non-runtime callers strictly
    below target for the "no shipped caller" condition; 6 -Library, -Project, -LagOnly, and -Json
    filters plus plain-text output; 7 empty/uncomparable versions and exit 2 error paths.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression.FileSystem
$tool = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\libraries\version-lag.ps1'))
$utf8 = [Text.UTF8Encoding]::new($false)
$shaA = '0123456789abcdef0123456789abcdef01234567'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Invoke-Lag([hashtable]$Params) {
    $global:LASTEXITCODE = 0
    $std = @(& $tool @Params 6>&1 | ForEach-Object {
        if ($_ -is [Management.Automation.InformationRecord]) { [string]$_.MessageData } else { "$_" }
    })
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = @($std); Text = ($std -join "`n") }
}

function Invoke-LagJson([hashtable]$Params) {
    $p = @{}
    foreach ($k in $Params.Keys) { $p[$k] = $Params[$k] }
    $p['Json'] = [switch]$true
    $global:LASTEXITCODE = 0
    $stdout = @(& $tool @p)
    $code = $LASTEXITCODE
    $raw = ($stdout -join "`n")
    return [pscustomobject]@{ Exit = $code; Raw = $raw; Json = ($raw | ConvertFrom-Json -DateKind String) }
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Save-Json([string]$Path, $Obj) {
    Write-Utf8 $Path ($Obj | ConvertTo-Json -Depth 20)
}

function New-Archive([string]$Path, [hashtable]$Entries) {
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $Entries.Keys) {
            $e = $zip.CreateEntry([string]$k)
            $s = $e.Open()
            try {
                $bytes = $utf8.GetBytes([string]$Entries[$k])
                $s.Write($bytes, 0, $bytes.Length)
            } finally { $s.Dispose() }
        }
    } finally { $zip.Dispose() }
}

function New-ManifestJson([string]$LibraryId, [string]$Version) {
    return ([ordered]@{
        schemaVersion = 1
        libraryId     = $LibraryId
        version       = $Version
        sourceCommit  = $shaA
        contracts     = @()
    } | ConvertTo-Json -Depth 5)
}

function New-Nuspec([string]$Id, [string]$Version) {
    return "<?xml version=`"1.0`" encoding=`"utf-8`"?><package xmlns=`"http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd`"><metadata><id>$Id</id><version>$Version</version></metadata></package>"
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('liblag-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    $lib = Join-Path $scratch 'dep-lib'
    $catalog = [ordered]@{
        schema      = '1'
        generatedAt = '2026-12-27T08:00:00Z'
        components  = @(
            [ordered]@{
                componentId = 'nuget:Sza.UiKit'
                triageBand  = 'P4'
                usedBy      = @(
                    [ordered]@{ projectKey = 'app-a'; version = '0.19.1'; scope = 'runtime'; couplingLevel = 'isolated' },
                    [ordered]@{ projectKey = 'app-b'; version = '0.17.1'; scope = 'runtime'; couplingLevel = 'moderate' },
                    [ordered]@{ projectKey = 'app-c'; version = '26.1227.942'; scope = 'runtime'; couplingLevel = 'isolated' }
                )
            },
            [ordered]@{
                componentId = 'nuget:Sza.ExchangeKit'
                triageBand  = 'P4'
                usedBy      = @(
                    [ordered]@{ projectKey = 'app-a'; version = '0.8.1'; scope = 'test'; couplingLevel = 'isolated' },
                    [ordered]@{ projectKey = 'app-b'; version = '0.8.0'; scope = 'runtime'; couplingLevel = 'isolated' }
                )
            },
            [ordered]@{
                componentId = 'gradle:com.sza.core:core-exchange'
                triageBand  = 'P4'
                usedBy      = @(
                    [ordered]@{ projectKey = 'mob-a'; version = '26.1226.1000'; scope = 'runtime'; couplingLevel = 'deep' },
                    [ordered]@{ projectKey = 'mob-b'; version = ''; scope = 'runtime'; couplingLevel = 'isolated' },
                    [ordered]@{ projectKey = 'mob-c'; version = 'local-dev'; scope = 'runtime'; couplingLevel = 'isolated' }
                )
            },
            [ordered]@{
                componentId = 'nuget:Newtonsoft.Json'
                triageBand  = 'P4'
                usedBy      = @([ordered]@{ projectKey = 'app-a'; version = '13.0.3'; scope = 'runtime'; couplingLevel = 'isolated' })
            },
            [ordered]@{
                componentId = 'other:sza-kit-css'
                triageBand  = 'P4'
                usedBy      = @([ordered]@{ projectKey = 'app-a'; version = '3.19'; scope = 'runtime'; couplingLevel = 'isolated' })
            }
        )
    }
    Save-Json (Join-Path $lib 'catalog.json') $catalog
    Save-Json (Join-Path $lib 'projects\app-b.json') ([ordered]@{
        schema = '1'; projectKey = 'app-b'; repoName = 'app-b'; scannedAt = '2026-12-27T08:00:00Z'
        ecosystems = @('nuget'); manifestsScanned = @('m')
        usages = @(
            [ordered]@{ componentId = 'nuget:Sza.ExchangeKit'; version = '0.8.0'; directOrTransitive = 'transitive'; scope = 'runtime'; couplingLevel = 'isolated'; usedFor = 'x'; entryPoints = @(); licenseObserved = 'MIT'; patentFlags = @(); notes = '' }
        )
    })

    $pubIdxJson = Join-Path $scratch 'published.json'
    Save-Json $pubIdxJson ([ordered]@{
        packages = @(
            [ordered]@{ libraryId = 'Sza.UiKit'; version = '0.19.1' },
            [ordered]@{ libraryId = 'sza.uikit'; version = '26.1227.0942' },
            [ordered]@{ libraryId = 'Sza.UiKit'; version = '26.1227.942' },
            [ordered]@{ libraryId = 'Sza.UiKit'; version = '26.1228.0100' },
            [ordered]@{ libraryId = 'Sza.ExchangeKit'; version = '0.8.0' },
            [ordered]@{ libraryId = 'Sza.UnusedKit'; version = '26.1227.0900' },
            [ordered]@{ libraryId = 'Newtonsoft.Json'; version = '13.0.4' }
        )
    })

    $pubIdxJsonl = Join-Path $scratch 'published.jsonl'
    Write-Utf8 $pubIdxJsonl (@(
        '{"libraryId":"com.sza.core:core-exchange","version":"26.1226.1000"}'
        '{"libraryId":"com.sza.core:core-exchange","version":"26.1227.0900"}'
        '{"libraryId":"com.sza.core:core-exchange","version":"26.1227.1000"}'
    ) -join "`n")

    $pubDir = Join-Path $scratch 'published-dir'
    New-Archive (Join-Path $pubDir 'Sza.ScheduledKit.26.1227.1200.nupkg') @{
        'sza-library.json' = New-ManifestJson 'Sza.ScheduledKit' '26.1227.1200'
    }
    New-Archive (Join-Path $pubDir 'Sza.UiKit.0.19.2.nupkg') @{
        'Sza.UiKit.nuspec' = New-Nuspec 'Sza.UiKit' '0.19.2'
    }
    New-Archive (Join-Path $pubDir 'core-diagnostics-26.1227.1500.aar') @{
        'META-INF/sza-library/com.sza.core_core-diagnostics.json' = New-ManifestJson 'com.sza.core:core-diagnostics' '26.1227.1500'
    }
    New-Archive (Join-Path $pubDir 'streams-catalog-26.1227.1600.jar') @{
        'META-INF/sza-library.json' = New-ManifestJson 'com.sza.streams:streams-catalog' '26.1227.1600'
    }
    New-Archive (Join-Path $pubDir 'mismatch-26.1227.1700.jar') @{
        'META-INF/sza-library/com.sza.core_wrong.json' = New-ManifestJson 'com.sza.core:right' '26.1227.1700'
    }
    New-Archive (Join-Path $pubDir 'ambig-26.1227.1800.jar') @{
        'META-INF/sza-library/com.sza.core_ambig.json' = New-ManifestJson 'com.sza.core:ambig' '26.1227.1800'
        'META-INF/sza-library.json' = New-ManifestJson 'com.sza.core:ambig' '26.1227.1800'
    }
    New-Archive (Join-Path $pubDir 'legacy-no-manifest-0.1.0.jar') @{
        'META-INF/MANIFEST.MF' = 'Manifest-Version: 1.0'
    }

    Run-Case '1 ledger-max fallback labels source honestly and excludes non-shared families' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Raw)"
        $ids = @($r.Json.libraries | ForEach-Object { $_.componentId })
        Assert-That ($ids.Count -eq 3) "expected 3 shared libs, got $($ids -join ', ')"
        Assert-That ($ids -notcontains 'nuget:Newtonsoft.Json' -and $ids -notcontains 'other:sza-kit-css') "unexpected non-shared lib in $($ids -join ', ')"
        Assert-That ($r.Json.summary.usedLedgerMax -eq 3) "expected usedLedgerMax=3, got $($r.Json.summary.usedLedgerMax)"
        $ui = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UiKit')[0]
        Assert-That ($ui.latestSource -eq 'ledger-max' -and $ui.latestVersion -eq '26.1227.942') "ui latest unexpected: $($ui | ConvertTo-Json -Compress)"
        $txt = Invoke-Lag @{ LibraryRoot = $lib }
        Assert-That ($txt.Text -match 'ledger-max') 'plain text must warn about ledger-max'
    }

    Run-Case '2 PublishedIndex JSON+JSONL computes behind/current/ahead, releasesBehind, zero-norm and no-callers' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson, $pubIdxJsonl) }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Raw)"
        $ui = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UiKit')[0]
        Assert-That ($ui.latestSource -eq 'published-index' -and $ui.latestVersion -eq '26.1228.0100') "ui latest unexpected"
        Assert-That ($ui.publishedCount -eq 3) "NuGet leading-zero version must dedupe to 3 releases, got $($ui.publishedCount)"
        $uC = @($ui.usages | Where-Object projectKey -eq 'app-c')[0]
        Assert-That ($uC.status -eq 'behind' -and $uC.releasesBehind -eq 1) "app-c expected behind relBehind=1, got $($uC.status)/$($uC.releasesBehind)"
        $uB = @($ui.usages | Where-Object projectKey -eq 'app-b')[0]
        Assert-That ($uB.status -eq 'behind' -and $uB.releasesBehind -eq 3) "app-b expected behind relBehind=3, got $($uB.status)/$($uB.releasesBehind)"

        $ex = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.ExchangeKit')[0]
        $exA = @($ex.usages | Where-Object projectKey -eq 'app-a')[0]
        $exB = @($ex.usages | Where-Object projectKey -eq 'app-b')[0]
        Assert-That ($exA.status -eq 'ahead' -and $exB.status -eq 'current') "exchange statuses unexpected: $($exA.status), $($exB.status)"

        $unused = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UnusedKit')[0]
        Assert-That ($null -ne $unused -and $unused.consumerCount -eq 0 -and $unused.shippedCallerCount -eq 0) 'unused published lib must show 0 callers'
        Assert-That ($r.Json.summary.noCallers -eq 1) "expected noCallers=1, got $($r.Json.summary.noCallers)"
        Assert-That (-not (@($r.Json.libraries | ForEach-Object { $_.componentId }) -contains 'nuget:Newtonsoft.Json')) 'non-shared index entry must be ignored'
    }

    Run-Case '3 PublishedDir reads per-module and legacy manifests, pre-manifest nuspec, and warns on bad/missing jars' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); PublishedDir = @($pubDir) }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Raw)"
        $ui = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UiKit')[0]
        Assert-That ($ui.latestSource -eq 'published-both' -and $ui.publishedCount -eq 4) "ui should combine index+dir (4 unique), got $($ui.latestSource)/$($ui.publishedCount)"
        $ids = @($r.Json.libraries | ForEach-Object { $_.componentId })
        Assert-That ($ids -contains 'nuget:Sza.ScheduledKit' -and $ids -contains 'gradle:com.sza.core:core-diagnostics' -and $ids -contains 'gradle:com.sza.streams:streams-catalog') "missing dir libs: $($ids -join ', ')"
        Assert-That ($ids -notcontains 'gradle:com.sza.core:right' -and $ids -notcontains 'gradle:com.sza.core:ambig') "mismatched/ambiguous jars must not be admitted: $($ids -join ', ')"
        $warns = ($r.Json.warnings -join ' | ')
        Assert-That ($warns -match 'legacy-no-manifest-0\.1\.0\.jar' -and $warns -match 'mismatch-26\.1227\.1700\.jar' -and $warns -match 'ambig-26\.1227\.1800\.jar') "expected warnings for missing/mismatch/ambig jars, got: $warns"
    }

    Run-Case '4 directOrTransitive enrichment and runtime shippedCallerCount' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson) }
        $ex = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.ExchangeKit')[0]
        Assert-That ($ex.consumerCount -eq 2 -and $ex.shippedCallerCount -eq 1) "exchange counts expected 2/1, got $($ex.consumerCount)/$($ex.shippedCallerCount)"
        $exB = @($ex.usages | Where-Object projectKey -eq 'app-b')[0]
        Assert-That ($exB.directOrTransitive -eq 'transitive') "expected transitive from projects/app-b.json, got '$($exB.directOrTransitive)'"
    }

    Run-Case '5 OlderThan flags runtime vs non-runtime callers strictly below target' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); OlderThan = '0.19.1' }
        $ui = @($r.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UiKit')[0]
        Assert-That ($ui.shippedBelowTarget -eq 1 -and $ui.otherBelowTarget -eq 0) "ui below 0.19.1 expected 1/0, got $($ui.shippedBelowTarget)/$($ui.otherBelowTarget)"

        $r2 = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); OlderThan = '0.8.2' }
        $ex = @($r2.Json.libraries | Where-Object componentId -eq 'nuget:Sza.ExchangeKit')[0]
        Assert-That ($ex.shippedBelowTarget -eq 1 -and $ex.otherBelowTarget -eq 1) "exchange below 0.8.2 expected 1/1, got $($ex.shippedBelowTarget)/$($ex.otherBelowTarget)"
        $txt = Invoke-Lag @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); OlderThan = '0.8.2' }
        Assert-That ($txt.Text -match 'shipped<0\.8\.2=1' -and $txt.Text -match 'other<0\.8\.2=1') "plain text missing OlderThan summary: $($txt.Text)"
    }

    Run-Case '6 filters -Library, -Project, -LagOnly, and plain-text output' {
        $rLib = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); Library = 'Sza.UiKit' }
        Assert-That ($rLib.Json.libraries.Count -eq 1 -and $rLib.Json.libraries[0].libraryId -eq 'Sza.UiKit') 'Library filter failed'

        $rProj = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); Project = 'app-a' }
        Assert-That ($rProj.Json.summary.usages -eq 2) "Project filter expected 2 usages, got $($rProj.Json.summary.usages)"

        $rLag = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJson); LagOnly = [switch]$true }
        $ex = @($rLag.Json.libraries | Where-Object componentId -eq 'nuget:Sza.ExchangeKit')[0]
        Assert-That (@($ex.usages | Where-Object status -eq 'current').Count -eq 0) 'LagOnly must exclude current rows'
        Assert-That (@($rLag.Json.libraries | Where-Object componentId -eq 'nuget:Sza.UnusedKit').Count -eq 0) 'LagOnly must exclude 0-usage libs'
    }

    Run-Case '7 empty/uncomparable versions and exit 2 error paths' {
        $r = Invoke-LagJson @{ LibraryRoot = $lib; PublishedIndex = @($pubIdxJsonl) }
        $core = @($r.Json.libraries | Where-Object componentId -eq 'gradle:com.sza.core:core-exchange')[0]
        $mB = @($core.usages | Where-Object projectKey -eq 'mob-b')[0]
        $mC = @($core.usages | Where-Object projectKey -eq 'mob-c')[0]
        Assert-That ($mB.status -eq 'unknown-pinned' -and $mC.status -eq 'uncomparable') "unexpected statuses: $($mB.status), $($mC.status)"

        $e1 = Invoke-Lag @{ LibraryRoot = (Join-Path $scratch 'missing') }
        Assert-That ($e1.Exit -eq 2) "missing catalog expected exit 2, got $($e1.Exit)"
        $e2 = Invoke-Lag @{ LibraryRoot = $lib; PublishedIndex = @((Join-Path $scratch 'nope.json')) }
        Assert-That ($e2.Exit -eq 2) "missing index expected exit 2, got $($e2.Exit)"
        $e3 = Invoke-Lag @{ LibraryRoot = $lib; OlderThan = 'not-a-version' }
        Assert-That ($e3.Exit -eq 2) "bad OlderThan expected exit 2, got $($e3.Exit)"
    }
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "library-version-lag: $passed of $run passed"
if ($failed -gt 0) { exit 1 }
exit 0
