#requires -Version 7.0
<# Fast offline fixtures for CANONR-0596 store-watch registry integration. #>
[CmdletBinding()]
param([switch] $KeepScratch)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$watchPath = Join-Path $repoRoot 'tools\store-watch.ps1'
. $watchPath
$passed = 0
$failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" }
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sw-reg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null
try {
    $registryPath = Join-Path $scratch 'registry.json'
    $sourcesPath = Join-Path $scratch 'sources.json'
    $sources = @{ sources = @(@{ platform = 'play'; kind = 'review'; externalId = 'play:app'; product = 'app' }) }
    $sources | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $sourcesPath -Encoding utf8
    $item = [pscustomobject]@{ id='play:app'; kind='play'; package='app'; repo='repo'; state='ok'; detail='reviews=2'; averageRating=4.5; ratingCount=8; reviewCount=2; unrepliedCount=1 }

    Run-Case 'maps declarations to a stable review record with aggregate details' {
        $records = @(ConvertTo-SwOutreachRecords -Items @($item) -ObservedAt '2026-12-20T12:00:00Z')
        Assert-That ($records.Count -eq 1) 'expected one channel record'
        Assert-That ($records[0].sourceId.externalId -eq 'play:app' -and $records[0].rating.count -eq 8) 'stable identity or rating details missing'
        $result = Sync-SwOutreachRegistry -Records $records -RegistryPath $registryPath -SourcesPath $sourcesPath
        Assert-That ($result.merged -eq 1 -and -not $result.error) 'record merge failed'
    }
    Run-Case 'repeat merge is idempotent and preserves manual records' {
        . (Join-Path $repoRoot 'tools\harness\outreach\_storage.ps1')
        $store = Read-OutreachStore -Path $registryPath
        $manual = [ordered]@{ schema='1'; kind='review'; sourceId=[ordered]@{platform='play';kind='review';externalId='manual:1'}; product='app'; state='discovered'; observedAt='2026-12-20T12:00:00Z'; provenance=[ordered]@{actor='owner';method='manual'}; note='keep' }
        $null = Merge-OutreachRegistryRecord -Store $store -Record $manual
        Write-OutreachStore -Store $store -Path $registryPath
        $records = @(ConvertTo-SwOutreachRecords -Items @($item) -ObservedAt '2026-12-20T12:01:00Z')
        $null = Sync-SwOutreachRegistry -Records $records -RegistryPath $registryPath -SourcesPath $sourcesPath
        $null = Sync-SwOutreachRegistry -Records $records -RegistryPath $registryPath -SourcesPath $sourcesPath
        $read = Read-OutreachStore -Path $registryPath
        Assert-That (@($read.records).Count -eq 2) 'duplicate records appeared or manual record disappeared'
        Assert-That (@($read.records | Where-Object { $_.note -eq 'keep' }).Count -eq 1) 'manual record was not preserved'
    }
    Run-Case 'access-restricted and unavailable results retain explicit states' {
        $items = @(
            [pscustomobject]@{ id='play:403'; kind='play'; package='app'; state='error'; detail='HTTP 403 Forbidden' },
            [pscustomobject]@{ id='play:429'; kind='play'; package='app'; state='error'; detail='HTTP 429 Too Many Requests' },
            [pscustomobject]@{ id='play:net'; kind='play'; package='app'; state='error'; detail='network timeout' }
        )
        $records = @(ConvertTo-SwOutreachRecords -Items $items -ObservedAt '2026-12-20T12:00:00Z')
        Assert-That ([bool]($records[0].state -eq 'access-restricted')) '403 not access-restricted'
        Assert-That ([bool]($records[1].state -eq 'unavailable' -and $records[2].state -eq 'unavailable')) '429/network not unavailable'
        $ignored = @(ConvertTo-SwOutreachRecords -Items @([pscustomobject]@{id='p';kind='play';state='offline'},[pscustomobject]@{id='m';kind='msstore';state='needs-chrome'}) -ObservedAt '2026-12-20T12:00:00Z')
        Assert-That ($ignored.Count -eq 0) 'offline or needs-chrome emitted as activity'
    }
    Run-Case 'dry run does not create or modify registry' {
        $dryPath = Join-Path $scratch 'dry.json'
        $records = @(ConvertTo-SwOutreachRecords -Items @($item) -ObservedAt '2026-12-20T12:00:00Z')
        $result = Sync-SwOutreachRegistry -Records $records -RegistryPath $dryPath -SourcesPath $sourcesPath -DryRun
        Assert-That (-not (Test-Path -LiteralPath $dryPath) -and $result.merged -eq 1) 'dry run wrote or failed to compute'
    }
    Run-Case 'undeclared source and missing declarations surface errors' {
        $badPath = Join-Path $scratch 'bad.json'
        $result = Sync-SwOutreachRegistry -Records @(ConvertTo-SwOutreachRecords -Items @($item) -ObservedAt '2026-12-20T12:00:00Z') -RegistryPath $badPath -SourcesPath (Join-Path $scratch 'missing.json')
        Assert-That ([bool]$result.error) 'missing source declaration file was hidden'
        $empty = Sync-SwOutreachRegistry -Records @() -RegistryPath $badPath -SourcesPath $sourcesPath
        Assert-That (-not $empty.error) 'network/HTTP state errors must not be confused with registry storage errors'
    }
    Write-Output "store-watch-registry: $passed passed, $failed failed"
    if ($failed -gt 0) { exit 1 }
} finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
