#requires -Version 7.0
<#
.SYNOPSIS
    Tag open campaign tickets across enabled registered repositories with **Agent:** <names> (TASK-FLOW 0.108).

.DESCRIPTION
    Walks enabled repositories in the portfolio registry, inspects each repository's active ticket ledger, matches
    open tickets whose ledger name or spec slug equals -Slug, and (when -Apply is given) inserts or updates
    **Agent:** <names> in the first 40 lines via Invoke-SzaProgramHeaderLine / spec_catalog/header-line.ps1
    idempotently while preserving UTF-8 BOM and line endings. Dry-run by default.

.PARAMETER Slug
    Campaign ticket name / spec slug to match (e.g. local-docs-proofread).

.PARAMETER Agent
    Non-empty comma-separated provider lane name(s) (e.g. local or local, gemini-plan).

.PARAMETER OnlyRepo
    Optional registered repository key(s) to restrict the walk (comma-separated or array).

.PARAMETER Apply
    Write changes. Without -Apply, runs in dry-run mode and writes nothing.

.PARAMETER RegistryPath
    Optional path to repos.json. Defaults to the active portfolio registry.

.PARAMETER Help
    Print this help.

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/set-campaign-agent.ps1 -Slug local-docs-proofread -Agent local

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/set-campaign-agent.ps1 -Slug local-docs-proofread -Agent local -OnlyRepo canon -Apply

.EXIT CODES
    0 - completed cleanly (dry-run or all matched repositories updated).
    1 - one or more matched repositories or ticket files could not be read or updated.
    2 - invalid invocation or unreadable/invalid portfolio registry.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]   $Slug = '',
    [string]   $Agent = '',
    [string[]] $OnlyRepo = @(),
    [switch]   $Apply,
    [string]   $RegistryPath = '',
    [switch]   $Help
)

if ($Help -and $MyInvocation.InvocationName -ne '.') { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$lib = Join-Path $PSScriptRoot 'lib'
foreach ($f in 'paths', 'registry', 'queue-file', 'ledger-watch') { . (Join-Path $lib "$f.ps1") }
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
. (Join-Path $PSScriptRoot '..\spec_catalog\lib\complexity-grade.ps1')
. (Join-Path $PSScriptRoot '..\lib\ticket-header-line.ps1')

function Invoke-SetCampaignAgent {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [string]   $Slug = '',
        [string]   $Agent = '',
        [string[]] $OnlyRepo = @(),
        [switch]   $Apply,
        [string]   $RegistryPath = ''
    )

    if ([string]::IsNullOrWhiteSpace($Slug) -or $Slug -match '[\s\r\n]' -or $Slug -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') {
        [Console]::Error.WriteLine("set-campaign-agent: invalid -Slug '$Slug'")
        return 2
    }

    try {
        $agentNames = @(ConvertTo-SzaAgentLaneList $Agent)
    }
    catch {
        [Console]::Error.WriteLine("set-campaign-agent: invalid -Agent - $($_.Exception.Message)")
        return 2
    }
    $targetLine = Format-SzaAgentLine $agentNames

    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    $read = Read-PqRegistry -Path $RegistryPath
    if (-not $read.ok) {
        $first = @($read.errors)[0]
        [Console]::Error.WriteLine("set-campaign-agent: $($first.name) at $($first.where) - $($first.message)")
        return 2
    }
    $document = $read.document
    $repos = @(Get-PqValue $document 'repos' @())

    $filterSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($raw in @($OnlyRepo)) {
        if ([string]::IsNullOrWhiteSpace($raw)) { continue }
        foreach ($part in ([string]$raw).Split(',')) {
            $k = $part.Trim()
            if ($k) { [void]$filterSet.Add($k) }
        }
    }
    if ($filterSet.Count -gt 0) {
        $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($r in $repos) {
            $rk = [string](Get-PqValue $r 'key' '')
            if ($rk) { [void]$known.Add($rk) }
        }
        $unknown = @($filterSet | Where-Object { -not $known.Contains($_) } | Sort-Object)
        if ($unknown.Count -gt 0) {
            [Console]::Error.WriteLine("set-campaign-agent: unknown -OnlyRepo key(s): $($unknown -join ', ')")
            return 2
        }
    }

    $repoCount = 0
    $matchedCount = 0
    $changedCount = 0
    $unchangedCount = 0
    $skipped = [Collections.Generic.List[string]]::new()

    foreach ($repo in $repos) {
        $key = [string](Get-PqValue $repo 'key' '')
        if ($filterSet.Count -gt 0 -and -not $filterSet.Contains($key)) { continue }
        if ((Get-PqValue $repo 'enabled' $false) -ne $true) {
            if ($filterSet.Count -gt 0) { Write-Output ($key + ': skipped (disabled)') }
            continue
        }
        $repoCount++
        $root = [string](Get-PqValue $repo 'path' '')
        if (-not $root -or -not [IO.Directory]::Exists($root)) { # native-guard: per-repo directory check
            $skipped.Add(($key + ': no directory at ' + $root))
            continue
        }
        try {
            $repoPaths = Get-PqRepoPaths -RepoPath $root
            if (-not (Test-SzaFileDoPath -Path $repoPaths.Ledger -PathType Leaf -DotNet)) { continue }
            $snap = Get-PqLedgerSnapshot -RepoPath $root -Key $key -Paths $repoPaths
            if (-not $snap.complete) {
                $skipped.Add(($key + ': ledger unreadable - ' + ($snap.errors -join '; ')))
                continue
            }
            $closedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            [void]$closedSet.Add('Archived')
            $prof = Read-PqRepoProfile $root
            $grammar = Get-PqValue $prof 'grammar' $null
            $closedCfg = @(Get-PqValue $grammar 'closedStatuses' @())
            if ($closedCfg.Count -gt 0) {
                foreach ($cs in $closedCfg) { if ($cs) { [void]$closedSet.Add([string]$cs) } }
            }
            else {
                [void]$closedSet.Add('Verified')
            }

            foreach ($rec in $snap.tickets.Values) {
                if ($closedSet.Contains([string]$rec.status)) { continue }
                $recId = [string]$rec.id
                $recName = [string]$rec.name
                $recFile = [string]$rec.file
                $specSlug = ''
                if ($recFile) {
                    $base = [IO.Path]::GetFileNameWithoutExtension($recFile)
                    $idPrefix = $recId + '_'
                    if ($base.StartsWith($idPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                        $specSlug = $base.Substring($idPrefix.Length)
                    }
                    elseif ($base -match '^[^_]+_(.+)$') {
                        $specSlug = $Matches[1]
                    }
                }
                if ($recName -cne $Slug -and $specSlug -cne $Slug) { continue }

                $matchedCount++
                if (-not $recFile) {
                    $skipped.Add(($key + ': ' + $recId + ' has no spec file path'))
                    continue
                }
                $specFull = Resolve-PqRepoPathValue $snap.root $recFile
                if (-not (Test-SzaFileDoPath -Path $specFull -PathType Leaf -DotNet)) {
                    $skipped.Add(($key + ': ' + $recId + ' spec file missing (' + $recFile + ')'))
                    continue
                }
                $rel = [IO.Path]::GetRelativePath($snap.root, $specFull).Replace('\', '/')
                $head = @(Get-SzaFileDoTextLines -Path $specFull -Head 40)
                $existing = $null
                foreach ($hl in $head) {
                    if (([string]$hl).StartsWith('**Agent:**', [StringComparison]::Ordinal)) {
                        $existing = [string]$hl
                        break
                    }
                }
                if ($existing -ceq $targetLine) {
                    $unchangedCount++
                    Write-Output ($key + ': ' + $recId + ' (' + $rel + ') unchanged (' + $targetLine + ')')
                    continue
                }
                if (-not $Apply) {
                    $changedCount++
                    Write-Output ($key + ': ' + $recId + ' (' + $rel + ") would set '" + $targetLine + "'")
                    continue
                }
                $wrote = Set-SzaTicketAgentLine -Path $specFull -Line $targetLine -Root $snap.root
                if ($wrote) {
                    $changedCount++
                    Write-Output ($key + ': ' + $recId + ' (' + $rel + ") set '" + $targetLine + "'")
                }
                else {
                    $unchangedCount++
                    Write-Output ($key + ': ' + $recId + ' (' + $rel + ') unchanged (' + $targetLine + ')')
                }
            }
        }
        catch {
            $skipped.Add(($key + ': ' + $_.Exception.Message))
        }
    }

    foreach ($s in $skipped) { Write-Output "skipped: $s" }
    $verb = if ($Apply) { 'updated' } else { 'would update' }
    Write-Output "set-campaign-agent: $verb $changedCount ticket(s) ($unchangedCount unchanged, $matchedCount matched across $repoCount repo(s))"
    if ($skipped.Count -gt 0) { return 1 }
    return 0
}

if ($MyInvocation.InvocationName -ne '.') {
    $exitCode = Invoke-SetCampaignAgent -Slug $Slug -Agent $Agent -OnlyRepo $OnlyRepo -Apply:$Apply -RegistryPath $RegistryPath
    if ($exitCode -ne 0) { exit $exitCode }
    $global:LASTEXITCODE = 0
}
