#requires -Version 7.0
<#
.SYNOPSIS
    Fast offline fixture tests for forum thread watcher outreach registry integration (CANONR-0597).

.DESCRIPTION
    Exercises forum-* channel and thread-ledger ingestion, idempotent persistence, manual-record
    preservation, unavailable/access-restricted classification, and DryRun in a throwaway folder.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
. (Join-Path $repoRoot 'tools\forum-thread-watcher.ps1')
. (Join-Path $repoRoot 'tools\harness\outreach\_storage.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ftw-reg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force
try {
    $channelsPath = Join-Path $scratch 'channels.json'
    $ledgerPath = Join-Path $scratch 'THREADS_LEDGER.md'
    $channelsJson = @'
{"schema":"1","packages":[{"id":"alpha"}],"channels":[
  {"key":"forum-ruboard","channel":"url","package":"alpha","url":"https://forum.ru-board.com/topic.cgi?forum=5&topic=51870"},
  {"key":"forum-not-configured","channel":"url"},
  {"key":"github","channel":"github","repo":"owner/repo"}
]}
'@
    $ledger = @'
# Thread ledger
| Product | Target 4PDA Section | Thread URL | State |
| --- | --- | --- | --- |
| Beta | `showforum=550` | `https://4pda.to/forum/index.php?showtopic=1120883` | Live |
'@
    [IO.File]::WriteAllText($channelsPath, $channelsJson, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($ledgerPath, $ledger, [Text.UTF8Encoding]::new($false))

    Run-Case 'forum-* channels and THREADS_LEDGER merge into the registry' {
        $registryPath = Join-Path $scratch 'outreach-registry.json'
        $statePath = Join-Path $scratch 'forum-state.json'
        $result = Invoke-ForumThreadWatcher -ChannelsJsonPath @($channelsPath) -LedgerPath @($ledgerPath) `
            -OutreachRegistryPath $registryPath -StatePath $statePath -Offline
        Assert-That ($result.exitCode -eq 0) "Expected exit 0, got $($result.exitCode): $($result.outreachRegistry.error)"
        Assert-That ($result.threadCount -eq 2) "Expected 2 threads, got $($result.threadCount)"
        $store = Read-OutreachStore -Path $registryPath
        Assert-That ($store.records.Count -eq 2) "Expected 2 registry records, got $($store.records.Count)"
        Assert-That (@($store.records | Where-Object { $_.sourceId.platform -eq 'forum-ruboard' -and $_.sourceId.externalId -eq 'ruboard:5:51870' }).Count -eq 1) 'Forum channel identity was not preserved'
        Assert-That (@($store.records | Where-Object { $_.sourceId.platform -eq 'forum-4pda' -and $_.sourceId.externalId -eq '4pda:1120883' }).Count -eq 1) 'Ledger thread was not mapped'
        Assert-That (@($store.records | Where-Object { $_.state -eq 'access-restricted' }).Count -eq 2) 'Offline status was not recorded explicitly'
    }

    Run-Case 'repeat observations remain deduplicated' {
        $registryPath = Join-Path $scratch 'outreach-registry.json'
        $result = Invoke-ForumThreadWatcher -ChannelsJsonPath @($channelsPath) -LedgerPath @($ledgerPath) `
            -OutreachRegistryPath $registryPath -StatePath (Join-Path $scratch 'repeat-state.json') -Offline
        Assert-That ($result.exitCode -eq 0) "Expected exit 0, got $($result.exitCode)"
        $store = Read-OutreachStore -Path $registryPath
        Assert-That ($store.records.Count -eq 2) "Repeat run created duplicates: $($store.records.Count)"
    }

    Run-Case 'CLI emits registry summary and persists forum channel observations' {
        $registryPath = Join-Path $scratch 'cli-registry.json'
        $raw = & pwsh -NoProfile -File (Join-Path $repoRoot 'tools\forum-thread-watcher.ps1') `
            -ChannelsJsonPath $channelsPath -OutreachRegistryPath $registryPath -StatePath (Join-Path $scratch 'cli-state.json') -Offline -Json
        Assert-That ($LASTEXITCODE -eq 0) "Expected CLI exit 0, got $LASTEXITCODE"
        $summary = ($raw -join "`n") | ConvertFrom-Json -Depth 16
        Assert-That ($summary.outreachRegistry.enabled -eq $true -and $summary.outreachRegistry.merged -eq 1) 'CLI registry summary does not report the merged forum thread'
        Assert-That ((Read-OutreachStore -Path $registryPath).records.Count -eq 1) 'CLI did not persist its forum record'
    }

    Run-Case 'manual records survive automated offline observations' {
        $registryPath = Join-Path $scratch 'manual-registry.json'
        $store = Read-OutreachStore -Path $registryPath
        $manualAt = [DateTimeOffset]::UtcNow.AddSeconds(-5).ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        $manual = [ordered]@{
            schema = '1'; kind = 'forum-thread'
            sourceId = [ordered]@{ platform = 'forum-4pda'; kind = 'forum-thread'; externalId = '4pda:1120883' }
            product = 'Beta'; state = 'published'; observedAt = $manualAt; updatedAt = $manualAt
            provenance = [ordered]@{ method = 'manual'; actor = 'owner' }; note = 'Owner verified publication'
        }
        $merge = Merge-OutreachRegistryRecord -Store $store -Record $manual
        Assert-That ($merge.ok -and $merge.action -eq 'inserted') "Could not insert manual fixture (action=$($merge.action)): $($merge.errors -join '; ')"
        Write-OutreachStore -Store $store -Path $registryPath
        $null = Invoke-ForumThreadWatcher -ChannelsJsonPath @($channelsPath) -LedgerPath @($ledgerPath) `
            -OutreachRegistryPath $registryPath -StatePath (Join-Path $scratch 'manual-state.json') -Offline
        $after = Read-OutreachStore -Path $registryPath
        $record = @($after.records | Where-Object { $_.sourceId.externalId -eq '4pda:1120883' })[0]
        Assert-That ($record.state -eq 'published' -and $record.note -eq 'Owner verified publication' -and $record.provenance.method -eq 'manual' -and $record.url -eq 'https://4pda.to/forum/index.php?showtopic=1120883') 'Automated observation overwrote manual fields or did not enrich missing url'
    }

    Run-Case 'HTTP gates are restricted and transport errors are unavailable' {
        $records = @(ConvertTo-FtwOutreachRecords -ObservedAt '2026-12-20T12:00:00Z' -Items @(
            [pscustomobject]@{ id = '4pda:1'; venueKind = '4pda'; venue = ''; state = 'error'; detail = 'HTTP 403'; product = 'alpha'; url = 'https://4pda.to/forum/index.php?showtopic=1' },
            [pscustomobject]@{ id = 'reddit:sub:2'; venueKind = 'reddit'; venue = ''; state = 'not-checked'; detail = 'HTTP 429 (rate limit)'; product = 'alpha'; url = 'https://reddit.com/r/sub/comments/2/' },
            [pscustomobject]@{ id = 'devto:user/post'; venueKind = 'devto'; venue = ''; state = 'error'; detail = 'network failure'; product = 'alpha'; url = 'https://dev.to/user/post' }
        ))
        Assert-That ($records.Count -eq 3) "Expected 3 records, got $($records.Count)"
        Assert-That (@($records | Where-Object { $_.state -eq 'access-restricted' }).Count -eq 2) 'HTTP gate states were not mapped to access-restricted'
        Assert-That (@($records | Where-Object { $_.state -eq 'unavailable' }).Count -eq 1) 'Transport failure was not mapped to unavailable'
    }

    Run-Case 'DryRun does not create or alter the registry' {
        $registryPath = Join-Path $scratch 'dry-run-registry.json'
        $result = Invoke-ForumThreadWatcher -ChannelsJsonPath @($channelsPath) -LedgerPath @($ledgerPath) `
            -OutreachRegistryPath $registryPath -StatePath (Join-Path $scratch 'dry-run-state.json') -Offline -DryRun
        Assert-That ($result.exitCode -eq 0 -and $result.dryRun) 'DryRun did not complete successfully'
        Assert-That (-not (Test-Path -LiteralPath $registryPath)) 'DryRun wrote the registry'
    }
}
finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "forum-thread-watcher-registry: $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
