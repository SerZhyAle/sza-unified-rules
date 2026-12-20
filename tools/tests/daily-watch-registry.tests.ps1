#requires -Version 7.0
<#
.SYNOPSIS
    Fast offline fixture tests for tools/daily-watch.ps1 outreach registry integration (CANONR-0595).

.DESCRIPTION
    Cases (all offline, scratch directory under system temp):
      1. Ingests portfolio source declarations and daily-watch findings into OUTREACH-REGISTRY 0.1.
      2. Idempotent repeat run produces no duplicate records.
      3. Preserves manually entered records across automated daily-watch runs.
      4. Explicitly records unavailable / access-restricted sources without collapsing to zero activity.
      5. -DryRun computes registry summary without creating or modifying the registry file.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$dailyWatchScript = Join-Path $repoRoot 'tools\daily-watch.ps1'
$storageLib = Join-Path $repoRoot 'tools\harness\outreach\_storage.ps1'
. $storageLib

$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$passed = 0
$failed = 0

function Assert-That([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string] $Name, [scriptblock] $Body) {
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('dw-reg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch -Force | Out-Null

try {
    $storeStatePath = Join-Path $scratch 'store-watch-state.json'
    $forumStatePath = Join-Path $scratch 'forum-threads-state.json'
    $dwStatePath = Join-Path $scratch 'daily-watch-state.json'
    $runRecordPath = Join-Path $scratch 'daily-watch-run.json'
    $registryPath = Join-Path $scratch 'outreach-registry.json'
    $sourcesPath = Join-Path $scratch 'outreach-sources.json'

    $channelsPath = Join-Path $scratch 'channels.json'
    $channelsJson = @'
{
  "schema": "1",
  "packages": [{ "id": "app", "title": "App" }],
  "channels": [
    { "key": "play-app", "channel": "play", "package": "app", "id": "com.example.app", "track": "production" }
  ]
}
'@
    [IO.File]::WriteAllText($channelsPath, $channelsJson, [Text.UTF8Encoding]::new($false))

    $sourcesJson = @'
{
  "sources": [
    { "platform": "play", "kind": "review", "externalId": "com.example.app:rev-1", "product": "com.example.app" },
    { "platform": "msstore", "kind": "review", "externalId": "9AAA1111BBBB:store-watch", "product": "9AAA1111BBBB" }
  ]
}
'@
    [IO.File]::WriteAllText($sourcesPath, $sourcesJson, [Text.UTF8Encoding]::new($false))

    $chromeSnapPath = Join-Path $scratch 'chrome-snapshot.json'
    $chromeSnapJson = @'
{
  "capturedAt": "2026-12-20T08:00:00Z",
  "play": {
    "com.example.app": {
      "reviews": [
        { "reviewId": "rev-1", "author": "User A", "rating": 5, "text": "Great app", "replied": false }
      ]
    }
  }
}
'@
    [IO.File]::WriteAllText($chromeSnapPath, $chromeSnapJson, [Text.UTF8Encoding]::new($false))

    $forumStateJson = @'
{
  "checkedAt": "2026-12-20T08:00:00Z",
  "items": [
    {
      "id": "t3_abc123",
      "platform": "reddit",
      "product": "sample-app",
      "status": "ok",
      "title": "Release discussion",
      "url": "https://example.test/r/app/t3_abc123"
    }
  ]
}
'@
    [IO.File]::WriteAllText($forumStatePath, $forumStateJson, [Text.UTF8Encoding]::new($false))

    Run-Case 'Ingests source declarations and findings into OUTREACH-REGISTRY 0.1' {
        $out = & $pwshExe -NoProfile -File $dailyWatchScript `
            -Offline -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -SkipConsolePass `
            -StoreChannelsJsonPath $channelsPath `
            -StoreChromeSnapshotPath $chromeSnapPath `
            -StoreStatePath $storeStatePath `
            -ForumStatePath $forumStatePath `
            -StatePath $dwStatePath `
            -RunRecordPath $runRecordPath `
            -OutreachRegistryPath $registryPath `
            -OutreachSourcesPath $sourcesPath `
            -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected exit 0, got $LASTEXITCODE"
        Assert-That (Test-Path -LiteralPath $registryPath) 'Registry file was not created'
        $parsed = ($out -join "`n") | ConvertFrom-Json -Depth 16
        Assert-That ($parsed.outreachRegistry.enabled -eq $true) 'outreachRegistry.enabled should be true'
        Assert-That ($parsed.outreachRegistry.rejected -eq 0) "Expected 0 rejected records, got $($parsed.outreachRegistry.rejected)"
    }

    Run-Case 'Idempotent repeat run produces no duplicate records' {
        $before = Read-OutreachStore -Path $registryPath
        $beforeCount = @($before['records']).Count
        $out = & $pwshExe -NoProfile -File $dailyWatchScript `
            -Offline -SkipStoreWatch -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -SkipConsolePass `
            -StoreStatePath $storeStatePath `
            -ForumStatePath $forumStatePath `
            -StatePath $dwStatePath `
            -RunRecordPath $runRecordPath `
            -OutreachRegistryPath $registryPath `
            -OutreachSourcesPath $sourcesPath `
            -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected exit 0, got $LASTEXITCODE"
        $after = Read-OutreachStore -Path $registryPath
        $afterCount = @($after['records']).Count
        Assert-That ($afterCount -eq $beforeCount) "Record count changed on repeat run: $beforeCount -> $afterCount"
    }

    Run-Case 'Preserves manual records across automated daily-watch runs' {
        $store = Read-OutreachStore -Path $registryPath
        $manualRec = [ordered]@{
            schema     = '1'
            kind       = 'forum-thread'
            sourceId   = [ordered]@{ platform = 'reddit'; kind = 'forum-thread'; externalId = 'owner-note-1' }
            product    = 'sample-app'
            state      = 'published'
            observedAt = '2026-12-20T09:00:00Z'
            updatedAt  = '2026-12-20T09:00:00Z'
            provenance = [ordered]@{ method = 'manual'; actor = 'owner' }
            note       = 'Owner replied manually'
        }
        $mRes = Merge-OutreachRegistryRecord -Store $store -Record $manualRec
        Assert-That ($mRes.ok) "Manual record merge failed: $($mRes.errors -join '; ')"
        Write-OutreachStore -Store $store -Path $registryPath

        $null = & $pwshExe -NoProfile -File $dailyWatchScript `
            -Offline -SkipStoreWatch -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -SkipConsolePass `
            -StoreStatePath $storeStatePath `
            -ForumStatePath $forumStatePath `
            -StatePath $dwStatePath `
            -RunRecordPath $runRecordPath `
            -OutreachRegistryPath $registryPath `
            -OutreachSourcesPath $sourcesPath `
            -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected exit 0, got $LASTEXITCODE"

        $after = Read-OutreachStore -Path $registryPath
        $found = @($after['records'] | Where-Object { $_.sourceId.externalId -eq 'owner-note-1' })
        Assert-That ($found.Count -eq 1) 'Manual record was not preserved'
        Assert-That ($found[0].note -eq 'Owner replied manually') 'Manual record note was altered'
    }

    Run-Case 'Explicitly tracks access-restricted and unavailable sources' {
        $store = Read-OutreachStore -Path $registryPath
        $unavailRec = [ordered]@{
            schema     = '1'
            kind       = 'review'
            sourceId   = [ordered]@{ platform = 'msstore'; kind = 'review'; externalId = '9AAA1111BBBB:store-watch' }
            product    = '9AAA1111BBBB'
            state      = 'access-restricted'
            observedAt = '2026-12-20T08:00:00Z'
            updatedAt  = '2026-12-20T08:00:00Z'
            provenance = [ordered]@{ method = 'daily-watch'; actor = 'daily-watch.ps1' }
            note       = 'HTTP 403'
        }
        $uRes = Merge-OutreachRegistryRecord -Store $store -Record $unavailRec
        Assert-That ($uRes.ok) "Unavailable record merge failed: $($uRes.errors -join '; ')"
        $summary = Get-OutreachStoreSummary -Store $store
        Assert-That ($summary.accessRestrictedCount -ge 1) "Expected accessRestrictedCount >= 1, got $($summary.accessRestrictedCount)"
        Assert-That ($summary.hasUnverifiedSources -eq $true) 'Expected hasUnverifiedSources to be true'
    }

    Run-Case 'DryRun computes registry summary without creating registry file' {
        $dryRegPath = Join-Path $scratch 'dryrun-registry.json'
        $out = & $pwshExe -NoProfile -File $dailyWatchScript `
            -Offline -DryRun -SkipStoreWatch -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -SkipConsolePass `
            -StoreStatePath $storeStatePath `
            -ForumStatePath $forumStatePath `
            -StatePath $dwStatePath `
            -RunRecordPath $runRecordPath `
            -OutreachRegistryPath $dryRegPath `
            -OutreachSourcesPath $sourcesPath `
            -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected exit 0, got $LASTEXITCODE"
        Assert-That (-not (Test-Path -LiteralPath $dryRegPath)) 'DryRun must not create registry file'
        $parsed = ($out -join "`n") | ConvertFrom-Json -Depth 16
        Assert-That ($parsed.outreachRegistry.dryRun -eq $true) 'outreachRegistry.dryRun should be true'
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Total: $($passed + $failed)  Passed: $passed  Failed: $failed"
if ($failed -gt 0) { exit 1 }
exit 0
