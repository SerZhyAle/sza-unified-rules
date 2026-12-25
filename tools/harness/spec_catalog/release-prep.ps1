#requires -Version 7.0
<#
.SYNOPSIS
    Manage one repository's release preparation state and phase (TASK-FLOW 0.82 section 57, CANONR-0709).

.DESCRIPTION
    One command opens release preparation (on the owner's go), moves its phase, reports the current state and held
    ticket counts, and lifts/closes it. Both `lift` and `close` clear the active phase and remove
    `**Stage:** after-release` from the repository's open tickets so they return to ordinary work.

    Verbs:
      show (default)   read current state, phase, warning (if unreadable) and held ticket counts
      open             open release preparation (default phase: runs)
      phase            move an open release preparation to a phase (runs|fixes|window-freeze|docs|gate)
      lift             lift release preparation and remove **Stage:** after-release headers
      close            close release preparation on a published release (same cleanup as lift)
      allow            open published documentation for one ticket: -Id <id> -Note "<the owner's words>".
                       Run only on the owner's explicit word, never on an agent's own judgment.

    State file: <specsDir>/release-prep.json (shared with CANONR-0684).
    A missing or unreadable state file reads as ordinary work (open = false), with a warning when unreadable.

    Exit codes:
      0  done (show on a missing or unreadable state file exits 0 and emits a warning if unreadable)
      1  operational error (phase while closed, or write failure)
      2  invalid invocation (unknown verb, missing/invalid -Phase, bad -RepoRoot)
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][string]$Verb = 'show',
    [string]$Phase = '',
    [string]$Note = '',
    [string]$Id = '',
    [string]$RepoRoot = '',
    [switch]$Json,
    [switch]$Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot '..\_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '_release-prep.ps1')

function Stop-Rp([int]$Code, [string]$Message) {
    [Console]::Error.WriteLine("release-prep: $Message")
    exit $Code
}

$validVerbs = @('show', 'open', 'phase', 'lift', 'close', 'allow')
$v = if ([string]::IsNullOrWhiteSpace($Verb)) { 'show' } else { $Verb.Trim().ToLowerInvariant() }
if ($validVerbs -cnotcontains $v) {
    Stop-Rp 2 "unknown verb '$Verb' (one of: $($validVerbs -join ', '))"
}

if ($RepoRoot) {
    if (-not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoPaths')) {
        . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
    }
    if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container)) {
        Stop-Rp 2 "-RepoRoot '$RepoRoot' is not a directory"
    }
    $env:SZA_PROJECT_ROOT = (Resolve-Path -LiteralPath $RepoRoot).Path
}

. (Join-Path $PSScriptRoot '..\_profile.ps1')
if ($RepoRoot) { Reset-SzaProfileCache }

try {
    $root = Get-SzaProjectRoot
    $specsDir = Get-SzaPath 'specsDir'
}
catch {
    Stop-Rp 2 $_.Exception.Message
}

function Read-RpCatalogRecords {
    $list = [Collections.Generic.List[object]]::new()
    $journalPath = Get-SzaPath 'journal'
    if (-not (Test-SzaFileDoPath -Path $journalPath -PathType Leaf -DotNet)) { return [object[]]@() }
    try {
        $raw = Read-ReleasePrepSharedText -Path $journalPath
        foreach ($line in ($raw -split "`r?`n")) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try { $list.Add((ConvertFrom-Json -InputObject $line -ErrorAction Stop)) } catch { }
        }
    }
    catch { }
    return [object[]]$list.ToArray()
}

try {
    switch ($v) {
        'show' {
            $state = Read-ReleasePrepState -SpecsDir $specsDir -EmitWarning
            $records = Read-RpCatalogRecords
            $held = Get-ReleasePrepHeldCounts -SpecsDir $specsDir -ProjectRoot $root -Records $records -State $state
            $payload = [ordered]@{
                path         = $state.path
                exists       = $state.exists
                valid        = $state.valid
                open         = $state.open
                phase        = $state.phase
                freezeActive = $state.freezeActive
                note         = $state.note
                openedAt     = $state.openedAt
                closedAt     = $state.closedAt
                closedBy     = $state.closedBy
                updatedAt    = $state.updatedAt
                warning      = $state.warning
                held         = [ordered]@{
                    releasePrep     = $held.releasePrep
                    afterRelease    = $held.afterRelease
                    total           = $held.total
                    releasePrepIds  = @($held.releasePrepIds)
                    afterReleaseIds = @($held.afterReleaseIds)
                }
            }
            if ($Json) {
                ConvertTo-Json -InputObject $payload -Depth 6
            }
            else {
                $statusWord = if ($state.open) { "open (phase=$($state.phase), freeze=$($state.freezeActive.ToString().ToLowerInvariant()))" } else { 'closed (ordinary work)' }
                Write-Output "release-prep: $statusWord"
                if ($state.note) { Write-Output "  note: $($state.note)" }
                Write-Output "  held: release-prep $($held.releasePrep), after-release $($held.afterRelease)"
                Write-Output "  file: $($state.path)"
            }
            exit 0
        }
        'open' {
            $targetPhase = if ([string]::IsNullOrWhiteSpace($Phase)) { 'runs' } else { $Phase }
            if ($script:ReleasePrepPhases -cnotcontains $targetPhase.Trim().ToLowerInvariant()) {
                Stop-Rp 2 "invalid -Phase '$Phase' (expected: $($script:ReleasePrepPhases -join ', '))"
            }
            $openArgs = @{ SpecsDir = $specsDir; Phase = $targetPhase }
            if ($PSBoundParameters.ContainsKey('Note')) { $openArgs.Note = $Note }
            $res = Open-ReleasePrepState @openArgs
            if ($Json) {
                ConvertTo-Json -InputObject ([ordered]@{ action = 'open'; wasOpen = $res.wasOpen; state = $res.state }) -Depth 6
            }
            else {
                Write-Output "release-prep: open (phase=$($res.state.phase)) - $($res.state.path)"
            }
            exit 0
        }
        'phase' {
            if ([string]::IsNullOrWhiteSpace($Phase)) {
                Stop-Rp 2 "-Phase is required (one of: $($script:ReleasePrepPhases -join ', '))"
            }
            if ($script:ReleasePrepPhases -cnotcontains $Phase.Trim().ToLowerInvariant()) {
                Stop-Rp 2 "invalid -Phase '$Phase' (expected: $($script:ReleasePrepPhases -join ', '))"
            }
            $phaseArgs = @{ SpecsDir = $specsDir; Phase = $Phase }
            if ($PSBoundParameters.ContainsKey('Note')) { $phaseArgs.Note = $Note }
            $res = Set-ReleasePrepPhase @phaseArgs
            if ($Json) {
                ConvertTo-Json -InputObject ([ordered]@{ action = 'phase'; previousPhase = $res.previousPhase; state = $res.state }) -Depth 6
            }
            else {
                Write-Output "release-prep: phase $($res.previousPhase) -> $($res.state.phase) (freeze=$($res.state.freezeActive.ToString().ToLowerInvariant()))"
            }
            exit 0
        }
        'allow' {
            if ([string]::IsNullOrWhiteSpace($Id) -or [string]::IsNullOrWhiteSpace($Note)) {
                Stop-Rp 2 "allow needs -Id <ticket> and -Note <the owner's words>"
            }
            $state = Add-ReleasePrepDocsAllowance -SpecsDir $specsDir -Id $Id.Trim() -Words $Note
            if ($Json) { ConvertTo-Json -InputObject ([ordered]@{ action = 'allow'; id = $Id.Trim(); state = $state }) -Depth 6 }
            else { Write-Output "release-prep: documentation open for $($Id.Trim()) on the owner's word" }
            exit 0
        }
        { $_ -in @('lift', 'close') } {
            $closedBy = if ($v -ceq 'close') { 'release' } else { 'lift' }
            $closeArgs = @{ SpecsDir = $specsDir; ClosedBy = $closedBy; ProjectRoot = $root }
            if ($PSBoundParameters.ContainsKey('Note')) { $closeArgs.Note = $Note }
            $res = Close-ReleasePrepState @closeArgs
            if ($Json) {
                ConvertTo-Json -InputObject ([ordered]@{ action = $v; wasOpen = $res.wasOpen; removedFrom = @($res.removedFrom); state = $res.state }) -Depth 6
            }
            else {
                Write-Output "release-prep: closed ($closedBy); removed after-release header from $($res.removedFrom.Count) ticket(s)"
            }
            exit 0
        }
    }
}
catch {
    Stop-Rp 1 $_.Exception.Message
}
