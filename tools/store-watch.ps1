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
    Chrome Web Store: the public page of the extension gives the average and the number of ratings (no words).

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

 .PARAMETER OutreachRegistryPath
    Optional unified outreach registry path. Defaults to <portfolioRoot>/outreach-registry.json when available.

.PARAMETER OutreachSourcesPath
    Optional outreach source declaration JSON path used to validate registry records.

.PARAMETER ChromeSnapshotPath
    Optional JSON file of signed-in Chrome observations for gated consoles (Partner Center, Edge Add-ons).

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
    [string] $OutreachRegistryPath = '',
    [string] $OutreachSourcesPath = '',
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
$script:SwFileDoCli = Join-Path $script:SwToolsDir 'harness/lib/filedo-cli.ps1'
# native-guard: runs before the library is loaded
if (Test-Path -LiteralPath $script:SwFileDoCli -PathType Leaf) { . $script:SwFileDoCli }
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any', [switch]$DotNet)
        if ($DotNet -and $PathType -eq 'Leaf') { return [IO.File]::Exists($Path) } # native-guard: standalone copy without the library
        if ($DotNet) { return [IO.Directory]::Exists($Path) } # native-guard: standalone copy without the library
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
    function Test-SzaFileDoPaths {
        param([AllowEmptyCollection()][object[]]$Path, [string]$PathType = 'Any')
        foreach ($p in $Path) { Test-SzaFileDoPath -Path $p -PathType $PathType }
    }
}
$script:SwReleasesLib = Join-Path $script:SwToolsDir 'harness/releases/_lib.ps1'
$script:SwReleasesProbes = Join-Path $script:SwToolsDir 'harness/releases/_probes.ps1'
$script:SwPortfolioPaths = Join-Path $script:SwToolsDir 'harness/portfolio/lib/paths.ps1'
$script:SwPortfolioRegistry = Join-Path $script:SwToolsDir 'harness/portfolio/lib/registry.ps1'

. $script:SwReleasesLib
. $script:SwReleasesProbes

$script:SwStoreKinds = @('play', 'msstore', 'vscode', 'chrome', 'edge')
$script:SwTokenCache = @{}
# Stores that tell a program the number of ratings but not the words of a review.
$script:SwCountOnlyKinds = @('chrome', 'vscode')
$script:SwNewRatingDays = 7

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

function ConvertTo-SwOutreachRecords {
    param([Parameter(Mandatory)][object[]] $Items, [string] $ObservedAt)

    $records = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Items) {
        $state = [string](Get-SwProp $item 'state' '')
        if ($state -in @('offline', 'needs-chrome', 'unverified')) { continue }
        $recordState = 'discovered'
        if ($state -eq 'error') {
            $detail = [string](Get-SwProp $item 'detail' '')
            $recordState = if ($detail -match '(?i)\b(401|403|unauthori[sz]ed|forbidden|access denied)\b') { 'access-restricted' } else { 'unavailable' }
        }
        $channelId = [string](Get-SwProp $item 'id' '')
        if (-not $channelId) { continue }
        $records.Add([ordered]@{
            schema = '1'
            kind = 'review'
            sourceId = [ordered]@{ platform = [string](Get-SwProp $item 'kind' 'store'); kind = 'review'; externalId = $channelId }
            product = [string](Get-SwProp $item 'package' (Get-SwProp $item 'repo' 'portfolio'))
            state = $recordState
            observedAt = $ObservedAt
            updatedAt = $ObservedAt
            provenance = [ordered]@{ method = 'store-watch'; actor = 'store-watch.ps1' }
            rating = [ordered]@{ average = (Get-SwProp $item 'averageRating' $null); count = [int](Get-SwProp $item 'ratingCount' 0) }
            reviewCount = [int](Get-SwProp $item 'reviewCount' 0)
            unrepliedCount = [int](Get-SwProp $item 'unrepliedCount' 0)
            note = [string](Get-SwProp $item 'detail' '')
        })
    }
    return $records.ToArray()
}

function Sync-SwOutreachRegistry {
    param([object[]] $Records = @(), [string] $RegistryPath = '', [string] $SourcesPath = '', [switch] $DryRun)
    if (-not $RegistryPath) { return [ordered]@{ enabled = $false; merged = 0; rejected = 0; error = '' } }
    $storageLib = Join-Path $script:SwToolsDir 'harness/outreach/_storage.ps1'
    if (-not (Test-SzaFileDoPath -Path $storageLib -PathType Leaf -DotNet)) { return [ordered]@{ enabled = $true; merged = 0; rejected = 0; error = 'Outreach storage library not found' } }
    try {
        . $storageLib
        $sources = $null
        if ($SourcesPath) {
            if (-not (Test-SzaFileDoPath -Path $SourcesPath -PathType Leaf -DotNet)) { throw "Sources file not found: $SourcesPath" }
            $sourceRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $SourcesPath -PreserveEol } else { Get-Content -LiteralPath $SourcesPath -Raw -Encoding UTF8 }
            $sourceDoc = $sourceRaw | ConvertFrom-Json -Depth 16
            $sources = if ($sourceDoc -is [array]) { @($sourceDoc) } elseif ($null -ne $sourceDoc.sources) { @($sourceDoc.sources) } else { @($sourceDoc) }
        }
        $store = Read-OutreachStore -Path $RegistryPath
        $merged = 0; $rejected = 0
        foreach ($record in $Records) {
            if ($null -ne $sources) {
                $sid = $record.sourceId
                $allowed = @($sources | Where-Object { $_.platform -ieq $sid.platform -and ($_.kind -ieq $sid.kind -or @($_.kinds) -icontains $sid.kind) })
                if ($allowed.Count -eq 0) { $rejected++; continue }
            }
            $result = Merge-OutreachRegistryRecord -Store $store -Record $record
            if ($result.ok) { $merged++ } else { $rejected++ }
        }
        if (-not $DryRun) { Write-OutreachStore -Store $store -Path $RegistryPath }
        return [ordered]@{ enabled = $true; merged = $merged; rejected = $rejected; error = '' }
    } catch {
        return [ordered]@{ enabled = $true; merged = 0; rejected = 0; error = $_.Exception.Message }
    }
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
        if (-not [IO.File]::Exists($chFile)) { return } # native-guard: runs once per registry repo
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
        if (-not (Test-SzaFileDoPath -Path $script:SwPortfolioPaths -PathType Leaf -DotNet) -or -not (Test-SzaFileDoPath -Path $script:SwPortfolioRegistry -PathType Leaf -DotNet)) {
            throw 'store-watch: portfolio registry libraries not found beside tools/harness/portfolio/lib'
        }
        . $script:SwPortfolioPaths
        . $script:SwPortfolioRegistry
        $regPath = Get-PqPath -Kind registry
        if (-not (Test-SzaFileDoPath -Path $regPath -PathType Leaf -DotNet)) {
            throw "store-watch: portfolio registry not found at $regPath"
        }
        $regRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $regPath -PreserveEol } else { [IO.File]::ReadAllText($regPath, [Text.UTF8Encoding]::new($false)) }
        $registry = ConvertFrom-RlJson $regRaw
        foreach ($repo in @(Get-SwProp $registry 'repos' @())) {
            $repoKey = [string](Get-SwProp $repo 'key' '')
            $repoPath = [string](Get-SwProp $repo 'path' '')
            if (-not $repoKey -or -not $repoPath -or -not [IO.Directory]::Exists($repoPath)) { continue } # native-guard: per-repo loop
            try {
                $dir = Resolve-RlDirForRepo $repoPath
                if ([IO.Directory]::Exists($dir)) { # native-guard: per-repo loop
                    & $addChannelsFromDir $repoKey $dir
                }
            } catch {
                Write-Verbose "store-watch: skipping ${repoKey}: $($_.Exception.Message)"
            }
        }
    }

    $given = @(@($ExplicitChannelsFiles) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $givenThere = @(Test-SzaFileDoPaths -Path $given -PathType Leaf)
    $givenIndex = -1
    foreach ($cf in $given) {
        $givenIndex++
        if (-not $givenThere[$givenIndex]) {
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
        elseif ($type -in @('ANR', 'APPLICATION_NOT_RESPONDING')) { $anrCount++ }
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

function ConvertFrom-SwChromePage {
    # The public page of one extension. Its first data block opens with the id, the icon, the name, the average rating and
    # the number of ratings; both figures are null until the first rating.
    param([AllowNull()][AllowEmptyString()][string] $Html, [Parameter(Mandatory)][string] $Id)
    $text = '(?:null|"(?:[^"\\]|\\.)*")'
    $m = [regex]::Match([string]$Html, "AF_initDataCallback\(\{key: 'ds:0'[^\[]{0,80}data:\[\[`"$([regex]::Escape($Id))`",$text,$text,(null|[0-9]+(?:\.[0-9]+)?),(null|[0-9]+),")
    if (-not $m.Success) {
        return [pscustomobject]@{ ok = $false; reason = 'the store page has no rating data in the expected place'; averageRating = $null; ratingCount = 0; users = '' }
    }
    $count = if ($m.Groups[2].Value -ceq 'null') { 0 } else { [int]$m.Groups[2].Value }
    $avg = if ($count -eq 0 -or $m.Groups[1].Value -ceq 'null') { $null } else { [Math]::Round([double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture), 2) }
    $users = [regex]::Match([string]$Html, '>([0-9][0-9.,]*[KMB]?\+?)</span>\s*<span[^>]*>users?<').Groups[1].Value
    return [pscustomobject]@{ ok = $true; reason = ''; averageRating = $avg; ratingCount = $count; users = $users }
}

# ---- Live channel probes ----

function Get-SwDeclineForm {
    # The "Reject all" form of Google's cookie page as [{ uri; fields }]; $null when the page offers no refusal.
    param([AllowNull()][AllowEmptyString()][string] $Html)
    foreach ($f in [regex]::Matches([string]$Html, '(?s)<form\b.*?</form>')) {
        if ($f.Value -notmatch 'value="Reject all"') { continue }
        $uri = [Net.WebUtility]::HtmlDecode([regex]::Match($f.Value, '\baction="([^"]+)"').Groups[1].Value)
        if (-not $uri.StartsWith('https://consent.google.com/', [StringComparison]::Ordinal)) { continue }
        $fields = @{}
        foreach ($i in [regex]::Matches($f.Value, '<input\b[^>]*type="hidden"[^>]*>')) {
            $name = [regex]::Match($i.Value, '\bname="([^"]*)"').Groups[1].Value
            if ($name) { $fields[$name] = [Net.WebUtility]::HtmlDecode([regex]::Match($i.Value, '\bvalue="([^"]*)"').Groups[1].Value) }
        }
        return [pscustomobject]@{ uri = $uri; fields = $fields }
    }
    return $null
}

function Get-SwChromePage {
    # One public store page. From the EU Google answers with its cookie page first: the cookies are refused there, as a
    # visitor would, and nothing of that session is kept. robots.txt closes /detail/*/reviews, so that page is never asked.
    param([Parameter(Mandatory)][string] $Id, [int] $Timeout = 15)
    $page = Invoke-WebRequest -Uri "https://chromewebstore.google.com/detail/${Id}?hl=en" -SessionVariable visit -TimeoutSec $Timeout
    if ($page.BaseResponse.RequestMessage.RequestUri.Host -cne 'consent.google.com') { return [string]$page.Content }
    $form = Get-SwDeclineForm -Html $page.Content
    if ($null -eq $form) { throw 'the cookie page of Google offers no refusal' }
    $page = Invoke-WebRequest -Uri $form.uri -Method Post -Body $form.fields -WebSession $visit -TimeoutSec $Timeout
    return [string]$page.Content
}

function Get-SwCachedPlayToken {
    param([Parameter(Mandatory)][string] $Scope)
    if ($script:SwTokenCache.ContainsKey($Scope)) { return $script:SwTokenCache[$Scope] }
    $keyFile = [string]$env:SZA_PLAY_SERVICE_ACCOUNT_JSON
    if (-not $keyFile -or -not (Test-SzaFileDoPath -Path $keyFile -PathType Leaf)) {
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
        openReviews      = @()
        issues           = @()
    }

    if ($IsOffline) {
        $base.state = if ($Channel.kind -in @('msstore', 'edge')) { 'needs-chrome' } else { 'offline' }
        $base.detailMode = if ($Channel.kind -in @('msstore', 'edge')) { 'needs-chrome' } else { 'offline' }
        $base.detail = 'offline mode'
        return [pscustomobject]$base
    }

    switch ($Channel.kind) {
        'play' {
            $appId = $Channel.targetId
            $keyFile = [string]$env:SZA_PLAY_SERVICE_ACCOUNT_JSON
            if (-not $keyFile -or -not (Test-SzaFileDoPath -Path $keyFile -PathType Leaf)) {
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

        'chrome' {
            $base.detailMode = 'public-page'
            if ($Channel.targetId -cnotmatch '^[a-p]{32}$') {
                $base.state = 'unverified'
                $base.detail = 'no 32-letter Chrome item id in channels.json'
                return [pscustomobject]$base
            }
            try {
                $parsed = ConvertFrom-SwChromePage -Html (Get-SwChromePage -Id $Channel.targetId -Timeout $Timeout) -Id $Channel.targetId
                if ($parsed.ok) {
                    $base.averageRating = $parsed.averageRating
                    $base.ratingCount = $parsed.ratingCount
                    $base.detail = "rating=$($parsed.averageRating) count=$($parsed.ratingCount) users=$($parsed.users)"
                } else {
                    $base.state = 'error'
                    $base.detail = $parsed.reason
                }
            } catch {
                $base.state = 'error'
                $base.detail = "Chrome Web Store page error: $((([string]$_.Exception.Message) -split "`n")[0])"
            }
        }

        default {
            # edge: detailed reviews & health live in the developer console
            $base.state = 'needs-chrome'
            $base.detailMode = 'needs-chrome'
            $base.detail = 'verify reviews/ratings in signed-in Chrome console'
        }
    }

    return [pscustomobject]$base
}

function Get-SwSnapshotAnswered {
    # Review ids the console pass saw answered (the `answeredReviews` list of a Chrome snapshot).
    param([string] $SnapshotPath)
    if ([string]::IsNullOrWhiteSpace($SnapshotPath) -or -not (Test-SzaFileDoPath -Path $SnapshotPath -PathType Leaf)) { return [string[]]@() }
    $snapRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $SnapshotPath -PreserveEol } else { [IO.File]::ReadAllText($SnapshotPath, [Text.UTF8Encoding]::new($false)) }
    $snap = ConvertFrom-RlJson $snapRaw
    return [string[]]@(Get-SwProp $snap 'answeredReviews' @() | Where-Object { $_ } | ForEach-Object { [string]$_ })
}

function Update-SwOpenReviews {
    # Carries what a single reading cannot see. The Play Reviews API returns the last seven days only, so an unanswered
    # review stays in openReviews until the API shows a reply or the console pass reports one. A store read through a
    # signed-in browser keeps its last reviews and crash figures on a day that page was not read.
    param(
        [Parameter(Mandatory)][object[]] $Items,
        [AllowNull()][object[]] $PreviousItems = @(),
        [AllowEmptyCollection()][string[]] $AnsweredIds = @(),
        [datetime] $Now = (Get-Date)
    )
    $prevById = @{}
    foreach ($p in @($PreviousItems | Where-Object { $null -ne $_ })) { $prevById[[string](Get-SwProp $p 'id' '')] = $p }
    foreach ($it in $Items) {
        $prev = if ($prevById.ContainsKey($it.id)) { $prevById[$it.id] } else { $null }
        if ($it.kind -eq 'play') {
            $open = [ordered]@{}
            $replied = @{}
            foreach ($r in @($it.reviews | Where-Object { $null -ne $_ })) {
                $rid = [string](Get-SwProp $r 'reviewId' '')
                if ([bool](Get-SwProp $r 'hasReply' $false)) { $replied[$rid] = $true } elseif ($rid) { $open[$rid] = $r }
            }
            $before = @(Get-SwProp $prev 'openReviews' @() | Where-Object { $null -ne $_ })
            if ($before.Count -eq 0) { $before = @(Get-SwProp $prev 'reviews' @() | Where-Object { $null -ne $_ -and -not [bool](Get-SwProp $_ 'hasReply' $false) }) }
            foreach ($r in $before) {
                $rid = [string](Get-SwProp $r 'reviewId' '')
                if ($rid -and -not $open.Contains($rid) -and -not $replied.ContainsKey($rid)) { $open[$rid] = $r }
            }
            foreach ($a in $AnsweredIds) { if ($open.Contains($a)) { $open.Remove($a) } }
            $it.openReviews = [object[]]@($open.Values)
            $it.unrepliedCount = $open.Count
            continue
        }
        if ($it.kind -cin $script:SwCountOnlyKinds) {
            # These stores give the number of ratings and no words, so a higher number is the only sign of a new review. It
            # stays visible for SwNewRatingDays; a day the store was not read keeps the last figures and raises nothing.
            $before = [int](Get-SwProp $prev 'ratingCount' 0)
            $known = ([string](Get-SwProp $prev 'state' '') -ceq 'ok' -or [bool](Get-SwProp $prev 'ratingsKnown' $false))
            $grown = [int](Get-SwProp $prev 'newRatings' 0); $at = [string](Get-SwProp $prev 'newRatingsAt' '')
            if ($at -and ($Now.Date - [datetime]::ParseExact($at, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)).Days -gt $script:SwNewRatingDays) { $grown = 0; $at = '' }
            if ($it.state -cne 'ok') {
                $it.averageRating = Get-SwProp $prev 'averageRating' $null
                $it.ratingCount = $before
            } elseif ($known -and [int]$it.ratingCount -gt $before) {
                $grown += [int]$it.ratingCount - $before
                $at = $Now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            }
            $it | Add-Member -NotePropertyName ratingsKnown -NotePropertyValue ($it.state -ceq 'ok' -or $known) -Force
            $it | Add-Member -NotePropertyName newRatings -NotePropertyValue $grown -Force
            $it | Add-Member -NotePropertyName newRatingsAt -NotePropertyValue $at -Force
            continue
        }
        if ($null -eq $prev -or [string](Get-SwProp $prev 'detailMode' '') -notlike 'chrome-snapshot*') { continue }
        $seen = [string]$it.detailMode -like 'chrome-snapshot*'
        if (-not $seen -or -not [bool](Get-SwProp $it 'reviewsRead' $false)) {
            $it.reviewCount = [int](Get-SwProp $prev 'reviewCount' 0)
            $it.unrepliedCount = [int](Get-SwProp $prev 'unrepliedCount' 0)
            $it.openReviews = [object[]]@(Get-SwProp $prev 'openReviews' @() | Where-Object { $null -ne $_ })
        }
        if (-not $seen -or -not [bool](Get-SwProp $it 'healthRead' $false)) {
            $it.errorIssueCount = [int](Get-SwProp $prev 'errorIssueCount' 0)
            $it.crashIssueCount = [int](Get-SwProp $prev 'crashIssueCount' 0)
        }
        if (-not $seen) {
            $it.detailMode = 'chrome-snapshot-kept'
            if ($it.state -eq 'needs-chrome') { $it.state = [string](Get-SwProp $prev 'state' 'needs-chrome') }
        }
    }
    return $Items
}

function Merge-SwChromeSnapshot {
    param(
        [Parameter(Mandatory)][object[]] $Items,
        [string] $SnapshotPath
    )
    if ([string]::IsNullOrWhiteSpace($SnapshotPath)) { return $Items }
    if (-not (Test-SzaFileDoPath -Path $SnapshotPath -PathType Leaf)) {
        throw "store-watch: Chrome snapshot file not found: $SnapshotPath"
    }
    $snapRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $SnapshotPath -PreserveEol } else { [IO.File]::ReadAllText($SnapshotPath, [Text.UTF8Encoding]::new($false)) }
    $snap = ConvertFrom-RlJson $snapRaw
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
        $it | Add-Member -NotePropertyName reviewsRead -NotePropertyValue ($null -ne $revc) -Force
        $it | Add-Member -NotePropertyName healthRead -NotePropertyValue ($null -ne $errCnt) -Force
        $it.openReviews = [object[]]@(Get-SwProp $o 'reviews' @() | Where-Object { $null -ne $_ } | ForEach-Object {
                [pscustomobject]@{
                    reviewId = ''; author = [string](Get-SwProp $_ 'author' ''); starRating = [int](Get-SwProp $_ 'stars' 0); hasReply = $false
                    lastModified = [string](Get-SwProp $_ 'date' ''); snippet = (ConvertTo-SwSnippet ([string](Get-SwProp $_ 'text' '')))
                }
            })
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
        if (Test-SzaFileDoPath -Path $StatePath -PathType Leaf) {
            try {
                $prevRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $StatePath -PreserveEol } else { [IO.File]::ReadAllText($StatePath, [Text.UTF8Encoding]::new($false)) }
                $prevObj = ConvertFrom-RlJson $prevRaw
                $prevItems = @(Get-SwProp $prevObj 'items' @())
                $prevSnapJson = (Get-SwNormalizedSnapshot -Items $prevItems | ConvertTo-Json -Depth 10 -Compress)
            } catch {
                $prevItems = @()
                $prevSnapJson = ''
            }
        }

        $items = @(Update-SwOpenReviews -Items $items -PreviousItems $prevItems -AnsweredIds (Get-SwSnapshotAnswered -SnapshotPath $ChromeSnapshotPath))

        $curSnap = Get-SwNormalizedSnapshot -Items $items
        $curSnapJson = ($curSnap | ConvertTo-Json -Depth 10 -Compress)
        $changed = ($curSnapJson -cne $prevSnapJson)
        $alerts = @(Get-SwAlerts -CurrentItems $items -PreviousItems $prevItems)
        $checkedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        $errorCount = @($items | Where-Object { $_.state -eq 'error' }).Count
        $unrepliedTotal = 0
        $crashIssuesTotal = 0
        foreach ($it in $items) {
            $unrepliedTotal += [int]$it.unrepliedCount
            $crashIssuesTotal += [int]$it.errorIssueCount
        }

        $effectiveRegistryPath = $OutreachRegistryPath
        if (-not $effectiveRegistryPath) {
            try { . $script:SwPortfolioPaths; $effectiveRegistryPath = Join-Path (Get-PqRoot) 'outreach-registry.json' } catch { $effectiveRegistryPath = '' }
        }
        $outreachRecords = @(ConvertTo-SwOutreachRecords -Items $items -ObservedAt $checkedAt)
        $outreachResult = Sync-SwOutreachRegistry -Records $outreachRecords -RegistryPath $effectiveRegistryPath -SourcesPath $OutreachSourcesPath -DryRun:$DryRun
        if ($outreachResult.error -or $outreachResult.rejected -gt 0) { $errorCount++ }

        $stateSaved = $false
        if ($changed -and -not $DryRun) {
            $stateDir = Split-Path -Parent $StatePath
            if ($stateDir -and -not (Test-SzaFileDoPath -Path $stateDir -PathType Container -DotNet)) {
                if (Test-Path -LiteralPath 'function:New-SzaFileDoDirectory') { New-SzaFileDoDirectory -Path $stateDir -Permanent }
                else { $null = New-Item -ItemType Directory -Path $stateDir -Force }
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
            $stateText = $payload + "`n"
            if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $StatePath -Content $stateText -Replace }
            else { [IO.File]::WriteAllText($StatePath, $stateText, [Text.UTF8Encoding]::new($false)) }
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
            outreachRegistry = $outreachResult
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
