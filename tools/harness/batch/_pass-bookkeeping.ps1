# Private handoff between the runner and its canon lifecycle child.

function Get-ManagedPassSkill([string]$Prompt) {
    if ($Prompt -match '^/sza:(spec-to-audit|spec-all)(?=\s|$)' -or
        $Prompt -match '^You have no slash commands\..* as the command /sza:(spec-to-audit|spec-all) would, with this argument string:') {
        return $Matches[1]
    }
}

function Initialize-PassBookkeeping([string]$Id, [string]$Root, [string]$TempDir) {
    $preambleScript = Get-SzaHarnessScript 'spec_catalog/spec-preamble.ps1'
    $lines = @(& $preambleScript -Id $Id -NoLease *>&1)
    if ($LASTEXITCODE -ne 0) { throw "spec-preamble exited ${LASTEXITCODE}: $($lines -join ' ')" }

    $dir = Join-Path (Join-Path $TempDir $Id) ('pass-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($dir)
    $preamble = Join-Path $dir 'preamble.txt'
    [IO.File]::WriteAllLines($preamble, [string[]]$lines)
    return @{
        preamble = [IO.Path]::GetRelativePath($Root, $preamble).Replace('\', '/')
        result   = [IO.Path]::GetRelativePath($Root, (Join-Path $dir 'result.json')).Replace('\', '/')
    }
}

function Add-PassBookkeepingPrompt([string]$Prompt, [string]$Skill, $Pass) {
    if ($Skill -ne 'spec-to-audit' -or -not $Pass) { return $Prompt }
    return "$Prompt Read the prepared ticket context at `"$($Pass.preamble)`". Query the document registry only if the ticket changes files under docs/. If you changed files, write the change summary and paths to `"$($Pass.result)`" using the unattended pass format."
}

# CANONR-0365 (TASK-FLOW 0.60 rule 29): tell a non-Claude child (non-slash prompt) the reserved id
# for its pass and forbid replacing the inherited <envPrefix>_AGENT_ID. Slash prompts stay untouched.
function Add-PassIdentityPrompt {
    param(
        [string]$Prompt,
        [bool]$IsClaudeChild,
        [string]$TicketId,
        [string]$SessionId,
        [string]$AgentIdVar,
        [bool]$HasReservation = $false
    )
    if ($IsClaudeChild -or [string]::IsNullOrWhiteSpace($SessionId) -or [string]::IsNullOrWhiteSpace($AgentIdVar)) {
        return $Prompt
    }
    if (-not [string]::IsNullOrWhiteSpace($Prompt) -and $Prompt.TrimStart().StartsWith('/')) {
        return $Prompt
    }
    $note = if ($HasReservation) {
        "Your ticket lease for $TicketId is already reserved under id $SessionId (exported in $AgentIdVar and SZA_PASS_LEASE). Keep the inherited $AgentIdVar value and do not overwrite or replace it."
    } else {
        "Your session id for $TicketId is $SessionId (exported in $AgentIdVar). Keep the inherited $AgentIdVar value and do not overwrite or replace it."
    }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $note }
    $prefix = 'You have no slash commands.'
    if ($Prompt.StartsWith($prefix, [StringComparison]::Ordinal)) {
        $rest = $Prompt.Substring($prefix.Length).TrimStart()
        if ($rest) { return "$prefix $note $rest" }
        return "$prefix $note"
    }
    return "$note $Prompt"
}

# CANONR-0390 (CANONR-0368's rule, for every project): a pass launched on a ticket whose previous pass ended
# `ceiling-hit` is told not to retry the whole ticket. The runner owns this line because a project's own prompt
# template (for example its own spec-all command) never loads the canon skill that carries the rule.
function Get-CeilingSplitLine([string]$TicketId, [string]$PreviousOutcome) {
    if ($PreviousOutcome -cne 'ceiling-hit') { return '' }
    return "The previous pass on $TicketId stopped at the pass ceiling (ceiling-hit). Do not retry the whole ticket in this pass: split the unfinished slices into focused Draft tickets (spec-draft), record the child ids in the parent spec with Blocker: lines, and move the parent to BlockByOtherTask through the status tool; if the parent's own scope is already complete, run its self-audit and close it instead."
}

# A slash prompt keeps its argument clean (words after `/cmd <id>` are read as part of the argument), so the line
# goes to the system prompt there (Test-CeilingSplitInPrompt is $false); any other prompt carries it as text.
function Test-CeilingSplitInPrompt([string]$Prompt) {
    return ([string]::IsNullOrWhiteSpace($Prompt) -or -not $Prompt.TrimStart().StartsWith('/'))
}

function Add-CeilingSplitPrompt([string]$Prompt, [string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line) -or -not (Test-CeilingSplitInPrompt $Prompt)) { return $Prompt }
    if ([string]::IsNullOrWhiteSpace($Prompt)) { return $Line }
    return "$Prompt $Line"
}

function Clear-PassBookkeeping([string]$Root, $Pass) {
    try {
        $preamble = Join-Path $Root $Pass.preamble
        $directory = [IO.Path]::GetDirectoryName($preamble)
        [IO.File]::Delete($preamble)
        [IO.File]::Delete((Join-Path $Root $Pass.result))
        if ([IO.Directory]::Exists($directory) -and -not (Get-ChildItem -LiteralPath $directory -Force | Select-Object -First 1)) {
            [IO.Directory]::Delete($directory)
        }
    } catch {
        Write-Warning "run-spec-queue: could not clear pass files - $($_.Exception.Message)"
    }
}

function Complete-PassBookkeeping([string]$Id, [string]$StatusBefore, $Record, [string]$ResultPath) {
    $status = [string]$Record.status
    if (-not $status -or $status -eq $StatusBefore) { return 0 }

    $devLogs = @()
    $resultInvalid = $false
    if ([IO.File]::Exists($ResultPath)) {
        try {
            $result = [IO.File]::ReadAllText($ResultPath) | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
            if ($result -isnot [System.Collections.IDictionary] -or
                $result.summary -isnot [string] -or $result.summary -notmatch '\S' -or $result.summary -match '[\r\n]' -or
                $result.files -isnot [array]) {
                throw 'Expected a single-line summary and an array of repository-relative files.'
            }
            foreach ($file in $result.files) {
                if ($file -isnot [string] -or $file -notmatch '\S' -or
                    $file -match '[\x00-\x1f:]' -or $file -match '^[\\/]|(^|[\\/])\.\.([\\/]|$)') {
                    throw 'Expected a repository-relative file path.'
                }
            }
            $files = @($result.files | ForEach-Object { $_.Replace('\', '/') } | Select-Object -Unique)
            if ($files.Count -gt 0) {
                $description = $result.summary
                if ($files.Count -gt 1) { $description += " [set of $($files.Count): $($files -join ', ')]" }
                $devLogs += @{ file = $files[0]; target = $Id; desc = $description } | ConvertTo-Json -Compress
            }
        } catch {
            Write-Warning "run-spec-queue: invalid result for ${Id}: $($_.Exception.Message)"
            $resultInvalid = $true
        }
    }
    $devLogs += @{ file = [string]$Record.file; target = $Id; desc = "Status moved from $StatusBefore to $status." } | ConvertTo-Json -Compress
    $closeScript = Get-SzaHarnessScript 'spec_catalog/close-and-log.ps1'
    & $closeScript -Id $Id -Status $status -PostStatus -DevLogs $devLogs | Out-Host
    if ($LASTEXITCODE -ne 0 -or $resultInvalid) { return 1 }
    return 0
}

# Names the pass's reservation to the lease tool through the child's environment (CANONR-0267): a child that gives
# itself another agent id still holds the ticket of its pass. An inherited value is always dropped.
function Set-PassLeaseVariable($Environment, [string]$Id, $Reservation) {
    [void]$Environment.Remove('SZA_PASS_LEASE')
    if ($Reservation -and $Reservation.session_id) { $Environment['SZA_PASS_LEASE'] = "${Id}:$($Reservation.session_id)" }
}

# Renews the reservation of a running pass. A child with an id of its own posts nothing under the holder's id, so the
# lease of a working pass would read as quiet and a sibling would sweep it. Only an existing own lease is renewed: one
# the child released, or another session holds, is left alone.
function Update-PassLeaseHeartbeat([string]$Id, [string]$LeaseScript, [string]$LeaseDir, $Reservation) {
    if (-not $Reservation -or -not $Reservation.session_id) { return }
    $prior = $env:SZA_PASS_LEASE
    try {
        $leasePath = Join-Path $LeaseDir "$Id.json"
        if (-not (Test-Path -LiteralPath $leasePath)) { return }
        if ([string](Get-Content -LiteralPath $leasePath -Raw | ConvertFrom-Json).sessionId -ne [string]$Reservation.session_id) { return }
        $env:SZA_PASS_LEASE = "${Id}:$($Reservation.session_id)"
        & $LeaseScript -Verb Claim -Id $Id *> $null
        if ($LASTEXITCODE -ne 0) { Write-Warning "run-spec-queue: could not renew the lease for $Id (exit $LASTEXITCODE)." }
    } catch {
        Write-Warning "run-spec-queue: lease renewal for ${Id} failed - $($_.Exception.Message)"
    } finally {
        $env:SZA_PASS_LEASE = $prior
    }
}

function Release-PassLease([string]$Id, [string]$LeaseScript, $Reservation) {
    if (-not (Test-Path -LiteralPath $LeaseScript)) { return }
    try {
        $releaseArgs = @{ Verb = 'Release'; Id = $Id; Force = $true }
        if ($Reservation.session_id) { $releaseArgs.ExpectedSessionId = [string]$Reservation.session_id }
        if ($Reservation.handoff_path) { $releaseArgs.Handoff = [string]$Reservation.handoff_path }
        & $LeaseScript @releaseArgs *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "run-spec-queue: could not release the lease for $Id (exit $LASTEXITCODE)."
            return
        }
        # Re-render only when a status write left this lease's marker in the plan.
        $planFile = Get-SzaPath 'releaseQueue'
        if ($planFile -and [IO.File]::Exists($planFile) -and
            ([IO.File]::ReadLines($planFile) | Where-Object { $_.StartsWith($Id) -and $_.Contains('[taken') } | Select-Object -First 1)) {
            & pwsh -NoProfile -File (Get-SzaHarnessScript 'spec_catalog/release-queue.ps1') -Reconcile *> $null
            if ($LASTEXITCODE -eq 1) {
                Write-Warning "run-spec-queue: the plan file still shows $Id as taken - run release-queue.ps1 -Reconcile."
            }
        }
    } catch {
        Write-Warning "run-spec-queue: lease cleanup for ${Id} failed - $($_.Exception.Message)"
    }
}
