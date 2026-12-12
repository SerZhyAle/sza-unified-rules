#requires -Version 7.0
<#
.SYNOPSIS
    Read-only monitor for store reviews, ratings, and crash/ANR error issues across portfolio products.

.DESCRIPTION
    Discovers store channels (Google Play, Microsoft Store, VS Code Marketplace, Chrome Web Store,
    Edge Add-ons) from release ledgers (`channels.json`), deduplicates shared app/store identifiers
    (for example internal and production tracks of one Play applicationId), queries read-only APIs,
    merges optional attended Chrome snapshots for gated store consoles, persists state only when
    changed, and emits typed alerts for new/unreplied reviews, crash/ANR issues, and rating shifts.

    Exit codes:
      0 - completed with zero probe errors (or -Help printed).
      1 - one or more channels returned a network/5xx/unexpected error.
      2 - invalid arguments, missing explicit input file, or zero store channels discovered.

.PARAMETER UsePqRegistry
    Discover store channels from every repository registered in the portfolio registry (`repos.json`).

.PARAMETER ChannelsJsonPath
    One or more explicit paths to `channels.json` files (used standalone or in offline tests).

.PARAMETER StatePath
    Path to the persisted JSON state snapshot (default: store-watch-state.json in current directory).

.PARAMETER ChromeSnapshotPath
    Optional JSON file of attended signed-in Chrome observations for gated consoles (Partner Center,
    Chrome Web Store, Edge Add-ons).

.PARAMETER TimeoutSec
    HTTP request timeout in seconds (default: 15).

.PARAMETER Offline
    Skip live HTTP/API calls (classify channels as offline/needs-chrome unless overridden by ChromeSnapshotPath).

.PARAMETER DryRun
    Compute results without writing StatePath.

.PARAMETER Quiet
    Suppress console output when nothing changed and there are no alerts.

.PARAMETER Json
    Emit a single JSON summary object.

.PARAMETER Help
    Print help text and exit 0.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch] $UsePqRegistry,
    [string[]] $ChannelsJsonPath = @(),
    [string] $StatePath = (Join-Path (Get-Location).Path 'store-watch-state.json'),
    [string] $ChromeSnapshotPath = '',
    [int] $TimeoutSec = 15,
    [switch] $Offline,
    [switch] $DryRun,
    [switch] $Quiet,
    [switch] $Json,
    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Help) {
    Get-Help $PSCommandPath -Detailed
    exit 0
}

if ($TimeoutSec -lt 1) {
    Write-Error 'TimeoutSec must be at least 1.' -ErrorAction Continue
    exit 2
}

$script:SwToolsDir = Split-Path -Parent $PSCommandPath
$script:SwReleasesLib = Join-Path $script:SwToolsDir 'harness/releases/_lib.ps1'
$script:SwReleasesProbes = Join-Path $script:SwToolsDir 'harness/releases/_probes.ps1'
$script:SwPortfolioPaths = Join-Path $script:SwToolsDir 'harness/portfolio/lib/paths.ps1'
$script:SwPortfolioRegistry = Join-Path $script:SwToolsDir 'harness/portfolio/lib/registry.ps1'

. $script:SwReleasesLib
. $script:SwReleasesProbes

$script:SwStoreKinds = @('play', 'msstore', 'vscode', 'chrome', 'edge')
$script:SwTokenCache = @{}

function Get-SwProp {
    param(
        [AllowNull()] $Obj,
        [Parameter(Mandatory)][string] $Name,
        $Default = $null
    )
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function ConvertTo-SwSnippet {
    param(
        [AllowNull()][string] $Text,
        [int] $MaxLen = 160
    )
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $flat = (($Text -replace '[\r\n\t]+', ' ') -replace '\s{2,}', ' ').Trim()
    if ($flat.Length -le $MaxLen) { return $flat }
    return ($flat.Substring(0, $MaxLen - 2).TrimEnd() + '..')
}

function Get-SwChannelTargetId {
    param(
        [Parameter(Mandatory)][string] $Kind,
        [Parameter(Mandatory)] $Spec
    )
    switch ($Kind) {
        'msstore' {
            $id = [string](Get-SwProp $Spec 'storeId' '')
            if (-not $id) { $id = [string](Get-SwProp $Spec 'id' '') }
            return $id.Trim()
        }
        default {
            $id = [string](Get-SwProp $Spec 'id' '')
            if (-not $id) { $id = [string](Get-SwProp $Spec 'storeId' '') }
            if (-not $id) { $id = [string](Get-SwProp $Spec 'url' '') }
            return $id.Trim()
        }
    }
}

function Get-SwDiscoveredChannels {
    param(
        [switch] $FromRegistry,
        [string[]] $ExplicitChannelsFiles = @()
    )

    $byId = [ordered]@{}

    $addChannelsFromDir = {
        param([string] $RepoKey, [string] $LedgerDir)
        $chFile = Join-Path $LedgerDir 'channels.json'
        if (-not [IO.File]::Exists($chFile)) { return }
        $parsed = Read-RlChannels $LedgerDir
        foreach ($c in @($parsed.channels)) {
            $kind = [string]$c.kind
            if ($script:SwStoreKinds -cnotcontains $kind) { continue }
            $targetId = Get-SwChannelTargetId -Kind $kind -Spec $c.spec
            if ([string]::IsNullOrWhiteSpace($targetId)) { continue }
            $canonicalId = "${kind}:${targetId}"
            if ($byId.Contains($canonicalId)) {
                $existing = $byId[$canonicalId]
                if ($existing.channelKeys -notcontains [string]$c.key) {
                    $existing.channelKeys = [string[]]@($existing.channelKeys + [string]$c.key)
                }
                continue
            }
            $byId[$canonicalId] = [ordered]@{
                id          = $canonicalId
                kind        = $kind
                targetId    = $targetId
                repo        = $RepoKey
                package     = [string]$c.package
                title       = [string]$c.title
                url         = [string](Get-SwProp $c.spec 'url' '')
                channelKeys = [string[]]@([string]$c.key)
            }
        }
    }

    if ($FromRegistry) {
        if (-not [IO.File]::Exists($script:SwPortfolioPaths) -or -not [IO.File]::Exists($script:SwPortfolioRegistry)) {
            throw 'store-watch: portfolio registry libraries not found beside tools/harness/portfolio/lib'
        }
        . $script:SwPortfolioPaths
        . $script:SwPortfolioRegistry
        $regPath = Get-PqPath -Kind registry
        if (-not [IO.File]::Exists($regPath)) {
            throw "store-watch: portfolio registry not found at $regPath"
        }
        $registry = ConvertFrom-RlJson ([IO.File]::ReadAllText($regPath, [Text.UTF8Encoding]::new($false)))
        foreach ($repo in @(Get-SwProp $registry 'repos' @())) {
            $repoKey = [string](Get-SwProp $repo 'key' '')
            $repoPath = [string](Get-SwProp $repo 'path' '')
            if (-not $repoKey -or -not $repoPath -or -not [IO.Directory]::Exists($repoPath)) { continue }
            try {
                $dir = Resolve-RlDirForRepo $repoPath
                if ([IO.Directory]::Exists($dir)) {
                    & $addChannelsFromDir $repoKey $dir
                }
            } catch {
                Write-Verbose "store-watch: skipping ${repoKey}: $($_.Exception.Message)"
            }
        }
    }

    foreach ($cf in @($ExplicitChannelsFiles)) {
        if ([string]::IsNullOrWhiteSpace($cf)) { continue }
        if (-not (Test-Path -LiteralPath $cf -PathType Leaf)) {
            throw "store-watch: channels file not found: $cf"
        }
        $full = [IO.Path]::GetFullPath($cf)
        $dir = Split-Path -Parent $full
        $repoName = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent $dir))
        if (-not $repoName) { $repoName = Split-Path -Leaf $dir }
        & $addChannelsFromDir $repoName $dir
    }

    return [object[]]@($byId.Values | ForEach-Object { [pscustomobject]$_ })
}

# ---- Pure response parsers (offline-testable) ----

function ConvertFrom-SwPlayReviews {
    param([AllowNull()] $Response)
    $rawReviews = @(Get-SwProp $Response 'reviews' @() | Where-Object { $null -ne $_ })
    $items = [System.Collections.Generic.List[object]]::new()
    $unreplied = 0
    $ratingSum = 0.0
    $ratingCount = 0
    $latestId = ''
    $latestAt = ''

    foreach ($rev in $rawReviews) {
        $revId = [string](Get-SwProp $rev 'reviewId' '')
        $author = [string](Get-SwProp $rev 'authorName' '')
        $comments = @(Get-SwProp $rev 'comments' @())
        $userComment = $null
        $devComment = $null
        foreach ($cm in $comments) {
            if ($null -ne (Get-SwProp $cm 'userComment' $null)) { $userComment = Get-SwProp $cm 'userComment' }
            if ($null -ne (Get-SwProp $cm 'developerComment' $null)) { $devComment = Get-SwProp $cm 'developerComment' }
        }
        $stars = 0
        $text = ''
        $modSec = ''
        if ($null -ne $userComment) {
            $sVal = Get-SwProp $userComment 'starRating' 0
            if ($null -ne $sVal) { $stars = [int]$sVal }
            $text = ConvertTo-SwSnippet ([string](Get-SwProp $userComment 'text' ''))
            $lm = Get-SwProp $userComment 'lastModified' $null
            if ($null -ne $lm) {
                $secs = [string](Get-SwProp $lm 'seconds' '')
                if ($secs -match '^\d+$') {
                    $modSec = [DateTimeOffset]::FromUnixTimeSeconds([int64]$secs).ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
                }
            }
        }
        $hasReply = ($null -ne $devComment)
        if (-not $hasReply) { $unreplied++ }
        if ($stars -gt 0) { $ratingSum += $stars; $ratingCount++ }
        if (-not $latestId -and $revId) { $latestId = $revId; $latestAt = $modSec }
        $items.Add([pscustomobject]@{
            reviewId     = $revId
            author       = $author
            starRating   = $stars
            hasReply     = $hasReply
            lastModified = $modSec
            snippet      = $text
        })
    }

    $avg = if ($ratingCount -gt 0) { [Math]::Round($ratingSum / $ratingCount, 2) } else { $null }
    return [pscustomobject]@{
        reviewCount    = $items.Count
        unrepliedCount = $unreplied
        averageRating  = $avg
        latestReviewId = $latestId
        latestReviewAt = $latestAt
        reviews        = [object[]]$items.ToArray()
    }
}

function ConvertFrom-SwPlayErrorIssues {
    param([AllowNull()] $Response)
    $rawIssues = @(Get-SwProp $Response 'errorIssues' @() | Where-Object { $null -ne $_ })
    $items = [System.Collections.Generic.List[object]]::new()
    $crashCount = 0
    $anrCount = 0
    $totalEvents = [int64]0
    $totalUsers = [int64]0

    foreach ($iss in $rawIssues) {
        $name = [string](Get-SwProp $iss 'name' '')
        $issueId = if ($name -match '/errorIssues/([^/]+)$') { $Matches[1] } else { $name }
        $type = ([string](Get-SwProp $iss 'type' '')).ToUpperInvariant()
        if ($type -eq 'CRASH') { $crashCount++ }
        elseif ($type -eq 'ANR') { $anrCount++ }
        $cause = ConvertTo-SwSnippet ([string](Get-SwProp $iss 'cause' '')) 120
        $location = ConvertTo-SwSnippet ([string](Get-SwProp $iss 'location' '')) 120
        $events = [int64](Get-SwProp $iss 'errorReportCount' 0)
        $users = [int64](Get-SwProp $iss 'distinctUsers' 0)
        $totalEvents += $events
        $totalUsers += $users
        $lastVerObj = Get-SwProp $iss 'lastAppVersion' $null
        $lastVer = if ($null -ne $lastVerObj) { [string](Get-SwProp $lastVerObj 'versionCode' '') } else { '' }
        $items.Add([pscustomobject]@{
            issueId          = $issueId
            type             = $type
            cause            = $cause
            location         = $location
            errorReportCount = $events
            distinctUsers    = $users
            lastVersionCode  = $lastVer
        })
    }

    return [pscustomobject]@{
        errorIssueCount  = $items.Count
        crashIssueCount  = $crashCount
        anrIssueCount    = $anrCount
        totalErrorEvents = $totalEvents
        affectedUsers    = $totalUsers
        issues           = [object[]]$items.ToArray()
    }
}

function ConvertFrom-SwMsStoreCatalog {
    param([AllowNull()] $Response)
    $products = @(Get-SwProp $Response 'Products' @() | Where-Object { $null -ne $_ })
    if ($products.Count -eq 0) {
        return [pscustomobject]@{ ok = $false; reason = 'product not returned by Display Catalog'; averageRating = $null; ratingCount = 0 }
    }
    $marketProps = @(Get-SwProp $products[0] 'MarketProperties' @() | Where-Object { $null -ne $_ })
    $usage = @()
    if ($marketProps.Count -gt 0) {
        $usage = @(Get-SwProp $marketProps[0] 'UsageData' @() | Where-Object { $null -ne $_ })
    }
    $allTime = @($usage | Where-Object { [string](Get-SwProp $_ 'AggregateTimeSpan' '') -eq 'AllTime' } | Select-Object -First 1)
    if ($allTime.Count -eq 0 -and $usage.Count -gt 0) { $allTime = @($usage[0]) }
    $avg = $null
    $cnt = 0
    if ($allTime.Count -gt 0) {
        $avgVal = Get-SwProp $allTime[0] 'AverageRating' $null
        if ($null -ne $avgVal) { $avg = [Math]::Round([double]$avgVal, 2) }
        $cntVal = Get-SwProp $allTime[0] 'RatingCount' 0
        if ($null -ne $cntVal) { $cnt = [int]$cntVal }
    }
    return [pscustomobject]@{ ok = $true; reason = ''; averageRating = $avg; ratingCount = $cnt }
}

function ConvertFrom-SwVsCodeGallery {
    param([AllowNull()] $Response)
    $results = @(Get-SwProp $Response 'results' @() | Where-Object { $null -ne $_ })
    if ($results.Count -eq 0) {
        return [pscustomobject]@{ ok = $false; reason = 'empty gallery results'; averageRating = $null; ratingCount = 0; installs = 0; downloads = 0 }
    }
    $exts = @(Get-SwProp $results[0] 'extensions' @() | Where-Object { $null -ne $_ })
    if ($exts.Count -eq 0) {
        return [pscustomobject]@{ ok = $false; reason = 'extension not found in gallery'; averageRating = $null; ratingCount = 0; installs = 0; downloads = 0 }
    }
    $stats = @(Get-SwProp $exts[0] 'statistics' @() | Where-Object { $null -ne $_ })
    $map = @{}
    foreach ($s in $stats) {
        $n = ([string](Get-SwProp $s 'statisticName' '')).ToLowerInvariant()
        if ($n) { $map[$n] = [double](Get-SwProp $s 'value' 0) }
    }
    $avg = $null
    if ($map.ContainsKey('averagerating')) { $avg = [Math]::Round($map['averagerating'], 2) }
    elseif ($map.ContainsKey('weightedrating')) { $avg = [Math]::Round($map['weightedrating'], 2) }
    $rc = if ($map.ContainsKey('ratingcount')) { [int]$map['ratingcount'] } else { 0 }
    $inst = if ($map.ContainsKey('install')) { [int]$map['install'] } else { 0 }
    $dl = if ($map.ContainsKey('downloadcount')) { [int]$map['downloadcount'] } else { 0 }
    return [pscustomobject]@{ ok = $true; reason = ''; averageRating = $avg; ratingCount = $rc; installs = $inst; downloads = $dl }
}

# ---- Live channel probes ----

function Get-SwCachedPlayToken {
    param([Parameter(Mandatory)][string] $Scope)
    if ($script:SwTokenCache.ContainsKey($Scope)) { return $script:SwTokenCache[$Scope] }
    $keyFile = [string]$env:SZA_PLAY_SERVICE_ACCOUNT_JSON
    if (-not $keyFile -or -not (Test-Path -LiteralPath $keyFile -PathType Leaf)) {
        return $null
    }
    $tok = Get-RlGoogleAccessToken -KeyFile $keyFile -Scope $Scope
    $script:SwTokenCache[$Scope] = $tok
    return $tok
}

function Invoke-SwProbeChannel {
    param(
        [Parameter(Mandatory)] $Channel,
        [int] $Timeout = 15,
        [switch] $IsOffline
    )

    $base = [ordered]@{
        id               = $Channel.id
        kind             = $Channel.kind
        targetId         = $Channel.targetId
        repo             = $Channel.repo
        package          = $Channel.package
        title            = $Channel.title
        state            = 'ok'
        detailMode       = 'api'
        detail           = ''
        averageRating    = $null
        ratingCount      = 0
        reviewCount      = 0
        unrepliedCount   = 0
        latestReviewId   = ''
        latestReviewAt   = ''
        errorIssueCount  = 0
        crashIssueCount  = 0
        anrIssueCount    = 0
        totalErrorEvents = [int64]0
        affectedUsers    = [int64]0
        reviews          = @()
        issues           = @()
    }

    if ($IsOffline) {
        $base.state = if ($Channel.kind -in @('msstore', 'chrome', 'edge')) { 'needs-chrome' } else { 'offline' }
        $base.detailMode = if ($Channel.kind -in @('msstore', 'chrome', 'edge')) { 'needs-chrome' } else { 'offline' }
        $base.detail = 'offline mode'
        return [pscustomobject]$base
    }

    switch ($Channel.kind) {
        'play' {
            $appId = $Channel.targetId
            $keyFile = [string]$env:SZA_PLAY_SERVICE_ACCOUNT_JSON
            if (-not $keyFile -or -not (Test-Path -LiteralPath $keyFile -PathType Leaf)) {
                $base.state = 'unverified'
                $base.detail = 'SZA_PLAY_SERVICE_ACCOUNT_JSON not configured'
                return [pscustomobject]$base
            }
            $notes = [System.Collections.Generic.List[string]]::new()
            $hadError = $false

            # 1. Play Reviews API
            try {
                $tokRev = Get-SwCachedPlayToken -Scope 'https://www.googleapis.com/auth/androidpublisher'
                $revResp = Invoke-RestMethod -Method Get -Uri "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/$appId/reviews?maxResults=20" `
                    -Headers @{ Authorization = "Bearer $tokRev" } -TimeoutSec $Timeout
                $rev = ConvertFrom-SwPlayReviews -Response $revResp
                $base.reviewCount = $rev.reviewCount
                $base.unrepliedCount = $rev.unrepliedCount
                $base.averageRating = $rev.averageRating
                $base.latestReviewId = $rev.latestReviewId
                $base.latestReviewAt = $rev.latestReviewAt
                $base.reviews = $rev.reviews
                $notes.Add("reviews=$($rev.reviewCount) (unreplied=$($rev.unrepliedCount))")
            } catch {
                $msg = $_.Exception.Message
                if ($msg -match '\b404\b|Not Found') {
                    $notes.Add('reviews=not-published-yet')
                } else {
                    $hadError = $true
                    $notes.Add("reviews-error: $msg")
                }
            }

            # 2. Play Developer Reporting API (crashes & ANRs)
            try {
                $tokRep = Get-SwCachedPlayToken -Scope 'https://www.googleapis.com/auth/playdeveloperreporting'
                $repResp = Invoke-RestMethod -Method Get -Uri "https://playdeveloperreporting.googleapis.com/v1beta1/apps/$appId/errorIssues:search?pageSize=20" `
                    -Headers @{ Authorization = "Bearer $tokRep" } -TimeoutSec $Timeout
                $rep = ConvertFrom-SwPlayErrorIssues -Response $repResp
                $base.errorIssueCount = $rep.errorIssueCount
                $base.crashIssueCount = $rep.crashIssueCount
                $base.anrIssueCount = $rep.anrIssueCount
                $base.totalErrorEvents = $rep.totalErrorEvents
                $base.affectedUsers = $rep.affectedUsers
                $base.issues = $rep.issues
                $notes.Add("issues=$($rep.errorIssueCount) (crash=$($rep.crashIssueCount), anr=$($rep.anrIssueCount))")
            } catch {
                $msg = $_.Exception.Message
                if ($msg -match '\b404\b|Not Found|403') {
                    $notes.Add('reporting=unavailable')
                } else {
                    $hadError = $true
                    $notes.Add("reporting-error: $msg")
                }
            }

            $base.state = if ($hadError) { 'error' } else { 'ok' }
            $base.detail = ($notes -join '; ')
        }

        'msstore' {
            $storeId = $Channel.targetId
            $base.detailMode = 'catalog+needs-chrome'
            try {
                $uri = "https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=$storeId&market=US&languages=en-us"
                $resp = Invoke-RestMethod -Method Get -Uri $uri -TimeoutSec $Timeout
                $parsed = ConvertFrom-SwMsStoreCatalog -Response $resp
                if ($parsed.ok) {
                    $base.state = 'ok'
                    $base.averageRating = $parsed.averageRating
                    $base.ratingCount = $parsed.ratingCount
                    $base.detail = "catalog rating=$($parsed.averageRating) count=$($parsed.ratingCount); detailed reviews/health need Partner Center Chrome"
                } else {
                    $base.state = 'unverified'
                    $base.detail = "$($parsed.reason); verify in Partner Center Chrome"
                }
            } catch {
                $base.state = 'error'
                $base.detail = "Display Catalog error: $($_.Exception.Message)"
            }
        }

        'vscode' {
            $extId = $Channel.targetId
            try {
                $body = (@{
                    filters = @(@{
                        criteria = @(@{ filterType = 7; value = $extId })
                    })
                    flags = 914
                } | ConvertTo-Json -Depth 6 -Compress)
                $resp = Invoke-RestMethod -Method Post -Uri 'https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery?api-version=3.0-preview.1' `
                    -ContentType 'application/json' -Body $body -TimeoutSec $Timeout
                $parsed = ConvertFrom-SwVsCodeGallery -Response $resp
                if ($parsed.ok) {
                    $base.state = 'ok'
                    $base.averageRating = $parsed.averageRating
                    $base.ratingCount = $parsed.ratingCount
                    $base.detail = "rating=$($parsed.averageRating) count=$($parsed.ratingCount) installs=$($parsed.installs) downloads=$($parsed.downloads)"
                } else {
                    $base.state = 'unverified'
                    $base.detail = $parsed.reason
                }
            } catch {
                $base.state = 'error'
                $base.detail = "VS Code Gallery error: $($_.Exception.Message)"
            }
        }

        default {
            # chrome / edge: detailed reviews & health live in developer consoles
            $base.state = 'needs-chrome'
            $base.detailMode = 'needs-chrome'
            $base.detail = 'verify reviews/ratings in signed-in Chrome console'
        }
    }

    return [pscustomobject]$base
}

function Merge-SwChromeSnapshot {
    param(
        [Parameter(Mandatory)][object[]] $Items,
        [string] $SnapshotPath
    )
    if ([string]::IsNullOrWhiteSpace($SnapshotPath)) { return $Items }
    if (-not (Test-Path -LiteralPath $SnapshotPath -PathType Leaf)) {
        throw "store-watch: Chrome snapshot file not found: $SnapshotPath"
    }
    $snap = ConvertFrom-RlJson ([IO.File]::ReadAllText($SnapshotPath, [Text.UTF8Encoding]::new($false)))
    $obsList = @(Get-SwProp $snap 'items' @() | Where-Object { $null -ne $_ })
    $byId = @{}
    foreach ($o in $obsList) {
        $id = [string](Get-SwProp $o 'id' '')
        if ($id) { $byId[$id] = $o }
    }
    foreach ($it in $Items) {
        if (-not $byId.ContainsKey($it.id)) { continue }
        $o = $byId[$it.id]
        $it.detailMode = 'chrome-snapshot'
        $st = [string](Get-SwProp $o 'state' '')
        if ($st) { $it.state = $st } elseif ($it.state -eq 'needs-chrome') { $it.state = 'ok' }
        $avg = Get-SwProp $o 'averageRating' $null
        if ($null -ne $avg) { $it.averageRating = [double]$avg }
        $rc = Get-SwProp $o 'ratingCount' $null
        if ($null -ne $rc) { $it.ratingCount = [int]$rc }
        $revc = Get-SwProp $o 'reviewCount' $null
        if ($null -ne $revc) { $it.reviewCount = [int]$revc }
        $unrep = Get-SwProp $o 'unrepliedCount' $null
        if ($null -ne $unrep) { $it.unrepliedCount = [int]$unrep }
        $errCnt = Get-SwProp $o 'errorIssueCount' $null
        if ($null -ne $errCnt) { $it.errorIssueCount = [int]$errCnt }
        $crCnt = Get-SwProp $o 'crashIssueCount' $null
        if ($null -ne $crCnt) { $it.crashIssueCount = [int]$crCnt }
        $note = [string](Get-SwProp $o 'detail' '')
        if ($note) { $it.detail = $note }
    }
    return $Items
}

function Get-SwNormalizedSnapshot {
    param([Parameter(Mandatory)][object[]] $Items)
    return [object[]]@($Items | Sort-Object -Property id | ForEach-Object {
        [ordered]@{
            id               = $_.id
            kind             = $_.kind
            repo             = $_.repo
            state            = $_.state
            averageRating    = $_.averageRating
            ratingCount      = [int]$_.ratingCount
            reviewCount      = [int]$_.reviewCount
            unrepliedCount   = [int]$_.unrepliedCount
            latestReviewId   = [string]$_.latestReviewId
            errorIssueCount  = [int]$_.errorIssueCount
            crashIssueCount  = [int]$_.crashIssueCount
            anrIssueCount    = [int]$_.anrIssueCount
            totalErrorEvents = [int64]$_.totalErrorEvents
            affectedUsers    = [int64]$_.affectedUsers
        }
    })
}

function Get-SwAlerts {
    param(
        [Parameter(Mandatory)][object[]] $CurrentItems,
        [AllowNull()][object[]] $PreviousItems = @()
    )
    $prevById = @{}
    foreach ($p in @($PreviousItems | Where-Object { $null -ne $_ })) {
        $prevById[[string](Get-SwProp $p 'id' '')] = $p
    }
    $alerts = [System.Collections.Generic.List[object]]::new()
    foreach ($cur in $CurrentItems) {
        $prev = if ($prevById.ContainsKey($cur.id)) { $prevById[$cur.id] } else { $null }

        # 1. Unreplied or new reviews
        $prevRevId = if ($prev) { [string](Get-SwProp $prev 'latestReviewId' '') } else { '' }
        $prevUnrep = if ($prev) { [int](Get-SwProp $prev 'unrepliedCount' 0) } else { 0 }
        $hasNewRev = ($cur.latestReviewId -and $cur.latestReviewId -ne $prevRevId)
        if ($hasNewRev -or ($cur.unrepliedCount -gt 0 -and ($null -eq $prev -or $cur.unrepliedCount -gt $prevUnrep))) {
            $alerts.Add([pscustomobject]@{
                severity = 'action'
                kind     = 'new-review'
                id       = $cur.id
                repo     = $cur.repo
                message  = "$($cur.repo) ($($cur.id)): $($cur.unrepliedCount) unreplied review(s), total recent=$($cur.reviewCount)"
            })
        }

        # 2. Crashes / ANRs
        $prevIssues = if ($prev) { [int](Get-SwProp $prev 'errorIssueCount' 0) } else { 0 }
        $prevEvents = if ($prev) { [int64](Get-SwProp $prev 'totalErrorEvents' 0) } else { [int64]0 }
        if ($cur.errorIssueCount -gt 0 -and ($null -eq $prev -or $cur.errorIssueCount -gt $prevIssues -or $cur.totalErrorEvents -gt $prevEvents)) {
            $alerts.Add([pscustomobject]@{
                severity = 'high'
                kind     = 'crash-or-anr'
                id       = $cur.id
                repo     = $cur.repo
                message  = "$($cur.repo) ($($cur.id)): $($cur.errorIssueCount) error issue(s) (crash=$($cur.crashIssueCount), anr=$($cur.anrIssueCount), events=$($cur.totalErrorEvents), users=$($cur.affectedUsers))"
            })
        }

        # 3. Rating count or average rating change (for catalog/gallery channels)
        if ($null -ne $prev) {
            $prevRatingCnt = [int](Get-SwProp $prev 'ratingCount' 0)
            $prevAvg = Get-SwProp $prev 'averageRating' $null
            if ($cur.ratingCount -ne $prevRatingCnt -or "$($cur.averageRating)" -ne "$prevAvg") {
                $alerts.Add([pscustomobject]@{
                    severity = 'info'
                    kind     = 'rating-changed'
                    id       = $cur.id
                    repo     = $cur.repo
                    message  = "$($cur.repo) ($($cur.id)): rating $prevAvg ($prevRatingCnt) -> $($cur.averageRating) ($($cur.ratingCount))"
                })
            }
        }
    }
    return [object[]]$alerts.ToArray()
}

# ---- Main execution (skipped when dot-sourced for unit tests) ----

if ($MyInvocation.InvocationName -ne '.') {
    try {
        if (-not $UsePqRegistry -and $ChannelsJsonPath.Count -eq 0) {
            Write-Error 'Specify -UsePqRegistry or at least one -ChannelsJsonPath.' -ErrorAction Continue
            exit 2
        }

        $channels = @(Get-SwDiscoveredChannels -FromRegistry:$UsePqRegistry -ExplicitChannelsFiles $ChannelsJsonPath)
        if ($channels.Count -eq 0) {
            Write-Error 'No store channels discovered.' -ErrorAction Continue
            exit 2
        }

        $probed = [System.Collections.Generic.List[object]]::new()
        foreach ($ch in $channels) {
            $probed.Add((Invoke-SwProbeChannel -Channel $ch -Timeout $TimeoutSec -IsOffline:$Offline))
        }
        $items = @(Merge-SwChromeSnapshot -Items @($probed.ToArray()) -SnapshotPath $ChromeSnapshotPath)

        $prevItems = @()
        $prevSnapJson = ''
        if (Test-Path -LiteralPath $StatePath -PathType Leaf) {
            try {
                $prevObj = ConvertFrom-RlJson ([IO.File]::ReadAllText($StatePath, [Text.UTF8Encoding]::new($false)))
                $prevItems = @(Get-SwProp $prevObj 'items' @())
                $prevSnapJson = (Get-SwNormalizedSnapshot -Items $prevItems | ConvertTo-Json -Depth 10 -Compress)
            } catch {
                $prevItems = @()
                $prevSnapJson = ''
            }
        }

        $curSnap = Get-SwNormalizedSnapshot -Items $items
        $curSnapJson = ($curSnap | ConvertTo-Json -Depth 10 -Compress)
        $changed = ($curSnapJson -cne $prevSnapJson)
        $alerts = @(Get-SwAlerts -CurrentItems $items -PreviousItems $prevItems)
        $checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK', [Globalization.CultureInfo]::InvariantCulture)
        $errorCount = @($items | Where-Object { $_.state -eq 'error' }).Count
        $unrepliedTotal = 0
        $crashIssuesTotal = 0
        foreach ($it in $items) {
            $unrepliedTotal += [int]$it.unrepliedCount
            $crashIssuesTotal += [int]$it.errorIssueCount
        }

        $stateSaved = $false
        if ($changed -and -not $DryRun) {
            $stateDir = Split-Path -Parent $StatePath
            if ($stateDir -and -not [IO.Directory]::Exists($stateDir)) {
                $null = New-Item -ItemType Directory -Path $stateDir -Force
            }
            $payload = [ordered]@{
                checkedAt        = $checkedAt
                channelCount     = $items.Count
                errorCount       = $errorCount
                unrepliedTotal   = $unrepliedTotal
                errorIssuesTotal = $crashIssuesTotal
                alertCount       = $alerts.Count
                alerts           = $alerts
                items            = $items
            } | ConvertTo-Json -Depth 10
            [IO.File]::WriteAllText($StatePath, $payload + "`n", [Text.UTF8Encoding]::new($false))
            $stateSaved = $true
        }

        $summary = [pscustomobject]@{
            checkedAt        = $checkedAt
            changed          = $changed
            stateSaved       = $stateSaved
            channelCount     = $items.Count
            errorCount       = $errorCount
            unrepliedTotal   = $unrepliedTotal
            errorIssuesTotal = $crashIssuesTotal
            alertCount       = $alerts.Count
            alerts           = $alerts
            items            = $items
        }

        if ($Json) {
            $summary | ConvertTo-Json -Depth 10
        } elseif (-not $Quiet -or $changed -or $alerts.Count -gt 0 -or $errorCount -gt 0) {
            foreach ($it in $items) {
                Write-Output ("[{0}] {1} | {2} | {3}" -f $it.state, $it.id, $it.repo, $it.detail)
            }
            foreach ($al in $alerts) {
                Write-Output ("ALERT [{0}/{1}] {2}" -f $al.severity, $al.kind, $al.message)
            }
            if ($changed) {
                Write-Output ("CHANGED: {0} store channel(s) checked; alerts={1}; errors={2}{3}." -f $items.Count, $alerts.Count, $errorCount, $(if ($stateSaved) { '; state saved' } else { ' (dry run)' }))
            } else {
                Write-Output ("NO_CHANGE: {0} store channel(s) checked; unreplied={1}; issues={2}." -f $items.Count, $unrepliedTotal, $crashIssuesTotal)
            }
        }

        if ($errorCount -gt 0) { exit 1 }
        exit 0
    } catch {
        Write-Error $_.Exception.Message -ErrorAction Continue
        exit 2
    }
}
