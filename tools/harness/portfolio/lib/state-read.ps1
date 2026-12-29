# Lean read-only state and process helpers shared by pq status, stop.ps1 and loop.ps1 (CANONR-1479).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. Keeping these helpers out
# of loop.ps1 lets short-lived status reads avoid parsing the full dispatcher loop and agent modules.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1')
}

# Keys of enabled repositories whose shared queue stop file (rule 26, paths.queueStopFile) exists: the owner's `rs`, or
# a release freeze that stopped the queue. It is read before a ticket is offered, because a start has to be refused
# on the owner's stop and not merely survive it: the runner a pass starts clears a shared stop only when a recorded run
# ended after it was written (S4464), and refuses to start - exit 3, nothing launched - when the stop is newer than
# the last run, so offering work there would only burn a launch. Only the shared file counts: an instance's own stop
# file is that instance's.
# A repository whose paths cannot be read is left to the picker, which reports it.
function Get-PqStoppedRepos($Registry) {
    $stopped = [Collections.Generic.List[string]]::new()
    foreach ($r in @($Registry.repos)) {
        if ((Get-PqValue $r 'enabled' $false) -ne $true) { continue }
        try { if ([IO.File]::Exists((Get-PqRepoPaths -RepoPath ([string]$r.path)).StopFile)) { $stopped.Add([string]$r.key) } } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
        catch { }
    }
    return [string[]]@($stopped)
}

function Test-PqProcessAlive([int]$ProcessId, $StartedAt) {
    if ($ProcessId -le 0) { return $false }
    try {
        $pRec = @(Get-SzaFileDoProcesses -ProcessId $ProcessId -Details)
        if ($pRec.Count -eq 0) { return $false }
        if (-not $StartedAt) { return $true }
        if ($pRec[0].ExactStartTime) { return ($pRec[0].StartedAtUtc.ToString('o') -ceq $StartedAt) }
        if ($null -ne $pRec[0].StartedAtUtc) {
            $expectedUtc = [DateTimeOffset]::Parse([string]$StartedAt, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
            return ([Math]::Abs(($pRec[0].StartedAtUtc - $expectedUtc).TotalSeconds) -lt 2)
        }
    }
    catch { }
    return $true
}

# The owners of these files are processes, not agent sessions: the dispatcher lives for the whole run, and the pass it
# started lives for the whole pass, so a process test is the right one here (unlike a lease or a code lock). A repository
# lock also names its pass: a dispatcher ended on its own leaves its runner running, and the repository stays occupied
# until that pass ends too (rule 60).
function Test-PqStateOwner($State) {
    if (Test-PqProcessAlive ([int](Get-PqValue $State 'pid' 0)) (Get-PqValue $State 'startedAt')) { return $true }
    return (Test-PqProcessAlive ([int](Get-PqValue $State 'passPid' 0)) (Get-PqValue $State 'passStartedAt'))
}

# Lock-free readers share ReadWrite|Delete (matching PQShell PortfolioState.vb) so atomic state-file replaces never collide.
function Read-PqTextShared([string]$Path) {
    return (Get-SzaFileDoText -Path $Path -PreserveEol)
}

function Read-PqState([string]$Path) {
    try { return (ConvertFrom-Json -InputObject (Read-PqTextShared $Path) -DateKind String) }
    catch { return $null }
}

# Lean read-only counts from run\cross-audit.json for pq status without loading cross-audit.ps1, loop.ps1 or agents.ps1.
function Get-PqCrossAuditSummaryLite {
    param([string]$Path = '')
    $target = if ($Path) { $Path } else { Get-PqPath -Kind crossAudit }
    $present = [IO.File]::Exists($target) # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $pending = 0
    $skipped = 0
    $skippedNoReviewer = 0
    $skippedFailed = 0
    $skippedReopened = 0
    $capped = 0
    if ($present) {
        $doc = Read-PqState $target
        $rawEntries = if (Test-PqObjectValue $doc) { Get-PqValue $doc 'entries' } else { $null }
        if (Test-PqObjectValue $rawEntries) {
            $values = if ($rawEntries -is [Collections.IDictionary]) { $rawEntries.Values } else { @($rawEntries.PSObject.Properties | ForEach-Object { $_.Value }) }
            foreach ($e in $values) {
                if (-not (Test-PqObjectValue $e)) { continue }
                $st = [string](Get-PqValue $e 'status' '')
                switch -CaseSensitive ($st) {
                    'pending' { $pending++ }
                    'skipped' {
                        $skipped++
                        $why = [string](Get-PqValue $e 'skipReason' '')
                        if ($why -ceq 'noQualifyingReviewer') { $skippedNoReviewer++ }
                        elseif ($why -ceq 'auditFailed') { $skippedFailed++ }
                        elseif ($why -ceq 'reopened') { $skippedReopened++ }
                    }
                    'capped' { $capped++ }
                }
            }
        }
    }
    return [ordered]@{
        present           = $present
        pending           = $pending
        skipped           = $skipped
        skippedNoReviewer = $skippedNoReviewer
        skippedFailed     = $skippedFailed
        skippedReopened   = $skippedReopened
        capped            = $capped
    }
}
