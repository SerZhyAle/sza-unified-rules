#requires -Version 7.0
<#
.SYNOPSIS
    Shared parsers and spec-note writers for re-checking BlockExternal tickets (CANONR-0381).

.DESCRIPTION
    Dot-sourced helper library for check-external-blocks.ps1. Extracts actionable external targets
    (microsoft/winget-pkgs pull requests, Microsoft Store Partner Center submissions, Google Play
    release lifecycles) from a BlockExternal ticket's statusNote and repository release ledger, probes
    them read-only (or via SZA_EXT_BLOCKS_STUB in tests), and records failure notes in the spec file.
#>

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
        [string]$Reason = ''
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
    }
}

function Get-ExtVersionHint {
    param([AllowNull()][AllowEmptyString()][string]$StatusNote = '')
    if ([string]::IsNullOrWhiteSpace($StatusNote)) { return '' }
    $m = [regex]::Match($StatusNote, '(?<![\w.#])v?(\d+(?:\.\d+){1,3})(?![\w.])')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function Get-ExtBlockTargets {
    param(
        [AllowNull()][AllowEmptyString()][string]$StatusNote = '',
        [AllowNull()][AllowEmptyCollection()][object[]]$Channels = @(),
        [AllowNull()][hashtable]$InFlightWingetPrs = @{}
    )
    $note = [string]$StatusNote
    if ([string]::IsNullOrWhiteSpace($note)) { return [object[]]@() }

    $vh = Get-ExtVersionHint -StatusNote $note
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

    # 2. Microsoft Store / Partner Center submissions (exclude un-uploaded owner staging waits)
    $isStagingWait = ($note -match '(?i)awaiting the owner''?s manual')
    $storeUrlMatches = [regex]::Matches($note, '(?i)apps\.microsoft\.com/detail/(?<id>[A-Za-z0-9]{12})')
    $hasStoreHint = ($storeUrlMatches.Count -gt 0) -or ($note -match '(?i)\b(?:microsoft\s+store|partner\s+center|msstore|store\s+(?:review|certification|submission|publish|publication)|msix\s+(?:review|certification|submission))\b')
    if (-not $isStagingWait -and $hasStoreHint) {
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
                    $matchedTracks.Add($tr)
                }
            }
            if ($matchedTracks.Count -eq 0) { $matchedTracks.Add('production') }
            foreach ($tr in $matchedTracks) {
                $pk = "$appId/$tr"
                if ($seenPlay.Add($pk)) {
                    $targets.Add([pscustomobject]@{
                            kind        = 'play'
                            key         = "play:$pk"
                            appId       = $appId
                            track       = $tr
                            ref         = "play:$appId ($tr)"
                            versionHint = $vh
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
                $pk = "$appId/$tr"
                if ($seenPlay.Add($pk)) {
                    $targets.Add([pscustomobject]@{
                            kind        = 'play'
                            key         = "play:$pk"
                            appId       = $appId
                            track       = $tr
                            ref         = "play:$appId ($tr)"
                            versionHint = $vh
                        })
                }
            }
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
        [string]$VersionHint = ''
    )
    if (-not [bool](Get-ExtProp $ProbeResult 'ok')) {
        return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                -Reason ([string](Get-ExtProp $ProbeResult 'reason')))
    }
    $diags = @(Get-ExtProp $ProbeResult 'diagnostics' | Where-Object { $null -ne $_ -and [string](Get-ExtProp $_ 'kind') -ceq 'play-lifecycle' })
    $pool = $diags
    if ($VersionHint -and $diags.Count -gt 0) {
        $matched = @($diags | Where-Object {
                $rel = [string](Get-ExtProp $_ 'release')
                $rel -and (Test-RlVersionMatch $VersionHint $rel)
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
    $state = if ($pool.Count -gt 0) { [string](Get-ExtProp $pool[0] 'lifecycle') } else { '' }
    return (New-ExtProbeVerdict -Ok $true -ActionRequired $false -Merged $false -Outcome 'waiting' `
            -State $state -Reason "Google Play track '$Track' has no unmitigated NOT_APPROVED release")
}

function Invoke-ExtBlockProbe {
    param([Parameter(Mandatory)]$Target)
    $stubFile = [string]$env:SZA_EXT_BLOCKS_STUB
    if ($stubFile) {
        if (-not (Test-Path -LiteralPath $stubFile -PathType Leaf)) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason "stub file '$stubFile' does not exist")
        }
        $stubMap = ConvertFrom-RlJson (Get-Content -LiteralPath $stubFile -Raw -Encoding utf8)
        $stub = Get-ExtProp $stubMap ([string]$Target.key)
        if ($null -eq $stub) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason "no stub for $($Target.key)")
        }
        if ((Test-RlHasProp $stub 'ok') -and -not [bool](Get-ExtProp $stub 'ok')) {
            return (New-ExtProbeVerdict -Ok $false -ActionRequired $false -Merged $false -Outcome 'unverified' `
                    -Reason ([string](Get-ExtProp $stub 'reason')))
        }
        switch ($Target.kind) {
            'winget-pr' {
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
                return (Test-ExtPlayLifecycleAction -ProbeResult $pr -AppId ([string]$Target.appId) -Track ([string]$Target.track) -VersionHint ([string]$Target.versionHint))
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
            return (Test-ExtPlayLifecycleAction -ProbeResult $pr -AppId ([string]$Target.appId) -Track ([string]$Target.track) -VersionHint ([string]$Target.versionHint))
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
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return 'missing' }
    $full = [IO.Path]::GetFullPath($File)
    $bytesKey = [Text.Encoding]::UTF8.GetBytes($full.ToLowerInvariant())
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytesKey))
    $mutex = [Threading.Mutex]::new($false, "Sza-ExtBlocks-$hash")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(3)) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw "Timed out waiting to write external block note to $File." }

        $rawBytes = [IO.File]::ReadAllBytes($full)
        $bom = $rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF
        $off = if ($bom) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false).GetString($rawBytes, $off, $rawBytes.Length - $off)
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
        $outBytes = [Text.UTF8Encoding]::new($bom).GetPreamble() + [Text.UTF8Encoding]::new($false).GetBytes($newText)
        $tmp = "$full.extblocks.tmp"
        [IO.File]::WriteAllBytes($tmp, [byte[]]$outBytes)
        if (Get-Command Move-ReplaceFile -ErrorAction Ignore) {
            Move-ReplaceFile -Source $tmp -Destination $full
        } else {
            [IO.File]::Move($tmp, $full, $true)
        }
        return 'written'
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
