<#
.SYNOPSIS
    Gate: a spec handed on as Verified or BlockNeedUserTest carries a written verdict (S2298, S2367), and one handed
    on as Verified also records an executed check and no open release item (TASK-FLOW 0.48).

.PARAMETER Id
    Ticket id, Sxxxx.

.PARAMETER NewStatus
    The status being entered. With `Verified` the block is also judged for its evidence; without it, or with any
    other value, only its presence is.

.NOTES
    The evidence of a Verified entry (patterns in _audit-evidence.ps1):
      executed check - at least one line matching
          (?i)^(?!\s*(?:(?:\d+\.|[-*+])\s+)?\[ \]).*`[^`]+`.*?\bexit(?:\s+code)?\s*[:=]?\s*0\b
        that is, a command between backticks followed on the same line by `exit 0`, not an unticked list item;
      no open release item - the `**Counts:**` line reads `RELEASE 0` where it names RELEASE, and no line of the
        block starts with the word RELEASE (a line that reads `RELEASE: none` excepted).

    Exit codes:
      0 - the spec carries a non-empty `## Last Audit` block, and for Verified the evidence above.
      1 - the block is absent or empty, or a Verified entry lacks the evidence.
      2 - bad invocation (malformed id, or an id no record carries), or catalog / spec unreadable.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Id,
    [string] $NewStatus
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# Gate for a transition INTO Verified (S2298) or BlockNeedUserTest (S2367).
#
# Contract:
#   - `Verified` means "the audit passed". The audit's verdict lives in exactly one
#     place, the `## Last Audit` block of the spec file: /spec-check writes it, /spec-fix
#     reads it, and no separate audit registry exists. A ticket reaching Verified without
#     that block asserts a result it cannot show - the class CLAUDE.md section 12 forbids.
#   - Measured 2026-09-01 across every live Verified spec: 7 of 129 carry no block at all
#     (S1783, S1872, S2002, S2053, S2197, S2263, S2280). Their spec files attribute the
#     closure to three different paths - /spec-all, /spec-code and no marker at all - so
#     the missing check is not a defect of one command. Assert-ClosingGates is the one
#     point every path passes through, which is why the gate sits there.
#   - `BlockNeedUserTest` joined the gated set in S2367. It hands the work to the owner,
#     which is a claim about coverage as much as Verified is, and measured 2026-09-02 it was
#     made 72 times out of 158 with no block at all. Its verdict is written WITHOUT running
#     /spec-check - see the pre-handoff block in .claude/commands/spec-code.md - because
#     /spec-check would flip the ticket out of the status and delete the probes the pending
#     device test needs (S2324). Same requirement, different writer.
#   - `Implemented` is deliberately NOT gated, unlike the two sibling closing gates:
#     it means "the code is done", and no audit has run by then by definition. Gating it
#     would demand a verdict before the thing that produces one.
#   - The block is found by HEADING TEXT through Get-AuditSectionHeadingPattern in
#     `_research-items.ps1`, shared verbatim with preview.ps1, so this gate's verdict and
#     the operator's `last_audit_present` flag cannot drift apart (the S1621 rule). Live
#     specs number their headings: `## 6. Last Audit` is a real spelling, and a literal
#     '## Last Audit' test reports it as absent.
#   - A heading with no content under it fails too. An empty block is the same absence of
#     evidence as no block, only with a table of contents.
#   - Archived is not reached: Assert-ClosingGates gates only Implemented and Verified.
#
# Exit codes: 0 = the spec carries a non-empty audit block (for Verified, with its evidence). 1 = block absent or
#             empty, or the evidence missing. 2 = bad invocation, or catalog / spec unreadable.

. (Join-Path $PSScriptRoot '_lib.ps1')
. (Join-Path $PSScriptRoot '_audit-evidence.ps1')

if (-not (Test-SzaTicketId $Id)) {
    # -ErrorAction Continue, not a bare Write-Error: _lib.ps1 sets $ErrorActionPreference = 'Stop',
    # under which a bare Write-Error throws and the documented `exit 2` is never reached (S1070).
    Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." -ErrorAction Continue
    exit 2
}

$chkCtx = Get-Variable -Name SzaSpecCheckContext -ValueOnly -ErrorAction Ignore
$useCtx = ($null -ne $chkCtx -and $chkCtx.Id -ceq $Id)
$record = if ($useCtx) { $chkCtx.Record } else { Find-Record -Id $Id }
if (-not $record) {
    Write-Error "No record with id '$Id' in the spec catalog." -ErrorAction Continue
    exit 2
}

$specPath = if ($useCtx) { [string]$chkCtx.SpecPath } else { Resolve-SpecPath -PathRef $record.file }
if (-not $useCtx -and -not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) {
    Write-Error "Spec file not found on disk: $specPath" -ErrorAction Continue
    exit 2
}

$rel = $record.file
$section = @()
if ($useCtx) {
    $section = @(Get-SpecSectionLines -Lines ([string[]]@($chkCtx.Lines)) -HeadingPattern (Get-AuditSectionHeadingPattern))
} else {
    $section = @(Get-SpecSectionLines -Lines @(Get-SzaFileDoTextLines -Path $specPath) -HeadingPattern (Get-AuditSectionHeadingPattern))
}

# A horizontal rule is layout, not a verdict: a block holding only `---` says nothing an
# empty one does not, and specs end sections with one routinely.
$content = @($section | Where-Object {
    $t = $_.Text.Trim()
    $t -and ($t -notmatch '^([-*_])\1{2,}$')
})

if ($section.Count -eq 0 -or $content.Count -eq 0) {
    $reason = if ($section.Count -eq 0) {
        "carries no '## Last Audit' block"
    } else {
        "carries a '## Last Audit' heading with nothing under it"
    }
    Write-Output "FAIL $Id"
    Write-Output ("- {0}: {1}." -f $rel, $reason)
    Write-Output ""
    Write-Output "A ticket is handed on with a verdict, and the verdict lives only in that block."
    Write-Output "Verified says the audit passed; BlockNeedUserTest says the work is ready for the"
    Write-Output "owner to observe. Both claim the result covers the task, and neither can be read"
    Write-Output "back without the block."
    Write-Output "Do one of:"
    Write-Output ("  1. closing the ticket - run the audit that produces it:  /spec-check {0}" -f $Id)
    Write-Output "  2. parking it for a device test - re-read the task from disk and write the block"
    Write-Output "     yourself, mode pre-handoff: coverage per goal, every unobserved criterion as"
    Write-Output "     an unticked '- [ ]' line. Do NOT run /spec-check for this: it would flip the"
    Write-Output "     ticket out of BlockNeedUserTest and delete the probes the device test needs."
    Write-Output "  3. if the re-read shows the work does not cover the task, that is Partial or"
    Write-Output "     Broken with the gap written into the spec - not a handover."
    Write-Output "Implemented, BlockNeedUserTest, and Verified all require a qualifying '## Last Audit' block (TASK-FLOW 0.72)."
    if (-not [string]::IsNullOrWhiteSpace([string](Get-SzaProfileValue 'commands.compileCheck'))) {
        Write-Output ("This repo configures commands.compileCheck: {0}" -f (Get-SzaProfileValue 'commands.compileCheck'))
    }
    Write-Output ""
    exit 1
}

if ($NewStatus -in @('Implemented', 'BlockNeedUserTest', 'Verified')) {
    $formerIds = @()
    if ($record.PSObject.Properties['formerIds'] -and $record.formerIds) {
        $formerIds = @($record.formerIds | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $ticketIdPattern = Get-SzaTicketIdFragment
    $compileCheck = [string](Get-SzaProfileValue 'commands.compileCheck')
    $hasCompileCheck = -not [string]::IsNullOrWhiteSpace($compileCheck)

    $evidenceArgs = @{
        Lines           = @($section | ForEach-Object { $_.Text })
        TicketId        = [string]$record.id
        TicketIdPattern = $ticketIdPattern
        TargetStatus    = $NewStatus
        HasCompileCheck = $hasCompileCheck
    }
    if ($formerIds.Count -gt 0) { $evidenceArgs.FormerIds = $formerIds }
    $evidence = Get-AuditEvidence @evidenceArgs

    if ($evidence.Missing.Count -gt 0) {
        Write-Output "FAIL $Id"
        foreach ($m in $evidence.Missing) { Write-Output ("- {0}: {1}." -f $rel, $m) }
        if ($evidence.IgnoredBareExistence -gt 0 -or $evidence.IgnoredBorrowed -gt 0) {
            foreach ($item in $section) {
                if ($item.Text -cmatch $script:SzaExecutedCheckPattern) {
                    $cmd = $Matches[1]
                    if (Test-AuditBareExistenceCommand -Command $cmd) {
                        Write-Output ("  ignored (bare existence): {0}" -f $item.Text.Trim())
                    }
                    elseif (Test-AuditBorrowedTicketLine -Line $item.Text -TicketId ([string]$record.id) -FormerIds $formerIds -TicketIdPattern $ticketIdPattern) {
                        Write-Output ("  ignored (borrowed ticket): {0}" -f $item.Text.Trim())
                    }
                }
            }
        }
        Write-Output ""
        if ($NewStatus -eq 'Verified') {
            Write-Output "Verified says a check ran and none is left to run (TASK-FLOW 0.48 / 0.72)."
            Write-Output ("Set the ticket to Implemented and report it as 'Implemented (unrun checks: {0})'." -f $evidence.Unrun)
            Write-Output "Verified is entered after the audit block records each executed check on its own line,"
            Write-Output "for example:  - ``<command>`` - exit 0"
            Write-Output "and its Counts line reads RELEASE 0. Never write a line for a command that did not run."
        }
        else {
            Write-Output ("{0} requires at least one executed check (PASS >= 1) or a concrete 'No fast check applies: <reason>' line (TASK-FLOW 0.72)." -f $NewStatus)
            Write-Output "Record the check on its own line, for example:  - ``<command>`` - exit 0"
            if ($hasCompileCheck) {
                Write-Output ("This repo configures commands.compileCheck: {0} (5-second excuses are not accepted)." -f $compileCheck)
            }
        }
        exit 1
    }
}

Write-Output "PASS $Id"
Write-Output ("Audit block present: {0} content line(s)." -f $content.Count)
exit 0
