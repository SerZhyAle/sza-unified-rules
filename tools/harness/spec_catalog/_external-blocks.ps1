#requires -Version 7.0
<#
.SYNOPSIS
    Shared parsers and spec-note writers for re-checking BlockExternal tickets (CANONR-0381, CANONR-0430).

.DESCRIPTION
    Dot-sourced helper library for check-external-blocks.ps1. Extracts actionable external targets
    (microsoft/winget-pkgs pull requests, Microsoft Store Partner Center submissions, Google Play
    release lifecycles, and Edge Add-ons listings) from a BlockExternal ticket's statusNote and
    repository release ledger, probes them read-only (or via SZA_EXT_BLOCKS_STUB in tests), and
    records actionable failure or approval notes in the spec file.
#>

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot '..\releases\_lib.ps1')
. (Join-Path $PSScriptRoot '..\releases\_probes.ps1')

function Get-ExtProp {
    param($Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function New-ExtProbeVerdict {
    param(
        [bool]$Ok,
        [bool]$ActionRequired,
        [bool]$Merged,
        [string]$Outcome,
        [string]$State = '',
        [string[]]$ActionLabels = @(),
        [string[]]$AllLabels = @(),
        [string]$Url = '',
        [string]$Title = '',
        [string]$Reason = '',
        [bool]$Passed = $false
    )
    return [pscustomobject]@{
        ok             = $Ok
        actionRequired = $ActionRequired
        merged         = $Merged
        outcome        = $Outcome
        state          = $State
        actionLabels   = [string[]]@($ActionLabels)
        allLabels      = [string[]]@($AllLabels)
        url            = $Url
        title          = $Title
        reason         = $Reason
        passed         = $Passed
    }
}

function Get-ExtVersionHint {
    param([AllowNull()][AllowEmptyString()][string]$StatusNote = '')
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return '' }
    $m = [regex]::Match($StatusNote, '(?<![\w.#])v?(\d+(?:\.\d+){1,3})(?![\w.])')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function Get-ExtVersionCodes {
    param([AllowNull()][AllowEmptyString()][string]$StatusNote = '')
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return [string[]]@() }
    $out = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pattern = '(?i)\b(?:version[\s_]*codes?\s*(?:[:=]\s*|\s+)|codes\s*[:=]\s*)\(?\s*(?<list>(?<![\w.-])\d+(?![\w.-])(?:\s*(?:[/,&+;]|\band\b)\s*(?<![\w.-])\d+(?![\w.-]))*)'
    foreach ($m in [regex]::Matches($StatusNote, $pattern)) {
        $list = $m.Groups['list'].Value
        foreach ($nm in [regex]::Matches($list, '(?<![\w.-])\d+(?![\w.-])')) {
            $code = $nm.Value
            if ($seen.Add($code)) { $out.Add($code) }
        }
    }
    return [string[]]$out.ToArray()
}

function ConvertFrom-ExtPlayReleaseVersion {
    param([AllowNull()][AllowEmptyString()][string]$Release = '')
    if ([string]::IsNullOrWhiteSpace($Release)) { return '' }
    $t = $Release.Trim()
    # Play track lifecycle releases often arrive as "<versionCode> (<versionName>)", e.g. "261117170 (2.61.1171.702)".
    if ($t -match '^\d+\s*\(\s*([^)]+?)\s*\)\s*$') {
        return $Matches[1].Trim()
    }
    return $t
}

function Get-ExtPlayDiagVersionCodes {
    param([AllowNull()]$Diag)
    if ($null -eq $Diag) { return [string[]]@() }
    $out = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($vc in @(Get-ExtProp $Diag 'versionCodes')) {
        $s = ([string]$vc).Trim()
        if ($s -match '^\d+$' -and $seen.Add($s)) { $out.Add($s) }
    }
    $rel = ([string](Get-ExtProp $Diag 'release')).Trim()
    if ($rel -match '^(\d+)$') {
        if ($seen.Add($Matches[1])) { $out.Add($Matches[1]) }
    } elseif ($rel -match '^(\d+)\s*\(\s*[^)]+?\s*\)\s*$') {
        if ($seen.Add($Matches[1])) { $out.Add($Matches[1]) }
    }
    return [string[]]$out.ToArray()
}

function Compare-ExtVersion {
    param(
        [AllowNull()][AllowEmptyString()][string]$A = '',
        [AllowNull()][AllowEmptyString()][string]$B = ''
    )
    if ([string]::IsNullOrWhiteSpace($A) -or [string]::IsNullOrWhiteSpace($B)) { return $null }
    $ca = ConvertTo-RlVersionCore $A
    $cb = ConvertTo-RlVersionCore $B
    # Never compare a bare numeric versionCode against a dotted versionName.
    if (($ca -match '^\d+$' -and $cb -match '^\d+\.\d+') -or ($cb -match '^\d+$' -and $ca -match '^\d+\.\d+')) {
        return $null
    }
    if ($ca -match '^\d+(?:\.\d+)*$' -and $cb -match '^\d+(?:\.\d+)*$') {
        $pa = $ca.Split('.')
        $pb = $cb.Split('.')
        $max = [Math]::Max($pa.Length, $pb.Length)
        for ($i = 0; $i -lt $max; $i++) {
            $va = if ($i -lt $pa.Length) { [System.Numerics.BigInteger]::Parse($pa[$i]) } else { [System.Numerics.BigInteger]::Zero }
            $vb = if ($i -lt $pb.Length) { [System.Numerics.BigInteger]::Parse($pb[$i]) } else { [System.Numerics.BigInteger]::Zero }
            $c = $va.CompareTo($vb)
            if ($c -ne 0) { return $c }
        }
        return 0
    }
    if ($ca -ceq $cb) { return 0 }
    return $null
}

function Test-ExtPlayListingOnlyNote {
    param([AllowNull()][AllowEmptyString()][string]$StatusNote = '')
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return $false }
    $hasListingCue = ($StatusNote -match '(?i)\b(?:listing\s+(?:text|update|metadata|change|review|localization|screenshot|graphic)|store\s+listing|metadata\s+(?:update|change|review)|data\s+safety|app\s+content|content\s+rating|age\s+rating|privacy\s+policy\s+declaration|declarations?)\b')
    if (-not $hasListingCue) { return $false }
    $hasBinaryCue = ($StatusNote -match '(?i)\b(?:aab|apk|versionCodes?|release\s+v?\d|resubmitted\s+release|production\s+\d{6,}|wear:production)\b')
    return (-not $hasBinaryCue)
}

function Test-ExtStoreHealthWaitNote {
    param([AllowNull()][AllowEmptyString()][string]$StatusNote = '')
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return $false }
    $hasHealthCue = ($StatusNote -match '(?i)\b(?:wer|windows\s+error\s+reporting|partner\s+center\s+health|store\s+health|health\s+(?:reports?|dashboards?|data|telemetry|alerts?|diagnostics?|stacks?)|uncategorized|crash\s*counts?|hang\s*counts?|diagnostic\s+(?:data|telemetry|reports?|alerts?|info)|stack\s*traces?|symbolicated\s+stacks?|(?:no|for|with|missing|without)\s+stacks?|crash\s+(?:dumps?|reports?|telemetry|data)|hang\s+(?:dumps?|reports?|telemetry|data)|cab\s+files?|watson)\b')
    if (-not $hasHealthCue) { return $false }
    # Active submission-review wait cues (excluding retrospective notes like "Submission 15 already Published").
    $hasSubmissionCue = ($StatusNote -match '(?i)\b(?:(?:store|partner\s+center|msstore|msix)\s+(?:review|certification|submission)\s+(?:\d+\s+)?(?:pending|in[\s-]+progress|awaiting)|(?:review|certification|submission)\s+(?:\d+\s+)?(?:pending|in[\s-]+progress|awaiting)|(?:pending|awaiting)\s+(?:microsoft\s+store|store|partner\s+center|msstore|msix)\s+(?:review|certification|submission)|(?:pending|awaiting)\s+(?:review|certification|submission))\b')
    return (-not $hasSubmissionCue)
}

function Test-ExtPlayTrackAllowed {
    param(
        [AllowNull()][AllowEmptyString()][string]$Track = '',
        [AllowNull()][AllowEmptyString()][string]$StatusNote = ''
    )
    if ($Track -notmatch '(?i)(?:^|:)internal$') { return $true }
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return $false }
    return ($StatusNote -match '(?i)(?:\b[a-z]+:internal\b|\binternal\s+(?:track|testing|test|release|review|channel)\b|\btrack\s+internal\b)')
}

function Get-ExtBlockTargets {
    param(
        [AllowNull()][AllowEmptyString()][string]$StatusNote = '',
        [AllowNull()][AllowEmptyCollection()][object[]]$Channels = @(),
        [AllowNull()][hashtable]$InFlightWingetPrs = @{},
        [AllowNull()][hashtable]$InFlightVersions = @{},
        [AllowNull()][hashtable]$LiveVersions = @{}
    )
    $note = [string]$StatusNote
    if ([string]::IsNullOrWhiteSpace($note)) { return [object[]]@() }

    $vh = Get-ExtVersionHint -StatusNote $note
    $vcs = @(Get-ExtVersionCodes -StatusNote $note)
    $targets = [System.Collections.Generic.List[object]]::new()

    # 1. winget-pkgs pull requests
    $seenPrs = [System.Collections.Generic.HashSet[int]]::new()
    $prPatterns = @(
        '(?i)github\.com/microsoft/winget-pkgs/pull/(?<n>\d+)',
        '(?i)(?:microsoft/)?winget-pkgs\s*(?:PR\s*)?#(?<n>\d+)',
        '(?i)\bwinget\b[^\r\n]{0,60}?\bPR\s*#?(?<n>\d+)'
    )
    foreach ($pat in $prPatterns) {
        foreach ($m in [regex]::Matches($note, $pat)) {
            $n = 0
            if ([int]::TryParse($m.Groups['n'].Value, [ref]$n) -and $n -gt 0 -and $seenPrs.Add($n)) {
                $targets.Add([pscustomobject]@{
                        kind        = 'winget-pr'
                        key         = "winget:$n"
                        pr          = $n
                        ref         = "microsoft/winget-pkgs#$n"
                        versionHint = $vh
                    })
            }
        }
    }
    if ($seenPrs.Count -eq 0 -and $note -match '(?i)\bwinget\b' -and $null -ne $InFlightWingetPrs -and $InFlightWingetPrs.Count -gt 0) {
        foreach ($k in @($InFlightWingetPrs.Keys | Sort-Object)) {
            $n = 0
            if ([int]::TryParse([string]$k, [ref]$n) -and $n -gt 0 -and $seenPrs.Add($n)) {
                $targets.Add([pscustomobject]@{
                        kind        = 'winget-pr'
                        key         = "winget:$n"
                        pr          = $n
                        ref         = "microsoft/winget-pkgs#$n"
                        versionHint = $vh
                    })
            }
        }
    }

    # 2. Microsoft Store / Partner Center submissions (exclude manual staging and Health/WER diagnostic waits)
    $isStagingWait = ($note -match '(?i)awaiting the owner''?s manual')
    $isStoreHealthWait = Test-ExtStoreHealthWaitNote -StatusNote $note
    $storeUrlMatches = [regex]::Matches($note, '(?i)apps\.microsoft\.com/detail/(?<id>[A-Za-z0-9]{12})')
    $hasStoreHint = ($storeUrlMatches.Count -gt 0) -or ($note -match '(?i)\b(?:microsoft\s+store|partner\s+center|msstore|(?<!\b(?:web|chrome|edge|play|add-?ons?)[\s-]+)store\s+(?:review|certification|submission|publish|publication)|msix\s+(?:review|certification|submission))\b')
    if (-not $isStagingWait -and -not $isStoreHealthWait -and $hasStoreHint) {
        $seenStore = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($m in $storeUrlMatches) {
            $sid = $m.Groups['id'].Value
            if ($sid -cmatch '^[A-Za-z0-9]{12}$' -and $seenStore.Add($sid)) {
                $targets.Add([pscustomobject]@{
                        kind        = 'msstore'
                        key         = "msstore:$sid"
                        storeId     = $sid
                        ref         = "msstore:$sid"
                        versionHint = $vh
                    })
            }
        }
        if ($seenStore.Count -eq 0) {
            foreach ($ch in @($Channels)) {
                if ($null -eq $ch) { continue }
                $ck = [string](Get-ExtProp $ch 'kind')
                if ($ck -cne 'msstore') { continue }
                $spec = Get-ExtProp $ch 'spec'
                $sid = [string](Get-ExtProp $spec 'storeId')
                if (-not $sid) { $sid = [string](Get-ExtProp $ch 'storeId') }
                if ($sid -cmatch '^[A-Za-z0-9]{12}$' -and $seenStore.Add($sid)) {
                    $targets.Add([pscustomobject]@{
                            kind        = 'msstore'
                            key         = "msstore:$sid"
                            storeId     = $sid
                            ref         = "msstore:$sid"
                            versionHint = $vh
                        })
                }
            }
        }
    }

    # 3. Google Play review / policy waits
    $playUrlMatches = [regex]::Matches($note, '(?i)play\.google\.com/store/apps/details\?id=(?<id>[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)')
    $hasPlayHint = ($playUrlMatches.Count -gt 0) -or ($note -match '(?i)\b(?:google\s+play|play\s+(?:console|store|review|policy|submission|publication|publishing))\b')
    $playListingOnly = if ($hasPlayHint) { Test-ExtPlayListingOnlyNote -StatusNote $note } else { $false }
    if ($hasPlayHint) {
        $seenPlay = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($m in $playUrlMatches) {
            $appId = $m.Groups['id'].Value
            if (-not (Test-RlApplicationId $appId)) { continue }
            $matchedTracks = [System.Collections.Generic.List[string]]::new()
            foreach ($ch in @($Channels)) {
                if ($null -eq $ch) { continue }
                if ([string](Get-ExtProp $ch 'kind') -cne 'play') { continue }
                $spec = Get-ExtProp $ch 'spec'
                $cid = [string](Get-ExtProp $spec 'id')
                if (-not $cid) { $cid = [string](Get-ExtProp $ch 'id') }
                if ($cid -ceq $appId) {
                    $tr = [string](Get-ExtProp $spec 'track')
                    if (-not $tr) { $tr = [string](Get-ExtProp $ch 'track') }
                    if (-not $tr) { $tr = 'production' }
                    if (Test-ExtPlayTrackAllowed -Track $tr -StatusNote $note) {
                        $matchedTracks.Add($tr)
                    }
                }
            }
            if ($matchedTracks.Count -eq 0) { $matchedTracks.Add('production') }
            foreach ($tr in $matchedTracks) {
                $pk = "$appId/$tr"
                if ($seenPlay.Add($pk)) {
                    $targets.Add([pscustomobject]@{
                            kind         = 'play'
                            key          = "play:$pk"
                            appId        = $appId
                            track        = $tr
                            ref          = "play:$appId ($tr)"
                            versionHint  = $vh
                            versionCodes = [string[]]$vcs
                            listingOnly  = $playListingOnly
                        })
                }
            }
        }
        if ($seenPlay.Count -eq 0) {
            foreach ($ch in @($Channels)) {
                if ($null -eq $ch) { continue }
                if ([string](Get-ExtProp $ch 'kind') -cne 'play') { continue }
                $spec = Get-ExtProp $ch 'spec'
                $appId = [string](Get-ExtProp $spec 'id')
                if (-not $appId) { $appId = [string](Get-ExtProp $ch 'id') }
                if (-not $appId -or -not (Test-RlApplicationId $appId)) { continue }
                $tr = [string](Get-ExtProp $spec 'track')
                if (-not $tr) { $tr = [string](Get-ExtProp $ch 'track') }
                if (-not $tr) { $tr = 'production' }
                if (-not (Test-ExtPlayTrackAllowed -Track $tr -StatusNote $note)) { continue }
                $pk = "$appId/$tr"
                if ($seenPlay.Add($pk)) {
                    $targets.Add([pscustomobject]@{
                            kind         = 'play'
                            key          = "play:$pk"
                            appId        = $appId
                            track        = $tr
                            ref          = "play:$appId ($tr)"
                            versionHint  = $vh
                            versionCodes = [string[]]$vcs
                            listingOnly  = $playListingOnly
                        })
                }
            }
        }
    }

    # 4. Microsoft Edge Add-ons submissions
    $edgeUrlMatches = [regex]::Matches($note, '(?i)microsoftedge\.microsoft\.com/addons/(?:detail/(?:[^/\s]+/)?|getproductdetailsbycrxid/)(?<id>[a-p]{32})')
    $hasEdgeHint = ($edgeUrlMatches.Count -gt 0) -or ($note -match '(?i)\b(?:edge\s+add-?ons?|microsoft\s+edge\s+(?:store|add-?ons?|extension|review|submission|certification|publish|publication)|edge\s+(?:store|extension)\s+(?:review|submission|certification|publish|publication))\b')
    if (($edgeUrlMatches.Count -gt 0) -or (-not $isStagingWait -and $hasEdgeHint)) {
        $seenEdge = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $addEdgeTarget = {
            param([string]$EdgeId)
            $eid = $EdgeId.ToLowerInvariant()
            if ($eid -cmatch '^[a-p]{32}$' -and $seenEdge.Add($eid)) {
                $tk = "edge:$eid"
                $evh = $vh
                if (-not $evh -and $null -ne $InFlightVersions -and $InFlightVersions.ContainsKey($tk)) {
                    $evh = [string]$InFlightVersions[$tk]
                }
                $ebv = if ($null -ne $LiveVersions -and $LiveVersions.ContainsKey($tk)) { [string]$LiveVersions[$tk] } else { '' }
                $targets.Add([pscustomobject]@{
                        kind            = 'edge'
                        key             = $tk
                        edgeId          = $eid
                        ref             = $tk
                        versionHint     = $evh
                        baselineVersion = $ebv
                    })
            }
        }
        foreach ($m in $edgeUrlMatches) {
            & $addEdgeTarget $m.Groups['id'].Value
        }
        if ($seenEdge.Count -eq 0) {
            foreach ($ch in @($Channels)) {
                if ($null -eq $ch) { continue }
                if ([string](Get-ExtProp $ch 'kind') -cne 'edge') { continue }
                $spec = Get-ExtProp $ch 'spec'
                $eid = [string](Get-ExtProp $spec 'id')
                if (-not $eid) { $eid = [string](Get-ExtProp $ch 'id') }
                if ($eid) { & $addEdgeTarget $eid }
            }
        }
    }

    # 5. Chrome Web Store submissions. A named Chrome wait always yields a target, so it holds the release.
    $chromeUrlMatches = [regex]::Matches($note, '(?i)(?:chromewebstore\.google\.com|chrome\.google\.com/webstore)/detail/(?:[^/\s]+/)?(?<id>[a-p]{32})')
    $hasChromeHint = ($chromeUrlMatches.Count -gt 0) -or ($note -match '(?i)\b(?:chrome\s+web\s*store|chrome\s+(?:store|extension)\s+(?:review|submission|certification|publish|publication)|CWS\s+(?:review|submission))\b')
    if (($chromeUrlMatches.Count -gt 0) -or (-not $isStagingWait -and $hasChromeHint)) {
        $chromeIds = @($chromeUrlMatches | ForEach-Object { $_.Groups['id'].Value })
        if ($chromeIds.Count -eq 0) {
            $chromeIds = @(foreach ($ch in @($Channels)) {
                    if ($null -eq $ch -or [string](Get-ExtProp $ch 'kind') -cne 'chrome') { continue }
                    $cid = [string](Get-ExtProp (Get-ExtProp $ch 'spec') 'id')
                    if (-not $cid) { $cid = [string](Get-ExtProp $ch 'id') }
                    $cid
                })
        }
        $chromeIds = @($chromeIds | ForEach-Object { $_.ToLowerInvariant() } | Where-Object { $_ -cmatch '^[a-p]{32}$' } | Select-Object -Unique)
        if ($chromeIds.Count -eq 0) { $chromeIds = @('') }
        foreach ($cid in $chromeIds) {
            $tk = "chrome:$cid"
            $cvh = $vh
            if (-not $cvh -and $null -ne $InFlightVersions -and $InFlightVersions.ContainsKey($tk)) { $cvh = [string]$InFlightVersions[$tk] }
            $targets.Add([pscustomobject]@{
                    kind            = 'chrome'
                    key             = $tk
                    chromeId        = $cid
                    ref             = $tk
                    versionHint     = $cvh
                    baselineVersion = if ($null -ne $LiveVersions -and $LiveVersions.ContainsKey($tk)) { [string]$LiveVersions[$tk] } else { '' }
                })
        }
    }

    return [object[]]$targets.ToArray()
}

function Test-ExtStoreSubmissionAction {
    param(
        [Parameter(Mandatory)]$ProbeResult,
        [Parameter(Mandatory)][string]$StoreId,
        [string]$VersionHint = ''
    )
    if (-not [bool](Get-ExtProp $ProbeResult 'ok')) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -Reason ([string](Get-ExtProp $ProbeResult 'reason')))
    }
    $obsList = @(Get-ExtProp $ProbeResult 'observed' | Where-Object { $null -ne $_ })
    $rejected = @($obsList | Where-Object { [string](Get-ExtProp $_ 'state') -ceq 'rejected' })
    if ($rejected.Count -gt 0) {
        $obs = $rejected[0]
        $obsVer = [string](Get-ExtProp $obs 'version')
        $obsNote = [string](Get-ExtProp $obs 'note')
        $obsUrl = [string](Get-ExtProp $obs 'url')
        if ($VersionHint -and $obsVer -and -not (Test-RlVersionMatch $VersionHint $obsVer)) {
            return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
                    -State $obsNote -Url $obsUrl `
                    -Reason "rejected Store version $obsVer does not match note version $VersionHint")
        }
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                -State $obsNote -Url $obsUrl `
                -Reason "Partner Center submission failed ($obsNote, version $obsVer)")
    }
    $live = @($obsList | Where-Object { [string](Get-ExtProp $_ 'state') -ceq 'live' })
    if ($live.Count -gt 0) {
        $obs = $live[0]
        $obsVer = [string](Get-ExtProp $obs 'version')
        $obsNote = [string](Get-ExtProp $obs 'note')
        if (-not $obsNote) { $obsNote = 'Store status Published' }
        $obsUrl = [string](Get-ExtProp $obs 'url')
        if (-not $VersionHint) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -State 'NO_DATA' -Url $obsUrl `
                    -Reason "no data - no version hint to compare with published Store version $obsVer")
        }
        if ($obsVer) {
            $cmp = Compare-ExtVersion $obsVer $VersionHint
            if ($cmp -ne 0 -and -not (Test-RlVersionMatch $VersionHint $obsVer)) {
                return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
                        -State $obsNote -Url $obsUrl `
                        -Reason "published Store version $obsVer does not match note version $VersionHint")
            }
        }
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                -State $obsNote -Url $obsUrl -Passed $true `
                -Reason "Partner Center submission published ($obsNote, version $obsVer; review passed)")
    }
    $state = ''
    $url = ''
    if ($obsList.Count -gt 0) {
        $first = $obsList[0]
        $state = [string](Get-ExtProp $first 'note')
        if (-not $state) { $state = [string](Get-ExtProp $first 'state') }
        $url = [string](Get-ExtProp $first 'url')
    }
    $reason = if ([string](Get-ExtProp $ProbeResult 'reason')) { [string](Get-ExtProp $ProbeResult 'reason') } elseif ($state) { "msstore:$StoreId $state" } else { "msstore:$StoreId awaiting review" }
    return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
            -State $state -Url $url -Reason $reason)
}

function Test-ExtPlayLifecycleAction {
    param(
        [Parameter(Mandatory)]$ProbeResult,
        [Parameter(Mandatory)][string]$AppId,
        [string]$Track = 'production',
        [string]$VersionHint = '',
        [bool]$ListingOnly = $false,
        [AllowNull()][AllowEmptyCollection()][string[]]$VersionCodes = @()
    )
    if (-not [bool](Get-ExtProp $ProbeResult 'ok')) {
        $rawReason = [string](Get-ExtProp $ProbeResult 'reason')
        $reason = if ($rawReason -match '(?i)quota|429|rate\s*limit') {
            "no data - Play API quota exceeded ($rawReason)"
        } else {
            $rawReason
        }
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' -Reason $reason)
    }
    $allDiags = @(Get-ExtProp $ProbeResult 'diagnostics' | Where-Object { $null -ne $_ })
    $diags = @($allDiags | Where-Object { [string](Get-ExtProp $_ 'kind') -ceq 'play-lifecycle' })
    $gaps = @($allDiags | Where-Object { [string](Get-ExtProp $_ 'kind') -ceq 'play-gap' })
    if ($diags.Count -eq 0) {
        $reason = if ($gaps.Count -gt 0) {
            "no data - $([string](Get-ExtProp $gaps[0] 'reason'))"
        } else {
            "no data - Google Play track '$Track' lists no releases (listing-only submissions do not appear in track lifecycle)"
        }
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' -Reason $reason)
    }
    if ($ListingOnly) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' `
                -Reason "no data - listing-only Google Play submissions do not appear in track '$Track' lifecycle; check Play Console Publishing overview")
    }
    $codeSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($vc in @($VersionCodes)) {
        $s = ([string]$vc).Trim()
        if ($s -match '^\d+$') { [void]$codeSet.Add($s) }
    }
    $matchesCode = {
        param($Diag)
        if ($codeSet.Count -eq 0) { return $false }
        foreach ($dc in (Get-ExtPlayDiagVersionCodes -Diag $Diag)) {
            if ($codeSet.Contains($dc)) { return $true }
        }
        return $false
    }
    $pool = $diags
    if (($VersionHint -or $codeSet.Count -gt 0) -and $diags.Count -gt 0) {
        $matched = @($diags | Where-Object {
                $relVer = ConvertFrom-ExtPlayReleaseVersion ([string](Get-ExtProp $_ 'release'))
                ($VersionHint -and $relVer -and (Test-RlVersionMatch $VersionHint $relVer)) -or (& $matchesCode $_)
            })
        if ($matched.Count -gt 0) { $pool = $matched }
    }
    $inReview = @($pool | Where-Object { [string](Get-ExtProp $_ 'lifecycle') -ceq 'IN_REVIEW' })
    $notApproved = @($pool | Where-Object { [string](Get-ExtProp $_ 'lifecycle') -ceq 'NOT_APPROVED' })
    if ($notApproved.Count -gt 0 -and $inReview.Count -eq 0) {
        $rel = [string](Get-ExtProp $notApproved[0] 'release')
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                -State 'NOT_APPROVED' `
                -Reason "Google Play track '$Track' release '$rel' NOT_APPROVED (policy/review rejection)")
    }
    $approvedNotPublished = @($pool | Where-Object { [string](Get-ExtProp $_ 'lifecycle') -ceq 'APPROVED_NOT_PUBLISHED' })
    if ($approvedNotPublished.Count -gt 0 -and $inReview.Count -eq 0) {
        $rel = [string](Get-ExtProp $approvedNotPublished[0] 'release')
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                -State 'APPROVED_NOT_PUBLISHED' `
                -Reason "Google Play track '$Track' release '$rel' APPROVED_NOT_PUBLISHED (managed publishing is ON - no Play API publish method exists; publish or turn off managed publishing in Play Console Publishing overview)")
    }
    $published = @($pool | Where-Object { [string](Get-ExtProp $_ 'lifecycle') -ceq 'PUBLISHED' })
    if (($VersionHint -or $codeSet.Count -gt 0) -and $inReview.Count -eq 0 -and $published.Count -gt 0) {
        $matchedPub = @($published | Where-Object {
                if (& $matchesCode $_) { return $true }
                if (-not $VersionHint) { return $false }
                $relVer = ConvertFrom-ExtPlayReleaseVersion ([string](Get-ExtProp $_ 'release'))
                if (-not $relVer) { return $false }
                if (Test-RlVersionMatch $VersionHint $relVer) { return $true }
                $cmp = Compare-ExtVersion $relVer $VersionHint
                return ($null -ne $cmp -and $cmp -ge 0)
            })
        if ($matchedPub.Count -gt 0) {
            $rel = [string](Get-ExtProp $matchedPub[0] 'release')
            if (-not $rel) { $rel = (Get-ExtPlayDiagVersionCodes -Diag $matchedPub[0]) -join ',' }
            return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                    -State 'PUBLISHED' -Passed $true `
                    -Reason "Google Play track '$Track' release '$rel' PUBLISHED (review passed; verify/close ticket)")
        }
    }
    $state = if ($pool.Count -gt 0) { [string](Get-ExtProp $pool[0] 'lifecycle') } else { '' }
    return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
            -State $state -Reason "Google Play track '$Track' has no unmitigated NOT_APPROVED release")
}

function Test-ExtEdgeSubmissionAction {
    param(
        [Parameter(Mandatory)]$ProbeResult,
        [Parameter(Mandatory)][string]$EdgeId,
        [string]$VersionHint = '',
        [string]$BaselineVersion = '',
        [string]$Label = 'Edge Add-ons',
        [string]$Kind = 'edge'
    )
    if (-not [bool](Get-ExtProp $ProbeResult 'ok')) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' -Reason ([string](Get-ExtProp $ProbeResult 'reason')))
    }
    $obsList = @(Get-ExtProp $ProbeResult 'observed' | Where-Object { $null -ne $_ })
    $live = @($obsList | Where-Object { [string](Get-ExtProp $_ 'state') -ceq 'live' })
    if ($live.Count -eq 0) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' -Reason "${Kind}:$EdgeId returned no live version")
    }
    $obs = $live[0]
    $obsVer = [string](Get-ExtProp $obs 'version')
    $obsUrl = [string](Get-ExtProp $obs 'url')
    if (-not $obsUrl -and $Kind -ceq 'edge') { $obsUrl = "https://microsoftedge.microsoft.com/addons/detail/$EdgeId" }
    if ($Kind -ceq 'chrome' -and -not $VersionHint -and -not $BaselineVersion) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -State 'NO_DATA' -Url $obsUrl -Reason "no data - no version to compare with the Chrome Web Store live version $obsVer")
    }
    if ($VersionHint) {
        $cmp = Compare-ExtVersion $obsVer $VersionHint
        if ((Test-RlVersionMatch $VersionHint $obsVer) -or ($null -ne $cmp -and $cmp -ge 0)) {
            return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                    -State "Published $obsVer" -Url $obsUrl -Passed $true `
                    -Reason "$Label listing live at version $obsVer (matches/exceeds $VersionHint; review passed)")
        }
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
                -State "live $obsVer" -Url $obsUrl `
                -Reason "$Label live version $obsVer is older than note version $VersionHint")
    }
    if ($BaselineVersion) {
        $cmp = Compare-ExtVersion $obsVer $BaselineVersion
        if ($null -ne $cmp -and $cmp -gt 0) {
            return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
                    -State "Published $obsVer" -Url $obsUrl -Passed $true `
                    -Reason "$Label listing advanced to live version $obsVer (was $BaselineVersion; review passed)")
        }
        return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
                -State "live $obsVer" -Url $obsUrl `
                -Reason "$Label live version $obsVer unchanged from recorded live version $BaselineVersion")
    }
    return (New-ExtProbeVerdict -Ok $true -ActionRequired $true -Merged $false -Outcome 'action-required' `
            -State "Published $obsVer" -Url $obsUrl -Passed $true `
            -Reason "$Label listing live at version $obsVer (review passed; verify/close ticket)")
}

function Invoke-ExtBlockProbe {
    param([Parameter(Mandatory)]$Target)
    $stubFile = [string]$env:SZA_EXT_BLOCKS_STUB
    if ($stubFile) {
        if (-not (Test-SzaFileDoPath -Path $stubFile -PathType Leaf)) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason "stub file '$stubFile' does not exist")
        }
        $stubMap = ConvertFrom-RlJson (Get-SzaFileDoText -Path $stubFile)
        $stub = Get-ExtProp $stubMap ([string]$Target.key)
        if ($null -eq $stub) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason "no stub for $($Target.key)")
        }
        switch ($Target.kind) {
            'winget-pr' {
                if ((Test-RlHasProp $stub 'ok') -and -not [bool](Get-ExtProp $stub 'ok')) {
                    return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                            -Reason ([string](Get-ExtProp $stub 'reason')))
                }
                $rawJson = if (Test-RlHasProp $stub 'rawJson') { [string](Get-ExtProp $stub 'rawJson') } else { ConvertTo-Json -InputObject $stub -Compress -Depth 6 }
                return (ConvertFrom-RlWingetPrState -Json $rawJson -PrNumber ([int]$Target.pr))
            }
            'msstore' {
                if (Test-RlHasProp $stub 'raw') {
                    $pr = ConvertFrom-RlStoreSubmission -Raw ([string](Get-ExtProp $stub 'raw')) -StoreId ([string]$Target.storeId)
                } else {
                    $obs = @(@(Get-ExtProp $stub 'observed') | Where-Object { $null -ne $_ } | ForEach-Object {
                            New-RlObservation -Version ([string](Get-ExtProp $_ 'version')) -State ([string](Get-ExtProp $_ 'state')) `
                                -At ([string](Get-ExtProp $_ 'at')) -Ref ([string](Get-ExtProp $_ 'ref')) -Url ([string](Get-ExtProp $_ 'url')) `
                                -Note ([string](Get-ExtProp $_ 'note')) -Track ([string](Get-ExtProp $_ 'track')) -Rollout (Get-ExtProp $_ 'rollout')
                        })
                    $okVal = if (Test-RlHasProp $stub 'ok') { [bool](Get-ExtProp $stub 'ok') } else { $true }
                    $pr = New-RlProbeResult -Ok $okVal -Reason ([string](Get-ExtProp $stub 'reason')) -Observed $obs
                }
                return (Test-ExtStoreSubmissionAction -ProbeResult $pr -StoreId ([string]$Target.storeId) -VersionHint ([string]$Target.versionHint))
            }
            'play' {
                if (Test-RlHasProp $stub 'response') {
                    $diags = @(ConvertFrom-RlPlayLifecycle -Response (Get-ExtProp $stub 'response') -TrackName ([string]$Target.track) -AppId ([string]$Target.appId))
                    $pr = New-RlProbeResult -Ok $true -Diagnostics $diags
                } else {
                    $okVal = if (Test-RlHasProp $stub 'ok') { [bool](Get-ExtProp $stub 'ok') } else { $true }
                    $diags = @(@(Get-ExtProp $stub 'diagnostics') | Where-Object { $null -ne $_ })
                    $pr = New-RlProbeResult -Ok $okVal -Reason ([string](Get-ExtProp $stub 'reason')) -Diagnostics $diags
                }
                $targetCodes = [string[]]@(@(Get-ExtProp $Target 'versionCodes') | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                return (Test-ExtPlayLifecycleAction -ProbeResult $pr -AppId ([string]$Target.appId) -Track ([string]$Target.track) -VersionHint ([string]$Target.versionHint) -ListingOnly ([bool](Get-ExtProp $Target 'listingOnly')) -VersionCodes $targetCodes)
            }
            'edge' {
                if (Test-RlHasProp $stub 'raw') {
                    $pr = ConvertFrom-RlEdgeDetails -Json ([string](Get-ExtProp $stub 'raw')) -Id ([string]$Target.edgeId)
                } elseif (Test-RlHasProp $stub 'version') {
                    $v = [string](Get-ExtProp $stub 'version')
                    $u = [string](Get-ExtProp $stub 'url')
                    if (-not $u) { $u = "https://microsoftedge.microsoft.com/addons/detail/$($Target.edgeId)" }
                    $obs = if ($v) { @(New-RlObservation -Version $v -State 'live' -Url $u) } else { @() }
                    $pr = New-RlProbeResult -Ok $true -Observed $obs
                } else {
                    $obs = @(@(Get-ExtProp $stub 'observed') | Where-Object { $null -ne $_ } | ForEach-Object {
                            New-RlObservation -Version ([string](Get-ExtProp $_ 'version')) -State ([string](Get-ExtProp $_ 'state')) `
                                -At ([string](Get-ExtProp $_ 'at')) -Ref ([string](Get-ExtProp $_ 'ref')) -Url ([string](Get-ExtProp $_ 'url')) `
                                -Note ([string](Get-ExtProp $_ 'note')) -Track ([string](Get-ExtProp $_ 'track')) -Rollout (Get-ExtProp $_ 'rollout')
                        })
                    $okVal = if (Test-RlHasProp $stub 'ok') { [bool](Get-ExtProp $stub 'ok') } else { $true }
                    $pr = New-RlProbeResult -Ok $okVal -Reason ([string](Get-ExtProp $stub 'reason')) -Observed $obs
                }
                return (Test-ExtEdgeSubmissionAction -ProbeResult $pr -EdgeId ([string]$Target.edgeId) -VersionHint ([string]$Target.versionHint) -BaselineVersion ([string](Get-ExtProp $Target 'baselineVersion')))
            }
            'chrome' {
                $v = [string](Get-ExtProp $stub 'version')
                $obs = if ($v) { @(New-RlObservation -Version $v -State 'live' -Url "https://chromewebstore.google.com/detail/$($Target.chromeId)") } else { @() }
                $pr = New-RlProbeResult -Ok $true -Observed $obs
                return (Test-ExtEdgeSubmissionAction -ProbeResult $pr -EdgeId ([string]$Target.chromeId) -VersionHint ([string]$Target.versionHint) -BaselineVersion ([string]$Target.baselineVersion) -Label 'Chrome Web Store' -Kind 'chrome')
            }
            default {
                return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                        -Reason "unknown target kind '$($Target.kind)'")
            }
        }
    }

    switch ($Target.kind) {
        'winget-pr' {
            return (Invoke-RlProbeWingetPr -PrNumber ([int]$Target.pr))
        }
        'msstore' {
            $pr = Invoke-RlProbeMsstore -Spec ([pscustomobject]@{ storeId = [string]$Target.storeId })
            return (Test-ExtStoreSubmissionAction -ProbeResult $pr -StoreId ([string]$Target.storeId) -VersionHint ([string]$Target.versionHint))
        }
        'play' {
            $pr = Invoke-RlProbePlayLifecycle -Spec ([pscustomobject]@{ id = [string]$Target.appId; track = [string]$Target.track })
            $targetCodes = [string[]]@(@(Get-ExtProp $Target 'versionCodes') | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
            return (Test-ExtPlayLifecycleAction -ProbeResult $pr -AppId ([string]$Target.appId) -Track ([string]$Target.track) -VersionHint ([string]$Target.versionHint) -ListingOnly ([bool](Get-ExtProp $Target 'listingOnly')) -VersionCodes $targetCodes)
        }
        'edge' {
            $pr = Invoke-RlProbeEdge -Spec ([pscustomobject]@{ id = [string]$Target.edgeId })
            return (Test-ExtEdgeSubmissionAction -ProbeResult $pr -EdgeId ([string]$Target.edgeId) -VersionHint ([string]$Target.versionHint) -BaselineVersion ([string](Get-ExtProp $Target 'baselineVersion')))
        }
        'chrome' {
            $pr = Invoke-RlProbeChrome -Spec ([pscustomobject]@{ id = [string]$Target.chromeId })
            return (Test-ExtEdgeSubmissionAction -ProbeResult $pr -EdgeId ([string]$Target.chromeId) -VersionHint ([string]$Target.versionHint) -BaselineVersion ([string]$Target.baselineVersion) -Label 'Chrome Web Store' -Kind 'chrome')
        }
        default {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason "unknown target kind '$($Target.kind)'")
        }
    }
}

function Add-ExtBlockSpecNote {
    param(
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)][string]$HeadingDate,
        [Parameter(Mandatory)][string]$SourceText,
        [string]$StateText = '',
        [string]$LabelsText = '',
        [Parameter(Mandatory)][string]$Reason,
        [string]$PreviousNote = '',
        [switch]$DryRun
    )
    if (-not (Test-SzaFileDoPath -Path $File -PathType Leaf)) { return 'missing' }
    $full = [IO.Path]::GetFullPath($File)
    $bytesKey = [Text.Encoding]::UTF8.GetBytes($full.ToLowerInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytesKey))
    $mutex = [Threading.Mutex]::new($false, "Sza-ExtBlocks-$hash")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(3)) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw "Timed out waiting to write external block note to $File." }

        $exact = Get-SzaFileDoTextExact -Path $full
        $bom = [bool]$exact.HasBom
        $text = [string]$exact.Text
        $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }

        $lines = [System.Collections.Generic.List[string]]::new([string[]]($text -split '\r?\n'))

        # Idempotency: skip if an existing External block check section already records this exact reason.
        $inSection = $false
        $reasonLine = "- **Reason:** $Reason"
        foreach ($ln in $lines) {
            if ($ln -match '^###[ \t]+External block check\b') { $inSection = $true; continue }
            if ($inSection -and $ln -match '^#{1,3}[ \t]') { $inSection = $false }
            if ($inSection -and $ln.TrimEnd() -ceq $reasonLine) { return 'unchanged' }
        }

        if ($DryRun) { return 'would-write' }

        $stateLine = if ($LabelsText) { "- **State:** $StateText | **Labels:** $LabelsText" } elseif ($StateText) { "- **State:** $StateText" } else { '' }
        $block = [System.Collections.Generic.List[string]]::new()
        $block.Add("### External block check ($HeadingDate)")
        $block.Add('')
        $block.Add("- **Source:** $SourceText")
        if ($stateLine) { $block.Add($stateLine) }
        $block.Add($reasonLine)
        if ($PreviousNote) { $block.Add("- **Previous block note:** $PreviousNote") }
        $block.Add('')

        $auditIdx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^##[ \t]+(?:\d+\.[ \t]*)?Last Audit\b') { $auditIdx = $i; break }
        }
        if ($auditIdx -ge 0) {
            if ($auditIdx -gt 0 -and $lines[$auditIdx - 1].Trim() -ne '') {
                $lines.Insert($auditIdx, '')
                $auditIdx++
            }
            $lines.InsertRange($auditIdx, $block.ToArray())
        } else {
            while ($lines.Count -gt 0 -and -not $lines[$lines.Count - 1].Trim()) { $lines.RemoveAt($lines.Count - 1) }
            $lines.Add('')
            $lines.AddRange($block.ToArray())
        }

        $newText = ($lines.ToArray() -join $nl)
        $tmp = "$full.extblocks.tmp"
        Set-SzaFileDoText -Path $tmp -Content $newText -Replace -Bom:([bool]$bom)
        if (Test-SzaFunction Move-ReplaceFile) {
            Move-ReplaceFile -Source $tmp -Destination $full
        } else {
            Move-SzaFileDoReplace -Source $tmp -Destination $full
        }
        return 'written'
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
