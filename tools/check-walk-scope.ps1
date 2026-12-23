#requires -Version 7.0
<#
.SYNOPSIS
    Diff-backed device-walk scope planner (CANONR-0395).

.DESCRIPTION
    Determines which sections (screen, surface, locale, module) of a long device
    walk, help walk, UI matrix, or Wear round-shape walk must re-run and which
    can carry forward prior valid passing evidence based on git diff.

    A section is marked `run` when:
      1. It is listed in -PriorInvalid or its config has lastValidWalk.valid=false.
      2. It has no valid base commit (new or unbaselined section).
      3. Any changed file matches sharedPaths (unless ignoreShared=true) or its
         referenced sharedGroups.
      4. Any changed file matches the section's covered paths.
      5. The section declares stringKeys and a changed Android strings XML file
         matching its locale modified one of those keys (or could not be parsed).

    Otherwise the section is marked `carry` with the git diff range as its reason.

    Usage:
      pwsh -NoProfile -File tools/check-walk-scope.ps1 [-RepoRoot <path>] [-BaseRef <ref>] [-HeadRef <ref>] [-IncludeWorkingTree] [-Config <json>] [-Section <id=glob1;glob2>...] [-Shared <glob>...] [-PriorInvalid <id>...] [-RunOnly] [-Markdown] [-Json] [-Help]

    Exit codes (CHECK-VERDICT section 2):
      0 = PASS (scope computed cleanly)
      2 = COULD NOT VERIFY (bad invocation, missing repo/config, unresolvable ref)
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [string]$BaseRef = '',
    [string]$HeadRef = 'HEAD',
    [switch]$IncludeWorkingTree,
    [string]$Config = '',
    [string[]]$Section = @(),
    [string[]]$Shared = @(),
    [string[]]$PriorInvalid = @(),
    [switch]$RunOnly,
    [switch]$Markdown,
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot 'harness/_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Error "check-walk-scope: needs PowerShell 7+ (running $($PSVersionTable.PSVersion))" -ErrorAction Continue
    exit 2
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

function Fail-CouldNotVerify {
    param([Parameter(Mandatory)][string]$Message)
    if ($Json) {
        [pscustomobject]@{
            verdict = 'COULD NOT VERIFY'
            error   = $Message
        } | ConvertTo-Json -Depth 6
    }
    else {
        Write-Output "walk-scope: COULD NOT VERIFY ($Message)"
    }
    exit 2
}

function Normalize-RepoPath {
    param([Parameter(Mandatory)][string]$PathText)
    $p = ($PathText -replace '\\', '/').Trim()
    while ($p.StartsWith('./')) { $p = $p.Substring(2) }
    return $p.TrimStart('/')
}

function Convert-GlobToRegex {
    param([Parameter(Mandatory)][string]$Pattern)
    $norm = Normalize-RepoPath $Pattern
    if ($norm.EndsWith('/')) { $norm = $norm + '**' }
    $sb = [System.Text.StringBuilder]::new('^')
    $i = 0
    while ($i -lt $norm.Length) {
        $ch = $norm[$i]
        if ($ch -eq '*') {
            if (($i + 1) -lt $norm.Length -and $norm[$i + 1] -eq '*') {
                if (($i + 2) -lt $norm.Length -and $norm[$i + 2] -eq '/') {
                    [void]$sb.Append('(?:.*/)?')
                    $i += 3
                    continue
                }
                [void]$sb.Append('.*')
                $i += 2
                continue
            }
            [void]$sb.Append('[^/]*')
            $i++
            continue
        }
        if ($ch -eq '?') {
            [void]$sb.Append('[^/]')
            $i++
            continue
        }
        [void]$sb.Append([regex]::Escape([string]$ch))
        $i++
    }
    [void]$sb.Append('$')
    return [regex]::new($sb.ToString(), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Test-AnyGlobMatch {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][regex[]]$Regexes
    )
    foreach ($rx in $Regexes) {
        if ($rx.IsMatch($Path)) { return $true }
    }
    return $false
}

function Normalize-LocaleTag {
    param([AllowEmptyString()][string]$Tag)
    if ([string]::IsNullOrWhiteSpace($Tag)) { return '' }
    $t = $Tag.Trim().ToLowerInvariant().Replace('_', '-')
    if ($t -eq 'default') { return 'en' }
    if ($t -match '^zh-(?:hans|cn|sg)$' -or $t -eq 'zh-rcn' -or $t -eq 'b+zh+hans') { return 'zh-hans' }
    if ($t -match '^zh-(?:hant|tw|hk|mo)$' -or $t -eq 'zh-rtw' -or $t -eq 'b+zh+hant') { return 'zh-hant' }
    if ($t -match '^([a-z]{2,3})-r([a-z]{2})$') { return "$($Matches[1])-$($Matches[2])" }
    return $t
}

function Get-AndroidResourceLocale {
    param([Parameter(Mandatory)][string]$RelPath)
    $norm = Normalize-RepoPath $RelPath
    if ($norm -notmatch '(?:^|/)res/(values[^/]*)/') { return 'default' }
    $folder = $Matches[1]
    if ($folder -eq 'values') { return 'default' }
    $qual = $folder.Substring('values-'.Length)
    $parts = @($qual -split '-')
    $i = 0
    while ($i -lt $parts.Count) {
        $seg = $parts[$i]
        if ($seg -match '^(?:mcc|mnc)\d+$') { $i++; continue }
        if ($seg -cmatch '^b\+(.+)$') {
            return (Normalize-LocaleTag ($Matches[1] -replace '\+', '-'))
        }
        if ($seg -cmatch '^[a-z]{2,3}$' -and $seg -notin @('car', 'key', 'nav', 'not')) {
            if (($i + 1) -lt $parts.Count -and $parts[$i + 1] -cmatch '^r([A-Z]{2})$') {
                return (Normalize-LocaleTag ("$seg-r$($Matches[1])"))
            }
            return (Normalize-LocaleTag $seg)
        }
        break
    }
    return 'default'
}

function Test-LocaleMatches {
    param(
        [AllowEmptyString()][string]$SectionLocale,
        [Parameter(Mandatory)][string]$FileLocale
    )
    if ([string]::IsNullOrWhiteSpace($SectionLocale)) { return $true }
    $sec = Normalize-LocaleTag $SectionLocale
    $file = if ($FileLocale -eq 'default') { 'en' } else { Normalize-LocaleTag $FileLocale }
    if ($sec -eq $file) { return $true }
    if ($sec.Contains('-') -and $sec.Split('-')[0] -eq $file) { return $true }
    if ($file.Contains('-') -and $file.Split('-')[0] -eq $sec) { return $true }
    return $false
}

function Invoke-GitCapture {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$Args
    )
    $out = & git --no-optional-locks -C $Root -c core.quotepath=false @Args 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{
        ExitCode = $code
        Lines    = @($out | ForEach-Object { "$_" })
        Text     = (@($out | ForEach-Object { "$_" }) -join "`n")
    }
}

function Read-GitObjectText {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Rev,
        [Parameter(Mandatory)][string]$RelPath
    )
    $spec = "${Rev}:$RelPath"
    $exists = & git --no-optional-locks -C $Root cat-file -e $spec 2>$null
    if ($LASTEXITCODE -ne 0) {
        return [pscustomobject]@{ Exists = $false; Text = '' }
    }
    $bytesOut = & git --no-optional-locks -C $Root show $spec 2>$null
    if ($LASTEXITCODE -ne 0) {
        return [pscustomobject]@{ Exists = $false; Text = '' }
    }
    return [pscustomobject]@{ Exists = $true; Text = (@($bytesOut) -join "`n") }
}

function Read-AndroidStringEntries {
    param([AllowEmptyString()][string]$XmlText)
    if ([string]::IsNullOrWhiteSpace($XmlText)) {
        return [pscustomobject]@{ Parsed = $true; Entries = @{} }
    }
    try {
        [xml]$doc = $XmlText
        $map = @{}
        if ($null -ne $doc.DocumentElement) {
            foreach ($node in $doc.DocumentElement.ChildNodes) {
                if ($node -isnot [System.Xml.XmlElement]) { continue }
                if ($node.LocalName -notin @('string', 'plurals', 'string-array')) { continue }
                $name = $node.GetAttribute('name').Trim()
                if (-not $name) { continue }
                $map["$($node.LocalName):$name"] = $node.OuterXml
            }
        }
        return [pscustomobject]@{ Parsed = $true; Entries = $map }
    }
    catch {
        return [pscustomobject]@{ Parsed = $false; Entries = @{} }
    }
}

function Get-ChangedStringKeys {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaseRev,
        [Parameter(Mandatory)][string]$HeadRev,
        [switch]$WorkingTree,
        [Parameter(Mandatory)][string]$RelPath
    )
    $baseObj = Read-GitObjectText -Root $Root -Rev $BaseRev -RelPath $RelPath
    $headObj = if ($WorkingTree) {
        $diskPath = Join-Path $Root ($RelPath -replace '/', '\')
        if (Test-Path -LiteralPath $diskPath -PathType Leaf) {
            [pscustomobject]@{ Exists = $true; Text = (Get-SzaFileDoText -Path $diskPath -PreserveEol) }
        }
        else {
            [pscustomobject]@{ Exists = $false; Text = '' }
        }
    }
    else {
        Read-GitObjectText -Root $Root -Rev $HeadRev -RelPath $RelPath
    }

    $baseParsed = if ($baseObj.Exists) { Read-AndroidStringEntries $baseObj.Text } else { [pscustomobject]@{ Parsed = $true; Entries = @{} } }
    $headParsed = if ($headObj.Exists) { Read-AndroidStringEntries $headObj.Text } else { [pscustomobject]@{ Parsed = $true; Entries = @{} } }

    if (-not $baseParsed.Parsed -or -not $headParsed.Parsed) {
        return [pscustomobject]@{
            Locale   = Get-AndroidResourceLocale $RelPath
            Unparsed = $true
            Keys     = @()
        }
    }

    $changed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($k in $baseParsed.Entries.Keys) {
        if (-not $headParsed.Entries.ContainsKey($k) -or $headParsed.Entries[$k] -cne $baseParsed.Entries[$k]) {
            [void]$changed.Add($k.Substring($k.IndexOf(':') + 1))
        }
    }
    foreach ($k in $headParsed.Entries.Keys) {
        if (-not $baseParsed.Entries.ContainsKey($k)) {
            [void]$changed.Add($k.Substring($k.IndexOf(':') + 1))
        }
    }
    return [pscustomobject]@{
        Locale   = Get-AndroidResourceLocale $RelPath
        Unparsed = $false
        Keys     = @($changed | Sort-Object)
    }
}

try {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Fail-CouldNotVerify 'git executable not found on PATH'
    }

    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $RepoRoot = (Get-Location).Path
    }
    if (-not (Test-Path -LiteralPath $RepoRoot -PathType Container)) {
        Fail-CouldNotVerify "RepoRoot does not exist: $RepoRoot"
    }
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path

    $inside = Invoke-GitCapture -Root $RepoRoot -Args @('rev-parse', '--is-inside-work-tree')
    if ($inside.ExitCode -ne 0 -or $inside.Text.Trim() -ne 'true') {
        Fail-CouldNotVerify "not a git repository: $RepoRoot"
    }

    $headProbe = Invoke-GitCapture -Root $RepoRoot -Args @('rev-parse', '--verify', "$HeadRef^{commit}")
    if ($headProbe.ExitCode -ne 0) {
        Fail-CouldNotVerify "cannot resolve HeadRef '$HeadRef'"
    }
    $headSha = $headProbe.Text.Trim()
    $headShort = $headSha.Substring(0, [Math]::Min(7, $headSha.Length))

    $sharedPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($s in $Shared) {
        if (-not [string]::IsNullOrWhiteSpace($s)) { $sharedPaths.Add($s.Trim()) }
    }
    $sharedGroups = @{}
    $stringPatterns = @('**/res/values*/strings*.xml')
    $sectionsInput = [System.Collections.Generic.List[object]]::new()

    if (-not [string]::IsNullOrWhiteSpace($Config)) {
        $cfgPath = if ([IO.Path]::IsPathRooted($Config)) { $Config } else { Join-Path $RepoRoot $Config }
        if (-not (Test-Path -LiteralPath $cfgPath -PathType Leaf)) {
            Fail-CouldNotVerify "Config file not found: $Config"
        }
        try {
            $cfg = (Get-SzaFileDoText -Path $cfgPath -PreserveEol) | ConvertFrom-Json
        }
        catch {
            Fail-CouldNotVerify "invalid Config JSON '$Config': $($_.Exception.Message)"
        }
        if ($cfg.PSObject.Properties['sharedPaths']) {
            foreach ($sp in @($cfg.sharedPaths)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$sp)) { $sharedPaths.Add([string]$sp) }
            }
        }
        if ($cfg.PSObject.Properties['sharedGroups'] -and $null -ne $cfg.sharedGroups) {
            foreach ($prop in $cfg.sharedGroups.PSObject.Properties) {
                $sharedGroups[$prop.Name] = @($prop.Value | ForEach-Object { [string]$_ } | Where-Object { $_ })
            }
        }
        if ($cfg.PSObject.Properties['stringFilePatterns'] -and @($cfg.stringFilePatterns).Count -gt 0) {
            $stringPatterns = @($cfg.stringFilePatterns | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
        if ($cfg.PSObject.Properties['sections']) {
            foreach ($sec in @($cfg.sections)) {
                if ($null -eq $sec) { continue }
                $sectionsInput.Add($sec)
            }
        }
    }

    foreach ($rawSec in $Section) {
        if ([string]::IsNullOrWhiteSpace($rawSec)) { continue }
        $eqIdx = $rawSec.IndexOf('=')
        if ($eqIdx -le 0) {
            Fail-CouldNotVerify "invalid -Section '$rawSec' (expected <id>=<glob1>;<glob2>)"
        }
        $secId = $rawSec.Substring(0, $eqIdx).Trim()
        $secGlobs = @($rawSec.Substring($eqIdx + 1) -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if (-not $secId -or $secGlobs.Count -eq 0) {
            Fail-CouldNotVerify "invalid -Section '$rawSec' (empty id or path globs)"
        }
        $sectionsInput.Add([pscustomobject]@{
            id    = $secId
            kind  = 'section'
            paths = $secGlobs
        })
    }

    if ($sectionsInput.Count -eq 0) {
        Fail-CouldNotVerify 'no sections supplied (pass -Config or -Section)'
    }

    $priorInvalidSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($pi in $PriorInvalid) {
        if (-not [string]::IsNullOrWhiteSpace($pi)) { [void]$priorInvalidSet.Add($pi.Trim()) }
    }

    $globalBaseShort = ''
    if (-not [string]::IsNullOrWhiteSpace($BaseRef)) {
        $gbProbe = Invoke-GitCapture -Root $RepoRoot -Args @('rev-parse', '--verify', "$BaseRef^{commit}")
        if ($gbProbe.ExitCode -ne 0) {
            Fail-CouldNotVerify "cannot resolve BaseRef '$BaseRef'"
        }
        $BaseRef = $gbProbe.Text.Trim()
        $globalBaseShort = $BaseRef.Substring(0, [Math]::Min(7, $BaseRef.Length))
    }

    $sharedRegexes = @($sharedPaths | ForEach-Object { Convert-GlobToRegex $_ })
    $groupRegexes = @{}
    foreach ($gk in $sharedGroups.Keys) {
        $groupRegexes[$gk] = @($sharedGroups[$gk] | ForEach-Object { Convert-GlobToRegex $_ })
    }
    $stringFileRegexes = @($stringPatterns | ForEach-Object { Convert-GlobToRegex $_ })

    # Cache git diff + string-file analysis per distinct base commit.
    $diffCache = @{}
    $stringDiffCache = @{}

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($sec in $sectionsInput) {
        $secId = if ($sec.PSObject.Properties['id']) { [string]$sec.id } else { '' }
        if ([string]::IsNullOrWhiteSpace($secId)) {
            Fail-CouldNotVerify 'section entry is missing required "id"'
        }
        $kind = if ($sec.PSObject.Properties['kind'] -and $sec.kind) { [string]$sec.kind } else { 'section' }
        $secPaths = @(if ($sec.PSObject.Properties['paths']) { $sec.paths | ForEach-Object { [string]$_ } | Where-Object { $_ } })
        $secGroups = @(if ($sec.PSObject.Properties['groups']) { $sec.groups | ForEach-Object { [string]$_ } | Where-Object { $_ } })
        $ignoreShared = if ($sec.PSObject.Properties['ignoreShared']) { [bool]$sec.ignoreShared } else { $false }
        $secLocale = if ($sec.PSObject.Properties['locale'] -and $sec.locale) { [string]$sec.locale } else { '' }
        $secStringKeys = @(if ($sec.PSObject.Properties['stringKeys']) { $sec.stringKeys | ForEach-Object { [string]$_ } | Where-Object { $_ } })

        $hasLvwProp = $null -ne $sec.PSObject.Properties['lastValidWalk']
        $lvw = if ($hasLvwProp) { $sec.lastValidWalk } else { $null }
        $lvwCommit = if ($null -ne $lvw -and $lvw.PSObject.Properties['commit'] -and $null -ne $lvw.commit) { [string]$lvw.commit } else { '' }
        $lvwValid = if ($null -ne $lvw -and $lvw.PSObject.Properties['valid'] -and $null -ne $lvw.valid) { [bool]$lvw.valid } else { $true }
        $lvwReason = if ($null -ne $lvw -and $lvw.PSObject.Properties['reason'] -and $lvw.reason) { [string]$lvw.reason } else { '' }
        $lvwVersion = if ($null -ne $lvw -and $lvw.PSObject.Properties['version'] -and $lvw.version) { [string]$lvw.version } else { '' }

        $effBase = if ($hasLvwProp) { $lvwCommit.Trim() } else { $BaseRef }
        $effBaseShort = ''

        if ($priorInvalidSet.Contains($secId) -or (-not $lvwValid)) {
            $why = 'prior walk invalid'
            if ($lvwReason) { $why += " ($lvwReason)" }
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = $effBase
                priorVersion = $lvwVersion
                matchedPaths = @()
                matchedKeys  = @()
                reason       = $why
            })
            continue
        }

        if ([string]::IsNullOrWhiteSpace($effBase)) {
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = ''
                priorVersion = $lvwVersion
                matchedPaths = @()
                matchedKeys  = @()
                reason       = 'no valid prior walk (new or unbaselined section)'
            })
            continue
        }

        $bProbe = Invoke-GitCapture -Root $RepoRoot -Args @('rev-parse', '--verify', "$effBase^{commit}")
        if ($bProbe.ExitCode -ne 0) {
            Fail-CouldNotVerify "cannot resolve section '$secId' base commit '$effBase'"
        }
        $effBaseSha = $bProbe.Text.Trim()
        $effBaseShort = $effBaseSha.Substring(0, [Math]::Min(7, $effBaseSha.Length))

        if (-not $diffCache.ContainsKey($effBaseSha)) {
            $diffArgs = @(if ($IncludeWorkingTree) {
                'diff', '--name-status', '-M', $effBaseSha
            }
            else {
                'diff', '--name-status', '-M', $effBaseSha, $headSha
            })
            $diffRes = Invoke-GitCapture -Root $RepoRoot -Args $diffArgs
            if ($diffRes.ExitCode -ne 0) {
                Fail-CouldNotVerify "git diff failed for $effBaseShort..$headShort"
            }
            $changedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($line in $diffRes.Lines) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $cols = $line -split "`t"
                if ($cols.Count -ge 2) {
                    $st = $cols[0].Trim()
                    if ($st -match '^[RC]' -and $cols.Count -ge 3) {
                        [void]$changedSet.Add((Normalize-RepoPath $cols[1]))
                        [void]$changedSet.Add((Normalize-RepoPath $cols[2]))
                    }
                    else {
                        [void]$changedSet.Add((Normalize-RepoPath $cols[1]))
                    }
                }
            }
            if ($IncludeWorkingTree) {
                $untracked = Invoke-GitCapture -Root $RepoRoot -Args @('ls-files', '--others', '--exclude-standard')
                if ($untracked.ExitCode -eq 0) {
                    foreach ($u in $untracked.Lines) {
                        if (-not [string]::IsNullOrWhiteSpace($u)) {
                            [void]$changedSet.Add((Normalize-RepoPath $u))
                        }
                    }
                }
            }
            $diffCache[$effBaseSha] = @($changedSet | Sort-Object)
        }

        $changedFiles = $diffCache[$effBaseSha]
        $matchedShared = [System.Collections.Generic.List[string]]::new()
        $matchedPaths = [System.Collections.Generic.List[string]]::new()
        $matchedKeys = [System.Collections.Generic.List[string]]::new()
        $unparsedStringFiles = [System.Collections.Generic.List[string]]::new()

        $secRegexes = @($secPaths | ForEach-Object { Convert-GlobToRegex $_ })
        $secGroupRegexes = [System.Collections.Generic.List[regex]]::new()
        foreach ($gName in $secGroups) {
            if (-not $groupRegexes.ContainsKey($gName)) {
                Fail-CouldNotVerify "section '$secId' references unknown sharedGroup '$gName'"
            }
            foreach ($grx in $groupRegexes[$gName]) { $secGroupRegexes.Add($grx) }
        }

        foreach ($cf in $changedFiles) {
            $isStringFile = ($stringFileRegexes.Count -gt 0) -and (Test-AnyGlobMatch -Path $cf -Regexes $stringFileRegexes)

            if (-not $ignoreShared -and $sharedRegexes.Count -gt 0 -and (Test-AnyGlobMatch -Path $cf -Regexes $sharedRegexes)) {
                $matchedShared.Add($cf)
                continue
            }
            if ($secGroupRegexes.Count -gt 0 -and (Test-AnyGlobMatch -Path $cf -Regexes $secGroupRegexes.ToArray())) {
                $matchedShared.Add($cf)
                continue
            }

            if ($secStringKeys.Count -gt 0 -and $isStringFile) {
                $cacheKey = "$effBaseSha|$cf"
                if (-not $stringDiffCache.ContainsKey($cacheKey)) {
                    $stringDiffCache[$cacheKey] = Get-ChangedStringKeys -Root $RepoRoot -BaseRev $effBaseSha -HeadRev $headSha -WorkingTree:$IncludeWorkingTree -RelPath $cf
                }
                $sInfo = $stringDiffCache[$cacheKey]
                if (Test-LocaleMatches -SectionLocale $secLocale -FileLocale $sInfo.Locale) {
                    if ($sInfo.Unparsed) {
                        $unparsedStringFiles.Add($cf)
                    }
                    else {
                        $hits = @($sInfo.Keys | Where-Object { $secStringKeys -contains $_ })
                        if ($hits.Count -gt 0) {
                            $matchedPaths.Add($cf)
                            foreach ($hk in $hits) { $matchedKeys.Add($hk) }
                        }
                    }
                }
                continue
            }

            if ($secRegexes.Count -gt 0 -and (Test-AnyGlobMatch -Path $cf -Regexes $secRegexes)) {
                $matchedPaths.Add($cf)
            }
        }

        $targetTag = if ($IncludeWorkingTree) { "$headShort+wt" } else { $headShort }
        if ($matchedShared.Count -gt 0) {
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = $effBaseSha
                priorVersion = $lvwVersion
                matchedPaths = @($matchedShared)
                matchedKeys  = @()
                reason       = "shared input changed in $effBaseShort..$targetTag ($($matchedShared -join ', '))"
            })
        }
        elseif ($unparsedStringFiles.Count -gt 0) {
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = $effBaseSha
                priorVersion = $lvwVersion
                matchedPaths = @($unparsedStringFiles)
                matchedKeys  = @()
                reason       = "unparsed string-file edit in $effBaseShort..$targetTag ($($unparsedStringFiles -join ', '))"
            })
        }
        elseif ($matchedKeys.Count -gt 0) {
            $uniqKeys = @($matchedKeys | Select-Object -Unique)
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = $effBaseSha
                priorVersion = $lvwVersion
                matchedPaths = @($matchedPaths)
                matchedKeys  = $uniqKeys
                reason       = "string key changed in $effBaseShort..$targetTag ($($uniqKeys -join ', ') in $($matchedPaths -join ', '))"
            })
        }
        elseif ($matchedPaths.Count -gt 0) {
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'run'
                baseCommit   = $effBaseSha
                priorVersion = $lvwVersion
                matchedPaths = @($matchedPaths)
                matchedKeys  = @()
                reason       = "covered path changed in $effBaseShort..$targetTag ($($matchedPaths -join ', '))"
            })
        }
        else {
            $results.Add([pscustomobject]@{
                id           = $secId
                kind         = $kind
                action       = 'carry'
                baseCommit   = $effBaseSha
                priorVersion = $lvwVersion
                matchedPaths = @()
                matchedKeys  = @()
                reason       = "unchanged in $effBaseShort..$targetTag (0 matching paths/keys out of $($changedFiles.Count) changed file(s))"
            })
        }
    }

    $runList = @($results | Where-Object { $_.action -eq 'run' })
    $carryList = @($results | Where-Object { $_.action -eq 'carry' })
    $baseSummary = if ($globalBaseShort) { $globalBaseShort } else { 'per-section' }

    if ($Json) {
        [pscustomobject]@{
            verdict    = 'PASS'
            repoRoot   = $RepoRoot
            baseRef    = $baseSummary
            headRef    = $headShort
            totalCount = $results.Count
            runCount   = $runList.Count
            carryCount = $carryList.Count
            runIds     = @($runList | ForEach-Object { $_.id })
            carryIds   = @($carryList | ForEach-Object { $_.id })
            sections   = @($results)
        } | ConvertTo-Json -Depth 6
        exit 0
    }

    if ($RunOnly) {
        foreach ($r in $runList) { Write-Output $r.id }
        exit 0
    }

    if ($Markdown) {
        Write-Output '| Section | Kind | Action | Prior version | Reason |'
        Write-Output '| --- | --- | --- | --- | --- |'
        foreach ($r in $results) {
            $pv = if ($r.priorVersion) { $r.priorVersion } else { '-' }
            $rsn = $r.reason.Replace('|', '\|')
            Write-Output "| $($r.id) | $($r.kind) | $($r.action) | $pv | $rsn |"
        }
        Write-Output ''
        Write-Output "walk-scope: PASS (run=$($runList.Count) carry=$($carryList.Count) total=$($results.Count) base=$baseSummary head=$headShort)"
        exit 0
    }

    foreach ($r in $results) {
        $act = $r.action.ToUpperInvariant()
        Write-Output "$act`t$($r.id)`t$($r.reason)"
    }
    Write-Output "walk-scope: PASS (run=$($runList.Count) carry=$($carryList.Count) total=$($results.Count) base=$baseSummary head=$headShort)"
    exit 0
}
catch {
    Fail-CouldNotVerify $_.Exception.Message
}
