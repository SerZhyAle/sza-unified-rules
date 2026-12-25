#requires -Version 7.0
<#
.SYNOPSIS
    Re-check BlockExternal tickets waiting on winget-pkgs PRs, Microsoft Store Partner Center
    submissions, Google Play review, or Edge Add-ons review, and return actionable outcomes to Partial.

.DESCRIPTION
    Scans BlockExternal tickets in the repository (or all registered portfolio repositories with
    -AllRepos), inspects referenced winget-pkgs PRs (via gh pr view --json state,labels,url,title),
    Microsoft Store submissions (via msstore submission get), Chrome Web Store live versions, Google Play track lifecycles
    (via edit-free GET tracks/<track>/releases), and Edge Add-ons public product details, and moves
    any ticket whose external party now requires author action (Needs-Author-Feedback,
    Validation-*-Failed/-Error, CLOSED unmerged PR, Partner Center *Failed or Published, Play
    NOT_APPROVED, APPROVED_NOT_PUBLISHED, or matching PUBLISHED, or Edge Add-ons live version) to
    Partial with the finding recorded in its spec and statusNote. Play quota-exceeded, empty
    lifecycle, or listing-only submissions report as unverified (no data) rather than waiting.

    Set SZA_EXT_BLOCKS_STUB to a JSON file mapping target keys ("winget:<n>", "msstore:<id>",
    "play:<appId>/<track>", "edge:<crxId>", "chrome:<itemId>") to stub responses for offline testing.

    Exit codes: 0 = done (including nothing actionable or unverified targets); 1 = at least one
    ticket update was refused or failed; 2 = bad invocation or unknown ticket id.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $Id,
    [switch] $AllRepos,
    [switch] $DryRun,
    [switch] $Json,
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction 'Get-SzaFileDoText')) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
if ($Help) { Show-SzaHelp $PSCommandPath; exit 0 }

if ($Id -and $AllRepos) {
    Write-Host 'check-external-blocks: -Id cannot be combined with -AllRepos (see -Help).' -ForegroundColor Red
    exit 2
}

$script:PwshExe = [Environment]::ProcessPath
if (-not $script:PwshExe -or -not (Test-SzaFileDoPath -Path $script:PwshExe)) { $script:PwshExe = 'pwsh' }

function Write-EbLine([string]$Text, [string]$Color = 'Gray') {
    if (-not $Json) { Write-Host "check-external-blocks: $Text" -ForegroundColor $Color }
}

function ConvertTo-EbPathKey([string]$Path) {
    if (-not $Path) { return '' }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { $full = $Path }
    return $full.TrimEnd('\', '/').ToLowerInvariant()
}

function Get-EbRegistry {
    $root = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $env:USERPROFILE '.sza\portfolio' }
    $file = Join-Path $root 'repos.json'
    $repos = @()
    if (Test-SzaFileDoPath -Path $file -PathType Leaf) {
        try {
            $doc = (Get-SzaFileDoText -Path $file) | ConvertFrom-Json
            foreach ($r in @($doc.repos)) {
                if ($null -eq $r) { continue }
                $k = [string]$r.PSObject.Properties['key'].Value
                $p = [string]$r.PSObject.Properties['path'].Value
                if ($k -and $p) { $repos += [pscustomobject]@{ key = $k; path = $p } }
            }
        } catch {
            Write-EbLine "the portfolio registry $file cannot be read: $($_.Exception.Message)" 'Yellow'
        }
    }
    return $repos
}

if ($AllRepos) {
    $rc = 0
    $allResults = [System.Collections.Generic.List[object]]::new()
    $ebRepos = @(Get-EbRegistry)
    $ebPaths = [string[]]@($ebRepos | ForEach-Object { [string]$_.path })
    $ebExists = if ($ebPaths.Count -gt 0) { @(Test-SzaFileDoPaths -Path $ebPaths -PathType Container) } else { @() }
    for ($ei = 0; $ei -lt $ebRepos.Count; $ei++) {
        $r = $ebRepos[$ei]
        if (-not $ebExists[$ei]) {
            Write-EbLine "$($r.key): folder missing, skipped." 'Yellow'
            continue
        }
        if (-not $Json) { Write-EbLine "== $($r.key) ($($r.path))" 'Cyan' }
        $splat = @{}
        if ($DryRun) { $splat['DryRun'] = $true }
        if ($Json) { $splat['Json'] = $true }
        $saved = $env:SZA_PROJECT_ROOT; $savedProfile = $env:SZA_PROFILE_PATH
        try {
            $env:SZA_PROJECT_ROOT = $r.path; $env:SZA_PROFILE_PATH = $null
            if ($Json) {
                $global:LASTEXITCODE = 0
                $out = & $PSCommandPath @splat 2>&1
                $childCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
                if ($childCode -ne 0) { $rc = 1 }
                $rawOut = (@($out) -join "`n").Trim()
                if ($rawOut) {
                    try {
                        $parsed = $rawOut | ConvertFrom-Json -DateKind String
                        foreach ($item in @($parsed)) {
                            if ($null -eq $item) { continue }
                            $item | Add-Member -NotePropertyName repo -NotePropertyValue $r.key -Force
                            $allResults.Add($item)
                        }
                    } catch {
                        $rc = 1
                    }
                }
            } else {
                $global:LASTEXITCODE = 0
                & $PSCommandPath @splat
                $childCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
                if ($childCode -ne 0) { $rc = 1 }
            }
        } finally {
            $env:SZA_PROJECT_ROOT = $saved; $env:SZA_PROFILE_PATH = $savedProfile
        }
    }
    if ($Json) { ConvertTo-Json -InputObject ([object[]]$allResults.ToArray()) -Depth 6 }
    exit $rc
}

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_external-blocks.ps1')

$selfRoot = [IO.Path]::GetFullPath((Get-SzaProjectRoot))
$selfKey = Split-Path -Leaf $selfRoot
$selfKeyNorm = ConvertTo-EbPathKey $selfRoot
foreach ($r in (Get-EbRegistry)) {
    if ((ConvertTo-EbPathKey $r.path) -eq $selfKeyNorm) { $selfKey = $r.key; break }
}

# Load release ledger channels & in-flight/live context (best-effort; absent ledger is normal).
$channels = @()
$inFlightWingetPrs = @{}
$inFlightVersions = @{}
$liveVersions = @{}
try {
    $rlDir = Resolve-RlDirForRepo $selfRoot
    $chRead = Read-RlChannels $rlDir
    if ($chRead.exists -and $chRead.errors.Count -eq 0) {
        $channels = @($chRead.channels)
        $channelByKey = @{}
        foreach ($ch in $channels) {
            if ($null -ne $ch -and [string](Get-ExtProp $ch 'key')) { $channelByKey[[string](Get-ExtProp $ch 'key')] = $ch }
        }
        $snap = Get-RlSnapshot $rlDir -ChannelsOnly
        foreach ($c in @($snap.channels)) {
            $ck = [string](Get-ExtProp $c 'kind')
            if ($ck -ceq 'winget') {
                foreach ($f in @(Get-ExtProp $c 'inFlight')) {
                    $refText = [string](Get-ExtProp $f 'ref')
                    if ($refText -match '^PR#(\d+)$') { $inFlightWingetPrs[$Matches[1]] = $f }
                }
            } elseif ($ck -in @('edge', 'chrome', 'msstore')) {
                $chDef = $channelByKey[[string](Get-ExtProp $c 'key')]
                $spec = if ($null -ne $chDef) { Get-ExtProp $chDef 'spec' } else { $null }
                $targetKey = ''
                if ($ck -in @('edge', 'chrome')) {
                    $eid = [string](Get-ExtProp $spec 'id')
                    if (-not $eid -and $null -ne $chDef) { $eid = [string](Get-ExtProp $chDef 'id') }
                    if ($eid) { $targetKey = "${ck}:$($eid.ToLowerInvariant())" }
                } else {
                    $sid = [string](Get-ExtProp $spec 'storeId')
                    if (-not $sid -and $null -ne $chDef) { $sid = [string](Get-ExtProp $chDef 'storeId') }
                    if ($sid) { $targetKey = "msstore:$sid" }
                }
                if ($targetKey) {
                    $fl = @(Get-ExtProp $c 'inFlight')
                    if ($fl.Count -gt 0) {
                        $fv = [string](Get-ExtProp $fl[0] 'version')
                        if ($fv) { $inFlightVersions[$targetKey] = $fv }
                    }
                    $lv = Get-ExtProp $c 'live'
                    if ($null -ne $lv) {
                        $lver = [string](Get-ExtProp $lv 'version')
                        if ($lver) { $liveVersions[$targetKey] = $lver }
                    }
                }
            }
        }
    }
} catch { }

$recordsToCheck = [System.Collections.Generic.List[object]]::new()
$results = [System.Collections.Generic.List[object]]::new()
$rc = 0

if ($Id) {
    $rec = Find-Record -Id $Id
    if (-not $rec) {
        if (-not $Json) { Write-Host "check-external-blocks: $Id is not in this repository's ledger." -ForegroundColor Red }
        exit 2
    }
    if ([string]$rec.status -cne 'BlockExternal') {
        $entry = [pscustomobject]@{
            repo         = $selfKey
            id           = [string]$rec.id
            status       = [string]$rec.status
            action       = 'not-blockexternal'
            targetStatus = [string]$rec.status
            targets      = [object[]]@()
            reason       = "$($rec.id) is $($rec.status)"
        }
        $results.Add($entry)
        Write-EbLine "$($rec.id) is $($rec.status) (not BlockExternal)." 'Gray'
        if ($Json) { ConvertTo-Json -InputObject ([object[]]$results.ToArray()) -Depth 6 }
        exit 0
    }
    $recordsToCheck.Add($rec)
} else {
    foreach ($r in (Read-Catalog)) {
        if ($null -ne $r -and [string]$r.status -ceq 'BlockExternal') { $recordsToCheck.Add($r) }
    }
}

if ($recordsToCheck.Count -eq 0) {
    Write-EbLine "no BlockExternal ticket in $selfRoot." 'Gray'
    if ($Json) { ConvertTo-Json -InputObject ([object[]]@()) -Depth 6 }
    exit 0
}

$today = (Get-Date).ToString('yyyy-MM-dd')
$updateScript = Join-Path $PSScriptRoot 'update.ps1'

foreach ($rec in $recordsToCheck) {
    $tid = [string]$rec.id
    $note = [string](Get-ExtProp $rec 'statusNote')
    $targets = @(Get-ExtBlockTargets -StatusNote $note -Channels $channels -InFlightWingetPrs $inFlightWingetPrs -InFlightVersions $inFlightVersions -LiveVersions $liveVersions)
    if ($targets.Count -eq 0) {
        $entry = [pscustomobject]@{
            repo         = $selfKey
            id           = $tid
            status       = 'BlockExternal'
            action       = 'skipped'
            targetStatus = 'BlockExternal'
            targets      = [object[]]@()
            reason       = 'no checkable winget, Store, Play, or Edge target in statusNote'
        }
        $results.Add($entry)
        Write-EbLine "$tid skipped: no checkable winget/Store/Play/Edge target." 'Gray'
        continue
    }

    $probeRows = [System.Collections.Generic.List[object]]::new()
    $actionItems = [System.Collections.Generic.List[object]]::new()
    $mergedItems = [System.Collections.Generic.List[object]]::new()
    $waitingItems = [System.Collections.Generic.List[object]]::new()
    $unverifiedItems = [System.Collections.Generic.List[object]]::new()

    foreach ($t in $targets) {
        $v = Invoke-ExtBlockProbe -Target $t
        $row = [pscustomobject]@{
            kind           = $t.kind
            key            = $t.key
            ref            = $t.ref
            outcome        = $v.outcome
            actionRequired = [bool]$v.actionRequired
            merged         = [bool]$v.merged
            state          = $v.state
            actionLabels   = [string[]]@($v.actionLabels)
            url            = $v.url
            reason         = $v.reason
            passed         = [bool](Get-ExtProp $v 'passed')
        }
        $probeRows.Add($row)
        if ($v.actionRequired) { $actionItems.Add($row) }
        elseif ($v.merged) { $mergedItems.Add($row) }
        elseif ($v.outcome -ceq 'unverified') { $unverifiedItems.Add($row) }
        else { $waitingItems.Add($row) }
    }

    # A note naming several waits is not released on approvals until every named store or PR confirms.
    # A failure that needs the author still releases at once.
    $unconfirmed = @($probeRows | ForEach-Object { $_.kind } | Select-Object -Unique | Where-Object {
            $k = $_
            -not @($probeRows | Where-Object { $_.kind -ceq $k -and ($_.passed -or $_.merged) })
        })
    $onlyPasses = @($actionItems | Where-Object { -not $_.passed }).Count -eq 0
    if ($actionItems.Count -gt 0 -and -not ($onlyPasses -and $unconfirmed.Count -gt 0)) {
        $reasons = @($actionItems | ForEach-Object { $_.reason } | Where-Object { $_ })
        $combinedReason = $reasons -join '; '
        $sources = @($actionItems | ForEach-Object { if ($_.url) { "$($_.ref) ($($_.url))" } else { $_.ref } }) -join '; '
        $states = @($actionItems | ForEach-Object { $_.state } | Where-Object { $_ } | Select-Object -Unique) -join ', '
        $labels = @($actionItems | ForEach-Object { @($_.actionLabels) } | Where-Object { $_ } | Select-Object -Unique) -join ', '

        $flatReason = ($combinedReason -replace '\s*[\r\n]+\s*', ' ').Trim()
        $shortNote = "External action required: $flatReason"
        if ($shortNote.Length -gt 240) { $shortNote = $shortNote.Substring(0, 237).TrimEnd() + '..' }

        if ($DryRun) {
            $results.Add([pscustomobject]@{
                    repo         = $selfKey
                    id           = $tid
                    status       = 'BlockExternal'
                    action       = 'would-move'
                    targetStatus = 'Partial'
                    targets      = [object[]]$probeRows.ToArray()
                    reason       = $combinedReason
                })
            Write-EbLine "$tid would move BlockExternal -> Partial ($combinedReason)" 'Green'
            continue
        }

        $specPath = if ([string](Get-ExtProp $rec 'file')) { Resolve-SpecPath -PathRef ([string]$rec.file) } else { '' }
        if ($specPath -and (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) {
            [void](Add-ExtBlockSpecNote -File $specPath -HeadingDate $today -SourceText $sources `
                    -StateText $states -LabelsText $labels -Reason $flatReason -PreviousNote $note)
        }

        $savedRoot = $env:SZA_PROJECT_ROOT
        $exitCode = 1
        $outText = ''
        try {
            $env:SZA_PROJECT_ROOT = $selfRoot
            $global:LASTEXITCODE = 0
            $uOut = & $updateScript -Id $tid -Status Partial -ExpectedStatus BlockExternal -StatusNote $shortNote *>&1
            $exitCode = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
            $outText = (@($uOut) -join "`n").Trim()
        } finally {
            $env:SZA_PROJECT_ROOT = $savedRoot
        }

        if ($exitCode -eq 0) {
            $results.Add([pscustomobject]@{
                    repo         = $selfKey
                    id           = $tid
                    status       = 'Partial'
                    action       = 'moved'
                    targetStatus = 'Partial'
                    targets      = [object[]]$probeRows.ToArray()
                    reason       = $combinedReason
                })
            Write-EbLine "$tid BlockExternal -> Partial ($combinedReason)" 'Green'
        } else {
            $rc = 1
            $errLine = (($outText -split '\r?\n') | Where-Object { $_.Trim() } | Select-Object -Last 1)
            $results.Add([pscustomobject]@{
                    repo         = $selfKey
                    id           = $tid
                    status       = 'BlockExternal'
                    action       = 'refused'
                    targetStatus = 'BlockExternal'
                    targets      = [object[]]$probeRows.ToArray()
                    reason       = "update.ps1 refused $tid -> Partial: $errLine"
                })
            Write-EbLine "$tid NOT moved to Partial: $errLine" 'Yellow'
        }
    } elseif ($mergedItems.Count -gt 0 -and $waitingItems.Count -eq 0 -and $unverifiedItems.Count -eq 0) {
        $msg = (@($mergedItems | ForEach-Object { $_.reason }) -join '; ')
        $results.Add([pscustomobject]@{
                repo         = $selfKey
                id           = $tid
                status       = 'BlockExternal'
                action       = 'merged'
                targetStatus = 'BlockExternal'
                targets      = [object[]]$probeRows.ToArray()
                reason       = $msg
            })
        Write-EbLine "$tid merged ($msg); left BlockExternal for closure/verification." 'Cyan'
    } elseif ($unverifiedItems.Count -gt 0) {
        $msg = (@($probeRows | ForEach-Object { $_.reason }) -join '; ')
        $isNoData = @($unverifiedItems | Where-Object { ([string]$_.state -ceq 'NO_DATA') -or ([string]$_.reason -match '(?i)\bno data\b|quota') }).Count -gt 0
        $results.Add([pscustomobject]@{
                repo         = $selfKey
                id           = $tid
                status       = 'BlockExternal'
                action       = 'unverified'
                targetStatus = 'BlockExternal'
                targets      = [object[]]$probeRows.ToArray()
                reason       = $msg
            })
        if ($isNoData) { Write-EbLine "$tid no data ($msg)." 'Yellow' }
        else { Write-EbLine "$tid unverified ($msg)." 'Yellow' }
    } else {
        $msg = (@($probeRows | ForEach-Object { $_.reason }) -join '; ')
        $results.Add([pscustomobject]@{
                repo         = $selfKey
                id           = $tid
                status       = 'BlockExternal'
                action       = 'waiting'
                targetStatus = 'BlockExternal'
                targets      = [object[]]$probeRows.ToArray()
                reason       = $msg
            })
        Write-EbLine "$tid still waiting ($msg)." 'Gray'
    }
}

if ($Json) { ConvertTo-Json -InputObject ([object[]]$results.ToArray()) -Depth 6 }
exit $rc
