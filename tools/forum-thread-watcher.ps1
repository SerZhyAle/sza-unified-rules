#requires -Version 7.0
<#
.SYNOPSIS
    Monitor portfolio forum threads for new comments and moderation changes, persisting state only when changed.

.DESCRIPTION
    Collects active forum thread URLs from one or more inputs (pq releases JSON, a promo-weekly Markdown report,
    and Markdown thread ledgers), deduplicates them by canonical thread identity, probes public HTTP/API venues,
    merges optional attended Chrome snapshots and read-only Gmail notification alerts, and routes detected
    comment or moderation activity according to PROMOTION.md section 1 rule 9.

    Exit codes:
      0 - completed with zero error threads (or -Help printed).
      1 - one or more threads returned HTTP 404/410/5xx or a network error.
      2 - invalid arguments, missing explicit input file, or zero threads discovered.

.PARAMETER ReportPath
    Path to a Markdown promotion report with section "## 3. Published Topics and Verifiable Links".

.PARAMETER LedgerPath
    One or more paths to Markdown thread ledgers containing live forum URLs.

.PARAMETER ReleasesJsonPath
    Path to a JSON file produced by `pq releases -Json`.

.PARAMETER UsePqReleases
    Run `tools/harness/portfolio/pq.ps1 releases -Json` relative to this script as an additional thread source.

.PARAMETER StatePath
    Path to the persisted JSON state snapshot (default: forum-threads-state.json in current directory).

.PARAMETER ChannelsJsonPath
    One or more channels.json files; forum-* channel URLs are added to the thread inventory.

.PARAMETER OutreachRegistryPath
    Optional unified outreach registry path. Defaults to <portfolioRoot>/outreach-registry.json when available.

.PARAMETER ChromeSnapshotPath
    Optional JSON file of attended signed-in Chrome observations for gated venues (Ru-Board, 4PDA).

.PARAMETER CheckGmail
    Query read-only `gmail search` for recent venue reply notifications (degrades cleanly when unavailable).

.PARAMETER GmailLookbackDays
    Lookback window in days for -CheckGmail (default: 7).

.PARAMETER DraftDir
    Optional directory where triage/reply draft Markdown files are written for detected comments/moderation changes.

.PARAMETER TimeoutSec
    HTTP request timeout in seconds (default: 15).

.PARAMETER Offline
    Skip live HTTP calls (mark live HTTP probes as offline/needs-chrome unless overridden by -ChromeSnapshotPath).

.PARAMETER DryRun
    Compute results without writing StatePath or DraftDir files.

.PARAMETER Quiet
    Suppress console output when nothing changed.

.PARAMETER Json
    Emit a single JSON summary object.

.PARAMETER Help
    Print help text and exit 0.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $ReportPath = '',
    [string[]] $LedgerPath = @(),
    [string] $ReleasesJsonPath = '',
    [switch] $UsePqReleases,
    [string[]] $ChannelsJsonPath = @(),
    [string] $StatePath = (Join-Path (Get-Location).Path 'forum-threads-state.json'),
    [string] $OutreachRegistryPath = '',
    [string] $ChromeSnapshotPath = '',
    [switch] $CheckGmail,
    [int] $GmailLookbackDays = 7,
    [string] $DraftDir = '',
    [int] $TimeoutSec = 15,
    [switch] $Offline,
    [switch] $DryRun,
    [switch] $Quiet,
    [switch] $Json,
    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$filedoCliLib = Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1'
# native-guard: runs before the library is loaded
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib }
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

function Get-OptionalPropValue {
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
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Get-QueryParamsMap {
    param([string] $Query)
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($Query)) { return $map }
    $q = $Query.TrimStart('?')
    foreach ($pair in ($q -split '&')) {
        if ([string]::IsNullOrWhiteSpace($pair)) { continue }
        $kv = $pair -split '=', 2
        $k = [Uri]::UnescapeDataString($kv[0]).ToLowerInvariant()
        $v = if ($kv.Count -gt 1) { [Uri]::UnescapeDataString($kv[1]) } else { '' }
        $map[$k] = $v
    }
    return $map
}

function Get-ForumThreadIdentity {
    param(
        [Parameter(Mandatory)][string] $Url,
        [string] $Venue = ''
    )

    $trimmed = $Url.Trim()
    $uri = [Uri]$trimmed
    $hostName = $uri.Host.ToLowerInvariant()
    $path = $uri.AbsolutePath
    $qMap = Get-QueryParamsMap -Query $uri.Query

    if ($hostName -eq 'forum.ru-board.com' -and $qMap.ContainsKey('topic')) {
        $forum = if ($qMap.ContainsKey('forum')) { $qMap['forum'] } else { '5' }
        $topic = $qMap['topic']
        return [pscustomobject]@{
            id           = "ruboard:${forum}:${topic}"
            canonicalUrl = "https://forum.ru-board.com/topic.cgi?forum=${forum}&topic=${topic}"
            venueKind    = 'ruboard'
            language     = 'ru'
            replyPolicy  = 'auto-factual-chrome'
            monitorMode  = 'chrome-or-gmail'
        }
    }

    if ($hostName -eq '4pda.to' -and $qMap.ContainsKey('showtopic')) {
        $topic = $qMap['showtopic']
        return [pscustomobject]@{
            id           = "4pda:${topic}"
            canonicalUrl = "https://4pda.to/forum/index.php?showtopic=${topic}"
            venueKind    = '4pda'
            language     = 'ru'
            replyPolicy  = 'auto-factual-chrome'
            monitorMode  = 'chrome-or-gmail'
        }
    }

    if ($hostName -eq 'dev.to' -and $path -match '^/([^/]+)/([^/?#]+)') {
        $user = $Matches[1]
        $slug = $Matches[2]
        return [pscustomobject]@{
            id           = "devto:${user}/${slug}"
            canonicalUrl = "https://dev.to/${user}/${slug}"
            venueKind    = 'devto'
            language     = 'en'
            replyPolicy  = 'owner-only'
            monitorMode  = 'public-api'
        }
    }

    if ($hostName -eq 'io.hsoub.com' -and $path -match '^/([^/]+)/(\d+)') {
        $postId = $Matches[2]
        $cleanUrl = $uri.GetLeftPart([UriPartial]::Path)
        return [pscustomobject]@{
            id           = "hsoub:${postId}"
            canonicalUrl = $cleanUrl
            venueKind    = 'hsoub'
            language     = 'ar'
            replyPolicy  = 'auto-factual-chrome'
            monitorMode  = 'public-http'
        }
    }

    if (($hostName -eq 'reddit.com' -or $hostName -eq 'www.reddit.com') -and $path -match '^/r/([^/]+)/comments/([^/]+)') {
        $sub = $Matches[1]
        $subLower = $sub.ToLowerInvariant()
        $postId = $Matches[2]
        $lang = switch ($subLower) {
            'ukraine_dev' { 'uk' }
            'frenchtech' { 'fr' }
            'programmation' { 'fr' }
            'devsarg' { 'es' }
            'indiatech' { 'en-IN' }
            default { 'en' }
        }
        $cleanUrl = $uri.GetLeftPart([UriPartial]::Path)
        if (-not $cleanUrl.EndsWith('/')) { $cleanUrl += '/' }
        return [pscustomobject]@{
            id           = "reddit:${subLower}:${postId}"
            canonicalUrl = $cleanUrl
            venueKind    = 'reddit'
            language     = $lang
            replyPolicy  = 'owner-only'
            monitorMode  = 'public-http-readonly'
        }
    }

    return [pscustomobject]@{
        id           = "url:$($uri.GetLeftPart([UriPartial]::Query))"
        canonicalUrl = $uri.GetLeftPart([UriPartial]::Query)
        venueKind    = 'other'
        language     = 'en'
        replyPolicy  = 'owner-only'
        monitorMode  = 'public-http'
    }
}

function Read-ForumThreadsFromReleasesJson {
    param([Parameter(Mandatory)][string] $JsonText)

    $parsed = $JsonText | ConvertFrom-Json
    $repos = @(Get-OptionalPropValue -Obj $parsed -Name 'repos' -Default @())
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($repo in $repos) {
        $repoKey = [string](Get-OptionalPropValue -Obj $repo -Name 'key' -Default '')
        foreach ($th in @(Get-OptionalPropValue -Obj $repo -Name 'threads' -Default @())) {
            $url = [string](Get-OptionalPropValue -Obj $th -Name 'url' -Default '')
            if ([string]::IsNullOrWhiteSpace($url)) { continue }
            $venueKey = [string](Get-OptionalPropValue -Obj $th -Name 'key' -Default '')
            $rows.Add([pscustomobject]@{
                source   = 'pq-releases'
                repo     = $repoKey
                product  = $repoKey
                venue    = $venueKey
                url      = $url
                posted   = [string](Get-OptionalPropValue -Obj $th -Name 'posted' -Default '')
                postedAt = [string](Get-OptionalPropValue -Obj $th -Name 'postedAt' -Default '')
                public   = [string](Get-OptionalPropValue -Obj $th -Name 'public' -Default '')
            })
        }
    }
    return @($rows.ToArray())
}

function Read-ForumThreadsFromReport {
    param([AllowEmptyString()][AllowEmptyCollection()][string[]] $Lines = @())

    $inSection = $false
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^##\s+3\.\s+Published Topics and Verifiable Links\b') {
            $inSection = $true
            continue
        }
        if ($inSection -and $line -match '^##\s+(?!3\.)') { break }
        if (-not $inSection) { continue }

        $trimmed = $line.Trim()
        if (-not $trimmed.StartsWith('|')) { continue }
        $parts = @($trimmed.Trim('|') -split '\|')
        if ($parts.Count -lt 4) { continue }

        $col0 = $parts[0].Trim()
        $col1 = $parts[1].Trim()
        $col2 = $parts[2].Trim()
        $col3 = $parts[3].Trim()
        if ($col0 -eq 'Date' -or $col0 -match '^-{3,}$') { continue }

        $url = $col3
        if ($url -match '\[[^\]]*\]\((https?://[^)\s]+)\)') {
            $url = $Matches[1]
        } elseif ($url -match '(https?://[^\s>]+)') {
            $url = $Matches[1]
        } else {
            continue
        }

        $rows.Add([pscustomobject]@{
            source   = 'promo-report'
            repo     = ''
            product  = $col1
            venue    = $col2
            url      = $url
            posted   = ''
            postedAt = $col0
            public   = ''
        })
    }
    return @($rows.ToArray())
}

function Read-ForumThreadsFromLedger {
    param([AllowEmptyString()][AllowEmptyCollection()][string[]] $Lines = @())

    $rows = [System.Collections.Generic.List[object]]::new()
    $headers = $null
    $urlIdx = -1
    $prodIdx = -1
    $sectionIdx = -1

    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        $trimmed = $line.Trim()
        if (-not $trimmed.StartsWith('|')) {
            $headers = $null
            $urlIdx = -1
            $prodIdx = -1
            $sectionIdx = -1
            continue
        }

        $parts = @($trimmed.Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
        if ($null -eq $headers) {
            $headers = $parts
            for ($i = 0; $i -lt $parts.Count; $i++) {
                if ($parts[$i] -match '^(Thread URL|URL)$') { $urlIdx = $i }
                elseif ($parts[$i] -match '^Product$') { $prodIdx = $i }
                elseif ($parts[$i] -match 'Section$') { $sectionIdx = $i }
            }
            continue
        }

        if ($parts.Count -gt 0 -and $parts[0] -match '^-{3,}$') { continue }
        if ($urlIdx -lt 0 -or $urlIdx -ge $parts.Count) { continue }

        $cell = $parts[$urlIdx]
        $url = ''
        if ($cell -match '\[[^\]]*\]\((https?://[^)\s]+)\)') {
            $url = $Matches[1]
        } elseif ($cell -match '(https?://[^\s>`]+)') {
            $url = $Matches[1]
        } else {
            continue
        }

        $prod = if ($prodIdx -ge 0 -and $prodIdx -lt $parts.Count) { ($parts[$prodIdx] -replace '\*', '').Trim() } else { '' }
        $sec = if ($sectionIdx -ge 0 -and $sectionIdx -lt $parts.Count) { $parts[$sectionIdx].Trim('`', ' ') } else { '' }

        $rows.Add([pscustomobject]@{
            source   = 'thread-ledger'
            repo     = ''
            product  = $prod
            venue    = $sec
            url      = $url
            posted   = ''
            postedAt = ''
            public   = ''
        })
    }
    return @($rows.ToArray())
}

function Merge-ForumThreadInventory {
    param([AllowEmptyCollection()][object[]] $Records = @())

    $byId = [ordered]@{}
    foreach ($rec in $Records) {
        if ($null -eq $rec -or [string]::IsNullOrWhiteSpace([string]$rec.url)) { continue }
        $ident = Get-ForumThreadIdentity -Url ([string]$rec.url) -Venue ([string](Get-OptionalPropValue $rec 'venue' ''))
        if (-not $byId.Contains($ident.id)) {
            $byId[$ident.id] = [ordered]@{
                id           = $ident.id
                url          = $ident.canonicalUrl
                venueKind    = $ident.venueKind
                language     = $ident.language
                replyPolicy  = $ident.replyPolicy
                monitorMode  = $ident.monitorMode
                repo         = [string](Get-OptionalPropValue $rec 'repo' '')
                product      = [string](Get-OptionalPropValue $rec 'product' '')
                venue        = [string](Get-OptionalPropValue $rec 'venue' '')
                channelKey   = [string](Get-OptionalPropValue $rec 'channelKey' '')
                posted       = [string](Get-OptionalPropValue $rec 'posted' '')
                public       = [string](Get-OptionalPropValue $rec 'public' '')
                sources      = [System.Collections.Generic.List[string]]::new()
            }
        }
        $entry = $byId[$ident.id]
        $src = [string](Get-OptionalPropValue $rec 'source' '')
        if ($src -and -not $entry.sources.Contains($src)) { $entry.sources.Add($src) }
        $rRepo = [string](Get-OptionalPropValue $rec 'repo' '')
        $rProd = [string](Get-OptionalPropValue $rec 'product' '')
        $rVenue = [string](Get-OptionalPropValue $rec 'venue' '')
        $rPosted = [string](Get-OptionalPropValue $rec 'posted' '')
        $rPublic = [string](Get-OptionalPropValue $rec 'public' '')
        if (-not $entry.repo -and $rRepo) { $entry.repo = $rRepo }
        if ($rProd -and (-not $entry.product -or ($entry.product -eq $entry.repo -and $rProd -ne $entry.repo))) {
            $entry.product = $rProd
        }
        if ($rVenue -and (-not $entry.venue -or $entry.venue -like 'forum-*')) { $entry.venue = $rVenue }
        $rChannelKey = [string](Get-OptionalPropValue $rec 'channelKey' '')
        if ($rChannelKey -and -not $entry.channelKey) { $entry.channelKey = $rChannelKey }
        if (-not $entry.posted -and $rPosted) { $entry.posted = $rPosted }
        if (-not $entry.public -and $rPublic) { $entry.public = $rPublic }
    }

    $out = foreach ($v in $byId.Values) {
        [pscustomobject]@{
            id          = $v.id
            url         = $v.url
            venueKind   = $v.venueKind
            language    = $v.language
            replyPolicy = $v.replyPolicy
            monitorMode = $v.monitorMode
            repo        = $v.repo
            product     = $v.product
            venue       = $v.venue
            channelKey  = $v.channelKey
            posted      = $v.posted
            public      = $v.public
            sources     = @($v.sources.ToArray())
        }
    }
    return @($out)
}

function Read-ForumThreadsFromChannelsJson {
    param([Parameter(Mandatory)][string] $JsonText)

    $parsed = $JsonText | ConvertFrom-Json -Depth 16
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($channel in @(Get-OptionalPropValue -Obj $parsed -Name 'channels' -Default @())) {
        $key = [string](Get-OptionalPropValue -Obj $channel -Name 'key' -Default '')
        if ($key -notmatch '^forum-') { continue }
        $url = [string](Get-OptionalPropValue -Obj $channel -Name 'url' -Default '')
        if ([string]::IsNullOrWhiteSpace($url)) { continue }
        $package = [string](Get-OptionalPropValue -Obj $channel -Name 'package' -Default '')
        $rows.Add([pscustomobject]@{
            source = 'channels-json'
            repo = ''
            product = $package
            venue = $key
            channelKey = $key
            url = $url
            posted = ''
            postedAt = ''
            public = ''
        })
    }
    return @($rows.ToArray())
}

function ConvertTo-FtwOutreachRecords {
    param([Parameter(Mandatory)][object[]] $Items, [Parameter(Mandatory)][string] $ObservedAt)

    $records = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Items) {
        $probeState = [string](Get-OptionalPropValue -Obj $item -Name 'state' -Default '')
        $detail = [string](Get-OptionalPropValue -Obj $item -Name 'detail' -Default '')
        $recordState = switch ($probeState) {
            'error' { if ($detail -match '(?i)\b(401|403|407|429|unauthori[sz]ed|forbidden|access denied|rate limit|browser check|js challenge)\b') { 'access-restricted' } else { 'unavailable' }; break }
            { $_ -in @('offline', 'needs-chrome', 'not-checked', 'bot-gate-anon') } { 'access-restricted'; break }
            default { 'discovered' }
        }
        $platform = [string](Get-OptionalPropValue -Obj $item -Name 'channelKey' -Default '')
        if (-not $platform) {
            $venue = [string](Get-OptionalPropValue -Obj $item -Name 'venue' -Default '')
            $platform = if ($venue -match '^forum-') { $venue } else { 'forum-' + [string](Get-OptionalPropValue -Obj $item -Name 'venueKind' -Default 'unknown') }
        }
        $externalId = [string](Get-OptionalPropValue -Obj $item -Name 'id' -Default '')
        if (-not $externalId) { continue }
        $records.Add([ordered]@{
            schema = '1'
            kind = 'forum-thread'
            sourceId = [ordered]@{ platform = $platform; kind = 'forum-thread'; externalId = $externalId }
            product = [string](Get-OptionalPropValue -Obj $item -Name 'product' 'portfolio')
            state = $recordState
            observedAt = $ObservedAt
            updatedAt = $ObservedAt
            provenance = [ordered]@{ method = 'forum-thread-watcher'; actor = 'forum-thread-watcher.ps1' }
            url = [string](Get-OptionalPropValue -Obj $item -Name 'url' '')
            commentCount = Get-OptionalPropValue -Obj $item -Name 'commentCount' $null
            lastCommentId = [string](Get-OptionalPropValue -Obj $item -Name 'lastCommentId' '')
            lastCommentAuthor = [string](Get-OptionalPropValue -Obj $item -Name 'lastCommentAuthor' '')
            lastCommentAt = [string](Get-OptionalPropValue -Obj $item -Name 'lastCommentAt' '')
            moderationNote = [string](Get-OptionalPropValue -Obj $item -Name 'moderationNote' '')
            note = $detail
        })
    }
    return @($records.ToArray())
}

function Sync-FtwOutreachRegistry {
    param([object[]] $Records = @(), [string] $RegistryPath = '', [switch] $DryRun)

    if (-not $RegistryPath) { return [ordered]@{ enabled = $false; path = ''; total = $Records.Count; merged = 0; rejected = 0; error = '' } }
    $storageLib = Join-Path $PSScriptRoot 'harness/outreach/_storage.ps1'
    if (-not (Test-SzaFileDoPath -Path $storageLib -PathType Leaf -DotNet)) { return [ordered]@{ enabled = $true; path = $RegistryPath; total = $Records.Count; merged = 0; rejected = 0; error = 'Outreach storage library not found' } }
    try {
        . $storageLib
        $store = Read-OutreachStore -Path $RegistryPath
        $merged = 0; $rejected = 0
        foreach ($record in $Records) {
            $result = Merge-OutreachRegistryRecord -Store $store -Record $record
            if ($result.ok) { $merged++ } else { $rejected++ }
        }
        if (-not $DryRun) { Write-OutreachStore -Store $store -Path $RegistryPath }
        return [ordered]@{ enabled = $true; path = $RegistryPath; total = $Records.Count; merged = $merged; rejected = $rejected; error = '' }
    } catch {
        return [ordered]@{ enabled = $true; path = $RegistryPath; total = $Records.Count; merged = 0; rejected = 0; error = $_.Exception.Message }
    }
}

function Get-LatestDevToCommentNode {
    param([AllowEmptyCollection()][object[]] $Nodes = @())

    $best = $null
    foreach ($n in $Nodes) {
        if ($null -eq $n) { continue }
        $best = $n
        $children = @(Get-OptionalPropValue -Obj $n -Name 'children' -Default @())
        if ($children.Count -gt 0) {
            $childBest = Get-LatestDevToCommentNode -Nodes $children
            if ($null -ne $childBest) { $best = $childBest }
        }
    }
    return $best
}

function ConvertFrom-DevToApiResponse {
    param(
        [Parameter(Mandatory)][string] $ArticleJson,
        [string] $CommentsJson = ''
    )

    $art = $ArticleJson | ConvertFrom-Json
    $articleId = [string](Get-OptionalPropValue -Obj $art -Name 'id' -Default '')
    $count = [int](Get-OptionalPropValue -Obj $art -Name 'comments_count' -Default 0)
    $lastId = ''
    $lastAuthor = ''
    $lastAt = ''

    if (-not [string]::IsNullOrWhiteSpace($CommentsJson)) {
        $comments = @($CommentsJson | ConvertFrom-Json)
        $latest = Get-LatestDevToCommentNode -Nodes $comments
        if ($null -ne $latest) {
            $lastId = [string](Get-OptionalPropValue -Obj $latest -Name 'id_code' -Default '')
            $userObj = Get-OptionalPropValue -Obj $latest -Name 'user' -Default $null
            $lastAuthor = [string](Get-OptionalPropValue -Obj $userObj -Name 'username' -Default '')
            if (-not $lastAuthor) { $lastAuthor = [string](Get-OptionalPropValue -Obj $userObj -Name 'name' -Default '') }
            $lastAt = [string](Get-OptionalPropValue -Obj $latest -Name 'created_at' -Default '')
        }
    }

    return [pscustomobject]@{
        state             = 'ok'
        articleId         = $articleId
        commentCount      = $count
        lastCommentId     = $lastId
        lastCommentAuthor = $lastAuthor
        lastCommentAt     = $lastAt
        moderationNote    = ''
        detail            = "DEV.to API ok (comments=$count)"
    }
}

function ConvertFrom-HsoubHtml {
    param(
        [Parameter(Mandatory)][int] $StatusCode,
        [AllowEmptyString()][string] $Body = ''
    )

    if ($StatusCode -eq 403 -or $StatusCode -eq 429) {
        return [pscustomobject]@{
            state = 'bot-gate-anon'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (anonymous anti-bot gate)"
        }
    }
    if ($StatusCode -lt 200 -or $StatusCode -ge 300) {
        return [pscustomobject]@{
            state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode"
        }
    }

    $pendingArabic = ([char]0x0628 + [char]0x0627 + [char]0x0646 + [char]0x062a + [char]0x0638 + [char]0x0627 + [char]0x0631 + ' ' +
        [char]0x0627 + [char]0x0644 + [char]0x0645 + [char]0x0631 + [char]0x0627 + [char]0x062c + [char]0x0639 + [char]0x0629)
    if ($Body.Contains($pendingArabic)) {
        return [pscustomobject]@{
            state = 'pending-mod'; commentCount = 0; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = 'awaiting moderator review'; detail = "HTTP $StatusCode (awaiting moderator review)"
        }
    }

    $count = 0
    if ($Body -match '"commentCount"\s*:\s*(\d+)') {
        $count = [int]$Matches[1]
    }
    $idMatches = @([regex]::Matches($Body, '(?:id=["'']comment[-_]?|data-comment-id=["''])(\d+)', 'IgnoreCase'))
    $lastId = ''
    if ($idMatches.Count -gt 0) {
        $lastId = [string]$idMatches[$idMatches.Count - 1].Groups[1].Value
        if ($count -eq 0) { $count = $idMatches.Count }
    }

    return [pscustomobject]@{
        state = 'ok'; commentCount = $count; lastCommentId = $lastId; lastCommentAuthor = ''; lastCommentAt = ''
        moderationNote = ''; detail = "HTTP $StatusCode (comments=$count)"
    }
}

function ConvertFrom-RedditHtml {
    param(
        [Parameter(Mandatory)][int] $StatusCode,
        [AllowEmptyString()][string] $Body = ''
    )

    if ($StatusCode -eq 403 -or $StatusCode -eq 429) {
        return [pscustomobject]@{
            state = 'not-checked'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (anonymous rate limit or block; never bypassed)"
        }
    }
    if ($StatusCode -lt 200 -or $StatusCode -ge 300) {
        return [pscustomobject]@{
            state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode"
        }
    }

    if (-not $Body.Contains('<shreddit-post') -and -not $Body.Contains('comment-count=')) {
        return [pscustomobject]@{
            state = 'not-checked'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (anonymous JS challenge gate; never bypassed)"
        }
    }

    $count = 0
    if ($Body -match 'comment-count=["''](\d+)["'']') {
        $count = [int]$Matches[1]
    }
    $modNote = ''
    $state = 'ok'
    if ($Body -match 'removed-by-category=["'']([^"'']+)["'']') {
        $cat = $Matches[1].Trim()
        if ($cat -and $cat -ne 'null') {
            $modNote = "removed:$cat"
            $state = 'removed'
        }
    }

    $lastId = ''
    $lastAuthor = ''
    $cMatches = @([regex]::Matches($Body, '<shreddit-comment\b[^>]*>', 'IgnoreCase'))
    if ($cMatches.Count -gt 0) {
        $tag = $cMatches[$cMatches.Count - 1].Value
        if ($tag -match 'thingid=["'']([^"'']+)["'']') { $lastId = $Matches[1] }
        if ($tag -match 'author=["'']([^"'']+)["'']') { $lastAuthor = $Matches[1] }
    }

    return [pscustomobject]@{
        state = $state; commentCount = $count; lastCommentId = $lastId; lastCommentAuthor = $lastAuthor; lastCommentAt = ''
        moderationNote = $modNote; detail = "HTTP $StatusCode (comments=$count)"
    }
}

function ConvertFrom-RuBoardHtml {
    param(
        [Parameter(Mandatory)][int] $StatusCode,
        [AllowEmptyString()][string] $Body = ''
    )

    if ($StatusCode -eq 403 -or $StatusCode -eq 429) {
        return [pscustomobject]@{
            state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (requires signed-in Chrome)"
        }
    }
    if ($StatusCode -lt 200 -or $StatusCode -ge 300) {
        return [pscustomobject]@{
            state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode"
        }
    }

    $browserCheck = (-join ([int[]]@(0x041f,0x0440,0x043e,0x0432,0x0435,0x0440,0x043a,0x0430,0x0020,0x0431,0x0440,0x0430,0x0443,0x0437,0x0435,0x0440,0x0430) | ForEach-Object { [char]$_ }))
    $postMatches = @([regex]::Matches($Body, '(?:id|name)=["'']p(\d+)["'']|topic\.cgi\?forum=\d+&(?:amp;)?topic=\d+&(?:amp;)?post=(\d+)', 'IgnoreCase'))
    if ($Body.Contains($browserCheck) -or $postMatches.Count -eq 0) {
        return [pscustomobject]@{
            state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (anonymous browser check; inspect in signed-in Chrome)"
        }
    }

    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($m in $postMatches) {
        $pidVal = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        if ($pidVal -and -not $ids.Contains($pidVal)) { $ids.Add($pidVal) }
    }
    $replyCount = [Math]::Max(0, $ids.Count - 1)
    $lastId = if ($ids.Count -gt 1) { $ids[$ids.Count - 1] } else { '' }
    return [pscustomobject]@{
        state = 'ok'; commentCount = $replyCount; lastCommentId = $lastId; lastCommentAuthor = ''; lastCommentAt = ''
        moderationNote = ''; detail = "HTTP $StatusCode (replies=$replyCount)"
    }
}

function ConvertFrom-FourPdaProbe {
    param(
        [Parameter(Mandatory)][int] $StatusCode,
        [AllowEmptyString()][string] $Body = ''
    )

    if ($StatusCode -eq 403 -or $StatusCode -eq 429) {
        return [pscustomobject]@{
            state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (requires signed-in Chrome)"
        }
    }
    if ($StatusCode -lt 200 -or $StatusCode -ge 300) {
        return [pscustomobject]@{
            state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode"
        }
    }

    $postMatches = @([regex]::Matches($Body, '(?:data-post=["'']|id=["'']entry)(\d+)', 'IgnoreCase'))
    if ($postMatches.Count -eq 0) {
        return [pscustomobject]@{
            state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "HTTP $StatusCode (no topic posts visible; inspect in signed-in Chrome)"
        }
    }

    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($m in $postMatches) {
        $v = $m.Groups[1].Value
        if ($v -and -not $ids.Contains($v)) { $ids.Add($v) }
    }
    $replyCount = [Math]::Max(0, $ids.Count - 1)
    $lastId = if ($ids.Count -gt 1) { $ids[$ids.Count - 1] } else { '' }
    return [pscustomobject]@{
        state = 'ok'; commentCount = $replyCount; lastCommentId = $lastId; lastCommentAuthor = ''; lastCommentAt = ''
        moderationNote = ''; detail = "HTTP $StatusCode (replies=$replyCount)"
    }
}

function Get-ForumReplyAction {
    param(
        [Parameter(Mandatory)] $Thread,
        [string] $ChangeType = 'new-comments'
    )

    $isMod = [bool](Get-OptionalPropValue -Obj $Thread -Name 'isModerator' -Default $false)
    $isAmbig = [bool](Get-OptionalPropValue -Obj $Thread -Name 'ambiguous' -Default $false)
    $policy = [string](Get-OptionalPropValue -Obj $Thread -Name 'replyPolicy' -Default 'owner-only')

    if ($isMod -or $ChangeType -eq 'moderation-change') {
        return [pscustomobject]@{
            action = 'escalate-owner'
            tag    = 'O'
            reason = 'Moderator dialogue or moderation state change stays with the owner (PROMOTION section 1 rule 9)'
        }
    }
    if ($policy -eq 'owner-only') {
        return [pscustomobject]@{
            action = 'draft-for-owner'
            tag    = 'O'
            reason = 'Venue stays owner-only under PROMOTION section 1 rule 9'
        }
    }
    if ($isAmbig) {
        return [pscustomobject]@{
            action = 'escalate-owner'
            tag    = 'O'
            reason = 'Ambiguous or disputed question stays with the owner (PROMOTION section 1 rule 9)'
        }
    }
    return [pscustomobject]@{
        action = 'auto-reply-attended-chrome'
        tag    = 'A (attended Chrome)'
        reason = 'Factual user reply allowed in attended signed-in Chrome without per-reply approval (PROMOTION section 1 rule 9)'
    }
}

function Invoke-GmailForumFallback {
    param(
        [int] $LookbackDays = 7,
        [scriptblock] $Runner = $null
    )

    $query = "newer_than:${LookbackDays}d (from:4pda.to OR from:ru-board.com OR from:redditmail.com OR from:dev.to OR from:hsoub.com)"
    $argsList = @('search', $query, '--max', '25', '--json')

    try {
        if ($null -ne $Runner) {
            $res = & $Runner $argsList
            $code = [int](Get-OptionalPropValue $res 'code' 1)
            $outText = [string](Get-OptionalPropValue $res 'output' '')
        } else {
            $cmd = Get-Command 'gmail' -ErrorAction SilentlyContinue
            if ($null -eq $cmd) {
                return [pscustomobject]@{ status = 'unavailable'; reason = 'gmail CLI not found'; alerts = @() }
            }
            $raw = & gmail @argsList 2>&1
            $code = $LASTEXITCODE
            $outText = (@($raw) -join "`n").Trim()
        }

        if ($code -ne 0 -or $outText -match '(?i)not logged in|auth login') {
            $reason = if ($outText) { ($outText -split "`r?`n")[0] } else { "gmail exited $code" }
            return [pscustomobject]@{ status = 'unavailable'; reason = $reason; alerts = @() }
        }

        if ([string]::IsNullOrWhiteSpace($outText) -or $outText -eq '[]' -or $outText -eq 'null') {
            return [pscustomobject]@{ status = 'ok'; reason = ''; alerts = @() }
        }

        $parsed = $outText | ConvertFrom-Json
        $msgs = if ($parsed -is [System.Array]) { @($parsed) }
            elseif ($null -ne (Get-OptionalPropValue $parsed 'messages' $null)) { @($parsed.messages) }
            else { @($parsed) }

        $alerts = foreach ($m in $msgs) {
            if ($null -eq $m) { continue }
            $mid = [string](Get-OptionalPropValue $m 'id' '')
            if (-not $mid) { $mid = [string](Get-OptionalPropValue $m 'threadId' '') }
            if (-not $mid) { continue }
            [pscustomobject]@{
                id      = $mid
                from    = [string](Get-OptionalPropValue $m 'from' '')
                subject = [string](Get-OptionalPropValue $m 'subject' '')
                date    = [string](Get-OptionalPropValue $m 'date' '')
                snippet = [string](Get-OptionalPropValue $m 'snippet' '')
            }
        }
        return [pscustomobject]@{ status = 'ok'; reason = ''; alerts = @($alerts) }
    } catch {
        return [pscustomobject]@{ status = 'unavailable'; reason = $_.Exception.Message; alerts = @() }
    }
}

function Invoke-ForumThreadProbe {
    param(
        [Parameter(Mandatory)] $Thread,
        [System.Net.Http.HttpClient] $Client = $null,
        [switch] $Offline
    )

    if ($Offline) {
        if ($Thread.monitorMode -eq 'chrome-or-gmail') {
            return [pscustomobject]@{
                state = 'needs-chrome'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
                moderationNote = ''; detail = 'offline (requires signed-in Chrome)'
            }
        }
        return [pscustomobject]@{
            state = 'not-checked'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = 'offline mode'
        }
    }

    try {
        if ($Thread.venueKind -eq 'devto') {
            $uri = [Uri]$Thread.url
            $seg = $uri.AbsolutePath.Trim('/')
            $artUrl = "https://dev.to/api/articles/$seg"
            $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $artUrl)
            $resp = $Client.SendAsync($req).GetAwaiter().GetResult()
            try {
                $code = [int]$resp.StatusCode
                $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                if ($code -lt 200 -or $code -ge 300) {
                    return [pscustomobject]@{
                        state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
                        moderationNote = ''; detail = "DEV.to API HTTP $code"
                    }
                }
                $parsed = ConvertFrom-DevToApiResponse -ArticleJson $body
                $commentsJson = ''
                if ($parsed.commentCount -gt 0 -and $parsed.articleId) {
                    $cReq = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, "https://dev.to/api/comments?a_id=$($parsed.articleId)")
                    $cResp = $Client.SendAsync($cReq).GetAwaiter().GetResult()
                    try {
                        if ([int]$cResp.StatusCode -ge 200 -and [int]$cResp.StatusCode -lt 300) {
                            $commentsJson = $cResp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                        }
                    } finally {
                        $cResp.Dispose()
                        $cReq.Dispose()
                    }
                    $parsed = ConvertFrom-DevToApiResponse -ArticleJson $body -CommentsJson $commentsJson
                }
                return $parsed
            } finally {
                $resp.Dispose()
                $req.Dispose()
            }
        }

        $req2 = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $Thread.url)
        $resp2 = $Client.SendAsync($req2).GetAwaiter().GetResult()
        try {
            $code2 = [int]$resp2.StatusCode
            $body2 = $resp2.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            switch ($Thread.venueKind) {
                'hsoub'   { return (ConvertFrom-HsoubHtml -StatusCode $code2 -Body $body2) }
                'reddit'  { return (ConvertFrom-RedditHtml -StatusCode $code2 -Body $body2) }
                'ruboard' { return (ConvertFrom-RuBoardHtml -StatusCode $code2 -Body $body2) }
                '4pda'    { return (ConvertFrom-FourPdaProbe -StatusCode $code2 -Body $body2) }
                default {
                    $st = if ($code2 -ge 200 -and $code2 -lt 300) { 'ok' } else { 'error' }
                    return [pscustomobject]@{
                        state = $st; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
                        moderationNote = ''; detail = "HTTP $code2"
                    }
                }
            }
        } finally {
            $resp2.Dispose()
            $req2.Dispose()
        }
    } catch {
        $msg = $_.Exception.Message
        if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
        return [pscustomobject]@{
            state = 'error'; commentCount = $null; lastCommentId = ''; lastCommentAuthor = ''; lastCommentAt = ''
            moderationNote = ''; detail = "Network/request error: $msg"
        }
    }
}

function Compare-ForumThreadState {
    param(
        [AllowNull()] $Previous,
        [Parameter(Mandatory)][object[]] $CurrentItems,
        [AllowNull()] $GmailResult,
        [Parameter(Mandatory)][string] $CheckedAt
    )

    $prevMap = @{}
    $prevGmailIds = @()
    $hasPrev = ($null -ne $Previous)
    if ($hasPrev) {
        foreach ($p in @(Get-OptionalPropValue -Obj $Previous -Name 'items' -Default @())) {
            $pidKey = [string](Get-OptionalPropValue $p 'id' '')
            if ($pidKey) { $prevMap[$pidKey] = $p }
        }
        $prevGmailIds = @(@(Get-OptionalPropValue -Obj $Previous -Name 'gmailSeenIds' -Default @()) | ForEach-Object { [string]$_ })
    }

    $changes = [System.Collections.Generic.List[object]]::new()
    $curIds = @{}

    foreach ($cur in $CurrentItems) {
        $curIds[$cur.id] = $true
        $prev = if ($prevMap.ContainsKey($cur.id)) { $prevMap[$cur.id] } else { $null }

        # A topic that was not read this time keeps its last known post: a day without the browser is no change, and the
        # next reading is compared with the post really seen last.
        if ($null -ne $prev -and [string](Get-OptionalPropValue $cur 'state' '') -in @('needs-chrome', 'not-checked', 'offline') -and
            [string](Get-OptionalPropValue $prev 'lastCommentId' '')) {
            foreach ($n in @('state', 'commentCount', 'lastCommentId', 'lastCommentAuthor', 'lastCommentAt', 'moderationNote')) {
                $cur | Add-Member -NotePropertyName $n -NotePropertyValue (Get-OptionalPropValue $prev $n $null) -Force
            }
        }

        $curCount = Get-OptionalPropValue $cur 'commentCount' $null
        $curLastId = [string](Get-OptionalPropValue $cur 'lastCommentId' '')
        $curMod = [string](Get-OptionalPropValue $cur 'moderationNote' '')
        $curState = [string](Get-OptionalPropValue $cur 'state' '')
        $curIsMod = [bool](Get-OptionalPropValue $cur 'isModerator' $false)
        $curAmbig = [bool](Get-OptionalPropValue $cur 'ambiguous' $false)

        if ($null -eq $prev) {
            if ($hasPrev) {
                $routing = if (($null -ne $curCount -and [int]$curCount -gt 0) -or $curIsMod -or $curAmbig) {
                    Get-ForumReplyAction -Thread $cur -ChangeType 'new-comments'
                } else { $null }
                $changes.Add([pscustomobject]@{
                    id = $cur.id; type = 'new-thread'; url = $cur.url; product = $cur.product; language = $cur.language
                    detail = "Thread added to watch inventory ($curState)"
                    routing = $routing
                })
            } elseif (($null -ne $curCount -and [int]$curCount -gt 0) -or $curIsMod -or $curAmbig -or $curMod) {
                $cType = if ($curMod -and $curState -eq 'removed') { 'moderation-change' } else { 'new-comments' }
                $routing = Get-ForumReplyAction -Thread $cur -ChangeType $cType
                $changes.Add([pscustomobject]@{
                    id = $cur.id; type = $cType; url = $cur.url; product = $cur.product; language = $cur.language
                    detail = "Initial baseline observed activity ($curState, comments=$curCount)"
                    routing = $routing
                })
            }
            continue
        }

        $prevCount = Get-OptionalPropValue $prev 'commentCount' $null
        $prevLastId = [string](Get-OptionalPropValue $prev 'lastCommentId' '')
        $prevMod = [string](Get-OptionalPropValue $prev 'moderationNote' '')
        $prevState = [string](Get-OptionalPropValue $prev 'state' '')

        $modChanged = ($curMod -cne $prevMod) -or (
            ($curState -ne $prevState) -and ($curState -in @('pending-mod', 'removed') -or $prevState -in @('pending-mod', 'removed'))
        )
        if ($modChanged) {
            $routing = Get-ForumReplyAction -Thread $cur -ChangeType 'moderation-change'
            $changes.Add([pscustomobject]@{
                id = $cur.id; type = 'moderation-change'; url = $cur.url; product = $cur.product; language = $cur.language
                detail = "Moderation state changed: $prevState/$prevMod -> $curState/$curMod"
                routing = $routing
            })
        }

        $countIncreased = ($null -ne $curCount -and $null -ne $prevCount -and [int]$curCount -gt [int]$prevCount) -or
            ($null -ne $curCount -and $null -eq $prevCount -and [int]$curCount -gt 0)
        $idAdvanced = ($curLastId -and $curLastId -cne $prevLastId)
        if ($countIncreased -or $idAdvanced) {
            # Our own post answers nobody's question: it is recorded and routed nowhere.
            $isOwn = [bool](Get-OptionalPropValue $cur 'isOwn' $false)
            $routing = if ($isOwn) { $null } else { Get-ForumReplyAction -Thread $cur -ChangeType 'new-comments' }
            $changes.Add([pscustomobject]@{
                id = $cur.id; type = 'new-comments'; url = $cur.url; product = $cur.product; language = $cur.language
                detail = "Comment activity: count $prevCount -> $curCount, lastId '$prevLastId' -> '$curLastId'"
                routing = $routing
            })
        } elseif (-not $modChanged -and $curState -cne $prevState) {
            $changes.Add([pscustomobject]@{
                id = $cur.id; type = 'state-change'; url = $cur.url; product = $cur.product; language = $cur.language
                detail = "Probe state changed: $prevState -> $curState"
                routing = $null
            })
        }
    }

    if ($hasPrev) {
        foreach ($oldId in $prevMap.Keys) {
            if (-not $curIds.ContainsKey($oldId)) {
                $old = $prevMap[$oldId]
                $changes.Add([pscustomobject]@{
                    id = $oldId; type = 'removed-thread'; url = [string](Get-OptionalPropValue $old 'url' '')
                    product = [string](Get-OptionalPropValue $old 'product' '')
                    language = [string](Get-OptionalPropValue $old 'language' '')
                    detail = 'Thread removed from inventory'
                    routing = $null
                })
            }
        }
    }

    $seenSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($gid in $prevGmailIds) { if ($gid) { [void]$seenSet.Add($gid) } }
    $newAlerts = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $GmailResult -and $GmailResult.status -eq 'ok') {
        foreach ($a in @($GmailResult.alerts)) {
            if ($a.id -and -not $seenSet.Contains($a.id)) {
                [void]$seenSet.Add($a.id)
                $newAlerts.Add($a)
            }
        }
    }

    $changed = (-not $hasPrev) -or ($changes.Count -gt 0) -or ($newAlerts.Count -gt 0)
    $sortedSeen = @($seenSet | Sort-Object)

    $snapshotItems = @($CurrentItems | Sort-Object id | ForEach-Object {
        [ordered]@{
            id                = $_.id
            url               = $_.url
            venueKind         = $_.venueKind
            language          = $_.language
            replyPolicy       = $_.replyPolicy
            monitorMode       = $_.monitorMode
            repo              = $_.repo
            product           = $_.product
            venue             = $_.venue
            state             = $_.state
            commentCount      = $_.commentCount
            lastCommentId     = $_.lastCommentId
            lastCommentAuthor = $_.lastCommentAuthor
            lastCommentAt     = $_.lastCommentAt
            moderationNote    = $_.moderationNote
            sources           = @($_.sources)
        }
    })

    $nextState = [ordered]@{
        schema       = 1
        checkedAt    = $CheckedAt
        gmailStatus  = if ($null -ne $GmailResult) { $GmailResult.status } else { 'skipped' }
        gmailSeenIds = $sortedSeen
        items        = $snapshotItems
    }

    return [pscustomobject]@{
        changed        = $changed
        changes        = @($changes.ToArray())
        newGmailAlerts = @($newAlerts.ToArray())
        nextState      = $nextState
    }
}

function Write-ForumReplyDraft {
    param(
        [Parameter(Mandatory)][string] $DraftDir,
        [Parameter(Mandatory)] $Thread,
        [Parameter(Mandatory)] $Change
    )

    if ($null -eq $Change.routing) { return '' }
    if (Test-Path -LiteralPath 'function:New-SzaFileDoDirectory') { New-SzaFileDoDirectory -Path $DraftDir -Permanent }
    else { $null = New-Item -ItemType Directory -Force -Path $DraftDir }
    $safeId = ($Thread.id -replace '[^A-Za-z0-9_-]', '_')
    $outPath = Join-Path $DraftDir "${safeId}.md"

    $lines = @(
        "# Forum Reply Triage: $($Thread.id)"
        ""
        "- **Thread URL:** $($Thread.url)"
        "- **Product / Repo:** $($Thread.product) ($($Thread.repo))"
        "- **Venue:** $($Thread.venueKind) | **Language:** $($Thread.language)"
        "- **Detection:** $($Change.type) - $($Change.detail)"
        "- **Routing:** ``$($Change.routing.action)`` (**$($Change.routing.tag)**) - $($Change.routing.reason)"
        "- **Last comment author / id / at:** $($Thread.lastCommentAuthor) | $($Thread.lastCommentId) | $($Thread.lastCommentAt)"
        "- **Snippet:** $($Thread.snippet)"
        ""
        "## Pre-post checks (mandatory before posting)"
        ""
        "- [ ] Verify every factual claim against the product's released tag/source (``PROMOTION.md`` section 1 rule 4)."
        "- [ ] Re-read the live venue rules before posting (``PROMOTION.md`` section 6)."
        "- [ ] Reply in thread language ``$($Thread.language)`` with zero competitor names and no unrequested AI label."
        "- [ ] Re-read the last page right before submitting so no already-answered question is answered twice."
        "- [ ] Record the new ``lastCommentId`` and ``commentCount`` in the watcher state."
    )
    $draftContent = ($lines -join "`n") + "`n"
    if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $outPath -Content $draftContent -Replace }
    else { [System.IO.File]::WriteAllText($outPath, $draftContent, [System.Text.UTF8Encoding]::new($false)) }
    return $outPath
}

function Invoke-ForumThreadWatcher {
    param(
        [string] $ReportPath = '',
        [string[]] $LedgerPath = @(),
        [string] $ReleasesJsonPath = '',
        [switch] $UsePqReleases,
        [string[]] $ChannelsJsonPath = @(),
        [string] $StatePath = (Join-Path (Get-Location).Path 'forum-threads-state.json'),
        [string] $OutreachRegistryPath = '',
        [string] $ChromeSnapshotPath = '',
        [switch] $CheckGmail,
        [int] $GmailLookbackDays = 7,
        [string] $DraftDir = '',
        [int] $TimeoutSec = 15,
        [switch] $Offline,
        [switch] $DryRun,
        [switch] $Quiet,
        [switch] $Json,
        [scriptblock] $ProbeRunner = $null,
        [scriptblock] $GmailRunner = $null
    )

    if ($TimeoutSec -lt 1) {
        Write-Error 'TimeoutSec must be at least 1.' -ErrorAction Continue
        return [pscustomobject]@{ exitCode = 2; error = 'TimeoutSec must be at least 1.' }
    }
    if ($GmailLookbackDays -lt 1) {
        Write-Error 'GmailLookbackDays must be at least 1.' -ErrorAction Continue
        return [pscustomobject]@{ exitCode = 2; error = 'GmailLookbackDays must be at least 1.' }
    }

    $rawRecords = [System.Collections.Generic.List[object]]::new()

    if ($ReportPath) {
        if (-not (Test-SzaFileDoPath -Path $ReportPath -PathType Leaf)) {
            Write-Error "Report file not found: $ReportPath" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Report file not found: $ReportPath" }
        }
        $repLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $ReportPath } else { [System.IO.File]::ReadAllText($ReportPath, [System.Text.UTF8Encoding]::new($false)) -split '\r?\n' }
        foreach ($r in @(Read-ForumThreadsFromReport -Lines $repLines)) { $rawRecords.Add($r) }
    }

    $given = @(@($LedgerPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $givenThere = @(Test-SzaFileDoPaths -Path $given -PathType Leaf)
    $givenIndex = -1
    foreach ($lp in $given) {
        $givenIndex++
        if (-not $givenThere[$givenIndex]) {
            Write-Error "Ledger file not found: $lp" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Ledger file not found: $lp" }
        }
        $ledLines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $lp } else { [System.IO.File]::ReadAllText($lp, [System.Text.UTF8Encoding]::new($false)) -split '\r?\n' }
        foreach ($r in @(Read-ForumThreadsFromLedger -Lines $ledLines)) { $rawRecords.Add($r) }
    }

    $given = @(@($ChannelsJsonPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $givenThere = @(Test-SzaFileDoPaths -Path $given -PathType Leaf)
    $givenIndex = -1
    foreach ($cp in $given) {
        $givenIndex++
        if (-not $givenThere[$givenIndex]) {
            Write-Error "Channels file not found: $cp" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Channels file not found: $cp" }
        }
        $channelsRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $cp -PreserveEol } else { [System.IO.File]::ReadAllText($cp, [System.Text.UTF8Encoding]::new($false)) }
        foreach ($r in @(Read-ForumThreadsFromChannelsJson -JsonText $channelsRaw)) { $rawRecords.Add($r) }
    }

    if ($ReleasesJsonPath) {
        if (-not (Test-SzaFileDoPath -Path $ReleasesJsonPath -PathType Leaf)) {
            Write-Error "Releases JSON file not found: $ReleasesJsonPath" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Releases JSON file not found: $ReleasesJsonPath" }
        }
        $relRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $ReleasesJsonPath -PreserveEol } else { [System.IO.File]::ReadAllText($ReleasesJsonPath, [System.Text.UTF8Encoding]::new($false)) }
        foreach ($r in @(Read-ForumThreadsFromReleasesJson -JsonText $relRaw)) { $rawRecords.Add($r) }
    }

    if ($UsePqReleases) {
        $pqScript = Join-Path $PSScriptRoot 'harness/portfolio/pq.ps1'
        if (-not (Test-SzaFileDoPath -Path $pqScript -PathType Leaf)) {
            Write-Error "Portfolio script not found: $pqScript" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Portfolio script not found: $pqScript" }
        }
        $pqOut = & pwsh -NoProfile -File $pqScript releases -Json 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Error ("pq releases -Json failed (exit {0})" -f $LASTEXITCODE) -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "pq releases -Json failed (exit $LASTEXITCODE)" }
        }
        $pqText = (@($pqOut) -join "`n")
        $jsonStart = $pqText.IndexOf('{')
        if ($jsonStart -lt 0) {
            Write-Error 'pq releases -Json returned no JSON object.' -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = 'pq releases -Json returned no JSON object.' }
        }
        foreach ($r in @(Read-ForumThreadsFromReleasesJson -JsonText $pqText.Substring($jsonStart))) { $rawRecords.Add($r) }
    }

    $threads = @(Merge-ForumThreadInventory -Records @($rawRecords.ToArray()))
    if ($threads.Count -eq 0) {
        Write-Error 'No forum threads discovered from inputs.' -ErrorAction Continue
        return [pscustomobject]@{ exitCode = 2; error = 'No forum threads discovered from inputs.' }
    }

    $chromeById = @{}
    if ($ChromeSnapshotPath) {
        if (-not (Test-SzaFileDoPath -Path $ChromeSnapshotPath -PathType Leaf)) {
            Write-Error "Chrome snapshot file not found: $ChromeSnapshotPath" -ErrorAction Continue
            return [pscustomobject]@{ exitCode = 2; error = "Chrome snapshot file not found: $ChromeSnapshotPath" }
        }
        $snapRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $ChromeSnapshotPath -PreserveEol } else { [System.IO.File]::ReadAllText($ChromeSnapshotPath, [System.Text.UTF8Encoding]::new($false)) }
        $snapParsed = $snapRaw | ConvertFrom-Json
        $snapItems = if ($snapParsed -is [System.Array]) { @($snapParsed) } else { @(Get-OptionalPropValue $snapParsed 'items' @()) }
        foreach ($si in $snapItems) {
            $sid = [string](Get-OptionalPropValue $si 'id' '')
            if (-not $sid) {
                $surl = [string](Get-OptionalPropValue $si 'url' '')
                if ($surl) { $sid = (Get-ForumThreadIdentity -Url $surl).id }
            }
            if ($sid) { $chromeById[$sid] = $si }
        }
    }

    $handler = $null
    $client = $null
    $observed = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($th in $threads) {
            $probe = $null
            $isMod = $false
            $isAmbig = $false
            $isOwn = $false
            $snippet = ''

            if ($chromeById.ContainsKey($th.id)) {
                $ci = $chromeById[$th.id]
                $cState = [string](Get-OptionalPropValue $ci 'state' 'ok')
                $cCount = Get-OptionalPropValue $ci 'commentCount' $null
                $probe = [pscustomobject]@{
                    state             = $cState
                    commentCount      = if ($null -ne $cCount) { [int]$cCount } else { $null }
                    lastCommentId     = [string](Get-OptionalPropValue $ci 'lastCommentId' '')
                    lastCommentAuthor = [string](Get-OptionalPropValue $ci 'lastCommentAuthor' '')
                    lastCommentAt     = [string](Get-OptionalPropValue $ci 'lastCommentAt' '')
                    moderationNote    = [string](Get-OptionalPropValue $ci 'moderationNote' '')
                    detail            = 'checked via Chrome snapshot'
                }
                $isMod = [bool](Get-OptionalPropValue $ci 'isModerator' $false)
                $isAmbig = [bool](Get-OptionalPropValue $ci 'ambiguous' $false)
                $isOwn = [bool](Get-OptionalPropValue $ci 'isOwn' $false)
                $snippet = [string](Get-OptionalPropValue $ci 'snippet' '')
            } elseif ($null -ne $ProbeRunner) {
                $probe = & $ProbeRunner $th
            } else {
                if (-not $Offline -and $null -eq $client) {
                    $handler = [System.Net.Http.HttpClientHandler]::new()
                    $handler.AllowAutoRedirect = $true
                    $handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
                    $client = [System.Net.Http.HttpClient]::new($handler)
                    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
                    $client.DefaultRequestHeaders.UserAgent.ParseAdd('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36')
                    $client.DefaultRequestHeaders.Accept.ParseAdd('text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8')
                }
                $probe = Invoke-ForumThreadProbe -Thread $th -Client $client -Offline:$Offline
            }

            $observed.Add([pscustomobject]@{
                id                = $th.id
                url               = $th.url
                venueKind         = $th.venueKind
                language          = $th.language
                replyPolicy       = $th.replyPolicy
                monitorMode       = $th.monitorMode
                repo              = $th.repo
                product           = $th.product
                venue             = $th.venue
                sources           = $th.sources
                state             = $probe.state
                commentCount      = $probe.commentCount
                lastCommentId     = $probe.lastCommentId
                lastCommentAuthor = $probe.lastCommentAuthor
                lastCommentAt     = $probe.lastCommentAt
                moderationNote    = $probe.moderationNote
                detail            = $probe.detail
                isModerator       = $isMod
                ambiguous         = $isAmbig
                isOwn             = $isOwn
                snippet           = $snippet
            })
        }
    } finally {
        if ($null -ne $client) { $client.Dispose() }
        if ($null -ne $handler) { $handler.Dispose() }
    }

    $gmailResult = if ($CheckGmail) {
        Invoke-GmailForumFallback -LookbackDays $GmailLookbackDays -Runner $GmailRunner
    } else {
        [pscustomobject]@{ status = 'skipped'; reason = ''; alerts = @() }
    }

    $checkedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
    $outreachRegistryPath = $OutreachRegistryPath
    if (-not $outreachRegistryPath -and ($UsePqReleases -or @($ChannelsJsonPath).Count -gt 0)) {
        try {
            . (Join-Path $PSScriptRoot 'harness/portfolio/lib/paths.ps1')
            $outreachRegistryPath = Join-Path (Get-PqRoot) 'outreach-registry.json'
        } catch { $outreachRegistryPath = '' }
    }
    $outreachRecords = @(ConvertTo-FtwOutreachRecords -Items @($observed.ToArray()) -ObservedAt $checkedAt)
    $outreachResult = Sync-FtwOutreachRegistry -Records $outreachRecords -RegistryPath $outreachRegistryPath -DryRun:$DryRun

    $previous = $null
    if (Test-SzaFileDoPath -Path $StatePath -PathType Leaf) {
        try {
            $prevRaw = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $StatePath -PreserveEol } else { [System.IO.File]::ReadAllText($StatePath, [System.Text.UTF8Encoding]::new($false)) }
            $previous = $prevRaw | ConvertFrom-Json
        } catch {
            $previous = $null
        }
    }

    $checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
    $obsArray = @($observed.ToArray())
    $cmp = Compare-ForumThreadState -Previous $previous -CurrentItems $obsArray -GmailResult $gmailResult -CheckedAt $checkedAt

    $draftFiles = [System.Collections.Generic.List[string]]::new()
    if ($cmp.changed -and -not $DryRun) {
        $stateParent = Split-Path -Parent $StatePath
        if ($stateParent) {
            if (Test-Path -LiteralPath 'function:New-SzaFileDoDirectory') { New-SzaFileDoDirectory -Path $stateParent -Permanent }
            else { $null = New-Item -ItemType Directory -Force -Path $stateParent }
        }
        $stateJson = ($cmp.nextState | ConvertTo-Json -Depth 6) + "`n"
        if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $StatePath -Content $stateJson -Replace }
        else { [System.IO.File]::WriteAllText($StatePath, $stateJson, [System.Text.UTF8Encoding]::new($false)) }

        if ($DraftDir) {
            $obsById = @{}
            foreach ($o in $obsArray) { $obsById[$o.id] = $o }
            foreach ($ch in $cmp.changes) {
                if ($null -ne $ch.routing -and $obsById.ContainsKey($ch.id)) {
                    $df = Write-ForumReplyDraft -DraftDir $DraftDir -Thread $obsById[$ch.id] -Change $ch
                    if ($df) { $draftFiles.Add($df) }
                }
            }
        }
    }

    $errorCount = @($obsArray | Where-Object { $_.state -eq 'error' }).Count
    if ($outreachResult.error -or $outreachResult.rejected -gt 0) { $errorCount++ }
    $exitCode = if ($errorCount -gt 0) { 1 } else { 0 }

    return [pscustomobject]@{
        exitCode       = $exitCode
        checkedAt      = $checkedAt
        changed        = $cmp.changed
        dryRun         = $DryRun.IsPresent
        threadCount    = $obsArray.Count
        errorCount     = $errorCount
        gmail          = $gmailResult
        outreachRegistry = $outreachResult
        changes        = @($cmp.changes)
        newGmailAlerts = @($cmp.newGmailAlerts)
        draftFiles     = @($draftFiles.ToArray())
        items          = $obsArray
    }
}

function Format-ForumThreadWatcherOutput {
    param(
        [Parameter(Mandatory)] $Result,
        [switch] $Json,
        [switch] $Quiet
    )

    if ($Result.exitCode -eq 2) { return }

    if ($Json) {
        $payload = [pscustomobject]@{
            checkedAt      = $Result.checkedAt
            changed        = $Result.changed
            dryRun         = $Result.dryRun
            threadCount    = $Result.threadCount
            errorCount     = $Result.errorCount
            gmail          = $Result.gmail
            outreachRegistry = $Result.outreachRegistry
            changes        = $Result.changes
            newGmailAlerts = $Result.newGmailAlerts
            draftFiles     = $Result.draftFiles
            items          = $Result.items
        }
        Write-Output ($payload | ConvertTo-Json -Depth 6)
        return
    }

    if (-not $Result.changed -and $Quiet) { return }

    foreach ($it in $Result.items) {
        $cText = if ($null -ne $it.commentCount) { "comments=$($it.commentCount)" } else { 'comments=n/a' }
        Write-Output ("[{0}] {1} | {2} | {3} | {4} ({5})" -f $it.state, $it.id, $it.product, $cText, $it.url, $it.detail)
    }
    foreach ($ch in $Result.changes) {
        $rText = if ($null -ne $ch.routing) { " -> $($ch.routing.action) [$($ch.routing.tag)]" } else { '' }
        Write-Output ("CHANGE [{0}] {1}: {2}{3}" -f $ch.type, $ch.id, $ch.detail, $rText)
    }
    if ($Result.newGmailAlerts.Count -gt 0) {
        Write-Output ("GMAIL_ALERTS: {0} new alert(s)" -f $Result.newGmailAlerts.Count)
    }
    if ($Result.changed) {
        Write-Output ("CHANGED: {0} thread(s) checked; state {1}." -f $Result.threadCount, $(if ($Result.dryRun) { 'not written (dry run)' } else { 'saved' }))
    } else {
        Write-Output ("NO_CHANGE: {0} thread(s) checked; nothing to report." -f $Result.threadCount)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if ($Help) {
        Get-Help $PSCommandPath -Detailed
        exit 0
    }
    $result = Invoke-ForumThreadWatcher `
        -ReportPath $ReportPath `
        -LedgerPath $LedgerPath `
        -ReleasesJsonPath $ReleasesJsonPath `
        -UsePqReleases:$UsePqReleases `
        -ChannelsJsonPath $ChannelsJsonPath `
        -StatePath $StatePath `
        -OutreachRegistryPath $OutreachRegistryPath `
        -ChromeSnapshotPath $ChromeSnapshotPath `
        -CheckGmail:$CheckGmail `
        -GmailLookbackDays $GmailLookbackDays `
        -DraftDir $DraftDir `
        -TimeoutSec $TimeoutSec `
        -Offline:$Offline `
        -DryRun:$DryRun `
        -Quiet:$Quiet `
        -Json:$Json
    Format-ForumThreadWatcherOutput -Result $result -Json:$Json -Quiet:$Quiet
    exit $result.exitCode
}
