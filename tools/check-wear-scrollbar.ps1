#requires -Version 7.0
<#
.SYNOPSIS
    Static Wear OS scroll indicator gate (Wear App Quality Guidelines).

.DESCRIPTION
    Scans every module in an Android repository that declares
    <uses-feature android:name="android.hardware.type.watch" /> (excluding test,
    androidTest, debug, noLegal, and sideload source sets) and verifies that
    every scrolling Wear screen or layout draws a visible scroll indicator:

      - Compose (.kt): composables calling verticalScroll, ScalingLazyColumn,
        TransformingLazyColumn, LazyColumn, LazyVerticalGrid, or a transitive
        state-hoisting wrapper around them must either draw PositionIndicator /
        ScrollIndicator (directly, via Material 3 ScreenScaffold(scrollState=...),
        or via a visible indicator helper) or hoist the scroll state to a caller.
        Inline remember*State() passed directly to a scroll modifier/container
        without a hoisted state variable is flagged even when another indicator
        is present. @Preview and @WearPreview* composables are skipped.
      - XML layouts (res/layout*/**/*.xml): RecyclerView and
        WearableRecyclerView must declare android:scrollbars with vertical;
        ScrollView, NestedScrollView, and ListView must not set
        android:scrollbars="none".

    Usage:
      pwsh -NoProfile -File tools/check-wear-scrollbar.ps1 [-RepoRoot <path>] [-Json] [-Help]

    Exit codes:
      0 = PASS (all Wear OS modules satisfy the scrollbar check, or none exist)
      1 = FAIL (one or more scrolling screens/layouts omit a scroll indicator)
      2 = COULD NOT VERIFY (PowerShell < 7, missing RepoRoot, or malformed XML)
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot 'harness/_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error "check-wear-scrollbar: needs PowerShell 7+ (running $($PSVersionTable.PSVersion))" -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$script:AndroidNs = 'http://schemas.android.com/apk/res/android'
$script:ExcludedDirs = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        '.git', '.gradle', '.idea', '.kotlin', 'build', 'build-logic', 'buildSrc',
        'temp', 'PLAN', 'node_modules', 'docs', 'site', 'assets', 'DOWNLOADS',
        '.claude', '.vscode', 'gradle', 'out', 'dist'
    ),
    [System.StringComparer]::OrdinalIgnoreCase
)

$script:BaseScrollStateTypes = @(
    'ScrollState',
    'ScalingLazyListState',
    'LazyListState',
    'TransformingLazyColumnState',
    'LazyGridState'
)

$script:DirectScrollPattern = '\b(?:verticalScroll|ScalingLazyColumn|TransformingLazyColumn|LazyColumn|LazyVerticalGrid)\s*\('
$script:InlineStatePattern = '(?:\bverticalScroll\s*\(\s*rememberScrollState\s*\(|\b(?:ScalingLazyColumn|TransformingLazyColumn|LazyColumn|LazyVerticalGrid)\s*\([^)]*\bstate\s*=\s*remember(?:ScalingLazyList|TransformingLazyColumn|LazyList|LazyGrid)State\s*\()'
$script:DirectIndicatorPattern = '\b(?:PositionIndicator|ScrollIndicator)\s*\('

function Get-AndroidAttr {
    param(
        [Parameter(Mandatory)][System.Xml.XmlElement]$Element,
        [Parameter(Mandatory)][string]$LocalName
    )
    $v = $Element.GetAttribute($LocalName, $script:AndroidNs)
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

function Test-WatchModule {
    param([AllowEmptyCollection()][string[]]$SourceSets)
    $hasWatchFeature = $false
    $manifests = @(foreach ($ss in $SourceSets) { Join-Path $ss 'AndroidManifest.xml' })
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
        foreach ($uf in $doc.SelectNodes('/manifest/uses-feature')) {
            if ($uf -isnot [System.Xml.XmlElement]) { continue }
            $fname = Get-AndroidAttr $uf 'name'
            $freq = Get-AndroidAttr $uf 'required'
            if ($fname -eq 'android.hardware.type.watch') {
                $hasWatchFeature = ($freq -ne 'false')
            }
        }
    }
    return $hasWatchFeature
}

function Remove-KotlinCommentsAndStrings {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $rx = '"""[\s\S]*?"""|"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''|/\*[\s\S]*?\*/|//[^\r\n]*'
    return [regex]::Replace($Text, $rx, {
        param($m)
        return [regex]::Replace($m.Value, '[^\r\n]', ' ')
    })
}

function Parse-KotlinFunctions {
    param(
        [Parameter(Mandatory)][string]$CleanText,
        [Parameter(Mandatory)][string]$RelPath,
        [Parameter(Mandatory)][bool]$HasM3Import
    )
    $list = [System.Collections.Generic.List[object]]::new()
    $fnRx = [regex]'(?ms)((?:(?:@\w+(?:\([^)]*\))?|\b(?:private|internal|public|protected|inline|override))\s+)*)\bfun\s+(?!(?:interface)\b)(?:<[^>]+>\s*)?(?:[\w.]+\.)?([A-Za-z_][A-Za-z0-9_]*)\s*\('
    $len = $CleanText.Length

    foreach ($m in $fnRx.Matches($CleanText)) {
        $prefix = $m.Groups[1].Value
        $name = $m.Groups[2].Value
        $paramStart = $m.Index + $m.Length - 1

        $depth = 0
        $i = $paramStart
        while ($i -lt $len) {
            $ch = $CleanText[$i]
            if ($ch -eq '(') { $depth++ }
            elseif ($ch -eq ')') {
                $depth--
                if ($depth -eq 0) { break }
            }
            $i++
        }
        if ($depth -ne 0) { continue }

        $paramsText = $CleanText.Substring($paramStart + 1, $i - $paramStart - 1)
        $pos = $i + 1
        $bodyStart = -1
        $bodyKind = ''
        $bDepth = 0
        while ($pos -lt $len) {
            $ch = $CleanText[$pos]
            if ($ch -eq '(' -or $ch -eq '<') { $bDepth++ }
            elseif ($ch -eq ')' -or $ch -eq '>') { if ($bDepth -gt 0) { $bDepth-- } }
            elseif ($bDepth -eq 0 -and ($ch -eq '{' -or $ch -eq '=')) {
                $bodyStart = $pos
                $bodyKind = [string]$ch
                break
            }
            $pos++
        }
        if ($bodyStart -lt 0) { continue }

        $returnHeader = $CleanText.Substring($i + 1, $bodyStart - ($i + 1))
        $bodyText = ''
        if ($bodyKind -eq '{') {
            $d = 0
            $j = $bodyStart
            while ($j -lt $len) {
                $ch = $CleanText[$j]
                if ($ch -eq '{') { $d++ }
                elseif ($ch -eq '}') {
                    $d--
                    if ($d -eq 0) { break }
                }
                $j++
            }
            if ($d -ne 0) { continue }
            $bodyText = $CleanText.Substring($bodyStart, $j - $bodyStart + 1)
        }
        else {
            $rest = $CleanText.Substring($bodyStart)
            $nextDecl = [regex]::Match($rest, '(?m)^\s*(?:@Composable|@Preview|@WearPreview|@OptIn|@Suppress|(?:private|internal|public|protected)\s+fun\b|fun\s|class\s|data\s+class\s|object\s|enum\s|(?:private|internal)\s+(?:val|const)\b|val\s|const\s)')
            $endOffset = if ($nextDecl.Success -and $nextDecl.Index -gt 0) { $nextDecl.Index } else { $len - $bodyStart }
            $bodyText = $CleanText.Substring($bodyStart, $endOffset)
        }

        $funLine = 1 + ([regex]::Matches($CleanText.Substring(0, $m.Index), "`n")).Count
        $list.Add([pscustomobject]@{
            Name         = $name
            File         = $RelPath
            Line         = $funLine
            IsComposable = ($prefix -match '@Composable\b')
            IsPreview    = ($prefix -match '@(?:Preview|WearPreview\w*)\b')
            IsPrivate    = ($prefix -match '\bprivate\b')
            Params       = $paramsText
            ReturnHeader = $returnHeader
            Body         = $bodyText
            HasM3Import  = $HasM3Import
            Hoists       = $false
            DirectInd    = $false
            HasInd       = $false
            DirectScroll = $false
            Scrolls      = $false
        })
    }
    return @($list)
}

function Test-FunctionVisibleCall {
    param(
        [Parameter(Mandatory)][object]$Caller,
        [Parameter(Mandatory)][object]$Callee
    )
    if ($Callee.IsPrivate -and $Callee.File -ne $Caller.File) { return $false }
    return ($Caller.Body -match ("\b" + [regex]::Escape($Callee.Name) + "\s*\("))
}

function Test-WearModuleScrollbar {
    param(
        [Parameter(Mandatory)][string]$RootDir,
        [Parameter(Mandatory)][string]$ModuleDir,
        [Parameter(Mandatory)][string[]]$SourceSets
    )
    $relMod = [IO.Path]::GetRelativePath($RootDir, $ModuleDir) -replace '\\', '/'
    if ($relMod -eq '.') { $relMod = [System.IO.Path]::GetFileName($ModuleDir) }

    $stateHolderTypes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($t in $script:BaseScrollStateTypes) { [void]$stateHolderTypes.Add($t) }

    $ktEntries = [System.Collections.Generic.List[object]]::new()
    $xmlFiles = [System.Collections.Generic.List[string]]::new()

    $setList = @($SourceSets)
    $setIsDir = @(Test-SzaFileDoPaths -Path $setList -PathType Container)
    $resIsDir = @(Test-SzaFileDoPaths -Path @($setList | ForEach-Object { Join-Path $_ 'res' }) -PathType Container)
    for ($si = 0; $si -lt $setList.Count; $si++) {
        $ss = $setList[$si]
        if ($setIsDir[$si]) {
            foreach ($kf in (@(Get-SzaFileDoChildFiles -Path $ss -Filter '*.kt' -Recurse -IncludeHidden | ForEach-Object FullName) | Sort-Object)) {
                $raw = Get-SzaFileDoText -Path $kf -PreserveEol
                $clean = Remove-KotlinCommentsAndStrings -Text $raw
                foreach ($cm in [regex]::Matches($clean, '(?ms)\b(?:data\s+)?class\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)')) {
                    if ($cm.Groups[2].Value -match '\b(?:ScrollState|ScalingLazyListState|LazyListState|TransformingLazyColumnState|LazyGridState)\b') {
                        [void]$stateHolderTypes.Add($cm.Groups[1].Value)
                    }
                }
                if ($clean -match '@Composable\b' -or $clean -match $script:DirectIndicatorPattern) {
                    $rel = [IO.Path]::GetRelativePath($RootDir, $kf) -replace '\\', '/'
                    $hasM3 = ($clean -match 'import\s+androidx\.wear\.compose\.material3\.')
                    $ktEntries.Add([pscustomobject]@{
                        RelPath = $rel
                        Clean   = $clean
                        HasM3   = $hasM3
                    })
                }
            }
        }

        $resDir = Join-Path $ss 'res'
        if ($resIsDir[$si]) {
            foreach ($sub in (@(Get-SzaFileDoChildDirectories -Path $resDir -Filter 'layout*' -IncludeHidden) | Sort-Object)) {
                foreach ($xf in (@(Get-SzaFileDoChildFiles -Path $sub -Filter '*.xml' -IncludeHidden | ForEach-Object FullName) | Sort-Object)) {
                    $xmlFiles.Add($xf)
                }
            }
        }
    }

    $allFns = [System.Collections.Generic.List[object]]::new()
    foreach ($ke in $ktEntries) {
        foreach ($fn in (Parse-KotlinFunctions -CleanText $ke.Clean -RelPath $ke.RelPath -HasM3Import $ke.HasM3)) {
            $allFns.Add($fn)
        }
    }

    $stateTypeRx = '\b(?:' + (($stateHolderTypes | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')\b'
    foreach ($fn in $allFns) {
        $fn.Hoists = ($fn.Params -match $stateTypeRx)
        $hasM3ScaffoldInd = $fn.HasM3Import -and
            ($fn.Body -match '\bScreenScaffold\s*\(') -and
            ($fn.Body -match '\bscrollState\s*=') -and
            ($fn.Body -notmatch '\bscrollIndicator\s*=\s*null\b')
        $fn.DirectInd = ($fn.Body -match $script:DirectIndicatorPattern) -or $hasM3ScaffoldInd
        $fn.HasInd = $fn.DirectInd
        $fn.DirectScroll = ($fn.Body -match $script:DirectScrollPattern)
        $fn.Scrolls = $fn.DirectScroll
    }

    # Propagate indicator helpers (both @Composable helpers and indicator factory functions like playerPositionIndicator).
    $indHelpers = [System.Collections.Generic.List[object]]::new()
    $seenInd = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    do {
        $changed = $false
        foreach ($fn in $allFns) {
            if (-not $fn.HasInd) {
                foreach ($h in $indHelpers) {
                    if (Test-FunctionVisibleCall -Caller $fn -Callee $h) {
                        $fn.HasInd = $true
                        break
                    }
                }
            }
            $isFactory = ($fn.ReturnHeader -match '@Composable\b')
            if ($fn.HasInd -and ($fn.Hoists -or $isFactory)) {
                $key = "$($fn.File)|$($fn.Line)|$($fn.Name)"
                if ($seenInd.Add($key)) {
                    $indHelpers.Add($fn)
                    $changed = $true
                }
            }
        }
    } while ($changed)

    # Propagate transitive state-hoisting scroll wrappers.
    $wrappers = [System.Collections.Generic.List[object]]::new()
    $seenWrap = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    do {
        $changed = $false
        foreach ($fn in $allFns) {
            if (-not $fn.IsComposable) { continue }
            if (-not $fn.Scrolls) {
                foreach ($w in $wrappers) {
                    if (Test-FunctionVisibleCall -Caller $fn -Callee $w) {
                        $fn.Scrolls = $true
                        break
                    }
                }
            }
            if ($fn.Scrolls -and -not $fn.HasInd -and $fn.Hoists) {
                $key = "$($fn.File)|$($fn.Line)|$($fn.Name)"
                if ($seenWrap.Add($key)) {
                    $wrappers.Add($fn)
                    $changed = $true
                }
            }
        }
    } while ($changed)

    $violations = [System.Collections.Generic.List[object]]::new()
    foreach ($fn in $allFns) {
        if (-not $fn.IsComposable -or $fn.IsPreview) { continue }
        if ($fn.Body -match $script:InlineStatePattern) {
            $violations.Add([pscustomobject]@{
                Rule       = 'unreferenced-scroll-state'
                File       = $fn.File
                Line       = $fn.Line
                Composable = $fn.Name
                Message    = "$($fn.File):$($fn.Line): $($fn.Name)() creates an inline remember*State() inside a scrolling modifier/container without binding a scroll indicator."
            })
        }
        elseif ($fn.Scrolls -and -not $fn.HasInd -and -not $fn.Hoists) {
            $violations.Add([pscustomobject]@{
                Rule       = 'missing-scrollbar'
                File       = $fn.File
                Line       = $fn.Line
                Composable = $fn.Name
                Message    = "$($fn.File):$($fn.Line): $($fn.Name)() scrolls without drawing PositionIndicator/ScrollIndicator or hoisting its scroll state."
            })
        }
    }

    # Scan XML layouts in store source sets.
    foreach ($xf in $xmlFiles) {
        $relXml = [IO.Path]::GetRelativePath($RootDir, $xf) -replace '\\', '/'
        try {
            [xml]$xdoc = Get-SzaFileDoText -Path $xf -PreserveEol
        }
        catch {
            throw "Malformed XML in layout '$xf': $($_.Exception.Message)"
        }
        foreach ($el in $xdoc.SelectNodes('//*')) {
            if ($el -isnot [System.Xml.XmlElement]) { continue }
            $tag = $el.LocalName
            $scrollbars = Get-AndroidAttr $el 'scrollbars'
            if ($tag -match '(?:^|\.)(?:Wearable)?RecyclerView$') {
                if ($scrollbars -notmatch '\bvertical\b') {
                    $violations.Add([pscustomobject]@{
                        Rule       = 'missing-xml-scrollbar'
                        File       = $relXml
                        Line       = 0
                        Composable = $tag
                        Message    = "$($relXml): <$tag> must declare android:scrollbars=`"vertical`" in a Wear OS module."
                    })
                }
            }
            elseif ($tag -match '(?:^|\.)(?:Nested)?ScrollView$|^(?:android\.widget\.)?ListView$') {
                if ($scrollbars -eq 'none') {
                    $violations.Add([pscustomobject]@{
                        Rule       = 'disabled-xml-scrollbar'
                        File       = $relXml
                        Line       = 0
                        Composable = $tag
                        Message    = "$($relXml): <$tag> sets android:scrollbars=`"none`", hiding the Wear OS scroll bar."
                    })
                }
            }
        }
    }

    return [pscustomobject]@{
        Target          = $relMod
        ComposableCount = @($allFns | Where-Object { $_.IsComposable -and -not $_.IsPreview }).Count
        XmlLayoutCount  = $xmlFiles.Count
        Status          = if ($violations.Count -eq 0) { 'PASS' } else { 'FAIL' }
        Violations      = @($violations)
    }
}

try {
    $resolvedRoot = if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container)) {
            throw "RepoRoot not found: $RepoRoot"
        }
        (Resolve-SzaFileDoRealPath -Path $RepoRoot)
    }
    else {
        (Get-Location).Path
    }

    $candidateDirs = [System.Collections.Generic.List[string]]::new()
    Find-CandidateModuleDirs -Dir $resolvedRoot -Depth 0 -Result $candidateDirs

    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($modDir in $candidateDirs) {
        $sourceSets = @(Get-StoreSourceSets -ModuleDir $modDir)
        if ($sourceSets.Count -eq 0) { continue }
        if (-not (Test-WatchModule -SourceSets $sourceSets)) { continue }
        $results.Add((Test-WearModuleScrollbar -RootDir $resolvedRoot -ModuleDir $modDir -SourceSets $sourceSets))
    }

    $failCount = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
    $overall = if ($results.Count -eq 0) { 'N/A' } elseif ($failCount -eq 0) { 'PASS' } else { 'FAIL' }

    if ($Json) {
        [pscustomobject]@{
            status  = $overall
            modules = @($results)
        } | ConvertTo-Json -Depth 8
    }
    else {
        if ($results.Count -eq 0) {
            Write-Output "wear-scrollbar: N/A (no Wear OS modules found)"
        }
        else {
            foreach ($r in $results) {
                Write-Output ("{0} [{1}] composables={2} xmlLayouts={3}" -f $r.Status, $r.Target, $r.ComposableCount, $r.XmlLayoutCount)
                foreach ($v in $r.Violations) {
                    Write-Output ("  - [{0}] {1}" -f $v.Rule, $v.Message)
                }
            }
            Write-Output ("wear-scrollbar: {0} ({1} module(s), {2} failed)" -f $overall, $results.Count, $failCount)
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
        Write-Output "wear-scrollbar: COULD NOT VERIFY - $msg"
    }
    exit 2
}
