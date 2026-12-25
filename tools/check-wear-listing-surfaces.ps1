#requires -Version 7.0
<#
.SYNOPSIS
    Static Wear OS store-listing surface parity gate (GOOGLE-PLAY section F).

.DESCRIPTION
    Without -Live, compares Wear OS surfaces declared in a watch bundle's
    AndroidManifest.xml (or the repository's non-test/non-sideload Wear source
    sets) against every Google Play listing language's full description:
      - tile services (androidx.wear.tiles.action.BIND_TILE_PROVIDER or
        com.google.android.wearable.permission.BIND_TILE_PROVIDER)
      - complication data sources (ACTION_COMPLICATION_UPDATE_REQUEST or
        com.google.android.wearable.permission.BIND_COMPLICATION_PROVIDER)
      - watch faces (Watch Face Format property com.google.wear.watchface.format.version
        or android.service.wallpaper.WallpaperService)

    Every listing language's full description must name each surface the watch
    bundle declares and must not claim a Wear surface the bundle does not ship
    (explicit separate watch-face package references and complication modifiers
    such as "watch face complications" are distinguished).

    Without -ListingPath and without -Live, the app listing is the first of
    these that holds one:
      play/listing, publishing/play/listing, docs/play/PLAY_LISTING*.md,
      fastlane/metadata/android, meta/listing
    A listing folder has one folder per language with full_description.txt or
    listing.json (its "fullDescription" text), or PLAY_LISTING*.md files.

    With -Live, reads the live store listings from Google Play via the Play
    Developer API (edits.insert -> edits.listings.list -> edits.delete) under the
    machine-wide GOOGLE-PLAY 0.5 section 9 per-application lock, using
    -ServiceAccountKey or SZA_PLAY_SERVICE_ACCOUNT_JSON and resolving the
    application id from -ApplicationId or channels.json (dev/releases or
    docs/releases).

    Usage:
      pwsh -NoProfile -File tools/check-wear-listing-surfaces.ps1 [-RepoRoot <path>] [-ManifestPath <path>...] [-ListingPath <path>...] [-Target auto|app|watchface] [-Live] [-ApplicationId <id>] [-ServiceAccountKey <path>] [-Json] [-Help]

    Exit codes:
      0 = PASS (all Wear OS targets match every listing language, or none exist)
      1 = FAIL (missing surface mention, over-claim, or missing listing)
      2 = COULD NOT VERIFY (PowerShell < 7, missing path, malformed XML or listing JSON, missing credential/app id, held Play lock, or API failure)
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [string[]]$ManifestPath = @(),
    [string[]]$ListingPath = @(),
    [ValidateSet('auto', 'app', 'watchface')]
    [string]$Target = 'auto',
    [switch]$Live,
    [string]$ApplicationId = '',
    [string]$ServiceAccountKey = '',
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot 'harness/_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error "check-wear-listing-surfaces: needs PowerShell 7+ (running $($PSVersionTable.PSVersion))" -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$script:AndroidNs = 'http://schemas.android.com/apk/res/android'
$script:ToolsNs = 'http://schemas.android.com/tools'
$script:ExcludedDirs = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        '.git', '.gradle', '.idea', '.kotlin', 'build', 'build-logic', 'buildSrc',
        'temp', 'PLAN', 'node_modules', 'docs', 'site', 'assets', 'DOWNLOADS',
        '.claude', '.vscode', 'gradle', 'out', 'dist'
    ),
    [System.StringComparer]::OrdinalIgnoreCase
)

# Per-language and universal patterns for the 13 portfolio languages.
$script:WatchContextPatterns = @{
    en = '\b(?:wear\s*os|smart\s*watch(?:es)?|watch(?:es)?|wrist)\b'
    ru = '(?:\bwear\s*os\b|(?<![\p{L}])(?:смарт-?час\p{L}*|час(?:ы|ов|ам|ами|ах)|наручн\p{L}*|запясть\p{L}*))'
    uk = '(?:\bwear\s*os\b|(?<![\p{L}])(?:смарт-?годинник\p{L}*|годинник\p{L}*|наручн\p{L}*|зап[\x27\u2019]яст\p{L}*))'
    de = '(?:\bwear\s*os\b|\b(?:smart\s*uhr(?:en)?|uhr(?:en)?|handgelenk)\b)'
    es = '(?:\bwear\s*os\b|\b(?:reloj(?:es)?|muñeca)\b)'
    fr = '(?:\bwear\s*os\b|\b(?:montre(?:s)?|poignet)\b)'
    it = '(?:\bwear\s*os\b|\b(?:orologi[o]?|polso)\b)'
    pt = '(?:\bwear\s*os\b|\b(?:rel[oó]gio(?:s)?|pulso)\b)'
    ar = '(?:\bwear\s*os\b|(?<![\p{L}])ساع(?:ة(?!\s+(?:ال)?إيقاف)|ات|تك|تي)|معصم)'
    bn = '(?:\bwear\s*os\b|স্মার্টওয়াচ|ঘড়ি(?:তে|র)?|কব্জি)'
    hi = '(?:\bwear\s*os\b|स्मार्टवॉच|घड़ी|घड़ियों|कलाई)'
    ur = '(?:\bwear\s*os\b|اسمارٹ\s*واچ|گھڑی|کلائی)'
    zh = '(?:\bwear\s*os\b|手表|手錶|腕表|腕錶|手腕)'
}

$script:QuickSettingsStripPatterns = @(
    '(?i)\bquick[- ]settings?\s+tiles?\b',
    '(?i)плитк\p{L}*\s+(?:быстр\p{L}*\s+настро\p{L}*|панели\s+уведомлений)',
    '(?i)плитк\p{L}*\s+(?:швидк\p{L}*\s+налаштув\p{L}*|панелі\s+сповіщень)',
    '(?i)\bSchnelleinstellung\p{L}*\s*[- ]?Kachel\p{L}*',
    '(?i)\b(?:mosaico|tarjeta|cuadro|icono)s?\s+de\s+ajustes?\s+r[aá]pidos?',
    '(?i)\b(?:tuile|carte|vignette)s?\s+(?:de\s+)?r[eé]glages?\s+rapides?',
    '(?i)\b(?:riquadr[oi]|tesser[ae]|sched[ae])\s+(?:delle\s+|di\s+)?impostazioni\s+rapide',
    '(?i)\b(?:bloco|cart[aã]o|cart[oõ]es|mosaico)s?\s+(?:de\s+)?configura[cç][oõ]es\s+r[aá]pidas',
    'بطاق(?:ة|ات)\s+الإعدادات\s+السريعة|لوح(?:ة|ات)\s+الإعدادات\s+السريعة',
    'দ্রুত\s+সেটিংস\s+টাইল',
    'क्विक\s+सेटिंग्स\s+टाइल',
    'فوری\s+ترتیبات\s+ٹائل',
    '快[捷速]设置(?:磁贴|瓷贴|图块|功能块)?|快[捷速]設定(?:磁貼|圖塊|功能塊)?'
)

$script:TilePatterns = @{
    en = '\btiles?\b'
    ru = '(?<![\p{L}])(?:плитк\p{L}*|плиток)'
    uk = '(?<![\p{L}])(?:плитк\p{L}*|плиток)'
    de = '\bkachel(?:n)?\b'
    es = '\b(?:tarjeta|mosaico|cuadro)s?\b'
    fr = '\b(?:tuile|carte|vignette)s?\b'
    it = '\b(?:riquadr[oi]|sched[ae]|tesser[ae])\b'
    pt = '\b(?:bloquinho|bloco|mosaico)s?\b|\bcart(?:ão|ões)\b'
    ar = '(?<![\p{L}])(?:(?:[وبفكل])?(?:ال)?|لل)(?:بطاق(?:ة|ات)(?!\s+(?:ال)?ذاكرة|\s*SD)|مربع(?:ات)?(?!\s+(?:ال)?حوار))'
    bn = '(?<![\p{L}\p{M}])(?:টাইল(?:স)?)'
    hi = '(?<![\p{L}\p{M}])(?:टाइल(?:्स)?)'
    ur = '(?<![\p{L}\p{M}])(?:ٹائل(?:ز)?)'
    zh = '(?:功能块|功能塊|信息块|資訊方塊|磁贴|磁貼|瓷贴|图块|圖塊)'
}

$script:ComplicationPatterns = @{
    en = '\bcomplications?\b'
    ru = '(?<![\p{L}])(?:усложнени\p{L}*|компликаци\p{L}*|информер\p{L}*\s+циферблат\p{L}*|дополнени\p{L}*\s+(?:для\s+)?циферблат\p{L}*)'
    uk = '(?<![\p{L}])(?:ускладненн\p{L}*|комплікаці\p{L}*|інформер\p{L}*\s+циферблат\p{L}*|доповненн\p{L}*\s+(?:для\s+)?циферблат\p{L}*)'
    de = '\b(?:komplikation(?:en)?|zifferblatt-?(?:zusatz|widget|erweiterung)\p{L}*)\b'
    es = '\bcomplicaci(?:ón|ones|on(?:es)?)\b'
    fr = '\bcomplications?\b'
    it = '\bcomplicazion[ei]\b'
    pt = '\bcomplica(?:ção|ções|cao|coes)\b'
    ar = '(?:مضاعف(?:ة|ات)|إضاف(?:ة|ات)\s+(?:ال)?واجهة|إضاف(?:ة|ات)\s+المينا)'
    bn = '(?:কমপ্লিকেশন|জটিলতা)'
    hi = '(?:कॉम्प्लिकेशन(?:्स|स)?|जटिलता)'
    ur = '(?:کمپلیکیشن(?:ز)?)'
    zh = '(?:复杂功能|複雜功能|表盘组件|錶盤組件|表盘小部件|錶盤小部件)'
}

$script:WatchFacePatterns = @{
    en = '\bwatch\s*faces?\b'
    ru = '(?<![\p{L}])циферблат\p{L}*'
    uk = '(?<![\p{L}])циферблат\p{L}*'
    de = '\bzifferbl[aä]tt(?:er|ern)?\b'
    es = '\b(?:esfera|car[aá]tula)s?\b'
    fr = '\bcadrans?\b'
    it = '\bquadrant[ei]\b'
    pt = '\bmostrador(?:es)?\b'
    ar = '(?:واجه(?:ة|ات)\s*(?:ال)?ساع(?:ة|ات)|مينا\s*(?:ال)?ساعة)'
    bn = '(?:ওয়াচ\s*ফেস|ঘড়ির\s*মুখ)'
    hi = '(?:वॉच\s*फ़ेस|वॉच\s*फेस)'
    ur = '(?:واچ\s*فیس)'
    zh = '(?<!仪|儀)(?:表盘|錶盤)'
}

$script:NegationPattern = '(?i)(?:\b(?:no|without|excludes?|not\s+include[sd]?|does\s+not\s+(?:include|ship|provide|have))\b|(?<![\p{L}])(?:без|нет|не\s+включа\p{L}*|не\s+содерж\p{L}*|немає|не\s+містить|не\s+включає)|(?:\bohne\b|\bkein(?:e|en|es)?\b)|(?:\bsin\b|\bno\s+incluye\b)|(?:\bsans\b|\bne\s+comprend\s+pas\b)|(?:\bsenza\b|\bnon\s+include\b)|(?:\bsem\b|\bn[aã]o\s+inclui\b)|بدون|ছাড়া|बिना|بغیر|不含|不包含|没有)'

$script:SeparateWatchFacePackagePattern = '(?i)(?:\bseparate\b|\bstandalone\b|\bcompanion\s+app\b|\bon\s+google\s+play\b|(?<![\p{L}])(?:в|у|на)\s+google\s+play|play\.google\.com/store/apps/details|\b__PLAY_STORE_APP_LINK__\b|(?<![\p{L}])(?:отдельн\p{L}*|окрем\p{L}*)|eigenst[aä]ndig\p{L}*|separat\p{L}*|independiente|por\s+separado|s[eé]par[eé]e?|separat[ao]|separado|منفصل(?:ة)?|مستقل(?:ة)?|পৃথক|আলাদা|अलग|الگ|独立|单独|單獨)'

function Get-BaseLang {
    param([string]$Locale)
    if ([string]::IsNullOrWhiteSpace($Locale)) { return 'en' }
    $norm = $Locale.Trim().ToLowerInvariant()
    if ($norm -match '^([a-z]{2,3})(?:[-_].*)?$') {
        return $Matches[1]
    }
    return 'en'
}

function Get-PatternForLang {
    param(
        [hashtable]$Map,
        [string]$BaseLang
    )
    if ($Map.ContainsKey($BaseLang)) {
        if ($BaseLang -eq 'en') { return "(?:$($Map['en']))" }
        return "(?:$($Map[$BaseLang])|$($Map['en']))"
    }
    $all = ($Map.Values | ForEach-Object { "(?:$_)" }) -join '|'
    return "(?:$all)"
}

function Get-XmlAttr {
    param(
        [Parameter(Mandatory)][System.Xml.XmlElement]$Element,
        [Parameter(Mandatory)][string]$NamespaceUri,
        [Parameter(Mandatory)][string]$LocalName
    )
    $v = $Element.GetAttribute($LocalName, $NamespaceUri)
    if ($null -eq $v) { return '' }
    return $v.Trim()
}

function Find-CandidateModuleDirs {
    param(
        [Parameter(Mandatory)][string]$Dir,
        [int]$Depth = 0,
        [AllowEmptyCollection()][System.Collections.Generic.List[string]]$Result
    )
    $srcPath = Join-Path $Dir 'src'
    if (Test-SzaFileDoPath -Path $srcPath -PathType Container) {
        $Result.Add($Dir)
        return
    }
    if ($Depth -ge 3) { return }
    foreach ($sub in @(Get-SzaFileDoChildDirectories -Path $Dir -IncludeHidden)) {
        $name = [System.IO.Path]::GetFileName($sub)
        if ($script:ExcludedDirs.Contains($name)) { continue }
        Find-CandidateModuleDirs -Dir $sub -Depth ($Depth + 1) -Result $Result
    }
}

function Get-StoreSourceSets {
    param([Parameter(Mandatory)][string]$ModuleDir)
    $srcDir = Join-Path $ModuleDir 'src'
    $list = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-SzaFileDoPath -Path $srcDir -PathType Container)) { return $list }
    $dirs = @(Get-SzaFileDoChildDirectories -Path $srcDir -IncludeHidden | Sort-Object {
        $n = [System.IO.Path]::GetFileName($_)
        if ($n -eq 'main') { '0_' + $n } else { '1_' + $n }
    })
    foreach ($d in $dirs) {
        $name = [System.IO.Path]::GetFileName($d)
        if ($name -match '^(?:test|androidTest|debug|noLegal|sideload)(?:$|[A-Z])') { continue }
        $list.Add($d)
    }
    return $list
}

function Read-ManifestSurfaceInfo {
    param(
        [Parameter(Mandatory)][object[]]$ManifestEntries,
        [string[]]$SourceSets = @()
    )
    $hasWatchFeature = $false
    $hasLauncher = $false
    $hasWatchFaceFormat = $false
    $services = @{}

    foreach ($entry in $ManifestEntries) {
        $doc = $entry.Doc
        foreach ($uf in $doc.SelectNodes('/manifest/uses-feature')) {
            if ($uf -isnot [System.Xml.XmlElement]) { continue }
            $fname = Get-XmlAttr $uf $script:AndroidNs 'name'
            $freq = Get-XmlAttr $uf $script:AndroidNs 'required'
            if ($fname -eq 'android.hardware.type.watch') {
                if ($freq -eq 'false') {
                    $hasWatchFeature = $false
                }
                else {
                    $hasWatchFeature = $true
                }
            }
        }

        $app = $doc.SelectSingleNode('/manifest/application')
        if ($app -isnot [System.Xml.XmlElement]) { continue }

        foreach ($node in $app.ChildNodes) {
            if ($node -isnot [System.Xml.XmlElement]) { continue }

            if ($node.LocalName -in @('activity', 'activity-alias')) {
                $toolsNode = Get-XmlAttr $node $script:ToolsNs 'node'
                if ($toolsNode -eq 'remove') { continue }
                if ((Get-XmlAttr $node $script:AndroidNs 'enabled') -eq 'false') { continue }
                foreach ($ifNode in $node.ChildNodes) {
                    if ($ifNode -isnot [System.Xml.XmlElement] -or $ifNode.LocalName -ne 'intent-filter') { continue }
                    foreach ($cat in $ifNode.ChildNodes) {
                        if ($cat -is [System.Xml.XmlElement] -and $cat.LocalName -eq 'category') {
                            if ((Get-XmlAttr $cat $script:AndroidNs 'name') -eq 'android.intent.category.LAUNCHER') {
                                $hasLauncher = $true
                            }
                        }
                    }
                }
            }
            elseif ($node.LocalName -eq 'property') {
                $pname = Get-XmlAttr $node $script:AndroidNs 'name'
                $toolsNode = Get-XmlAttr $node $script:ToolsNs 'node'
                if ($pname -eq 'com.google.wear.watchface.format.version') {
                    $hasWatchFaceFormat = ($toolsNode -ne 'remove')
                }
            }
            elseif ($node.LocalName -eq 'service') {
                $sname = Get-XmlAttr $node $script:AndroidNs 'name'
                if ([string]::IsNullOrWhiteSpace($sname)) { continue }
                $toolsNode = Get-XmlAttr $node $script:ToolsNs 'node'
                if ($toolsNode -eq 'remove') {
                    $services.Remove($sname)
                    continue
                }

                $enabledAttr = Get-XmlAttr $node $script:AndroidNs 'enabled'
                $isEnabled = ($enabledAttr -ne 'false')
                $perm = Get-XmlAttr $node $script:AndroidNs 'permission'

                $isTile = ($perm -eq 'com.google.android.wearable.permission.BIND_TILE_PROVIDER')
                $isComp = ($perm -eq 'com.google.android.wearable.permission.BIND_COMPLICATION_PROVIDER')
                $isWf = $false

                foreach ($ifNode in $node.ChildNodes) {
                    if ($ifNode -isnot [System.Xml.XmlElement] -or $ifNode.LocalName -ne 'intent-filter') { continue }
                    foreach ($act in $ifNode.ChildNodes) {
                        if ($act -isnot [System.Xml.XmlElement] -or $act.LocalName -ne 'action') { continue }
                        $aname = Get-XmlAttr $act $script:AndroidNs 'name'
                        if ($aname -eq 'androidx.wear.tiles.action.BIND_TILE_PROVIDER') { $isTile = $true }
                        if ($aname -eq 'android.support.wearable.complications.ACTION_COMPLICATION_UPDATE_REQUEST' -or
                            $aname -eq 'androidx.wear.watchface.complications.datasource.action.ACTION_COMPLICATION_UPDATE_REQUEST') {
                            $isComp = $true
                        }
                        if ($aname -eq 'android.service.wallpaper.WallpaperService') { $isWf = $true }
                    }
                }

                if ($services.ContainsKey($sname) -and $toolsNode -ne 'replace') {
                    $prev = $services[$sname]
                    if ($enabledAttr -eq '') { $isEnabled = $prev.Enabled }
                    $isTile = $isTile -or $prev.Tile
                    $isComp = $isComp -or $prev.Complication
                    $isWf = $isWf -or $prev.WatchFace
                }

                $services[$sname] = [pscustomobject]@{
                    Name         = $sname
                    Enabled      = $isEnabled
                    Tile         = $isTile
                    Complication = $isComp
                    WatchFace    = $isWf
                }
            }
        }
    }

    $tileServices = [System.Collections.Generic.List[string]]::new()
    $compServices = [System.Collections.Generic.List[string]]::new()
    $wfServices = [System.Collections.Generic.List[string]]::new()

    foreach ($svc in $services.Values) {
        if (-not $svc.Enabled) { continue }
        if ($svc.Tile) { $tileServices.Add($svc.Name) }
        if ($svc.Complication) { $compServices.Add($svc.Name) }
        if ($svc.WatchFace) { $wfServices.Add($svc.Name) }
    }

    $hasWatchFace = $hasWatchFaceFormat -or ($wfServices.Count -gt 0)
    $declared = [System.Collections.Generic.List[string]]::new()
    if ($tileServices.Count -gt 0) { $declared.Add('tile') }
    if ($compServices.Count -gt 0) { $declared.Add('complication') }
    if ($hasWatchFace) { $declared.Add('watchface') }

    $kind = if ($hasWatchFace -and -not $hasLauncher) { 'watchface' } else { 'app' }

    $hasComplicationSlots = $false
    if ($kind -eq 'watchface' -and $SourceSets.Count -gt 0) {
        $rawDirs = @(foreach ($ss in $SourceSets) { Join-Path $ss 'res\raw' })
        $rawIsDir = @(Test-SzaFileDoPaths -Path $rawDirs -PathType Container)
        for ($ri = 0; $ri -lt $rawDirs.Count; $ri++) {
            $rawDir = $rawDirs[$ri]
            if (-not $rawIsDir[$ri]) { continue }
            foreach ($xf in @(Get-SzaFileDoChildFiles -Path $rawDir -Filter '*.xml' -IncludeHidden)) {
                $txt = Get-SzaFileDoText -Path $xf.FullName -PreserveEol
                if ($txt -match '<ComplicationSlot\b') {
                    $hasComplicationSlots = $true
                    break
                }
            }
            if ($hasComplicationSlots) { break }
        }
    }

    return [pscustomobject]@{
        HasWatchFeature      = $hasWatchFeature
        HasLauncher          = $hasLauncher
        TargetKind           = $kind
        DeclaredSurfaces     = @($declared)
        TileServices         = @($tileServices)
        ComplicationServices = @($compServices)
        WatchFaceFormat      = $hasWatchFaceFormat
        WatchFaceServices    = @($wfServices)
        HasComplicationSlots = $hasComplicationSlots
    }
}

function Parse-ListingMarkdown {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$RootDir
    )
    $raw = Get-SzaFileDoText -Path $FilePath -PreserveEol
    $rel = if ($RootDir) { ([IO.Path]::GetRelativePath($RootDir, $FilePath) -replace '\\', '/') } else { $FilePath }
    $fileName = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)

    $entries = [System.Collections.Generic.List[object]]::new()

    # Check single-locale shape: top-level ## Full description (or ru/uk equivalent).
    $mSingle = [regex]::Match($raw, '(?ms)^##\s+(?:Full description|Полное описание|Повний опис)\s*\r?\n(.*?)(?=^##\s+|\z)')
    if ($mSingle.Success) {
        $loc = 'en-US'
        if ($fileName -match '^(?:PLAY_LISTING|PLAY_LISTING_WATCHFACE)-(.+)$') {
            $loc = $Matches[1].Trim()
        }
        $entries.Add([pscustomobject]@{
            Locale   = $loc
            BaseLang = Get-BaseLang $loc
            Text     = $mSingle.Groups[1].Value.Trim()
            File     = $rel
        })
        return @($entries)
    }

    # Check embedded multi-locale shape: ## Language (locale-code) with **Full description:** blocks.
    $sectionMatches = [regex]::Matches($raw, '(?ms)^##\s+[^\r\n]*?\(([A-Za-z0-9-]+)\)\s*\r?\n(.*?)(?=^##\s+|\z)')
    foreach ($sm in $sectionMatches) {
        $loc = $sm.Groups[1].Value.Trim()
        $body = $sm.Groups[2].Value
        $mBody = [regex]::Match($body, '(?ms)^\*\*(?:Full description|Полное описание|Повний опис):\*\*\s*\r?\n(.*?)(?=^\*\*[^*\r\n]+:\*\*|\z)')
        if ($mBody.Success) {
            $entries.Add([pscustomobject]@{
                Locale   = $loc
                BaseLang = Get-BaseLang $loc
                Text     = $mBody.Groups[1].Value.Trim()
                File     = $rel
            })
        }
    }
    return @($entries)
}

function Read-ListingText {
    # A .json listing holds every store field; only its full description is judged.
    param([Parameter(Mandatory)][string]$FilePath)
    $raw = Get-SzaFileDoText -Path $FilePath -PreserveEol
    if ([System.IO.Path]::GetExtension($FilePath) -ne '.json') { return $raw.Trim() }
    try {
        $data = $raw | ConvertFrom-Json -AsHashtable
    }
    catch {
        throw "Malformed JSON in listing '$FilePath': $($_.Exception.Message)"
    }
    $full = if ($data -is [System.Collections.IDictionary]) { $data['fullDescription'] } else { $null }
    if ($full -isnot [string] -or [string]::IsNullOrWhiteSpace($full)) {
        throw "Listing '$FilePath' has no 'fullDescription' text."
    }
    return $full.Trim()
}

function Resolve-ListingsFromDir {
    param(
        [Parameter(Mandatory)][string]$DirPath,
        [Parameter(Mandatory)][string]$RootDir,
        [ValidateSet('all', 'app', 'watchface')][string]$MdMode = 'all'
    )
    $entries = [System.Collections.Generic.List[object]]::new()
    if ($MdMode -ne 'watchface') {
        $subs = @(@(Get-SzaFileDoChildDirectories -Path $DirPath -IncludeHidden) | Sort-Object)
        $textIsFile = @(Test-SzaFileDoPaths -Path @($subs | ForEach-Object { Join-Path $_ 'full_description.txt' }) -PathType Leaf)
        $jsonIsFile = @(Test-SzaFileDoPaths -Path @($subs | ForEach-Object { Join-Path $_ 'listing.json' }) -PathType Leaf)
        for ($si = 0; $si -lt $subs.Count; $si++) {
            $sub = $subs[$si]
            $fp = Join-Path $sub $(if ($textIsFile[$si]) { 'full_description.txt' } else { 'listing.json' })
            if ($textIsFile[$si] -or $jsonIsFile[$si]) {
                $loc = [System.IO.Path]::GetFileName($sub)
                $rel = if ($RootDir) { ([IO.Path]::GetRelativePath($RootDir, $fp) -replace '\\', '/') } else { $fp }
                $entries.Add([pscustomobject]@{
                    Locale   = $loc
                    BaseLang = Get-BaseLang $loc
                    Text     = Read-ListingText -FilePath $fp
                    File     = $rel
                })
            }
        }
        if ($entries.Count -gt 0) { return @($entries) }
    }

    $pattern = if ($MdMode -eq 'watchface') { 'PLAY_LISTING_WATCHFACE*.md' } else { 'PLAY_LISTING*.md' }
    $mdFiles = @(Get-SzaFileDoChildFiles -Path $DirPath -Filter $pattern -IncludeHidden | ForEach-Object FullName | Sort-Object)
    if ($MdMode -eq 'app') {
        $mdFiles = @($mdFiles | Where-Object { [System.IO.Path]::GetFileName($_) -notmatch '^PLAY_LISTING_WATCHFACE' })
    }
    foreach ($mf in $mdFiles) {
        foreach ($e in (Parse-ListingMarkdown -FilePath $mf -RootDir $RootDir)) {
            $entries.Add($e)
        }
    }
    return @($entries)
}

function Find-ListingEntries {
    param(
        [string]$RootDir,
        [Parameter(Mandatory)][ValidateSet('app', 'watchface')][string]$TargetKind,
        [string[]]$ExplicitListingPaths = @()
    )
    $entries = [System.Collections.Generic.List[object]]::new()

    if ($ExplicitListingPaths.Count -gt 0) {
        $lpList = @($ExplicitListingPaths)
        $lpIsDir = @(Test-SzaFileDoPaths -Path $lpList -PathType Container)
        $lpIsFile = @(Test-SzaFileDoPaths -Path $lpList -PathType Leaf)
        for ($li = 0; $li -lt $lpList.Count; $li++) {
            $lp = $lpList[$li]
            if ($lpIsDir[$li]) {
                foreach ($e in (Resolve-ListingsFromDir -DirPath $lp -RootDir $RootDir)) {
                    $entries.Add($e)
                }
            }
            elseif ($lpIsFile[$li]) {
                $ext = [System.IO.Path]::GetExtension($lp).ToLowerInvariant()
                if ($ext -eq '.md') {
                    foreach ($e in (Parse-ListingMarkdown -FilePath $lp -RootDir $RootDir)) {
                        $entries.Add($e)
                    }
                }
                else {
                    $loc = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($lp))
                    if ([string]::IsNullOrWhiteSpace($loc)) { $loc = 'default' }
                    $rel = if ($RootDir) { ([IO.Path]::GetRelativePath($RootDir, $lp) -replace '\\', '/') } else { $lp }
                    $entries.Add([pscustomobject]@{
                        Locale   = $loc
                        BaseLang = Get-BaseLang $loc
                        Text     = Read-ListingText -FilePath $lp
                        File     = $rel
                    })
                }
            }
        }
        return @($entries)
    }

    if ([string]::IsNullOrWhiteSpace($RootDir)) { return @() }

    if ($TargetKind -eq 'watchface') {
        $faceDirs = @(foreach ($relDir in @('play\watchface\listing', 'play\watchface')) { Join-Path $RootDir $relDir })
        $faceIsDir = @(Test-SzaFileDoPaths -Path $faceDirs -PathType Container)
        for ($i = 0; $i -lt $faceDirs.Count; $i++) {
            $dir = $faceDirs[$i]
            if ($faceIsDir[$i]) {
                $found = @(Resolve-ListingsFromDir -DirPath $dir -RootDir $RootDir)
                if ($found.Count -gt 0) { return $found }
            }
        }
        $faceAppDirs = @(foreach ($relDir in @('play\listing', 'publishing\play\listing', 'docs\play')) { Join-Path $RootDir $relDir })
        $faceAppIsDir = @(Test-SzaFileDoPaths -Path $faceAppDirs -PathType Container)
        for ($i = 0; $i -lt $faceAppDirs.Count; $i++) {
            $dir = $faceAppDirs[$i]
            if ($faceAppIsDir[$i]) {
                $found = @(Resolve-ListingsFromDir -DirPath $dir -RootDir $RootDir -MdMode 'watchface')
                if ($found.Count -gt 0) { return $found }
            }
        }
        return @()
    }

    # App target listing layouts in priority order.
    $appDirs = @(foreach ($relDir in @('play\listing', 'publishing\play\listing')) { Join-Path $RootDir $relDir })
    $appIsDir = @(Test-SzaFileDoPaths -Path $appDirs -PathType Container)
    for ($i = 0; $i -lt $appDirs.Count; $i++) {
        $dir = $appDirs[$i]
        if ($appIsDir[$i]) {
            $found = @(Resolve-ListingsFromDir -DirPath $dir -RootDir $RootDir -MdMode 'app')
            if ($found.Count -gt 0) { return $found }
        }
    }

    $docsPlayDir = Join-Path $RootDir 'docs\play'
    if (Test-SzaFileDoPath -Path $docsPlayDir -PathType Container) {
        $mdFiles = @(Get-SzaFileDoChildFiles -Path $docsPlayDir -Filter 'PLAY_LISTING*.md' -IncludeHidden |
            ForEach-Object FullName |
            Where-Object { [System.IO.Path]::GetFileName($_) -notmatch '^PLAY_LISTING_WATCHFACE' } |
            Sort-Object)
        foreach ($mf in $mdFiles) {
            foreach ($e in (Parse-ListingMarkdown -FilePath $mf -RootDir $RootDir)) {
                $entries.Add($e)
            }
        }
        if ($entries.Count -gt 0) { return @($entries) }
    }

    $otherDirs = @(foreach ($relDir in @('fastlane\metadata\android', 'meta\listing')) { Join-Path $RootDir $relDir })
    $otherIsDir = @(Test-SzaFileDoPaths -Path $otherDirs -PathType Container)
    for ($i = 0; $i -lt $otherDirs.Count; $i++) {
        $dir = $otherDirs[$i]
        if ($otherIsDir[$i]) {
            $found = @(Resolve-ListingsFromDir -DirPath $dir -RootDir $RootDir -MdMode 'app')
            if ($found.Count -gt 0) { return $found }
        }
    }

    return @()
}

function Test-PositiveMatchInParagraph {
    param(
        [Parameter(Mandatory)][string]$Paragraph,
        [Parameter(Mandatory)][string]$Pattern
    )
    $sentences = $Paragraph -split '[.!?。！？۔।\r\n]+'
    foreach ($s in $sentences) {
        $trim = $s.Trim()
        if (-not $trim) { continue }
        if ($trim -match "(?i)$Pattern") {
            if ($trim -notmatch $script:NegationPattern) {
                return $true
            }
        }
    }
    return $false
}

function Get-MentionedSurfaces {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$BaseLang,
        [Parameter(Mandatory)][ValidateSet('app', 'watchface')][string]$TargetKind
    )
    $watchRx = "(?i)$(Get-PatternForLang -Map $script:WatchContextPatterns -BaseLang $BaseLang)"
    $tileRx = "(?i)$(Get-PatternForLang -Map $script:TilePatterns -BaseLang $BaseLang)"
    $compRx = "(?i)$(Get-PatternForLang -Map $script:ComplicationPatterns -BaseLang $BaseLang)"
    $wfRx = "(?i)$(Get-PatternForLang -Map $script:WatchFacePatterns -BaseLang $BaseLang)"

    # Preserve Google Play store-app links as a dot-free token before stripping URLs so
    # SeparateWatchFacePackagePattern matches them without exposing package IDs or breaking sentences.
    $cleanText = [regex]::Replace($Text, '(?i)(?:https?://|(?<![\p{L}\d.]))play\.google\.com/store/apps/details(?:[^\s\)\]>]*[^\s\)\]>.,;!?])?', ' __PLAY_STORE_APP_LINK__ ')
    $cleanText = [regex]::Replace($cleanText, 'https?://[^\s\)\]>]+', ' ')
    foreach ($stripPat in $script:QuickSettingsStripPatterns) {
        $cleanText = [regex]::Replace($cleanText, $stripPat, ' ')
    }

    $paragraphs = @($cleanText -split '\r?\n\s*\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $sectionIsWatch = ($TargetKind -eq 'watchface')

    $mentionsTile = $false
    $mentionsComp = $false
    $mentionsWfDirect = $false
    $mentionsWfOwned = $false

    foreach ($para in $paragraphs) {
        $isBulletPara = ($para -match '^(?:[•\-\*]|\d+[.)])\s+')
        $paraHasWatch = ($para -match $watchRx)
        if (-not $isBulletPara) {
            $sectionIsWatch = ($TargetKind -eq 'watchface') -or $paraHasWatch
        }
        $inWatchContext = ($TargetKind -eq 'watchface') -or $sectionIsWatch -or $paraHasWatch

        if ($inWatchContext -and -not $mentionsTile) {
            if (Test-PositiveMatchInParagraph -Paragraph $para -Pattern $tileRx) {
                $mentionsTile = $true
            }
        }

        if (($inWatchContext -or ($para -match $wfRx)) -and -not $mentionsComp) {
            if (Test-PositiveMatchInParagraph -Paragraph $para -Pattern $compRx) {
                $mentionsComp = $true
            }
        }

        # Check watch face mentions sentence-by-sentence.
        $sentences = $para -split '[.!?。！？۔।\r\n]+'
        foreach ($s in $sentences) {
            $trim = $s.Trim()
            if (-not $trim) { continue }
            if ($trim -match $wfRx) {
                if ($trim -match $script:NegationPattern) { continue }
                $mentionsWfDirect = $true
                # Complication modifiers ("watch face complications" / "усложнения циферблата")
                # and explicit separate-package references do not claim an embedded watch face.
                if ($trim -match $compRx) { continue }
                if ($trim -match $script:SeparateWatchFacePackagePattern) { continue }
                $mentionsWfOwned = $true
            }
        }
    }

    return [pscustomobject]@{
        Tile            = $mentionsTile
        Complication    = $mentionsComp
        WatchFaceDirect = $mentionsWfDirect
        WatchFaceOwned  = $mentionsWfOwned
    }
}

function Resolve-PlayApplicationId {
    param(
        [string]$RootDir,
        [Parameter(Mandatory)][ValidateSet('app', 'watchface')][string]$TargetKind,
        [string]$ExplicitAppId = '',
        [int]$DistinctKinds = 1,
        [string]$TargetMode = 'auto'
    )
    if (-not [string]::IsNullOrWhiteSpace($ExplicitAppId)) {
        $trimmed = $ExplicitAppId.Trim()
        if (-not (Test-RlApplicationId $trimmed)) {
            throw "Invalid ApplicationId '$ExplicitAppId'."
        }
        if ($DistinctKinds -gt 1 -and $TargetMode -eq 'auto') {
            throw "Multiple Wear target kinds (app and watchface) found; pass -Target app or -Target watchface when supplying -ApplicationId."
        }
        return $trimmed
    }

    if ([string]::IsNullOrWhiteSpace($RootDir)) {
        throw "Cannot resolve Google Play application id without -RepoRoot or -ApplicationId."
    }

    $channelsPath = ''
    $candidates = @(foreach ($rel in @('dev\releases\channels.json', 'docs\releases\channels.json')) { Join-Path $RootDir $rel })
    $isFile = @(Test-SzaFileDoPaths -Path $candidates -PathType Leaf)
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        if ($isFile[$i]) {
            $channelsPath = $candidates[$i]
            break
        }
    }
    if (-not $channelsPath) {
        throw "No channels.json found under '$RootDir' (checked dev/releases/channels.json and docs/releases/channels.json); pass -ApplicationId."
    }

    try {
        $cfg = (Get-SzaFileDoText -Path $channelsPath -PreserveEol) | ConvertFrom-Json
    }
    catch {
        throw "Malformed JSON in '$channelsPath': $($_.Exception.Message)"
    }

    $playChannels = @()
    if ($null -ne $cfg -and $cfg.PSObject.Properties['channels'] -and $null -ne $cfg.channels) {
        $playChannels = @($cfg.channels | Where-Object {
            $null -ne $_ -and
            $_.PSObject.Properties['channel'] -and [string]$_.channel -eq 'play' -and
            $_.PSObject.Properties['id'] -and -not [string]::IsNullOrWhiteSpace([string]$_.id)
        })
    }

    $matched = @()
    if ($TargetKind -eq 'watchface') {
        $matched = @($playChannels | Where-Object { $_.PSObject.Properties['package'] -and [string]$_.package -eq 'watchface' })
        if ($matched.Count -eq 0) {
            $matched = @($playChannels | Where-Object { [string]$_.id -like '*.watchface' })
        }
    }
    else {
        $matched = @($playChannels | Where-Object { $_.PSObject.Properties['package'] -and [string]$_.package -eq 'wear' })
        if ($matched.Count -eq 0) {
            $matched = @($playChannels | Where-Object { $_.PSObject.Properties['package'] -and [string]$_.package -eq 'phone' })
        }
        if ($matched.Count -eq 0) {
            $matched = @($playChannels | Where-Object {
                ($_.PSObject.Properties['track'] -and [string]$_.track -like 'wear:*') -and
                (-not $_.PSObject.Properties['package'] -or [string]$_.package -ne 'watchface')
            })
        }
        if ($matched.Count -eq 0) {
            $matched = @($playChannels | Where-Object { [string]$_.id -notlike '*.watchface' })
        }
    }

    $ids = @($matched | ForEach-Object { ([string]$_.id).Trim() } | Where-Object { $_ } | Sort-Object -Unique)
    if ($ids.Count -eq 0) {
        throw "No Google Play application id found in '$channelsPath' for target kind '$TargetKind'; pass -ApplicationId."
    }
    if ($ids.Count -gt 1) {
        throw "Ambiguous Google Play application ids ($($ids -join ', ')) in '$channelsPath' for target kind '$TargetKind'; pass -ApplicationId."
    }
    if (-not (Test-RlApplicationId $ids[0])) {
        throw "Invalid Google Play application id '$($ids[0])' in '$channelsPath'."
    }
    return $ids[0]
}

function ConvertTo-WearPlayBase64Url {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-WearPlayAccessToken {
    param([Parameter(Mandatory)][string]$KeyFile)
    try {
        $sa = (Get-SzaFileDoText -Path $KeyFile -PreserveEol) | ConvertFrom-Json
    }
    catch {
        throw "Failed to parse Play service account JSON '$KeyFile': $($_.Exception.Message)"
    }
    $clientEmail = if ($null -ne $sa -and $sa.PSObject.Properties['client_email']) { [string]$sa.client_email } else { '' }
    $privateKey = if ($null -ne $sa -and $sa.PSObject.Properties['private_key']) { [string]$sa.private_key } else { '' }
    if ([string]::IsNullOrWhiteSpace($clientEmail) -or [string]::IsNullOrWhiteSpace($privateKey)) {
        throw "Play service account JSON '$KeyFile' is missing client_email or private_key."
    }

    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $header = ConvertTo-WearPlayBase64Url ([Text.Encoding]::UTF8.GetBytes('{"alg":"RS256","typ":"JWT"}'))
    $claims = [ordered]@{
        iss   = $clientEmail
        scope = 'https://www.googleapis.com/auth/androidpublisher'
        aud   = 'https://oauth2.googleapis.com/token'
        iat   = $now
        exp   = $now + 3600
    }
    $payload = ConvertTo-WearPlayBase64Url ([Text.Encoding]::UTF8.GetBytes(($claims | ConvertTo-Json -Compress)))
    $rsa = [Security.Cryptography.RSA]::Create()
    try {
        $rsa.ImportFromPem($privateKey)
        $sig = $rsa.SignData(
            [Text.Encoding]::UTF8.GetBytes("$header.$payload"),
            [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1
        )
    }
    finally {
        $rsa.Dispose()
    }
    $jwt = "$header.$payload.$(ConvertTo-WearPlayBase64Url $sig)"
    $resp = Invoke-RestMethod -Method Post -Uri 'https://oauth2.googleapis.com/token' `
        -Body @{ grant_type = 'urn:ietf:params:oauth:grant-type:jwt-bearer'; assertion = $jwt } `
        -TimeoutSec 25
    $token = if ($null -ne $resp -and $resp.PSObject.Properties['access_token']) { [string]$resp.access_token } else { '' }
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw "OAuth token endpoint returned no access_token."
    }
    return $token
}

function Read-PlayLiveListings {
    param(
        [Parameter(Mandatory)][string]$AppId,
        [Parameter(Mandatory)][string]$Token
    )
    $lock = Enter-RlPlayAppLock -AppId $AppId -Holder 'check-wear-listing-surfaces'
    if (-not $lock.held) {
        $loc = if ($lock.path) { $lock.path } else { $AppId }
        throw "Play app lock for '$AppId' is held ($loc): $($lock.reason)"
    }
    try {
        $base = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/$AppId"
        $headers = @{ Authorization = "Bearer $Token" }
        $edit = Invoke-RestMethod -Method Post -Uri "$base/edits" -Headers $headers -ContentType 'application/json' -Body '{}' -TimeoutSec 25
        $editId = if ($null -ne $edit -and $edit.PSObject.Properties['id']) { [string]$edit.id } else { '' }
        if ([string]::IsNullOrWhiteSpace($editId)) {
            throw "Play API edits.insert returned no edit id for '$AppId'."
        }
        try {
            $resp = Invoke-RestMethod -Method Get -Uri "$base/edits/$editId/listings" -Headers $headers -TimeoutSec 25
            $rawListings = if ($null -ne $resp -and $resp.PSObject.Properties['listings'] -and $null -ne $resp.listings) { @($resp.listings) } else { @() }
            $entries = [System.Collections.Generic.List[object]]::new()
            foreach ($item in ($rawListings | Sort-Object { [string]$_.language })) {
                if ($null -eq $item) { continue }
                $loc = if ($item.PSObject.Properties['language']) { ([string]$item.language).Trim() } else { '' }
                if ([string]::IsNullOrWhiteSpace($loc)) { continue }
                $full = if ($item.PSObject.Properties['fullDescription'] -and $null -ne $item.fullDescription) {
                    ([string]$item.fullDescription).Trim()
                } else { '' }
                $entries.Add([pscustomobject]@{
                    Locale   = $loc
                    BaseLang = Get-BaseLang $loc
                    Text     = $full
                    File     = "play-live:$AppId/$loc"
                })
            }
            return @($entries)
        }
        finally {
            try {
                Invoke-RestMethod -Method Delete -Uri "$base/edits/$editId" -Headers $headers -TimeoutSec 25 | Out-Null
            }
            catch {
                Write-Verbose "transient edit '$editId' cleanup failed"
            }
        }
    }
    finally {
        Exit-RlPlayAppLock $lock
    }
}

function Evaluate-WearTarget {
    param(
        [Parameter(Mandatory)][string]$TargetName,
        [Parameter(Mandatory)][object]$SurfaceInfo,
        [string]$RootDir,
        [string[]]$ExplicitListingPaths = @(),
        [switch]$UsePreloadedListings,
        [AllowEmptyCollection()][object[]]$PreloadedListings = @(),
        [string]$Source = 'local',
        [string]$ResolvedApplicationId = ''
    )
    $violations = [System.Collections.Generic.List[object]]::new()
    $listings = @(if ($UsePreloadedListings) {
        $PreloadedListings
    }
    else {
        Find-ListingEntries -RootDir $RootDir -TargetKind $SurfaceInfo.TargetKind -ExplicitListingPaths $ExplicitListingPaths
    })

    if ($SurfaceInfo.DeclaredSurfaces.Count -gt 0 -and $listings.Count -eq 0) {
        $violations.Add([pscustomobject]@{
            Locale  = '*'
            Rule    = 'missing-listing'
            Surface = ($SurfaceInfo.DeclaredSurfaces -join ',')
            File    = ''
            Message = "Declares Wear OS surface(s) [$($SurfaceInfo.DeclaredSurfaces -join ', ')] for '$($SurfaceInfo.TargetKind)' target, but no Play listing full description was found."
        })
    }

    $checkedLocales = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $listings) {
        $m = Get-MentionedSurfaces -Text $entry.Text -BaseLang $entry.BaseLang -TargetKind $SurfaceInfo.TargetKind
        $localeViolations = [System.Collections.Generic.List[object]]::new()

        foreach ($req in $SurfaceInfo.DeclaredSurfaces) {
            $ok = switch ($req) {
                'tile'         { $m.Tile }
                'complication' { $m.Complication }
                'watchface'    { $m.WatchFaceDirect }
            }
            if (-not $ok) {
                $v = [pscustomobject]@{
                    Locale  = $entry.Locale
                    Rule    = 'missing-surface'
                    Surface = $req
                    File    = $entry.File
                    Message = "$($entry.Locale) ($($entry.File)): full description does not mention declared Wear OS '$req' surface."
                }
                $violations.Add($v)
                $localeViolations.Add($v)
            }
        }

        if (('tile' -notin $SurfaceInfo.DeclaredSurfaces) -and $m.Tile) {
            $v = [pscustomobject]@{
                Locale  = $entry.Locale
                Rule    = 'over-claim'
                Surface = 'tile'
                File    = $entry.File
                Message = "$($entry.Locale) ($($entry.File)): full description mentions a Wear OS 'tile' surface, but no tile service is declared."
            }
            $violations.Add($v)
            $localeViolations.Add($v)
        }

        $compAllowed = ('complication' -in $SurfaceInfo.DeclaredSurfaces) -or $SurfaceInfo.HasComplicationSlots
        if ((-not $compAllowed) -and $m.Complication) {
            $v = [pscustomobject]@{
                Locale  = $entry.Locale
                Rule    = 'over-claim'
                Surface = 'complication'
                File    = $entry.File
                Message = "$($entry.Locale) ($($entry.File)): full description mentions a Wear OS 'complication' surface, but none is declared."
            }
            $violations.Add($v)
            $localeViolations.Add($v)
        }

        if (('watchface' -notin $SurfaceInfo.DeclaredSurfaces) -and $m.WatchFaceOwned) {
            $v = [pscustomobject]@{
                Locale  = $entry.Locale
                Rule    = 'over-claim'
                Surface = 'watchface'
                File    = $entry.File
                Message = "$($entry.Locale) ($($entry.File)): full description claims a 'watchface' surface, but none is declared."
            }
            $violations.Add($v)
            $localeViolations.Add($v)
        }

        $checkedLocales.Add([pscustomobject]@{
            Locale     = $entry.Locale
            File       = $entry.File
            Status     = if ($localeViolations.Count -eq 0) { 'PASS' } else { 'FAIL' }
            Mentioned  = $m
            Violations = @($localeViolations)
        })
    }

    return [pscustomobject]@{
        Target           = $TargetName
        TargetKind       = $SurfaceInfo.TargetKind
        Source           = $Source
        ApplicationId    = $ResolvedApplicationId
        DeclaredSurfaces = $SurfaceInfo.DeclaredSurfaces
        LocaleCount      = $listings.Count
        Locales          = @($checkedLocales)
        Status           = if ($violations.Count -eq 0) { 'PASS' } else { 'FAIL' }
        Violations       = @($violations)
    }
}

try {
    if ($Live -and $ListingPath.Count -gt 0) {
        throw "Cannot combine -Live with -ListingPath."
    }

    $resolvedRoot = ''
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container)) {
            throw "RepoRoot not found: $RepoRoot"
        }
        $resolvedRoot = (Resolve-SzaFileDoRealPath -Path $RepoRoot)
    }
    elseif ($ManifestPath.Count -eq 0) {
        $resolvedRoot = (Get-Location).Path
    }

    $lpExists = @(Test-SzaFileDoPaths -Path @($ListingPath))
    for ($i = 0; $i -lt @($ListingPath).Count; $i++) {
        $lp = @($ListingPath)[$i]
        if (-not $lpExists[$i]) {
            throw "ListingPath not found: $lp"
        }
    }

    $targets = [System.Collections.Generic.List[object]]::new()

    if ($ManifestPath.Count -gt 0) {
        $mpIsFile = @(Test-SzaFileDoPaths -Path @($ManifestPath) -PathType Leaf)
        for ($i = 0; $i -lt @($ManifestPath).Count; $i++) {
            $mp = @($ManifestPath)[$i]
            if (-not $mpIsFile[$i]) {
                throw "ManifestPath not found: $mp"
            }
            try {
                [xml]$doc = Get-SzaFileDoText -Path $mp -PreserveEol
            }
            catch {
                throw "Malformed XML in manifest '$mp': $($_.Exception.Message)"
            }
            $info = Read-ManifestSurfaceInfo -ManifestEntries @(@{ Path = $mp; Doc = $doc })
            if (-not $info.HasWatchFeature) { continue }
            if ($Target -ne 'auto' -and $info.TargetKind -ne $Target) { continue }
            $label = if ($resolvedRoot) { ([IO.Path]::GetRelativePath($resolvedRoot, (Resolve-SzaFileDoRealPath -Path $mp)) -replace '\\', '/') } else { [System.IO.Path]::GetFileName($mp) }
            $targets.Add([pscustomobject]@{ Label = $label; Info = $info; AppId = '' })
        }
    }
    else {
        $candidateDirs = [System.Collections.Generic.List[string]]::new()
        Find-CandidateModuleDirs -Dir $resolvedRoot -Depth 0 -Result $candidateDirs
        foreach ($modDir in $candidateDirs) {
            $sourceSets = Get-StoreSourceSets -ModuleDir $modDir
            $manifestEntries = [System.Collections.Generic.List[object]]::new()
            $manifests = @(foreach ($ss in $sourceSets) { Join-Path $ss 'AndroidManifest.xml' })
            $manifestIsFile = @(Test-SzaFileDoPaths -Path $manifests -PathType Leaf)
            for ($i = 0; $i -lt $manifests.Count; $i++) {
                $mp = $manifests[$i]
                if (-not $manifestIsFile[$i]) { continue }
                try {
                    [xml]$doc = Get-SzaFileDoText -Path $mp -PreserveEol
                }
                catch {
                    throw "Malformed XML in manifest '$mp': $($_.Exception.Message)"
                }
                $manifestEntries.Add(@{ Path = $mp; Doc = $doc })
            }
            if ($manifestEntries.Count -eq 0) { continue }
            $info = Read-ManifestSurfaceInfo -ManifestEntries $manifestEntries -SourceSets $sourceSets
            if (-not $info.HasWatchFeature) { continue }
            if ($Target -ne 'auto' -and $info.TargetKind -ne $Target) { continue }
            $relMod = [IO.Path]::GetRelativePath($resolvedRoot, $modDir) -replace '\\', '/'
            if ($relMod -eq '.') { $relMod = [System.IO.Path]::GetFileName($modDir) }
            $targets.Add([pscustomobject]@{ Label = $relMod; Info = $info; AppId = '' })
        }
    }

    $results = [System.Collections.Generic.List[object]]::new()
    if ($targets.Count -gt 0) {
        if ($Live) {
            . (Join-Path $PSScriptRoot 'harness\releases\_play-lock.ps1')
            if (-not [string]::IsNullOrWhiteSpace($env:SZA_PLAY_LOCK_DIR)) {
                $script:RlPlayLockDirOverride = $env:SZA_PLAY_LOCK_DIR
            }
            $keyPath = if (-not [string]::IsNullOrWhiteSpace($ServiceAccountKey)) {
                $ServiceAccountKey
            }
            else {
                [string]$env:SZA_PLAY_SERVICE_ACCOUNT_JSON
            }
            if ([string]::IsNullOrWhiteSpace($keyPath) -or -not (Test-SzaFileDoPath -Path $keyPath -PathType Leaf)) {
                throw "Play Developer API service account key not found (pass -ServiceAccountKey or set SZA_PLAY_SERVICE_ACCOUNT_JSON)."
            }

            $distinctKinds = @($targets | ForEach-Object { $_.Info.TargetKind } | Sort-Object -Unique).Count
            foreach ($t in $targets) {
                $t.AppId = Resolve-PlayApplicationId -RootDir $resolvedRoot -TargetKind $t.Info.TargetKind -ExplicitAppId $ApplicationId -DistinctKinds $distinctKinds -TargetMode $Target
            }

            $token = Get-WearPlayAccessToken -KeyFile $keyPath
            $liveCache = @{}
            foreach ($t in $targets) {
                if (-not $liveCache.ContainsKey($t.AppId)) {
                    $liveCache[$t.AppId] = @(Read-PlayLiveListings -AppId $t.AppId -Token $token)
                }
                $results.Add((Evaluate-WearTarget -TargetName $t.Label -SurfaceInfo $t.Info -UsePreloadedListings -PreloadedListings $liveCache[$t.AppId] -Source 'play-live' -ResolvedApplicationId $t.AppId))
            }
        }
        else {
            foreach ($t in $targets) {
                $results.Add((Evaluate-WearTarget -TargetName $t.Label -SurfaceInfo $t.Info -RootDir $resolvedRoot -ExplicitListingPaths $ListingPath -Source 'local'))
            }
        }
    }

    $failCount = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
    $overall = if ($results.Count -eq 0) { 'N/A' } elseif ($failCount -eq 0) { 'PASS' } else { 'FAIL' }

    if ($Json) {
        [pscustomobject]@{
            status  = $overall
            targets = @($results)
        } | ConvertTo-Json -Depth 8
    }
    else {
        if ($results.Count -eq 0) {
            Write-Output "wear-listing-surfaces: N/A (no matching Wear OS targets found)"
        }
        else {
            foreach ($r in $results) {
                $surfList = if ($r.DeclaredSurfaces.Count -gt 0) { $r.DeclaredSurfaces -join ',' } else { 'none' }
                $srcTail = if ($r.Source -eq 'play-live' -and $r.ApplicationId) { " source=play-live app=$($r.ApplicationId)" } else { '' }
                Write-Output ("{0} [{1}] kind={2} declared=[{3}] locales={4}{5}" -f $r.Status, $r.Target, $r.TargetKind, $surfList, $r.LocaleCount, $srcTail)
                foreach ($v in $r.Violations) {
                    Write-Output ("  - [{0}:{1}] {2}" -f $v.Rule, $v.Surface, $v.Message)
                }
            }
            Write-Output ("wear-listing-surfaces: {0} ({1} target(s), {2} failed)" -f $overall, $results.Count, $failCount)
        }
    }

    if ($failCount -gt 0) { exit 1 }
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ($Json) {
        [pscustomobject]@{
            status = 'COULD_NOT_VERIFY'
            error  = $msg
        } | ConvertTo-Json -Depth 4
    }
    else {
        Write-Output "wear-listing-surfaces: COULD NOT VERIFY - $msg"
    }
    exit 2
}
