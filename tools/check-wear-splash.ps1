#requires -Version 7.0
<#
.SYNOPSIS
    Static Wear OS splash screen release gate (Google Play WO-V15).

.DESCRIPTION
    Checks every module in an Android repository that declares
    <uses-feature android:name="android.hardware.type.watch" /> and a LAUNCHER activity
    against Wear App Quality requirement WO-V15 ("Missing app icon in splash screen"):
      1. When minSdk < 31 (or minSdk cannot be determined statically), the LAUNCHER
         activity's theme resolves android:windowBackground to a drawable that draws
         the launcher icon (@mipmap/ic_launcher or declared icon/roundIcon) at 48x48 dp
         on a black background.
      2. At API 31 (values-v31) and any higher values-v<N> qualifier defining the theme,
         android:windowSplashScreenBackground resolves to black and
         android:windowSplashScreenAnimatedIcon is explicitly set and resolves to the
         launcher icon itself (never unset, never another mark).
         (Also accepts androidx.core:core-splashscreen Theme.SplashScreen with
         windowSplashScreenBackground, windowSplashScreenAnimatedIcon, and
         postSplashScreenTheme.)
      3. The LAUNCHER activity calls setTheme(...) (to a theme other than the launch
         theme itself) or installSplashScreen() before super.onCreate(...) in onCreate().

    Modules with android.hardware.type.watch but no LAUNCHER activity (for example
    Watch Face Format modules) are skipped cleanly.

    Usage:
      pwsh -NoProfile -File tools/check-wear-splash.ps1 [-RepoRoot <path>] [-Json] [-Help]

    Exit codes:
      0 = PASS (all Wear OS launcher modules satisfy WO-V15, or none exist)
      1 = FAIL (one or more WO-V15 violations found)
      2 = COULD NOT VERIFY (PowerShell < 7, missing RepoRoot, malformed XML/source)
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
    Write-Error "check-wear-splash: needs PowerShell 7+ (running $($PSVersionTable.PSVersion))" -ErrorAction Continue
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

function Remove-CodeComments {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    # Strip /* ... */ and // ... comments while keeping string literals intact.
    $pattern = '"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''|/\*[\s\S]*?\*/|//[^\r\n]*'
    return [regex]::Replace($Text, $pattern, {
        param($m)
        $v = $m.Value
        if ($v.StartsWith('/*') -or $v.StartsWith('//')) {
            return [regex]::Replace($v, '[^\r\n]', ' ')
        }
        return $v
    })
}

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
        [System.Collections.Generic.List[string]]$Result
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

function Get-NonTestSourceSets {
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
        if ($name -match '^(?:test|androidTest)(?:$|[A-Z])') { continue }
        $list.Add($d)
    }
    return $list
}

function Resolve-ModuleNamespace {
    param(
        [Parameter(Mandatory)][string]$ModuleDir,
        [System.Xml.XmlDocument[]]$ManifestXmls
    )
    $gradleFiles = @(foreach ($n in @('build.gradle.kts', 'build.gradle')) { Join-Path $ModuleDir $n })
    $gradleIsFile = @(Test-SzaFileDoPaths -Path $gradleFiles -PathType Leaf)
    for ($i = 0; $i -lt $gradleFiles.Count; $i++) {
        $gp = $gradleFiles[$i]
        if ($gradleIsFile[$i]) {
            $clean = Remove-CodeComments (Get-SzaFileDoText -Path $gp -PreserveEol)
            $m = [regex]::Match($clean, '\bnamespace\s*(?:=|\s)\s*["'']([^"'']+)["'']')
            if ($m.Success) { return $m.Groups[1].Value.Trim() }
        }
    }
    foreach ($doc in $ManifestXmls) {
        $pkg = $doc.DocumentElement.GetAttribute('package')
        if (-not [string]::IsNullOrWhiteSpace($pkg)) { return $pkg.Trim() }
    }
    return ''
}

function Resolve-WearMinSdk {
    param(
        [Parameter(Mandatory)][string]$ModuleDir,
        [Parameter(Mandatory)][string]$RootDir,
        [System.Xml.XmlDocument[]]$ManifestXmls
    )
    $tomlPath = Join-Path $RootDir 'gradle\libs.versions.toml'
    $tomlVersionsText = ''
    if (Test-SzaFileDoPath -Path $tomlPath -PathType Leaf) {
        $tomlRaw = Get-SzaFileDoText -Path $tomlPath -PreserveEol
        $vm = [regex]::Match($tomlRaw, '(?ms)^\[versions\]\s*(.*?)(?=^\[|\z)')
        if ($vm.Success) {
            $tomlVersionsText = [regex]::Replace($vm.Groups[1].Value, '(?m)#.*$', '')
        }
    }

    $gradleNames = @('build.gradle.kts', 'build.gradle')
    $gradleFiles = @(foreach ($n in $gradleNames) { Join-Path $ModuleDir $n })
    $gradleIsFile = @(Test-SzaFileDoPaths -Path $gradleFiles -PathType Leaf)
    for ($i = 0; $i -lt $gradleFiles.Count; $i++) {
        $gradleName = $gradleNames[$i]
        $gp = $gradleFiles[$i]
        if (-not $gradleIsFile[$i]) { continue }
        $clean = Remove-CodeComments (Get-SzaFileDoText -Path $gp -PreserveEol)
        $mInt = [regex]::Match($clean, '\bminSdk(?:Version)?\s*(?:=|\()?\s*(\d+)\b')
        if ($mInt.Success) {
            return @{ Value = [int]$mInt.Groups[1].Value; Source = $gradleName }
        }
        $mRef = [regex]::Match($clean, '\bminSdk(?:Version)?\s*(?:=|\()?\s*libs\.versions\.([A-Za-z0-9_.]+)')
        if ($mRef.Success -and $tomlVersionsText) {
            $keyRaw = $mRef.Groups[1].Value -replace '(?:\.get|\.toInt)+$', ''
            $keyPattern = ($keyRaw.Split('.') | ForEach-Object { [regex]::Escape($_) }) -join '[-_.]'
            $tm = [regex]::Match($tomlVersionsText, "(?mi)^\s*$keyPattern\s*=\s*""?(\d+)""?")
            if ($tm.Success) {
                return @{ Value = [int]$tm.Groups[1].Value; Source = "libs.versions.toml ($keyRaw)" }
            }
        }
    }

    if ($tomlVersionsText) {
        $wm = [regex]::Match($tomlVersionsText, '(?mi)^\s*(?:min[-_.]?sdk[-_.]?wear|wear[-_.]?min[-_.]?sdk|minSdkWear|wearMinSdk)\s*=\s*"?(\d+)"?')
        if ($wm.Success) {
            return @{ Value = [int]$wm.Groups[1].Value; Source = 'gradle/libs.versions.toml' }
        }
    }

    foreach ($doc in $ManifestXmls) {
        $sdkNodes = $doc.SelectNodes('/manifest/uses-sdk')
        foreach ($sn in $sdkNodes) {
            if ($sn -isnot [System.Xml.XmlElement]) { continue }
            $val = Get-AndroidAttr $sn 'minSdkVersion'
            if ($val -match '^\d+$') {
                return @{ Value = [int]$val; Source = 'AndroidManifest.xml' }
            }
        }
    }

    return @{ Value = $null; Source = 'unknown' }
}

function Find-WearModules {
    param([Parameter(Mandatory)][string]$RootDir)
    $candidateDirs = [System.Collections.Generic.List[string]]::new()
    Find-CandidateModuleDirs -Dir $RootDir -Depth 0 -Result $candidateDirs

    $wearModules = [System.Collections.Generic.List[object]]::new()
    foreach ($modDir in $candidateDirs) {
        $sourceSets = Get-NonTestSourceSets -ModuleDir $modDir
        $manifestDocs = [System.Collections.Generic.List[object]]::new()
        $hasWatchFeature = $false

        $manifests = @(foreach ($ssDir in $sourceSets) { Join-Path $ssDir 'AndroidManifest.xml' })
        $manifestIsFile = @(Test-SzaFileDoPaths -Path $manifests -PathType Leaf)
        for ($mi = 0; $mi -lt $manifests.Count; $mi++) {
            $mp = $manifests[$mi]
            if (-not $manifestIsFile[$mi]) { continue }
            try {
                [xml]$doc = Get-SzaFileDoText -Path $mp -PreserveEol
            }
            catch {
                throw "Malformed XML in manifest '$mp': $($_.Exception.Message)"
            }
            $manifestDocs.Add(@{ Path = $mp; Doc = $doc })
            foreach ($uf in $doc.SelectNodes('/manifest/uses-feature')) {
                if ($uf -isnot [System.Xml.XmlElement]) { continue }
                $fname = Get-AndroidAttr $uf 'name'
                $freq = Get-AndroidAttr $uf 'required'
                if ($fname -eq 'android.hardware.type.watch' -and $freq -ne 'false') {
                    $hasWatchFeature = $true
                }
            }
        }

        if (-not $hasWatchFeature) { continue }

        $allXmls = @($manifestDocs | ForEach-Object { $_.Doc })
        $relMod = [IO.Path]::GetRelativePath($RootDir, $modDir) -replace '\\', '/'
        if ($relMod -eq '.') { $relMod = [IO.Path]::GetFileName($modDir) }
        $ns = Resolve-ModuleNamespace -ModuleDir $modDir -ManifestXmls $allXmls
        $minSdkInfo = Resolve-WearMinSdk -ModuleDir $modDir -RootDir $RootDir -ManifestXmls $allXmls

        # Collect application attributes and activity declarations across manifests.
        $appTheme = ''
        $appIcons = [System.Collections.Generic.List[string]]::new()
        $activityByName = @{}
        $launchers = [System.Collections.Generic.List[object]]::new()

        foreach ($mEntry in $manifestDocs) {
            $doc = $mEntry.Doc
            $app = $doc.SelectSingleNode('/manifest/application')
            if ($app -is [System.Xml.XmlElement]) {
                $t = Get-AndroidAttr $app 'theme'
                if ($t) { $appTheme = $t }
                foreach ($iconAttr in @('icon', 'roundIcon')) {
                    $iv = Get-AndroidAttr $app $iconAttr
                    if ($iv -and -not $appIcons.Contains($iv)) { $appIcons.Add($iv) }
                }
                foreach ($node in $app.ChildNodes) {
                    if ($node -isnot [System.Xml.XmlElement]) { continue }
                    if ($node.LocalName -eq 'activity') {
                        $aname = Get-AndroidAttr $node 'name'
                        if ($aname) { $activityByName[$aname] = $node }
                    }
                }
            }
        }

        foreach ($mEntry in $manifestDocs) {
            $doc = $mEntry.Doc
            $app = $doc.SelectSingleNode('/manifest/application')
            if ($app -isnot [System.Xml.XmlElement]) { continue }
            foreach ($node in $app.ChildNodes) {
                if ($node -isnot [System.Xml.XmlElement]) { continue }
                if ($node.LocalName -notin @('activity', 'activity-alias')) { continue }
                if ((Get-AndroidAttr $node 'enabled') -eq 'false') { continue }

                $isLauncher = $false
                foreach ($ifNode in $node.ChildNodes) {
                    if ($ifNode -isnot [System.Xml.XmlElement] -or $ifNode.LocalName -ne 'intent-filter') { continue }
                    foreach ($cat in $ifNode.ChildNodes) {
                        if ($cat -is [System.Xml.XmlElement] -and $cat.LocalName -eq 'category') {
                            if ((Get-AndroidAttr $cat 'name') -eq 'android.intent.category.LAUNCHER') {
                                $isLauncher = $true
                                break
                            }
                        }
                    }
                    if ($isLauncher) { break }
                }
                if (-not $isLauncher) { continue }

                $entryName = Get-AndroidAttr $node 'name'
                $targetNode = $node
                $targetName = $entryName
                if ($node.LocalName -eq 'activity-alias') {
                    $ta = Get-AndroidAttr $node 'targetActivity'
                    if ($ta) {
                        $targetName = $ta
                        if ($activityByName.ContainsKey($ta)) {
                            $targetNode = $activityByName[$ta]
                        }
                    }
                }

                $themeRef = Get-AndroidAttr $node 'theme'
                if (-not $themeRef -and $targetNode -ne $node) { $themeRef = Get-AndroidAttr $targetNode 'theme' }
                if (-not $themeRef) { $themeRef = $appTheme }

                $icons = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
                foreach ($ic in $appIcons) { [void]$icons.Add($ic) }
                foreach ($iconAttr in @('icon', 'roundIcon')) {
                    $iv1 = Get-AndroidAttr $node $iconAttr
                    if ($iv1) { [void]$icons.Add($iv1) }
                    if ($targetNode -ne $node) {
                        $iv2 = Get-AndroidAttr $targetNode $iconAttr
                        if ($iv2) { [void]$icons.Add($iv2) }
                    }
                }
                if ($icons.Count -eq 0) { [void]$icons.Add('@mipmap/ic_launcher') }

                $launchers.Add([pscustomobject]@{
                    EntryName     = $entryName
                    ActivityName  = $targetName
                    ThemeRef      = $themeRef
                    LauncherIcons = @($icons)
                    ManifestPath  = $mEntry.Path
                })
            }
        }

        $wearModules.Add([pscustomobject]@{
            Name         = $relMod
            Dir          = $modDir
            SourceSets   = $sourceSets
            Namespace    = $ns
            MinSdk       = $minSdkInfo.Value
            MinSdkSource = $minSdkInfo.Source
            Launchers    = @($launchers)
        })
    }
    return @($wearModules)
}

function Get-ModuleResources {
    param(
        [Parameter(Mandatory)][string]$RootDir,
        [Parameter(Mandatory)][string[]]$SourceSets
    )
    $styles = @{}
    $colors = @{}
    $dimens = @{}
    $drawables = @{}
    $vApis = [System.Collections.Generic.HashSet[int]]::new()
    [void]$vApis.Add(31)

    $resDirs = @(foreach ($ssDir in $SourceSets) { Join-Path $ssDir 'res' })
    $resIsDir = @(Test-SzaFileDoPaths -Path $resDirs -PathType Container)
    for ($ri = 0; $ri -lt $resDirs.Count; $ri++) {
        $resDir = $resDirs[$ri]
        if (-not $resIsDir[$ri]) { continue }

        foreach ($sub in @(Get-SzaFileDoChildDirectories -Path $resDir -IncludeHidden)) {
            $folderName = [System.IO.Path]::GetFileName($sub)

            if ($folderName -match '^values(?:-v(\d+))?$') {
                $api = if ($Matches[1]) { [int]$Matches[1] } else { 0 }
                if ($api -ge 31) { [void]$vApis.Add($api) }

                foreach ($xmlFile in @(Get-SzaFileDoChildFiles -Path $sub -Filter '*.xml' -IncludeHidden)) {
                    $raw = Get-SzaFileDoText -Path $xmlFile.FullName -PreserveEol
                    if ($raw -notmatch '<(?:style|color|dimen)\b') { continue }
                    try {
                        [xml]$xdoc = $raw
                    }
                    catch {
                        throw "Malformed XML in resource '$xmlFile': $($_.Exception.Message)"
                    }
                    $relFile = [IO.Path]::GetRelativePath($RootDir, $xmlFile) -replace '\\', '/'
                    $rootEl = $xdoc.DocumentElement
                    if ($null -eq $rootEl) { continue }

                    foreach ($child in $rootEl.ChildNodes) {
                        if ($child -isnot [System.Xml.XmlElement]) { continue }
                        switch ($child.LocalName) {
                            'style' {
                                $sname = $child.GetAttribute('name').Trim()
                                if (-not $sname) { continue }
                                $hasParent = $child.HasAttribute('parent')
                                $parentVal = if ($hasParent) { $child.GetAttribute('parent').Trim() } else { '' }
                                if (-not $styles.ContainsKey($api)) { $styles[$api] = @{} }
                                $items = @{}
                                if ($styles[$api].ContainsKey($sname)) {
                                    $items = $styles[$api][$sname].Items
                                }
                                foreach ($item in $child.ChildNodes) {
                                    if ($item -isnot [System.Xml.XmlElement] -or $item.LocalName -ne 'item') { continue }
                                    $iname = $item.GetAttribute('name').Trim()
                                    if ($iname) { $items[$iname] = $item.InnerText.Trim() }
                                }
                                $styles[$api][$sname] = [pscustomobject]@{
                                    Name           = $sname
                                    HasParentAttr  = $hasParent
                                    ExplicitParent = $parentVal
                                    Items          = $items
                                    File           = $relFile
                                }
                            }
                            'color' {
                                $cname = $child.GetAttribute('name').Trim()
                                if ($cname) {
                                    if (-not $colors.ContainsKey($api)) { $colors[$api] = @{} }
                                    $colors[$api][$cname] = $child.InnerText.Trim()
                                }
                            }
                            'dimen' {
                                $dname = $child.GetAttribute('name').Trim()
                                if ($dname) {
                                    if (-not $dimens.ContainsKey($api)) { $dimens[$api] = @{} }
                                    $dimens[$api][$dname] = $child.InnerText.Trim()
                                }
                            }
                        }
                    }
                }
            }
            elseif ($folderName -match '^drawable(?:-[a-zA-Z0-9]+)*?(?:-v(\d+))?$') {
                $dApi = if ($Matches[1]) { [int]$Matches[1] } else { 0 }
                foreach ($f in @(Get-SzaFileDoChildFiles -Path $sub -IncludeHidden | ForEach-Object FullName)) {
                    $base = [System.IO.Path]::GetFileNameWithoutExtension($f)
                    $ext = [System.IO.Path]::GetExtension($f).ToLowerInvariant()
                    if ($base -match '\.9$') { $base = $base.Substring(0, $base.Length - 2) }
                    if (-not $drawables.ContainsKey($base)) {
                        $drawables[$base] = [System.Collections.Generic.List[object]]::new()
                    }
                    $drawables[$base].Add([pscustomobject]@{
                        Api  = $dApi
                        Path = $f
                        Rel  = ([IO.Path]::GetRelativePath($RootDir, $f) -replace '\\', '/')
                        Ext  = $ext
                    })
                }
            }
        }
    }

    return [pscustomobject]@{
        Styles    = $styles
        Colors    = $colors
        Dimens    = $dimens
        Drawables = $drawables
        VApis     = @($vApis | Sort-Object)
    }
}

function Get-BestApiEntry {
    param(
        [Parameter(Mandatory)][hashtable]$Table,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][int]$ApiLevel
    )
    $bestApi = -1
    foreach ($k in $Table.Keys) {
        $kInt = [int]$k
        if ($kInt -le $ApiLevel -and $kInt -gt $bestApi -and $Table[$k].ContainsKey($Name)) {
            $bestApi = $kInt
        }
    }
    if ($bestApi -ge 0) {
        return @{ Api = $bestApi; Entry = $Table[$bestApi][$Name] }
    }
    return $null
}

function Resolve-StyleProperty {
    param(
        [Parameter(Mandatory)][object]$Resources,
        [Parameter(Mandatory)][string]$StyleName,
        [Parameter(Mandatory)][string]$AttrName,
        [Parameter(Mandatory)][int]$ApiLevel
    )
    $cur = $StyleName -replace '^@style/', ''
    if (-not $cur -or $cur -match '^(?:@?android:style/|android:)') { return $null }

    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    while ($cur -and -not ($cur -match '^(?:@?android:style/|android:)')) {
        if (-not $visited.Add($cur)) { break }
        $hit = Get-BestApiEntry -Table $Resources.Styles -Name $cur -ApiLevel $ApiLevel
        if ($null -eq $hit) { break }
        $def = $hit.Entry
        if ($def.Items.ContainsKey($AttrName)) {
            return [pscustomobject]@{
                Value     = $def.Items[$AttrName]
                DefinedIn = $def.File
                Style     = $cur
                Api       = $hit.Api
            }
        }
        if ($def.HasParentAttr) {
            $cur = $def.ExplicitParent -replace '^@style/', ''
        }
        elseif ($cur.Contains('.')) {
            $cur = $cur.Substring(0, $cur.LastIndexOf('.'))
        }
        else {
            break
        }
    }
    return $null
}

function Test-InheritsSplashScreen {
    param(
        [Parameter(Mandatory)][object]$Resources,
        [Parameter(Mandatory)][string]$StyleName
    )
    $cur = $StyleName -replace '^@style/', ''
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    while ($cur) {
        if ($cur -match '^Theme\.SplashScreen(?:\.|$)') { return $true }
        if ($cur -match '^(?:@?android:style/|android:)') { return $false }
        if (-not $visited.Add($cur)) { return $false }
        $hit = Get-BestApiEntry -Table $Resources.Styles -Name $cur -ApiLevel 0
        if ($null -eq $hit) {
            if ($cur.Contains('.')) {
                $cur = $cur.Substring(0, $cur.LastIndexOf('.'))
                continue
            }
            return $false
        }
        $def = $hit.Entry
        if ($def.HasParentAttr) {
            $cur = $def.ExplicitParent -replace '^@style/', ''
        }
        elseif ($cur.Contains('.')) {
            $cur = $cur.Substring(0, $cur.LastIndexOf('.'))
        }
        else {
            return $false
        }
    }
    return $false
}

function Test-IsBlackColor {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][object]$Resources,
        [int]$ApiLevel = 0,
        [System.Collections.Generic.HashSet[string]]$Visited = $null
    )
    $v = $Value.Trim()
    if (-not $v) { return $false }
    if ($v -eq '@android:color/black') { return $true }
    if ($v -match '(?i)^#(?:000|000000|FF000000)$') { return $true }
    if ($v -match '^@color/(.+)$') {
        $cname = $Matches[1]
        if ($null -eq $Visited) {
            $Visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        }
        if (-not $Visited.Add($cname)) { return $false }
        $hit = Get-BestApiEntry -Table $Resources.Colors -Name $cname -ApiLevel $ApiLevel
        if ($null -ne $hit) {
            return Test-IsBlackColor -Value $hit.Entry -Resources $Resources -ApiLevel $ApiLevel -Visited $Visited
        }
    }
    return $false
}

function Test-Is48Dp {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][object]$Resources,
        [int]$ApiLevel = 0,
        [System.Collections.Generic.HashSet[string]]$Visited = $null
    )
    $v = $Value.Trim()
    if (-not $v) { return $false }
    if ($v -match '(?i)^48(?:\.0+)?d(?:p|ip)$') { return $true }
    if ($v -match '^@dimen/(.+)$') {
        $dname = $Matches[1]
        if ($null -eq $Visited) {
            $Visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        }
        if (-not $Visited.Add($dname)) { return $false }
        $hit = Get-BestApiEntry -Table $Resources.Dimens -Name $dname -ApiLevel $ApiLevel
        if ($null -ne $hit) {
            return Test-Is48Dp -Value $hit.Entry -Resources $Resources -ApiLevel $ApiLevel -Visited $Visited
        }
    }
    return $false
}

function Merge-DrawableAnalysis {
    param(
        [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][hashtable]$Source
    )
    if ($Source.HasBlackLayer) { $Target.HasBlackLayer = $true }
    if ($Source.HasLauncherIcon) { $Target.HasLauncherIcon = $true }
    if ($Source.LauncherIconAt48Dp) { $Target.LauncherIconAt48Dp = $true }
    foreach ($u in $Source.UnresolvedRefs) {
        if (-not $Target.UnresolvedRefs.Contains($u)) { $Target.UnresolvedRefs.Add($u) }
    }
    foreach ($n in $Source.NonLauncherDrawables) {
        if (-not $Target.NonLauncherDrawables.Contains($n)) { $Target.NonLauncherDrawables.Add($n) }
    }
}

function Inspect-Drawable {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Ref,
        [Parameter(Mandatory)][int]$ApiLevel,
        [Parameter(Mandatory)][object]$Resources,
        [Parameter(Mandatory)][string[]]$LauncherIcons,
        [string]$InheritedWidth = '',
        [string]$InheritedHeight = '',
        [System.Collections.Generic.HashSet[string]]$Visited = $null
    )
    $res = @{
        HasBlackLayer        = $false
        HasLauncherIcon      = $false
        LauncherIconAt48Dp   = $false
        UnresolvedRefs       = [System.Collections.Generic.List[string]]::new()
        NonLauncherDrawables = [System.Collections.Generic.List[string]]::new()
    }
    $r = $Ref.Trim()
    if (-not $r) {
        $res.UnresolvedRefs.Add('<empty>')
        return $res
    }

    if ($LauncherIcons -contains $r) {
        $res.HasLauncherIcon = $true
        if ((Test-Is48Dp -Value $InheritedWidth -Resources $Resources -ApiLevel $ApiLevel) -and
            (Test-Is48Dp -Value $InheritedHeight -Resources $Resources -ApiLevel $ApiLevel)) {
            $res.LauncherIconAt48Dp = $true
        }
        return $res
    }

    if (Test-IsBlackColor -Value $r -Resources $Resources -ApiLevel $ApiLevel) {
        $res.HasBlackLayer = $true
        return $res
    }

    if ($r -notmatch '^@drawable/(.+)$') {
        $res.NonLauncherDrawables.Add($r)
        return $res
    }

    $dname = $Matches[1]
    if ($null -eq $Visited) {
        $Visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    }
    if (-not $Visited.Add($r)) { return $res }

    try {
        if (-not $Resources.Drawables.ContainsKey($dname)) {
            $res.UnresolvedRefs.Add($r)
            return $res
        }
        $candidates = @($Resources.Drawables[$dname] | Where-Object { $_.Api -le $ApiLevel } | Sort-Object Api -Descending)
        if ($candidates.Count -eq 0) {
            $res.UnresolvedRefs.Add($r)
            return $res
        }
        $chosen = $candidates[0]
        if ($chosen.Ext -ne '.xml') {
            $res.NonLauncherDrawables.Add("$r ($($chosen.Rel))")
            return $res
        }

        try {
            [xml]$xdoc = Get-SzaFileDoText -Path $chosen.Path -PreserveEol
        }
        catch {
            throw "Malformed XML in drawable '$($chosen.Rel)': $($_.Exception.Message)"
        }
        $rootEl = $xdoc.DocumentElement
        if ($null -eq $rootEl) {
            $res.UnresolvedRefs.Add($r)
            return $res
        }

        switch ($rootEl.LocalName) {
            'layer-list' {
                foreach ($item in $rootEl.ChildNodes) {
                    if ($item -isnot [System.Xml.XmlElement] -or $item.LocalName -ne 'item') { continue }
                    $w = Get-AndroidAttr $item 'width'
                    $h = Get-AndroidAttr $item 'height'
                    if (-not $w) { $w = $InheritedWidth }
                    if (-not $h) { $h = $InheritedHeight }
                    $dr = Get-AndroidAttr $item 'drawable'
                    if ($dr) {
                        $sub = Inspect-Drawable -Ref $dr -ApiLevel $ApiLevel -Resources $Resources -LauncherIcons $LauncherIcons `
                            -InheritedWidth $w -InheritedHeight $h -Visited $Visited
                        Merge-DrawableAnalysis -Target $res -Source $sub
                    }
                    foreach ($inline in $item.ChildNodes) {
                        if ($inline -isnot [System.Xml.XmlElement]) { continue }
                        switch ($inline.LocalName) {
                            'color' {
                                $cv = Get-AndroidAttr $inline 'color'
                                if (Test-IsBlackColor -Value $cv -Resources $Resources -ApiLevel $ApiLevel) {
                                    $res.HasBlackLayer = $true
                                }
                                else {
                                    $res.NonLauncherDrawables.Add("$r#<color:$cv>")
                                }
                            }
                            'shape' {
                                $solid = $inline.SelectSingleNode('./solid')
                                $sv = if ($solid -is [System.Xml.XmlElement]) { Get-AndroidAttr $solid 'color' } else { '' }
                                if (Test-IsBlackColor -Value $sv -Resources $Resources -ApiLevel $ApiLevel) {
                                    $res.HasBlackLayer = $true
                                }
                                else {
                                    $res.NonLauncherDrawables.Add("$r#<shape>")
                                }
                            }
                            'bitmap' {
                                $src = Get-AndroidAttr $inline 'src'
                                $sub = Inspect-Drawable -Ref $src -ApiLevel $ApiLevel -Resources $Resources -LauncherIcons $LauncherIcons `
                                    -InheritedWidth $w -InheritedHeight $h -Visited $Visited
                                Merge-DrawableAnalysis -Target $res -Source $sub
                            }
                            'inset' {
                                $idr = Get-AndroidAttr $inline 'drawable'
                                $sub = Inspect-Drawable -Ref $idr -ApiLevel $ApiLevel -Resources $Resources -LauncherIcons $LauncherIcons `
                                    -InheritedWidth $w -InheritedHeight $h -Visited $Visited
                                Merge-DrawableAnalysis -Target $res -Source $sub
                            }
                            default {
                                $res.NonLauncherDrawables.Add("$r#<$($inline.LocalName)>")
                            }
                        }
                    }
                }
            }
            { $_ -in @('inset', 'scale') } {
                $idr = Get-AndroidAttr $rootEl 'drawable'
                $sub = Inspect-Drawable -Ref $idr -ApiLevel $ApiLevel -Resources $Resources -LauncherIcons $LauncherIcons `
                    -InheritedWidth $InheritedWidth -InheritedHeight $InheritedHeight -Visited $Visited
                Merge-DrawableAnalysis -Target $res -Source $sub
            }
            'bitmap' {
                $src = Get-AndroidAttr $rootEl 'src'
                $sub = Inspect-Drawable -Ref $src -ApiLevel $ApiLevel -Resources $Resources -LauncherIcons $LauncherIcons `
                    -InheritedWidth $InheritedWidth -InheritedHeight $InheritedHeight -Visited $Visited
                Merge-DrawableAnalysis -Target $res -Source $sub
            }
            'shape' {
                $solid = $rootEl.SelectSingleNode('./solid')
                $sv = if ($solid -is [System.Xml.XmlElement]) { Get-AndroidAttr $solid 'color' } else { '' }
                if (Test-IsBlackColor -Value $sv -Resources $Resources -ApiLevel $ApiLevel) {
                    $res.HasBlackLayer = $true
                }
                else {
                    $res.NonLauncherDrawables.Add($r)
                }
            }
            default {
                $res.NonLauncherDrawables.Add("$r ($($chosen.Rel): <$($rootEl.LocalName)>)")
            }
        }
        return $res
    }
    finally {
        [void]$Visited.Remove($r)
    }
}

function Find-ActivitySourceFile {
    param(
        [Parameter(Mandatory)][string[]]$SourceSets,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Namespace,
        [Parameter(Mandatory)][string]$ActivityName
    )
    $fqcn = if ($ActivityName.StartsWith('.')) {
        if ($Namespace) { $Namespace + $ActivityName } else { $ActivityName.TrimStart('.') }
    }
    elseif ($ActivityName.Contains('.')) {
        $ActivityName
    }
    elseif ($Namespace) {
        "$Namespace.$ActivityName"
    }
    else {
        $ActivityName
    }

    $parts = $fqcn.Split('.')
    $simpleName = $parts[-1]
    $pkgRel = if ($parts.Count -gt 1) { ($parts[0..($parts.Count - 2)] -join [IO.Path]::DirectorySeparatorChar) } else { '' }

    $bases = @(foreach ($ssDir in $SourceSets) { foreach ($langDir in @('kotlin', 'java')) { Join-Path $ssDir $langDir } })
    $baseIsDir = @(Test-SzaFileDoPaths -Path $bases -PathType Container)
    $liveBases = @(for ($i = 0; $i -lt $bases.Count; $i++) { if ($baseIsDir[$i]) { $bases[$i] } })
    $cands = @(foreach ($base in $liveBases) {
            $dir = if ($pkgRel) { Join-Path $base $pkgRel } else { $base }
            foreach ($ext in @('.kt', '.java')) { Join-Path $dir ($simpleName + $ext) }
        })
    $candIsFile = @(Test-SzaFileDoPaths -Path $cands -PathType Leaf)
    for ($i = 0; $i -lt $cands.Count; $i++) {
        if ($candIsFile[$i]) { return $cands[$i] }
    }

    foreach ($ssDir in $SourceSets) {
        foreach ($langDir in @('kotlin', 'java')) {
            $base = Join-Path $ssDir $langDir
            if ($liveBases -cnotcontains $base) { continue }
            foreach ($f in @(Get-SzaFileDoChildFiles -Path $base -Recurse -IncludeHidden | ForEach-Object FullName)) {
                if ($f -notmatch '\.(?:kt|java)$') { continue }
                $txt = Get-SzaFileDoText -Path $f -PreserveEol
                if ($txt -match "\bclass\s+$([regex]::Escape($simpleName))\b") { return $f }
            }
        }
    }
    return $null
}

function Get-OnCreateBody {
    param([Parameter(Mandatory)][string]$CleanCode)
    $m = [regex]::Match($CleanCode, '\b(?:fun|void)\s+onCreate\s*\(')
    if (-not $m.Success) { return $null }

    # Walk past parameter list parentheses, then find the opening '{'.
    $len = $CleanCode.Length
    $i = $m.Index + $m.Length - 1
    $parenDepth = 0
    while ($i -lt $len) {
        $ch = $CleanCode[$i]
        if ($ch -eq '(') { $parenDepth++ }
        elseif ($ch -eq ')') {
            $parenDepth--
            if ($parenDepth -eq 0) { $i++; break }
        }
        $i++
    }
    $braceStart = -1
    while ($i -lt $len) {
        if ($CleanCode[$i] -eq '{') { $braceStart = $i; break }
        $i++
    }
    if ($braceStart -lt 0) { return $null }

    $depth = 0
    $inDouble = $false
    $inSingle = $false
    for ($j = $braceStart; $j -lt $len; $j++) {
        $c = $CleanCode[$j]
        if ($inDouble) {
            if ($c -eq '\') { $j++; continue }
            if ($c -eq '"') { $inDouble = $false }
            continue
        }
        if ($inSingle) {
            if ($c -eq '\') { $j++; continue }
            if ($c -eq "'") { $inSingle = $false }
            continue
        }
        if ($c -eq '"') { $inDouble = $true; continue }
        if ($c -eq "'") { $inSingle = $true; continue }
        if ($c -eq '{') { $depth++ }
        elseif ($c -eq '}') {
            $depth--
            if ($depth -eq 0) {
                return $CleanCode.Substring($braceStart + 1, $j - $braceStart - 1)
            }
        }
    }
    return $null
}

function Test-ActivityPreSuperTheme {
    param(
        [Parameter(Mandatory)][string]$RootDir,
        [Parameter(Mandatory)][string[]]$SourceSets,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Namespace,
        [Parameter(Mandatory)][string]$ActivityName,
        [AllowEmptyString()][string]$LaunchThemeRef
    )
    $srcFile = Find-ActivitySourceFile -SourceSets $SourceSets -Namespace $Namespace -ActivityName $ActivityName
    if (-not $srcFile) {
        return [pscustomobject]@{
            Passed = $false
            Mode   = 'missing-source'
            File   = ''
            Reason = "could not locate source file for launcher activity '$ActivityName'"
        }
    }
    $relFile = [IO.Path]::GetRelativePath($RootDir, $srcFile) -replace '\\', '/'
    $clean = Remove-CodeComments (Get-SzaFileDoText -Path $srcFile -PreserveEol)
    $body = Get-OnCreateBody -CleanCode $clean
    if ($null -eq $body) {
        return [pscustomobject]@{
            Passed = $false
            Mode   = 'missing-onCreate'
            File   = $relFile
            Reason = "onCreate() method not found in $relFile"
        }
    }

    $superMatch = [regex]::Match($body, '\bsuper\.onCreate\s*\(')
    if (-not $superMatch.Success) {
        return [pscustomobject]@{
            Passed = $false
            Mode   = 'missing-super'
            File   = $relFile
            Reason = "super.onCreate() call not found in $relFile"
        }
    }

    $beforeSuper = $body.Substring(0, $superMatch.Index)
    if ($beforeSuper -match '\binstallSplashScreen\s*\(') {
        return [pscustomobject]@{
            Passed = $true
            Mode   = 'installSplashScreen'
            File   = $relFile
            Reason = ''
        }
    }

    $launchStyleResource = ($LaunchThemeRef -replace '^@style/', '') -replace '\.', '_'
    $setThemeMatches = @([regex]::Matches($beforeSuper, '\bsetTheme\s*\(\s*([^)]+?)\s*\)'))
    if ($setThemeMatches.Count -gt 0) {
        foreach ($stm in $setThemeMatches) {
            $arg = $stm.Groups[1].Value.Trim()
            if ($launchStyleResource -and $arg -match "(?:^|\.)R\.style\.$([regex]::Escape($launchStyleResource))$") {
                continue
            }
            return [pscustomobject]@{
                Passed = $true
                Mode   = 'setTheme'
                File   = $relFile
                Reason = ''
            }
        }
        return [pscustomobject]@{
            Passed = $false
            Mode   = 'self-setTheme'
            File   = $relFile
            Reason = "setTheme() before super.onCreate() in $relFile re-applies the launch theme ($LaunchThemeRef) instead of switching to the app theme"
        }
    }

    $afterNote = if ($body -match '\b(?:setTheme|installSplashScreen)\s*\(') {
        ' (found only after super.onCreate())'
    }
    else {
        ''
    }
    return [pscustomobject]@{
        Passed = $false
        Mode   = 'missing-switch'
        File   = $relFile
        Reason = "launcher activity $relFile does not call setTheme(...) or installSplashScreen() before super.onCreate()$afterNote"
    }
}

function Test-WearModule {
    param(
        [Parameter(Mandatory)][string]$RootDir,
        [Parameter(Mandatory)][object]$Module
    )
    $violations = [System.Collections.Generic.List[object]]::new()
    if ($Module.Launchers.Count -eq 0) {
        return [pscustomobject]@{
            Module     = $Module.Name
            Status     = 'skipped'
            Reason     = 'no LAUNCHER activity (watchface or library module)'
            MinSdk     = $Module.MinSdk
            MinSdkSrc  = $Module.MinSdkSource
            Launchers  = @()
            Violations = @()
        }
    }

    $resources = Get-ModuleResources -RootDir $RootDir -SourceSets $Module.SourceSets
    $requirePre31 = ($null -eq $Module.MinSdk) -or ([int]$Module.MinSdk -lt 31)
    $launcherResults = [System.Collections.Generic.List[object]]::new()

    foreach ($launcher in $Module.Launchers) {
        $themeRef = $launcher.ThemeRef
        $icons = $launcher.LauncherIcons
        $actCheck = Test-ActivityPreSuperTheme -RootDir $RootDir -SourceSets $Module.SourceSets `
            -Namespace $Module.Namespace -ActivityName $launcher.ActivityName -LaunchThemeRef $themeRef

        if (-not $actCheck.Passed) {
            $violations.Add([pscustomobject]@{
                Module  = $Module.Name
                Check   = 'activity-theme-switch'
                File    = $actCheck.File
                Message = $actCheck.Reason
                Fix     = 'Call setTheme(R.style.<AppTheme>) or installSplashScreen() before super.onCreate(savedInstanceState).'
            })
        }

        if (-not $themeRef -or $themeRef -match '^(?:@?android:style/|android:)') {
            $themeLabel = if ($themeRef) { $themeRef } else { '<unset>' }
            if ($requirePre31) {
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = 'pre31-windowBackground'
                    File    = ([IO.Path]::GetRelativePath($RootDir, $launcher.ManifestPath) -replace '\\', '/')
                    Message = "launcher activity '$($launcher.EntryName)' uses theme '$themeLabel' with no custom 48x48 dp launcher-icon windowBackground for pre-API 31 (minSdk=$($Module.MinSdk ?? 'unknown'))"
                    Fix     = 'Set a custom launch theme on the LAUNCHER activity with android:windowBackground pointing to a 48dp launcher-icon layer-list on black.'
                })
            }
            $violations.Add([pscustomobject]@{
                Module  = $Module.Name
                Check   = 'v31-splash'
                File    = ([IO.Path]::GetRelativePath($RootDir, $launcher.ManifestPath) -replace '\\', '/')
                Message = "launcher activity '$($launcher.EntryName)' uses theme '$themeLabel' and defines no values-v31 splash attributes"
                Fix     = 'Define values-v31/themes.xml setting android:windowSplashScreenBackground to black and android:windowSplashScreenAnimatedIcon to the launcher icon drawable.'
            })
            $launcherResults.Add([pscustomobject]@{
                Activity     = $launcher.EntryName
                Theme        = $themeLabel
                Mechanism    = 'none'
                ActivityMode = $actCheck.Mode
            })
            continue
        }

        $isSplashLib = Test-InheritsSplashScreen -Resources $resources -StyleName $themeRef
        if ($isSplashLib) {
            # Mechanism 2: androidx.core:core-splashscreen (Theme.SplashScreen)
            $bgProp = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'windowSplashScreenBackground' -ApiLevel 31
            if ($null -eq $bgProp) {
                $bgProp = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'android:windowSplashScreenBackground' -ApiLevel 31
            }
            if ($null -eq $bgProp -or -not (Test-IsBlackColor -Value $bgProp.Value -Resources $resources -ApiLevel 31)) {
                $actualBg = if ($null -eq $bgProp) { '<unset>' } else { $bgProp.Value }
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = 'splashscreen-background'
                    File    = $(if ($bgProp) { $bgProp.DefinedIn } else { '' })
                    Message = "Theme.SplashScreen '$themeRef' windowSplashScreenBackground is '$actualBg', expected black"
                    Fix     = 'Set <item name="windowSplashScreenBackground">@android:color/black</item>.'
                })
            }

            $iconProp = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'windowSplashScreenAnimatedIcon' -ApiLevel 31
            if ($null -eq $iconProp) {
                $iconProp = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'android:windowSplashScreenAnimatedIcon' -ApiLevel 31
            }
            if ($null -eq $iconProp) {
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = 'splashscreen-icon'
                    File    = ''
                    Message = "Theme.SplashScreen '$themeRef' leaves windowSplashScreenAnimatedIcon unset"
                    Fix     = 'Set windowSplashScreenAnimatedIcon to a drawable resolving to the launcher icon (48dp layer-list on black).'
                })
            }
            else {
                $ia = Inspect-Drawable -Ref $iconProp.Value -ApiLevel 31 -Resources $resources -LauncherIcons $icons
                $sizeOk = (-not $requirePre31) -or $ia.LauncherIconAt48Dp -or ($icons -contains $iconProp.Value)
                if (-not $ia.HasLauncherIcon -or $ia.NonLauncherDrawables.Count -gt 0 -or $ia.UnresolvedRefs.Count -gt 0 -or -not $sizeOk) {
                    $violations.Add([pscustomobject]@{
                        Module  = $Module.Name
                        Check   = 'splashscreen-icon'
                        File    = $iconProp.DefinedIn
                        Message = "Theme.SplashScreen '$themeRef' windowSplashScreenAnimatedIcon='$($iconProp.Value)' does not cleanly resolve to launcher icon (hasLauncher=$($ia.HasLauncherIcon), at48dp=$($ia.LauncherIconAt48Dp), other=[$($ia.NonLauncherDrawables -join ', ')], unresolved=[$($ia.UnresolvedRefs -join ', ')])"
                        Fix     = 'Point windowSplashScreenAnimatedIcon to a 48dp layer-list of the launcher icon.'
                    })
                }
            }

            $postProp = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'postSplashScreenTheme' -ApiLevel 31
            if ($null -eq $postProp -or [string]::IsNullOrWhiteSpace($postProp.Value)) {
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = 'splashscreen-post-theme'
                    File    = ''
                    Message = "Theme.SplashScreen '$themeRef' does not set postSplashScreenTheme"
                    Fix     = 'Set <item name="postSplashScreenTheme">@style/...</item>.'
                })
            }

            $launcherResults.Add([pscustomobject]@{
                Activity     = $launcher.EntryName
                Theme        = $themeRef
                Mechanism    = 'core-splashscreen'
                ActivityMode = $actCheck.Mode
            })
            continue
        }

        # Mechanism 1: direct Android themes (values/ + values-v31+)
        if ($requirePre31) {
            $wb = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'android:windowBackground' -ApiLevel 0
            if ($null -eq $wb) {
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = 'pre31-windowBackground'
                    File    = ''
                    Message = "pre-API 31 check (minSdk=$($Module.MinSdk ?? 'unknown')): '$themeRef' does not define android:windowBackground"
                    Fix     = 'Define android:windowBackground on the launch theme in values/themes.xml pointing to a layer-list with black background and 48x48 dp launcher icon.'
                })
            }
            else {
                $wba = Inspect-Drawable -Ref $wb.Value -ApiLevel 0 -Resources $resources -LauncherIcons $icons
                if (-not $wba.HasBlackLayer -or -not $wba.HasLauncherIcon -or -not $wba.LauncherIconAt48Dp -or
                    $wba.NonLauncherDrawables.Count -gt 0 -or $wba.UnresolvedRefs.Count -gt 0) {
                    $violations.Add([pscustomobject]@{
                        Module  = $Module.Name
                        Check   = 'pre31-windowBackground'
                        File    = $wb.DefinedIn
                        Message = "pre-API 31 android:windowBackground='$($wb.Value)' on '$themeRef' failed WO-V15 (black=$($wba.HasBlackLayer), launcherIcon=$($wba.HasLauncherIcon), at48dp=$($wba.LauncherIconAt48Dp), other=[$($wba.NonLauncherDrawables -join ', ')], unresolved=[$($wba.UnresolvedRefs -join ', ')])"
                        Fix     = 'Use a layer-list drawable combining @android:color/black and a 48dp x 48dp centered @mipmap/ic_launcher item.'
                    })
                }
            }
        }

        foreach ($api in $resources.VApis) {
            $sbg = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'android:windowSplashScreenBackground' -ApiLevel $api
            if ($null -eq $sbg -or -not (Test-IsBlackColor -Value $sbg.Value -Resources $resources -ApiLevel $api)) {
                $actualSbg = if ($null -eq $sbg) { '<unset>' } else { $sbg.Value }
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = "v$api-splash-background"
                    File    = $(if ($sbg) { $sbg.DefinedIn } else { '' })
                    Message = "API $api theme '$themeRef' android:windowSplashScreenBackground is '$actualSbg', expected black"
                    Fix     = "Set <item name=`"android:windowSplashScreenBackground`">@android:color/black</item> in values-v31 (and avoid dropping it in values-v$api)."
                })
            }

            $sicon = Resolve-StyleProperty -Resources $resources -StyleName $themeRef -AttrName 'android:windowSplashScreenAnimatedIcon' -ApiLevel $api
            if ($null -eq $sicon) {
                $violations.Add([pscustomobject]@{
                    Module  = $Module.Name
                    Check   = "v$api-splash-icon"
                    File    = ''
                    Message = "API $api theme '$themeRef' leaves android:windowSplashScreenAnimatedIcon unset (unset drops adaptive icon plate)"
                    Fix     = 'Set android:windowSplashScreenAnimatedIcon to a drawable resolving to the launcher icon (48dp layer-list).'
                })
            }
            else {
                $sia = Inspect-Drawable -Ref $sicon.Value -ApiLevel $api -Resources $resources -LauncherIcons $icons
                if (-not $sia.HasLauncherIcon -or $sia.NonLauncherDrawables.Count -gt 0 -or $sia.UnresolvedRefs.Count -gt 0) {
                    $violations.Add([pscustomobject]@{
                        Module  = $Module.Name
                        Check   = "v$api-splash-icon"
                        File    = $sicon.DefinedIn
                        Message = "API $api theme '$themeRef' android:windowSplashScreenAnimatedIcon='$($sicon.Value)' does not cleanly resolve to launcher icon (launcherIcon=$($sia.HasLauncherIcon), other=[$($sia.NonLauncherDrawables -join ', ')], unresolved=[$($sia.UnresolvedRefs -join ', ')])"
                        Fix     = 'Point android:windowSplashScreenAnimatedIcon to the launcher icon (never another glyph/mark).'
                    })
                }
            }
        }

        $launcherResults.Add([pscustomobject]@{
            Activity     = $launcher.EntryName
            Theme        = $themeRef
            Mechanism    = 'platform-theme'
            ActivityMode = $actCheck.Mode
        })
    }

    $status = if ($violations.Count -eq 0) { 'pass' } else { 'fail' }
    return [pscustomobject]@{
        Module     = $Module.Name
        Status     = $status
        Reason     = ''
        MinSdk     = $Module.MinSdk
        MinSdkSrc  = $Module.MinSdkSource
        Launchers  = @($launcherResults)
        Violations = @($violations)
    }
}

try {
    if (-not $RepoRoot) {
        $top = & git rev-parse --show-toplevel 2>$null
        $RepoRoot = if ($LASTEXITCODE -eq 0 -and $top) { $top.Trim() } else { (Get-Location).Path }
    }
    if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container)) {
        Write-Error "check-wear-splash: RepoRoot does not exist: $RepoRoot" -ErrorAction Continue
        exit 2
    }
    $resolvedRoot = (Resolve-SzaFileDoRealPath -Path $RepoRoot)

    $wearModules = @(Find-WearModules -RootDir $resolvedRoot)
    $moduleReports = [System.Collections.Generic.List[object]]::new()
    $allViolations = [System.Collections.Generic.List[object]]::new()

    foreach ($wm in $wearModules) {
        $rep = Test-WearModule -RootDir $resolvedRoot -Module $wm
        $moduleReports.Add($rep)
        foreach ($v in $rep.Violations) {
            $allViolations.Add($v)
        }
    }

    $checkedCount = @($moduleReports | Where-Object { $_.Status -ne 'skipped' }).Count
    $verdict = if ($checkedCount -eq 0) { 'N/A' }
               elseif ($allViolations.Count -eq 0) { 'PASS' }
               else { 'FAIL' }

    if ($Json) {
        [pscustomobject]@{
            repo           = $resolvedRoot
            checkedAt      = (Get-Date).ToString('o')
            verdict        = $verdict
            moduleCount    = $moduleReports.Count
            checkedCount   = $checkedCount
            violationCount = $allViolations.Count
            modules        = @($moduleReports)
            violations     = @($allViolations)
        } | ConvertTo-Json -Depth 6
    }
    else {
        foreach ($mr in $moduleReports) {
            if ($mr.Status -eq 'skipped') {
                Write-Output "SKIP [$($mr.Module)] $($mr.Reason)"
            }
            elseif ($mr.Status -eq 'pass') {
                $minText = if ($null -ne $mr.MinSdk) { "minSdk=$($mr.MinSdk)" } else { 'minSdk=unknown (pre-31 enforced)' }
                $modes = @($mr.Launchers | ForEach-Object { "$($_.Activity):$($_.Mechanism)+$($_.ActivityMode)" }) -join ', '
                Write-Output "PASS [$($mr.Module)] $minText ($modes)"
            }
            else {
                $minText = if ($null -ne $mr.MinSdk) { "minSdk=$($mr.MinSdk)" } else { 'minSdk=unknown (pre-31 enforced)' }
                Write-Output "FAIL [$($mr.Module)] $minText ($($mr.Violations.Count) violation(s))"
                foreach ($v in $mr.Violations) {
                    $loc = if ($v.File) { " [$($v.File)]" } else { '' }
                    Write-Output "  - ($($v.Check))$loc $($v.Message)"
                }
            }
        }
        if ($verdict -eq 'N/A') {
            Write-Output 'wear-splash: N/A (no Wear OS launcher modules found)'
        }
        elseif ($verdict -eq 'PASS') {
            Write-Output "wear-splash: PASS ($checkedCount module(s) checked, 0 violations)"
        }
        else {
            Write-Output "wear-splash: FAIL ($checkedCount module(s) checked, $($allViolations.Count) violation(s))"
        }
    }

    if ($verdict -eq 'FAIL') { exit 1 }
    exit 0
}
catch {
    Write-Error "check-wear-splash: $($_.Exception.Message)" -ErrorAction Continue
    exit 2
}
