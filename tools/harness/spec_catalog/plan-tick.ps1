<#
.SYNOPSIS
    Batch state writer for tactical-plan steps (S1596).

.DESCRIPTION
    Executing a tactical plan used to cost one markdown edit per state change, on two surfaces:
    the step's inline marker in the phase file and the counters in INDEX.md. Measured over
    2026-08-05..11 that was 1 437 of 2 358 plan-file edits - about 61%, one turn each. This
    script moves an explicit list of steps in one operation.

    A step block may hold one line starting `**Check:**` with one command in backticks.
    On -State Done, every listed step's check is run from the project root via
    `pwsh -NoProfile -Command` with a 5-second ceiling before any write. A non-zero exit
    or timeout writes nothing and exits 1.

    THERE IS NO WHOLE-PHASE FORM, and that is a safety property, not an omission. The cost of
    marking one unfinished step done exceeds the cost of the edits a short form would save, and
    the explicit list is also the execution trace: a process audit reads the transcript, and an
    invocation carrying ticket, phase and step numbers proves which steps were executed, where
    the hand edit it replaces only proved that some plan file changed.

    Every state is reversible through the same parameter, so a wrong batch is undone the way it
    was made.

.PARAMETER Id
    Ticket id, Sxxxx. Its plan folder is PLAN/<Id>_<slug>/.

.PARAMETER Phase
    Phase number, one or two digits. Selects PLAN/<Id>_<slug>/PHASE_<Phase>__*.md in the folder
    layout, or the `# Phase <Phase>` block inside PLAN/<Id>_<slug>.md in the compact layout, where
    the Simple path writes the phase into the strategic file itself (S2666). Both layouts get the
    same states, the same counters and the same Step Log; only the folder layout has an INDEX.md.
    Optional when the strategic spec holds a `## <N>. Tactical Plan` (or `## Tactical Plan`)
    section with `- [ ] **Step N: ..**` or plain GFM checkbox bullets.

.PARAMETER Steps
    Comma-separated step numbers. Either bare (3,4,5) or fully qualified (02.3,02.4).
    A number with no matching step in the phase file is an error, never a silent no-op.

.PARAMETER State
    NotDone     -> `[ ]` not done
    InProgress  -> `[~]` in progress
    Done        -> `[x]` done
    Manual      -> `[manual - deferred]` <note>

.PARAMETER Note
    Trailing prose for the marker. On Done it replaces any existing trailing prose; without it
    existing prose is preserved. On Manual it is the body of the marker and is required.

.PARAMETER Log
    Text for the Step Log entry written when a step moves to Done. Defaults to -Note, then to a
    generated line. Separate from -Note because the marker carries a short clause and the log
    carries the account of the run; one parameter serving both forced a paragraph into the marker.

.PARAMETER Checkbox
    Comma-separated label fragments naming ordinary GFM bullets (- [ ] / - [x], plus [~] and
    [manual - deferred] in a compact Tactical Plan section) to flip. Mutually exclusive with -Steps.
    A fragment matching no bullet, or more than one, is an error naming the candidates - a guess
    here would tick the wrong gate silently. In a compact Tactical Plan section, -State Done also
    runs any `**Check:**` command attached to the matched bullet before writing.
    The separator is a comma, so a fragment may not contain one; pick a comma-free substring
    of the bullet instead.

.PARAMETER Target
    Which file the -Checkbox fragments are matched in: Phase (default) or Index.

.PARAMETER Json
    Emit a machine-readable summary instead of console lines.

.PARAMETER Reconcile
    Permit a requested step rewrite to repair a stale INDEX.md step counter from the phase file's
    markers first. Without this explicit switch, a counter disagreement still exits 3 untouched.

.EXAMPLE
    pwsh -NoProfile -File scripts/spec_catalog/plan-tick.ps1 -Id S1596 -Phase 02 -Steps 3,4,5 -State Done
    Marks steps 02.3, 02.4 and 02.5 done in one call.

.EXAMPLE
    pwsh -NoProfile -File scripts/spec_catalog/plan-tick.ps1 -Id S1596 -Phase 02 -Steps 3,4,5 -State NotDone
    Undoes the batch above.

.EXIT CODES
    0 - every listed step was rewritten.
    1 - a listed step was not found, a step's **Check:** failed or timed out, or a file could not be written.
    2 - usage error, or neither layout holds the requested phase.
    3 - INDEX.md and the phase file disagreed before the write; nothing was written at all.
    4 - a -Checkbox fragment matched no bullet, or matched more than one.
#>
[CmdletBinding(PositionalBinding = $false, DefaultParameterSetName = 'Steps')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Checkbox')][Parameter(Mandatory = $true, ParameterSetName = 'Steps')][Parameter(ParameterSetName = 'Help')]
    [ValidatePattern('^[A-Za-z][A-Za-z0-9-]*\d{2,}$')]   # the shape only; the profile's grammar is checked after it loads
    [string]$Id,

    [Parameter(Mandatory = $false, ParameterSetName = 'Steps')]
    [Parameter(Mandatory = $false, ParameterSetName = 'Checkbox')]
    [ValidatePattern('^\d{1,2}$')]
    [string]$Phase,

    [Parameter(Mandatory = $true, ParameterSetName = 'Steps')]
    [string]$Steps,

    [Parameter(Mandatory = $true, ParameterSetName = 'Checkbox')]
    [string]$Checkbox,

    [Parameter(ParameterSetName = 'Checkbox')]
    [ValidateSet('Phase', 'Index')]
    [string]$Target = 'Phase',

    [Parameter(Mandatory = $true, ParameterSetName = 'Checkbox')][Parameter(Mandatory = $true, ParameterSetName = 'Steps')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('NotDone', 'InProgress', 'Done', 'Manual')]
    [string]$State,

    [string]$Note = '',

    [string]$Log = '',

    [switch]$Json,

    [switch]$Reconcile,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')

# CANONR-1567: while the write mode of this project is `program`, the resident ticket program ticks the plan (this same
# script, in its warm process, step checks included). No answer or any error: the code below runs as before.
$programAnswer = $null
try {
    . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
    $programAnswer = Get-SzaProgramScript -Harness (Split-Path -Parent $PSScriptRoot) -Name 'plan-tick' -Bound $PSBoundParameters
} catch { $programAnswer = $null }
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

# The warm process of the program loads libraries that turn strict mode on; a run of its own has none.
Set-StrictMode -Off

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
if (-not (Test-SzaTicketId $Id)) { Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))."; exit 2 }

$ErrorActionPreference = 'Stop'

$root = (Get-SzaProjectRoot)
# -Checkbox -Target Index needs no phase, so this must survive an absent -Phase.
$phaseNumber = if ([string]::IsNullOrWhiteSpace($Phase)) { '' } else { '{0:d2}' -f [int]$Phase }

if ($State -eq 'Manual' -and [string]::IsNullOrWhiteSpace($Note)) {
    Write-Error 'plan-tick: -State Manual requires -Note describing what is deferred and why.' -ErrorAction Continue
    exit 2
}

# S0084 / TASK-FLOW rule 70: where the ticket's plan lives is not a fixed directory. A ticket entering Implemented,
# Verified or BlockNeedUserTest takes its spec file and folder into paths.specArchiveDir, and a tick of its steps still
# has to find them (a literal `PLAN` plus a glob exited 2 "nothing to tick" for exactly those tickets). The ledger row's
# `file` names the directory first; paths.specsDir and paths.specArchiveDir
# follow for a ticket with no row. The first directory that holds either shape wins, so the folder and the compact file
# of one ticket are never taken from two places.
$planFolder = $null
$compactFile = $null
foreach ($planHome in @(Get-SzaSpecHomes -FileRef (Get-SzaLedgerFileRef -Id $Id -RepoRoot $root) -RepoRoot $root)) {
    $planFolderPath = Get-SzaFileDoChildDirectories -Path $planHome -Filter "$($Id)_*" |
        Select-Object -First 1
    $planFolder = if ($planFolderPath) { [System.IO.DirectoryInfo]::new($planFolderPath) } else { $null }
    $compactFile = Get-SzaFileDoChildFiles -Path $planHome -Filter "$($Id)_*.md" |
        Select-Object -First 1
    if ($planFolder -or $compactFile) { break }
}
# S2666: the compact layout is the majority shape, not an edge case - 123 of the strategic files in
# PLAN/ carry their steps inline rather than in a tactical folder, because the Simple path writes
# them there. Resolving the folder alone made every one of those tickets unreachable through the
# documented tool, so a session either hand-edited the very markers this script exists to keep in
# step, or the ticket stalled. The strategic file is a SECOND surface, not a fallback for a missing
# folder: a compact ticket may legitimately own a folder holding only research/ and evidence/.
# (Both shapes are looked up in the loop above, in the same directory.)
if (-not $planFolder -and -not $compactFile) {
    $specsDir = Get-SzaPath 'specsDir' -Relative
    Write-Error "plan-tick: neither $specsDir/$($Id)_<slug>/ nor $specsDir/$($Id)_<slug>.md exists (nor in the archive directory) - nothing to tick." -ErrorAction Continue
    exit 2
}

function Resolve-PhaseSurface {
    <#
        Returns the file a phase lives in, plus the half-open line range that phase owns.

        Folder layout: the range is the whole file, so every pass below behaves exactly as it did
        before this function existed. Compact layout: the range runs from `# Phase <NN>` to the next
        level-1 heading or end of file, and the bound is load-bearing rather than tidy - a compact
        file holds the strategic sections AND, for a multi-phase ticket, its sibling phases, so an
        unbounded scan would count another phase's markers into this phase's **Steps done:** and
        rewrite that phase's header from this phase's tick.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][object]$Folder,
        [Parameter(Mandatory)][AllowNull()][object]$Compact,
        [Parameter(Mandatory)][string]$PhaseNumber
    )
    if ($Folder) {
        $folderCandidate = Get-SzaFileDoChildFiles -Path $Folder.FullName -Filter "PHASE_$($PhaseNumber)__*.md" |
            Select-Object -First 1
        if ($folderCandidate) {
            $folderBody = Get-SzaFileDoTextLines -Path $folderCandidate.FullName
            return [PSCustomObject]@{
                Path  = $folderCandidate.FullName
                Shape = 'phase-file'
                Start = 0
                End   = $folderBody.Length
                Lines = $folderBody
            }
        }
    }
    if ($Compact) {
        $compactBody = Get-SzaFileDoTextLines -Path $Compact.FullName
        # `0*1` rather than the padded string: a plan may write `# Phase 1` or `# Phase 01` and both
        # name the same phase, while the negative lookahead keeps phase 1 from matching phase 12.
        $headingPattern = "^#\s+Phase\s+0*$([int]$PhaseNumber)(?!\d)"
        $compactStart = -1
        for ($scan = 0; $scan -lt $compactBody.Length; $scan++) {
            if ($compactBody[$scan] -match $headingPattern) { $compactStart = $scan; break }
        }
        if ($compactStart -ge 0) {
            $compactEnd = $compactBody.Length
            for ($scan = $compactStart + 1; $scan -lt $compactBody.Length; $scan++) {
                if ($compactBody[$scan] -match '^#\s') { $compactEnd = $scan; break }
            }
            return [PSCustomObject]@{
                Path  = $Compact.FullName
                Shape = 'compact'
                Start = $compactStart
                End   = $compactEnd
                Lines = $compactBody
            }
        }
    }
    return $null
}

function Resolve-CompactPlanSurface {
    <#
        Returns the `## <N>. Tactical Plan` (or `## Tactical Plan`) section inside a compact spec
        file, skipping fenced code blocks. The range runs to the next heading of equal or higher
        level (or EOF), so `###` subsections stay inside the plan while `## Last Audit`,
        `## Release note`, or a later `##` section closes it.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()][object]$Compact
    )
    if (-not $Compact) { return $null }
    $compactBody = Get-SzaFileDoTextLines -Path $Compact.FullName
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    $planStart = -1
    $planLevel = 0
    for ($scan = 0; $scan -lt $compactBody.Length; $scan++) {
        $line = $compactBody[$scan]
        $trimmed = $line.Trim()
        if ($inFence) {
            if ($trimmed -match ('^{0}{{{1},}}\s*$' -f [regex]::Escape($fenceChar), $fenceLen)) {
                $inFence = $false; $fenceChar = ''; $fenceLen = 0
            }
            continue
        }
        if ($trimmed -match '^(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); $fenceLen = $Matches[1].Length
            continue
        }
        if ($line -match '^(#{2,6})\s+(.+?)\s*$') {
            $level = $Matches[1].Length
            $heading = $Matches[2].Trim()
            if ($planStart -ge 0) {
                if ($level -le $planLevel) {
                    return [PSCustomObject]@{
                        Path  = $Compact.FullName
                        Shape = 'compact-plan'
                        Start = $planStart
                        End   = $scan
                        Lines = $compactBody
                    }
                }
            } elseif ($heading -match '^(?:\d+\.?\s+)?Tactical\s+Plan\b') {
                $planStart = $scan
                $planLevel = $level
            }
        } elseif ($planStart -ge 0 -and $line -match '^#\s') {
            return [PSCustomObject]@{
                Path  = $Compact.FullName
                Shape = 'compact-plan'
                Start = $planStart
                End   = $scan
                Lines = $compactBody
            }
        }
    }
    if ($planStart -ge 0) {
        return [PSCustomObject]@{
            Path  = $Compact.FullName
            Shape = 'compact-plan'
            Start = $planStart
            End   = $compactBody.Length
            Lines = $compactBody
        }
    }
    return $null
}

function Get-PlanFormHint {
    <#
        The whole accepted plan form plus the step ids the ticket really has, appended to every
        "cannot find the plan or the step" refusal so one refusal is enough to fix the call.
    #>
    param($Compact, $Folder)
    $files = @()
    if ($Compact) { $files += $Compact.FullName }
    if ($Folder) { $files += @(Get-ChildItem -LiteralPath $Folder.FullName -Filter 'PHASE_*.md' -File | ForEach-Object { $_.FullName }) }
    $found = @(foreach ($file in $files) {
            $ids = @(foreach ($line in [System.IO.File]::ReadAllLines($file)) {
                    if ($line -match '^(?:###\s+|\s*-\s*\[(?:[ xX~]|manual\s*-\s*deferred)\]\s*\*{0,2})Step\s+(\d{1,3}(?:\.\d{1,3})?[a-z]?)(?![\w.])') { $Matches[1] }
                })
            if ($ids.Count) { "$(Split-Path -Leaf $file): $($ids -join ', ')" }
        })
    $foundText = if ($found.Count) { $found -join '; ' } else { 'none' }
    return @(
        ''
        'Accepted forms:'
        '  in the ticket file (no -Phase):'
        '    ## Tactical Plan'
        '    - [ ] **Step 1: <title>**'
        '      **Check:** `<command>`        (optional)'
        '    tick: -Steps 1,2 -State Done   (plain bullets without Step N: -Checkbox "<label fragment>")'
        '  in PHASE_<NN>__*.md, or under ''# Phase <NN>'' in the ticket file:'
        '    ### Step 01.1 - <title>'
        '    **Status:** `[ ]` not done'
        '    tick: -Phase 01 -Steps 1 -State Done'
        "Step ids found: $foundText"
    ) -join "`n"
}

function Get-BulletStepCheck {
    <#
        Extracts the first `**Check:** \`<cmd>\`` line belonging to a compact Tactical Plan bullet
        at BulletIndex, stopping before the next checkbox bullet, heading, or horizontal rule and
        ignoring fenced code blocks.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()][string[]]$Lines,
        [Parameter(Mandatory)][int]$BulletIndex,
        [Parameter(Mandatory)][int]$End
    )
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    for ($j = $BulletIndex + 1; $j -lt $End; $j++) {
        $line = $Lines[$j]
        $trimmed = $line.Trim()
        if ($inFence) {
            if ($trimmed -match ('^{0}{{{1},}}\s*$' -f [regex]::Escape($fenceChar), $fenceLen)) {
                $inFence = $false; $fenceChar = ''; $fenceLen = 0
            }
            continue
        }
        if ($trimmed -match '^(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); $fenceLen = $Matches[1].Length
            continue
        }
        if ($line -match '^#{1,6}\s' -or $line -match '^---\s*$') { break }
        if ($line -match '^\s*(?:[-*+]|\d+\.)\s*\[(?:[ xX~]|manual\s*-\s*deferred)\]') { break }
        if ($line -match '^\s*(?:[-*+]\s+)?\*\*Check:\*\*\s*`([^`]+)`') {
            return $Matches[1].Trim()
        }
    }
    return $null
}

function Invoke-PlanStepCheck {
    <#
        Runs a step's `**Check:**` command from the project root with a 5-second ceiling. Returns
        $true on exit 0; writes the failure or timeout diagnostic and returns $false otherwise.
    #>
    param(
        [Parameter(Mandatory)][string]$StepId,
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string]$WorkingDir
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'pwsh'
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-Command')
    $psi.ArgumentList.Add($Command)
    $psi.WorkingDirectory = $WorkingDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $finished = $proc.WaitForExit(5000)

    if (-not $finished) {
        try { $proc.Kill($true) } catch { try { $proc.Kill() } catch {} }
        $proc.WaitForExit(1000) | Out-Null
        $outText = if ($stdoutTask.IsCompleted) { $stdoutTask.Result } else { '' }
        $errText = if ($stderrTask.IsCompleted) { $stderrTask.Result } else { '' }
        $combined = (($outText, $errText) -join "`n").Trim()
        $tailLines = if ($combined) { @($combined -split '\r?\n' | Where-Object { $_ -ne '' }) } else { @() }
        if ($tailLines.Count -gt 5) { $tailLines = $tailLines[($tailLines.Count - 5)..($tailLines.Count - 1)] }
        $tailText = if ($tailLines.Count -gt 0) { $tailLines -join "`n" } else { '(no output)' }
        Write-Error "plan-tick: check for step $StepId timed out after 5s: ``$Command```n$tailText`nNothing was written." -ErrorAction Continue
        return $false
    }

    $proc.WaitForExit()
    $outText = $stdoutTask.GetAwaiter().GetResult()
    $errText = $stderrTask.GetAwaiter().GetResult()
    if ($proc.ExitCode -ne 0) {
        $combined = (($outText, $errText) -join "`n").Trim()
        $tailLines = if ($combined) { @($combined -split '\r?\n' | Where-Object { $_ -ne '' }) } else { @() }
        if ($tailLines.Count -gt 5) { $tailLines = $tailLines[($tailLines.Count - 5)..($tailLines.Count - 1)] }
        $tailText = if ($tailLines.Count -gt 0) { $tailLines -join "`n" } else { '(no output)' }
        Write-Error "plan-tick: check for step $StepId failed (exit $($proc.ExitCode)): ``$Command```n$tailText`nNothing was written." -ErrorAction Continue
        return $false
    }
    return $true
}

if ($PSCmdlet.ParameterSetName -eq 'Checkbox') {
    if ($Reconcile) {
        Write-Error 'plan-tick: -Reconcile applies only to -Steps because a checkbox has no phase-step counter.' -ErrorAction Continue
        exit 2
    }

    $boxSurface = $null
    if ($Target -eq 'Index') {
        if ($planFolder) {
            $indexCandidate = Join-Path $planFolder.FullName 'INDEX.md'
            if (Test-SzaFileDoPath -Path $indexCandidate) {
                $indexBody = Get-SzaFileDoTextLines -Path $indexCandidate
                $boxSurface = [PSCustomObject]@{
                    Path  = $indexCandidate
                    Shape = 'index'
                    Start = 0
                    End   = $indexBody.Length
                    Lines = $indexBody
                }
            }
        }
        if (-not $boxSurface) {
            # A compact ticket has no INDEX.md by construction. Matching nothing would read as "the
            # fragment was wrong" and send the caller hunting for a typo in their own text.
            Write-Error "plan-tick: -Target Index needs $(Get-SzaPath 'specsDir' -Relative)/$($Id)_<slug>/INDEX.md and this ticket has none - a compact spec keeps its gates in the phase block, so use -Target Phase." -ErrorAction Continue
            exit 2
        }
    } elseif ($PSBoundParameters.ContainsKey('Phase')) {
        $boxSurface = Resolve-PhaseSurface -Folder $planFolder -Compact $compactFile -PhaseNumber $phaseNumber
        if (-not $boxSurface) {
            Write-Error "plan-tick: no phase $phaseNumber to match -Checkbox against - looked for PHASE_$($phaseNumber)__*.md and for a '# Phase $phaseNumber' block in $($Id)_<slug>.md.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
            exit 2
        }
    } else {
        $boxSurface = Resolve-CompactPlanSurface -Compact $compactFile
        if (-not $boxSurface) {
            Write-Error "plan-tick: -Checkbox -Target Phase needs -Phase when $($Id)_<slug>.md has no '## ... Tactical Plan' section.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
            exit 2
        }
    }

    $isCompactPlanBox = ($boxSurface.Shape -eq 'compact-plan')
    if ($isCompactPlanBox) {
        if ($State -notin @('NotDone', 'InProgress', 'Done')) {
            Write-Error "plan-tick: -Checkbox in a compact Tactical Plan supports -State NotDone, InProgress, or Done only; use -Steps for '$State'." -ErrorAction Continue
            exit 2
        }
    } elseif ($State -notin @('NotDone', 'Done')) {
        Write-Error "plan-tick: -Checkbox supports -State NotDone or Done only; a GFM bullet has no '$State' form." -ErrorAction Continue
        exit 2
    }

    $boxFile = $boxSurface.Path
    $boxLines = $boxSurface.Lines
    $boxMark = switch ($State) {
        'Done' { 'x' }
        'InProgress' { '~' }
        default { ' ' }
    }
    $boxMatchPattern = if ($isCompactPlanBox) { '^\s*-\s*\[(?:[ xX~]|manual\s*-\s*deferred)\]\s*(.*)$' } else { '^\s*-\s*\[[ xX]\]\s*(.*)$' }
    $boxReplacePattern = if ($isCompactPlanBox) { '^(\s*-\s*)\[(?:[ xX~]|manual\s*-\s*deferred)\]' } else { '^(\s*-\s*)\[[ xX]\]' }
    $matchesToFlip = New-Object System.Collections.Generic.List[object]

    foreach ($rawFragment in ($Checkbox -split ',')) {
        $fragment = $rawFragment.Trim()
        if (-not $fragment) { continue }
        # Literal substring, NOT -like: a -like pattern reads backticks as escapes and brackets
        # as character classes, and plan files are made of `code spans` and [links]. A fragment
        # lifted straight out of the document would silently match nothing.
        $hits = @()
        $inFence = $false
        $fenceChar = ''
        $fenceLen = 0
        for ($i = $boxSurface.Start; $i -lt $boxSurface.End; $i++) {
            if ($isCompactPlanBox) {
                $trimmed = $boxLines[$i].Trim()
                if ($inFence) {
                    if ($trimmed -match ('^{0}{{{1},}}\s*$' -f [regex]::Escape($fenceChar), $fenceLen)) {
                        $inFence = $false; $fenceChar = ''; $fenceLen = 0
                    }
                    continue
                }
                if ($trimmed -match '^(`{3,}|~{3,})') {
                    $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); $fenceLen = $Matches[1].Length
                    continue
                }
            }
            if ($boxLines[$i] -match $boxMatchPattern) {
                $label = $Matches[1]
                if ($label.IndexOf($fragment, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $hits += $i
                }
            }
        }
        if ($hits.Count -ne 1) {
            $detail = if ($hits.Count -eq 0) { 'no bullet matched' } else { "matched $($hits.Count): " + (($hits | ForEach-Object { "line $($_ + 1)" }) -join ', ') }
            Write-Error "plan-tick: -Checkbox fragment '$fragment' is ambiguous - $detail. Nothing was written." -ErrorAction Continue
            exit 4
        }
        $matchesToFlip.Add([PSCustomObject]@{ fragment = $fragment; index = $hits[0] })
    }

    if ($State -eq 'Done' -and $isCompactPlanBox) {
        $checkedIndices = @{}
        foreach ($entry in $matchesToFlip) {
            if ($checkedIndices.ContainsKey($entry.index)) { continue }
            $checkedIndices[$entry.index] = $true
            $cmd = Get-BulletStepCheck -Lines $boxLines -BulletIndex $entry.index -End $boxSurface.End
            if ($cmd -and -not (Invoke-PlanStepCheck -StepId ("line $($entry.index + 1)") -Command $cmd -WorkingDir $root)) {
                exit 1
            }
        }
    }

    $flipped = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $matchesToFlip) {
        $line = $boxLines[$entry.index]
        $boxLines[$entry.index] = $line -replace $boxReplacePattern, "`${1}[$boxMark]"
        $flipped.Add([PSCustomObject]@{ fragment = $entry.fragment; line = $entry.index + 1; after = $boxLines[$entry.index].Trim() })
    }

    try {
        $boxRaw = Get-SzaFileDoText -Path $boxFile -PreserveEol
        $boxNewline = if ($boxRaw -match "`r`n") { "`r`n" } else { "`n" }
        $boxTail = if ($boxRaw.EndsWith("`n")) { $boxNewline } else { '' }
        Set-SzaFileDoText -Path $boxFile -Content (($boxLines -join $boxNewline) + $boxTail) -Replace
    } catch {
        Write-Error "plan-tick: could not write $(Split-Path -Leaf $boxFile): $($_.Exception.Message)" -ErrorAction Continue
        exit 1
    }

    $boxResult = [ordered]@{
        id      = $Id
        target  = $Target
        shape   = $boxSurface.Shape
        file    = (Split-Path -Leaf $boxFile)
        state   = $State
        flipped = @($flipped | ForEach-Object { $_.fragment })
        changed = $flipped.Count
    }
    if ($Json) {
        [PSCustomObject]$boxResult | ConvertTo-Json -Compress -Depth 4
    } else {
        $boxHeading = if ($isCompactPlanBox) { 'compact-plan' } else { $Target }
        Write-Host "plan-tick $Id $boxHeading checkbox -> $State" -ForegroundColor Cyan
        foreach ($entry in $flipped) {
            Write-Host ("  line {0,-5} {1}" -f $entry.line, $entry.after) -ForegroundColor DarkGray
        }
    }
    exit 0
}

$hasPhase = $PSBoundParameters.ContainsKey('Phase')
$surface = if ($hasPhase) {
    Resolve-PhaseSurface -Folder $planFolder -Compact $compactFile -PhaseNumber $phaseNumber
} else {
    if ($Reconcile) {
        Write-Error 'plan-tick: -Reconcile applies only to -Phase with an INDEX.md.' -ErrorAction Continue
        exit 2
    }
    Resolve-CompactPlanSurface -Compact $compactFile
}
if (-not $surface) {
    if ($hasPhase) {
        $folderName = if ($planFolder) { $planFolder.Name } else { "$($Id)_<slug>/" }
        $compactName = if ($compactFile) { $compactFile.Name } else { "$($Id)_<slug>.md" }
        Write-Error "plan-tick: no phase $phaseNumber - looked for PHASE_$($phaseNumber)__*.md in $folderName and for a '# Phase $phaseNumber' block in $compactName.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
    } else {
        $compactName = if ($compactFile) { $compactFile.Name } else { "$($Id)_<slug>.md" }
        Write-Error "plan-tick: -Steps needs -Phase when $compactName has no '## ... Tactical Plan' section.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
    }
    exit 2
}
$isCompactPlan = ($surface.Shape -eq 'compact-plan')
$phaseFileName = Split-Path -Leaf $surface.Path
$blockStart = $surface.Start
$blockEnd = $surface.End

# Step ids arrive either bare (3) or qualified (02.3). Both normalise to <phase>.<n> in phase
# layouts; in compact-plan layouts bare ids stay <n> (matching `**Step N**`) and dotted ids
# normalise to <p>.<n> (matching `**Step P.N**`).
$requested = New-Object System.Collections.Generic.List[string]
foreach ($token in ($Steps -split ',')) {
    $trimmed = $token.Trim()
    if (-not $trimmed) { continue }
    # The optional letter suffix is a real step id: a plan that inserts work between two already
    # ticked steps numbers it 4a rather than renumbering everything after it.
    if ($trimmed -match '^(\d{1,2})\.(\d{1,3})([a-z]?)$') {
        $tokenPhase = '{0:d2}' -f [int]$Matches[1]
        if (-not $isCompactPlan -and $tokenPhase -ne $phaseNumber) {
            Write-Error "plan-tick: step '$trimmed' names phase $tokenPhase but -Phase is $phaseNumber." -ErrorAction Continue
            exit 2
        }
        $requested.Add("$tokenPhase.$([int]$Matches[2])$($Matches[3])")
    } elseif ($trimmed -match '^(\d{1,3})([a-z]?)$') {
        if ($isCompactPlan) {
            $requested.Add("$([int]$Matches[1])$($Matches[2])")
        } else {
            $requested.Add("$phaseNumber.$([int]$Matches[1])$($Matches[2])")
        }
    } else {
        Write-Error "plan-tick: '$trimmed' is not a step number." -ErrorAction Continue
        exit 2
    }
}
if ($requested.Count -eq 0) {
    Write-Error 'plan-tick: -Steps listed no step numbers.' -ErrorAction Continue
    exit 2
}

function Get-MarkerText {
    param(
        [Parameter(Mandatory)][string]$TargetState,
        [string]$Trailing = ''
    )
    switch ($TargetState) {
        'NotDone' { return '**Status:** `[ ]` not done' }
        'InProgress' { return '**Status:** `[~]` in progress' }
        'Manual' { return "**Status:** ``[manual - deferred]`` $Trailing" }
        default {
            if ($Trailing) { return "**Status:** ``[x]`` done - $Trailing" }
            return '**Status:** `[x]` done'
        }
    }
}

$lines = $surface.Lines

# Map every step heading (phase layout) or step checkbox bullet (compact-plan layout) to its
# line index and optional `**Check:**` command.
$markerIndexByStep = @{}
$checkByStep = @{}
if ($isCompactPlan) {
    $inFence = $false
    $fenceChar = ''
    $fenceLen = 0
    for ($i = $blockStart; $i -lt $blockEnd; $i++) {
        $line = $lines[$i]
        $trimmed = $line.Trim()
        if ($inFence) {
            if ($trimmed -match ('^{0}{{{1},}}\s*$' -f [regex]::Escape($fenceChar), $fenceLen)) {
                $inFence = $false; $fenceChar = ''; $fenceLen = 0
            }
            continue
        }
        if ($trimmed -match '^(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); $fenceLen = $Matches[1].Length
            continue
        }
        $stepKey = $null
        if ($line -match '^\s*-\s*\[(?:[ xX~]|manual\s*-\s*deferred)\]\s*\*{0,2}Step\s+(\d{1,2})\.(\d{1,3})([a-z]?)(?![\w.])') {
            $stepKey = "$('{0:d2}' -f [int]$Matches[1]).$([int]$Matches[2])$($Matches[3])"
        } elseif ($line -match '^\s*-\s*\[(?:[ xX~]|manual\s*-\s*deferred)\]\s*\*{0,2}Step\s+(\d{1,3})([a-z]?)(?![\w.])') {
            $stepKey = "$([int]$Matches[1])$($Matches[2])"
        }
        if (-not $stepKey) { continue }
        if ($markerIndexByStep.ContainsKey($stepKey)) {
            $prevLine = $markerIndexByStep[$stepKey] + 1
            Write-Error "plan-tick: duplicate step marker '$stepKey' in $phaseFileName (lines $prevLine and $($i + 1)) - nothing was written." -ErrorAction Continue
            exit 1
        }
        $markerIndexByStep[$stepKey] = $i
        $cmd = Get-BulletStepCheck -Lines $lines -BulletIndex $i -End $blockEnd
        if ($cmd) { $checkByStep[$stepKey] = $cmd }
    }
} else {
    $currentStep = $null
    for ($i = $blockStart; $i -lt $blockEnd; $i++) {
        $line = $lines[$i]
        if ($line -match '^###\s+Step\s+(\d{1,2})\.(\d{1,3})([a-z]?)(?![\w.])') {
            $currentStep = "$('{0:d2}' -f [int]$Matches[1]).$([int]$Matches[2])$($Matches[3])"
            continue
        }
        if ($line -match '^##\s') { $currentStep = $null; continue }
        if ($currentStep -and $line -match '^\*\*Status:\*\*' -and -not $markerIndexByStep.ContainsKey($currentStep)) {
            $markerIndexByStep[$currentStep] = $i
        }
        if ($currentStep -and $line -match '^\*\*Check:\*\*\s*`([^`]+)`' -and -not $checkByStep.ContainsKey($currentStep)) {
            $checkByStep[$currentStep] = $Matches[1].Trim()
        }
    }
}

$missing = @($requested | Where-Object { -not $markerIndexByStep.ContainsKey($_) })
if ($missing.Count -gt 0) {
    if ($isCompactPlan) {
        Write-Error "plan-tick: no step marker for $($missing -join ', ') in $phaseFileName (compact Tactical Plan expects '- [ ] **Step N: ..**' bullets; use -Checkbox for plain bullets) - nothing was written.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
    } else {
        Write-Error "plan-tick: no step marker for $($missing -join ', ') in $phaseFileName - nothing was written.$(Get-PlanFormHint $compactFile $planFolder)" -ErrorAction Continue
    }
    exit 1
}

if ($State -eq 'Done') {
    foreach ($stepId in $requested) {
        if (-not $checkByStep.ContainsKey($stepId)) { continue }
        if (-not (Invoke-PlanStepCheck -StepId $stepId -Command $checkByStep[$stepId] -WorkingDir $root)) {
            exit 1
        }
    }
}

function Measure-DoneMarkers {
    # AllowEmptyString is load-bearing: a markdown file is mostly blank lines, and a mandatory
    # [string[]] rejects an array containing one.
    param(
        [Parameter(Mandatory)][AllowEmptyString()][AllowEmptyCollection()][string[]]$Body,
        [Parameter(Mandatory)][hashtable]$MarkerMap,
        [switch]$BulletMode
    )
    $done = 0
    $pattern = if ($BulletMode) { '^\s*-\s*\[[xX]\]' } else { '^\*\*Status:\*\*\s*`\[x\]`' }
    foreach ($index in $MarkerMap.Values) {
        if ($Body[$index] -match $pattern) { $done++ }
    }
    return $done
}

$totalSteps = $markerIndexByStep.Count
$doneBefore = Measure-DoneMarkers -Body $lines -MarkerMap $markerIndexByStep -BulletMode:$isCompactPlan

# The index is checked BEFORE anything is written. Reporting a divergence after half the write
# has landed would be a report about damage this script had just done.
# A compact ticket has no INDEX.md, so the divergence check and its exit 3 simply do not apply -
# there is no second surface to disagree with the phase block.
$indexFile = if ($planFolder -and -not $isCompactPlan) { Join-Path $planFolder.FullName 'INDEX.md' } else { $null }
$indexLines = $null
$indexRowNumber = -1
$reconciledIndex = $false
if ($indexFile -and (Test-SzaFileDoPath -Path $indexFile)) {
    $indexLines = Get-SzaFileDoTextLines -Path $indexFile
    for ($i = 0; $i -lt $indexLines.Length; $i++) {
        $cells = $indexLines[$i] -split '\|'
        if ($cells.Count -lt 7) { continue }
        if ($cells[1].Trim() -notmatch '^\d{1,2}$') { continue }
        if (('{0:d2}' -f [int]$cells[1].Trim()) -ne $phaseNumber) { continue }
        $indexRowNumber = $i
        break
    }
}

if ($indexRowNumber -ge 0) {
    $recorded = ($indexLines[$indexRowNumber] -split '\|')[5].Trim()
    if ($recorded -match '^(\d+)\s*/\s*(\d+)$') {
        $recordedDone = [int]$Matches[1]
        $recordedTotal = [int]$Matches[2]
        if ($recordedDone -ne $doneBefore -or $recordedTotal -ne $totalSteps) {
            if ($Reconcile) {
                $reconciledIndex = $true
            } else {
                # Built first, then reported on one line: a Write-Error whose -ErrorAction lands on a
                # continuation line reads to assert-exit-contract as a bare terminating call.
                $divergence = "plan-tick: INDEX.md says phase $phaseNumber is $recorded but $phaseFileName has $doneBefore/$totalSteps - the two surfaces disagree, so nothing was written. Reconcile them first."
                Write-Error $divergence -ErrorAction Continue
                exit 3
            }
        }
    }
}

$changed = New-Object System.Collections.Generic.List[object]
foreach ($step in $requested) {
    $index = $markerIndexByStep[$step]
    $before = $lines[$index]

    if ($isCompactPlan) {
        $bulletMark = switch ($State) {
            'NotDone' { ' ' }
            'InProgress' { '~' }
            'Manual' { 'manual - deferred' }
            default { 'x' }
        }
        $after = $before -replace '^(\s*-\s*)\[(?:[ xX~]|manual\s*-\s*deferred)\]', "`${1}[$bulletMark]"
        if ($State -eq 'Manual' -and $Note -and $after.IndexOf($Note, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            $after = "$after - $Note"
        }
    } else {
        # Trailing prose on a done marker records why, and is not the caller's to lose: it survives
        # unless -Note explicitly replaces it.
        $trailing = $Note
        if ($State -eq 'Done' -and -not $Note -and $before -match '^\*\*Status:\*\*\s*`\[x\]`\s*done\s*-\s*(.+)$') {
            $trailing = $Matches[1].Trim()
        }

        $after = Get-MarkerText -TargetState $State -Trailing $trailing
    }
    $lines[$index] = $after
    $changed.Add([PSCustomObject]@{ step = $step; line = $index + 1; before = $before; after = $after })
}

$doneAfter = Measure-DoneMarkers -Body $lines -MarkerMap $markerIndexByStep -BulletMode:$isCompactPlan

if (-not $isCompactPlan) {
    # The phase file carries the same counter in its own header; leaving it stale while fixing the
    # index would swap one divergence for another. Done before the write, so the file is touched once.
    for ($i = $blockStart; $i -lt $blockEnd; $i++) {
        if ($lines[$i] -match '^\*\*Steps done:\*\*') {
            $lines[$i] = "**Steps done:** $doneAfter / $totalSteps"
            break
        }
    }

    # S1723: the phase file's own header used to be left alone, so a finished phase read
    # "Status: not started" inside the very file documenting it while INDEX.md said Done for the same
    # phase - measured on 2026-08-17 as 74 of 138 phase files in PLAN/. The counter above and the row
    # in the index were kept in step with each other and with nothing else. Recomputed from the
    # markers, never incremented, for the same reason the index row is: a header that already drifted
    # by hand must end up equal to what the steps say, not equal to itself plus one.
    #
    # S1710: the two surfaces disagreed on the way down. The header recomputed all three states, while
    # the index row only ever moved up - Not started -> In Progress -> Done - so a step reopened after a
    # phase had finished left the row reading "✅ Done" above a "2/5" count, and **Phases:** below counts
    # exactly those ticks, which made the whole plan claim one more finished phase than it had. One
    # computed label now feeds both surfaces, so neither can drift from the markers in either direction.
    $phaseStatusLabel = if ($doneAfter -ge $totalSteps -and $totalSteps -gt 0) {
        '✅ Done'
    } elseif ($doneAfter -gt 0) {
        '🚧 In Progress'
    } else {
        '⬜ Not started'
    }
    $phaseStatusText = "**Status:** $phaseStatusLabel"
    $today = Get-Date -Format 'yyyy-MM-dd'
    for ($i = $blockStart; $i -lt $blockEnd; $i++) {
        if ($lines[$i] -match '^\*\*Status:\*\*\s*(⛔|⏭)') {
            # Blocked and Skipped are set by a person and carry a reason no step counter can express, so
            # a tick leaves them standing; the operator clears them deliberately. The index row below
            # applies the same exemption, because the two surfaces have to agree about it too.
            continue
        } elseif ($lines[$i] -match '^\*\*Status:\*\*\s*(⬜|🚧|✅)') {
            # Only the header form is touched: a step's own "**Status:** `[x] done`" line never starts
            # with one of these glyphs, so it cannot be hit by this branch.
            $lines[$i] = $phaseStatusText
        } elseif ($lines[$i] -match '^\*\*Started:\*\*\s*-\s*$' -and $doneAfter -gt 0) {
            $lines[$i] = "**Started:** $today"
        } elseif ($lines[$i] -match '^\*\*Completed:\*\*' -and $doneAfter -ge $totalSteps -and $totalSteps -gt 0) {
            $lines[$i] = "**Completed:** $today"
        } elseif ($lines[$i] -match '^\*\*Completed:\*\*' -and $doneAfter -lt $totalSteps) {
            # A step reopened after the phase was finished: the completion date is no longer true.
            $lines[$i] = '**Completed:** -'
        }
    }
}

# Durable trace. The primary machine-readable record of an execution is this script's own
# invocation - a process audit reads transcripts, and the ticket, phase and step numbers are
# right there in the arguments. The Step Log is the in-repository copy, so someone reading the
# plan sees the same fact as someone reading the transcript. No other file is written.
if (-not $isCompactPlan -and $State -eq 'Done' -and $changed.Count -gt 0) {
    $body = New-Object System.Collections.Generic.List[string]
    $body.AddRange([string[]]$lines)
    $stamp = (Get-Date).ToString('yyyy-MM-dd')

    # Descending, so an insertion never invalidates a marker index still to be processed.
    foreach ($entry in ($changed | Sort-Object -Property line -Descending)) {
        # S1710: a re-tick that moved no marker gets no line unless the caller brought text of their
        # own. The default "state set to done" would record a transition that did not happen, while
        # an explicit -Log on an already-done step is exactly how a phase-boundary note is appended.
        if ($entry.before -eq $entry.after -and -not $Log -and -not $Note) { continue }

        $markerLine = $entry.line - 1
        # NOT $note: PowerShell variable names are case-insensitive, so a local $note IS the
        # $Note parameter. Writing one step's default text into it made the next step reuse it.
        $logNote = if ($Log) { $Log } elseif ($Note) { $Note } else { "state set to done for $Id step $($entry.step)" }
        # The stamp is prepended below, so a caller who pasted today's date into -Log would get
        # it twice. Strip a leading ISO date rather than making every caller remember.
        $logNote = $logNote -replace '^\s*\d{4}-\d{2}-\d{2}\s*-\s*', ''

        $existingLog = -1
        for ($i = $markerLine + 1; $i -lt $body.Count; $i++) {
            # `^#\s` is listed with the other two because a compact file's next phase opens with a
            # level-1 heading, and walking past it would append this step's log into that phase.
            if ($body[$i] -match '^#{1,3}\s' -or $body[$i] -match '^---\s*$') { break }
            if ($body[$i] -match '^\*\*Step Log:\*\*') { $existingLog = $i; break }
        }

        if ($existingLog -ge 0) {
            # A horizontal rule also starts with a dash, so "keep walking while the line is a
            # bullet" would step straight over the end of the step's own block.
            $insertAt = $existingLog + 1
            while ($insertAt -lt $body.Count -and
                   $body[$insertAt] -notmatch '^---\s*$' -and
                   ($body[$insertAt].Trim() -eq '' -or $body[$insertAt] -match '^\s*-\s')) {
                $insertAt++
            }
            while ($insertAt -gt $existingLog + 1 -and $body[$insertAt - 1].Trim() -eq '') { $insertAt-- }
            $body.Insert($insertAt, "- $stamp - $logNote")
        } else {
            $body.InsertRange($markerLine + 1, [string[]]@('', '**Step Log:**', '', "- $stamp - $logNote"))
        }
    }
    $lines = $body.ToArray()
}

try {
    # Preserve the file's own newline convention rather than imposing one: these files are
    # diffed constantly and a wholesale line-ending flip would swamp the real change.
    $raw = Get-SzaFileDoText -Path $surface.Path -PreserveEol
    $newline = if ($raw -match "`r`n") { "`r`n" } else { "`n" }
    $trailingNewline = if ($raw.EndsWith("`n")) { $newline } else { '' }
    Set-SzaFileDoText -Path $surface.Path -Content (($lines -join $newline) + $trailingNewline) -Replace
} catch {
    Write-Error "plan-tick: could not write ${phaseFileName}: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}

$today = (Get-Date).ToString('yyyy-MM-dd')
$indexUpdated = $false

if ($indexRowNumber -ge 0) {
    # Recompute, never increment. An index that already drifted by a hand edit must end up
    # equal to what the phase file says, not equal to itself plus one.
    $cells = $indexLines[$indexRowNumber] -split '\|'
    $cells[5] = " $doneAfter/$totalSteps "
    if ($cells[4] -notmatch '⛔|⏭') {
        # The same computed label the phase header just took, exempting only the two operator-set
        # states. Assigned rather than compared, so the row moves down as readily as up.
        $cells[4] = " $phaseStatusLabel "
    }
    $indexLines[$indexRowNumber] = ($cells -join '|')

    $phaseRows = 0
    $phaseRowsDone = 0
    foreach ($line in $indexLines) {
        $rowCells = $line -split '\|'
        if ($rowCells.Count -lt 7) { continue }
        if ($rowCells[1].Trim() -notmatch '^\d{1,2}$') { continue }
        $phaseRows++
        if ($rowCells[4] -match '✅|⏭') { $phaseRowsDone++ }
    }

    for ($i = 0; $i -lt $indexLines.Length; $i++) {
        if ($indexLines[$i] -match '^\*\*Phases:\*\*') {
            $indexLines[$i] = $indexLines[$i] -replace '^\*\*Phases:\*\*\s*\d+\s*/\s*\d+\s+done', "**Phases:** $phaseRowsDone / $phaseRows done"
        } elseif ($indexLines[$i] -match '^\*\*Last updated:\*\*') {
            # Read mechanically by the drift check's tactical-index freshness proof. A batch
            # writer that stopped maintaining it would fix cost and break a gate.
            $indexLines[$i] = "**Last updated:** $today"
        }
    }

    try {
        $indexRaw = Get-SzaFileDoText -Path $indexFile -PreserveEol
        $indexNewline = if ($indexRaw -match "`r`n") { "`r`n" } else { "`n" }
        $indexTail = if ($indexRaw.EndsWith("`n")) { $indexNewline } else { '' }
        Set-SzaFileDoText -Path $indexFile -Content (($indexLines -join $indexNewline) + $indexTail) -Replace
        $indexUpdated = $true
    } catch {
        Write-Error "plan-tick: phase file written but INDEX.md could not be updated: $($_.Exception.Message)" -ErrorAction Continue
        exit 1
    }
}

$result = [ordered]@{
    id           = $Id
    phase        = $phaseNumber
    shape        = $surface.Shape
    file         = $phaseFileName
    state        = $State
    reconciled   = $reconciledIndex
    steps        = @($changed | ForEach-Object { $_.step })
    changed      = $changed.Count
    doneAfter    = $doneAfter
    totalSteps   = $totalSteps
    indexUpdated = $indexUpdated
}

if ($Json) {
    [PSCustomObject]$result | ConvertTo-Json -Compress -Depth 4
} else {
    $heading = if ($isCompactPlan) { 'compact-plan' } else { "phase $phaseNumber" }
    Write-Host "plan-tick $Id $heading -> $State" -ForegroundColor Cyan
    foreach ($entry in $changed) {
        Write-Host ("  step {0,-8} line {1,-5} {2}" -f $entry.step, $entry.line, $entry.after) -ForegroundColor DarkGray
    }
}

exit 0
