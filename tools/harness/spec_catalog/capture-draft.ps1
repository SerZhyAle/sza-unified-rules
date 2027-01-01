#requires -Version 7.0
<#
.SYNOPSIS
    Create a Draft ticket in one call: the ledger row and its spec file, with the owner's words kept
    byte for byte.

.DESCRIPTION
    insert.ps1 -Slug allocates the id and writes the ledger row, and stops there: the spec file that
    the validator and the next-ticket ranking read does not exist until something writes it, and a
    ledger row without its file is a malformed ticket. This is the missing half - it calls insert.ps1
    (the id is allocated inside the catalog lock, so two concurrent captures cannot be handed the same
    id) and then writes <specs>/<id>_<slug>.md from the project's ticket template, or the canon's when
    the project has none.

    The text lands exactly as typed: it is substituted last and with String.Replace, so a `$`, a
    `{{ID}}` token or a regex metacharacter inside it is written as it was given. The file is UTF-8
    without a BOM.

    The template is <specs>/TICKET_TEMPLATE.md when the project has one, else the canon's
    scaffold/templates/ticket-template.md (S0098) - the same fallback a plain capture takes, so a profiled
    project can receive work before its owner runs init-task-flow. Only the form falls back: the numbering,
    grammar and archive still come from the project profile, nothing is created in the project besides the
    ticket itself, and giving the project its own form stays init-task-flow's call (the owner's).
    Tokens: {{ID}}, {{SLUG}}, {{NAME}}, {{DATE}}, {{COMPLEXITY}}, {{TEXT}}. The text is written at the
    first {{TEXT}} only; a later one is replaced by a pointer, so a ticket never holds two copies.

    The `**Complexity:** <level> - <reason>` header line (DEVELOPMENT.md section 8) comes from the
    template's own `**Complexity:** {{COMPLEXITY}}` line: the token becomes the -Complexity value, else
    `medium - not assessed at capture`, which the spec pass rewrites. The canon form carries that line. A
    project-owned template without it yields a ticket without the line - nothing is inserted - and a
    reader then treats the ticket as it treats any spec with no declaration.

    If the row was written and the file could not be, the row is left in place and named in the error:
    `delete.ps1 -Id <id> -Confirm -Reason 'not needed: <why>'` retires it, or the file can be written by hand. Nothing is removed
    silently.

.PARAMETER Slug
    Kebab-case ticket name, [a-z0-9][a-z0-9_-]*, not starting with `spec_`.

.PARAMETER Text
    The owner's text. Exactly one of -Text and -TextFile.

.PARAMETER TextFile
    UTF-8 file holding the owner's text - the safe form for multi-line text or quotes.

.PARAMETER Name
    The ledger name. Defaults to the slug. An active ticket with the same name is refused by the ledger.

.PARAMETER Priority
    0..100, default 50. Order inside the queue file wins over priority; priority orders the rest.

.PARAMETER Tier
    A non-negative integer written to the record; omitted when not given.

.PARAMETER DedupQuery
    A symptom searched in the catalog first, archive included. Up to five hits print as `dedup:` lines
    with their status. A hit that is still open only prints, and the capture goes on: whether it is the
    same ticket is the caller's call. A hit in a CLOSED status stops the capture with exit 3, because the
    defect behind the symptom is already dealt with. The closed set is the profile's
    `grammar.closedStatuses` when it declares one, else Verified and Archived. With -WhatIf nothing is
    created, so the caller can read the hits and decide.

.PARAMETER Complexity
    `<level> - <one-line reason>`, written to the spec's `**Complexity:**` line. The level is a grade 0-100
    (`75 pinned` for the owner's own, TASK-FLOW 0.32; a single digit `d` is accepted and written as `d*10+5`) or
    light, medium or hard; it is case-insensitive and written lower-case. Omitted:
    `medium - not assessed at capture`. Another level, a missing reason or a reason over more than one line is
    refused with exit 2 before anything is created.

.PARAMETER AllowClosedDuplicate
    Capture anyway after a closed hit - the old defect really did come back, and the new ticket is a
    report rather than a duplicate.

.PARAMETER Attach
    Semicolon-separated files copied into the ticket's attachments folder and linked in section 0.

.PARAMETER AwaitApproval
    Park the captured specification directly in BlockQuestions with an APPROVE: token (TASK-FLOW 0.64) instead of
    starting in Draft, so no picker offers it to robots before the owner approves.

.PARAMETER ApprovalSummary
    One-line summary for the APPROVE: token when -AwaitApproval is set. Defaults to the ticket slug.

.PARAMETER Help
    Print this help.

.PARAMETER ProjectRoot
    Project root whose catalog receives the ticket. Defaults to the repository resolved by _profile.ps1.

.EXAMPLE
    pwsh -NoProfile -File capture-draft.ps1 -Slug login-crash -Text "The app closes when I tap Sign in."
    pwsh -NoProfile -File capture-draft.ps1 -Slug export-csv -TextFile request.txt -Priority 70 -DedupQuery export

.EXAMPLE
    pwsh -NoProfile -File capture-draft.ps1 -Slug fix-typo -Text "Settings says Sav." -Complexity "light - one string"

Exit codes: 0 the ticket exists (the id is the last line printed); 1 the catalog refused the insert or the
spec file could not be written; 2 bad invocation - slug, text, -Complexity, -CriticalDefect, -FollowUpKind,
a ticket template with no {{TEXT}} token (the owner's words would be lost, S0099), or both the project
template and the canon scaffold template missing (S0098: a broken harness install; a missing project template
alone falls back); 3 refused - the dedup query hit a closed ticket and -AllowClosedDuplicate was not given;
4 the robot filing throttle refused the request (TASK-FLOW section 71; only when the effective source is
robot and no critical defect is claimed).
#>
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [string] $Slug = '',
    [string] $Text,
    [string] $TextFile = '',
    [string] $Name = '',
    [ValidateRange(0, 100)]
    [int]    $Priority = 50,
    [int]    $Tier = -1,
    [string] $DedupQuery = '',
    [string] $Complexity = '',
    [string] $Attach = '',
    [switch] $AllowClosedDuplicate,
    [switch] $AwaitApproval,
    [string] $ApprovalSummary = '',
    [string] $CriticalDefect = '',
    [string] $FollowUpKind = 'finding',
    [string] $BatchFile = '',
    [string] $BatchJson = '',
    [string] $ProjectRoot = '',
    [switch] $Sync,
    [switch] $Help
)

if ($ProjectRoot) {
    if (-not (Test-Path -LiteralPath 'Function:\Test-SzaFileDoPaths')) {
        . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
    }
    if (-not (Test-SzaFileDoPath -Path $ProjectRoot -PathType Container)) {
        Write-Host "capture-draft: project root '$ProjectRoot' does not exist or is not a directory" -ForegroundColor Red
        exit 2
    }
    $env:SZA_PROJECT_ROOT = (Resolve-Path -LiteralPath $ProjectRoot).Path
}

. (Join-Path $PSScriptRoot '..\_profile.ps1')

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

# CANONR-1547: while the write mode of this project is `program`, the resident ticket program makes the ticket or the
# batch (this same script, in its warm process). No answer or any error: the code below runs as before. A preview
# (-WhatIf) stays here.
$programAnswer = $null
if (-not $WhatIfPreference) {
    try {
        . (Join-Path $PSScriptRoot '..\lib\ticket-write-client.ps1')
        $programAnswer = Get-SzaProgramNew -Harness (Split-Path -Parent $PSScriptRoot) -Action capture -Bound $PSBoundParameters
    } catch { $programAnswer = $null }
}
if ($null -ne $programAnswer) {
    Write-SzaProgramAnswer $programAnswer
    exit ([int]$programAnswer.exit)
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Add-DraftOwnerText)) { . (Join-Path $PSScriptRoot 'attachment-capture.ps1') }
if (-not (Test-SzaFunction Start-SzaCommandTiming)) { . (Join-Path $PSScriptRoot '..\lib\command-timing.ps1') }

$cmdTimer = Start-SzaCommandTiming -Command 'capture-draft'

function Stop-BadInvocation([string] $Reason) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 2
    Write-Host "capture-draft: $Reason" -ForegroundColor Red
    exit 2
}

function Normalize-CaptureComplexity([string] $Raw) {
    if ($Raw -match '[\r\n]') {
        Stop-BadInvocation "invalid -Complexity - the reason is one line; expected '<0-100|light|medium|hard> - <one-line reason>'"
    }
    if ($Raw) {
        $cx = [regex]::Match($Raw, '^\s*(light|medium|hard|[0-9]{1,3}(?:\s+pinned)?)\s+-\s+(\S.*?)\s*$', 'IgnoreCase')
        if (-not $cx.Success) {
            Stop-BadInvocation "invalid -Complexity '$Raw' - expected '<level> - <one-line reason>' with level 0-100 (optionally '<n> pinned'), light, medium or hard"
        }
        $level = $cx.Groups[1].Value.ToLowerInvariant() -replace '\s+', ' '
        if ($level -match '^(?<n>[0-9]{1,3})(?<pin>\s+pinned)?$') {
            $digits = $Matches['n']
            if ($digits.Length -eq 1) {
                $level = "$([int]$digits * 10 + 5)$($Matches['pin'])"
            } elseif ([int]$digits -gt 100) {
                Stop-BadInvocation "invalid -Complexity '$Raw' - grade '$digits' is above 100; expected 0-100"
            }
        }
        return ('{0} - {1}' -f $level, $cx.Groups[2].Value)
    }
    return 'medium - not assessed at capture'
}

$isBatch = ($BatchFile -ne '' -or $BatchJson -ne '')
if ($CriticalDefect -cnotin @('', 'data-loss', 'build-break')) { Stop-BadInvocation "invalid -CriticalDefect '$CriticalDefect' - expected '', 'data-loss' or 'build-break'" }
if ($FollowUpKind -cnotin @('finding', 'split')) { Stop-BadInvocation "invalid -FollowUpKind '$FollowUpKind' - expected 'finding' or 'split'" }
$hasText = $PSBoundParameters.ContainsKey('Text')
if ($isBatch) {
    if ($BatchFile -ne '' -and $BatchJson -ne '') { Stop-BadInvocation 'give at most one of -BatchFile and -BatchJson' }
    if ($Slug -ne '' -or $hasText -or $TextFile -ne '' -or $DedupQuery -ne '') {
        Stop-BadInvocation '-BatchFile/-BatchJson cannot be combined with -Slug, -Text, -TextFile or -DedupQuery'
    }
    $batchRaw = if ($BatchFile) {
        if (-not (Test-SzaFileDoPath -Path $BatchFile -PathType Leaf)) { Stop-BadInvocation "batch file '$BatchFile' does not exist" }
        Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $BatchFile)
    } else { $BatchJson }
    if ([string]::IsNullOrWhiteSpace($batchRaw)) { Stop-BadInvocation 'batch input is empty' }
    try {
        $batchItems = ConvertFrom-Json -InputObject $batchRaw -NoEnumerate -ErrorAction Stop
    } catch {
        Stop-BadInvocation "malformed batch JSON: $($_.Exception.Message)"
    }
    if ($null -eq $batchItems -or $batchItems -is [string] -or $batchItems -isnot [System.Collections.IEnumerable]) {
        Stop-BadInvocation 'batch JSON must be an array of ticket objects'
    }
    $batchList = @($batchItems)
    if ($batchList.Count -eq 0) { Stop-BadInvocation 'batch JSON array is empty' }

    $prepared = New-Object System.Collections.Generic.List[object]
    $batchTextFiles = [string[]]@($batchList | ForEach-Object {
        if ($_ -and $_ -isnot [string] -and $_ -isnot [ValueType] -and $_.PSObject.Properties['textFile'] -and [string]$_.textFile) { [string]$_.textFile }
    })
    $batchTextFileExists = @{}
    if ($batchTextFiles.Count -gt 0) {
        $btfFlags = @(Test-SzaFileDoPaths -Path $batchTextFiles -PathType Leaf)
        for ($ti = 0; $ti -lt $batchTextFiles.Count; $ti++) { $batchTextFileExists[$batchTextFiles[$ti]] = [bool]$btfFlags[$ti] }
    }
    $seenNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($bi = 0; $bi -lt $batchList.Count; $bi++) {
        $it = $batchList[$bi]
        if ($null -eq $it -or $it -is [string] -or $it -is [ValueType]) { Stop-BadInvocation "batch item [$bi] is not an object" }
        $pSlug = if ($it.PSObject.Properties['slug']) { [string]$it.slug } else { '' }
        if ($pSlug -cnotmatch '^[a-z0-9][a-z0-9_-]*$' -or $pSlug -match '^spec_') {
            Stop-BadInvocation "batch item [$bi] invalid slug '$pSlug'"
        }
        $hasItemText = ($null -ne $it.PSObject.Properties['text'] -and $null -ne $it.PSObject.Properties['text'].Value)
        $pTextFile = if ($it.PSObject.Properties['textFile']) { [string]$it.textFile } else { '' }
        if ($hasItemText -eq [bool]$pTextFile) { Stop-BadInvocation "batch item [$bi] ($pSlug): give exactly one of text and textFile" }
        $pText = if ($pTextFile) {
            if (-not $batchTextFileExists[$pTextFile]) { Stop-BadInvocation "batch item [$bi] textFile '$pTextFile' does not exist" }
            Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $pTextFile) -PreserveEol
        } else { [string]$it.text }
        if ([string]::IsNullOrWhiteSpace($pText)) { Stop-BadInvocation "batch item [$bi] ($pSlug): text is empty" }
        $pName = if ($it.PSObject.Properties['name'] -and -not [string]::IsNullOrWhiteSpace([string]$it.name)) { [string]$it.name } else { $pSlug }
        if (-not $seenNames.Add($pName)) { Stop-BadInvocation "batch item [$bi] duplicate name '$pName' within batch" }
        $pPri = if ($it.PSObject.Properties['priority'] -and $null -ne $it.priority) { [int]$it.priority } else { $Priority }
        if ($pPri -lt 0 -or $pPri -gt 100) { Stop-BadInvocation "batch item [$bi] ($pSlug) invalid priority '$pPri' (0..100)" }
        $pTier = if ($it.PSObject.Properties['tier'] -and $null -ne $it.tier) { [int]$it.tier } else { $Tier }
        $pCxRaw = if ($it.PSObject.Properties['complexity']) { [string]$it.complexity } else { $Complexity }
        $pCx = Normalize-CaptureComplexity $pCxRaw
        $pAttachRaw = if ($it.PSObject.Properties['attach']) { [string]$it.attach } else { '' }
        $pAttach = @()
        if ($pAttachRaw) {
            try { $pAttach = @(Resolve-DraftAttachments $pAttachRaw) }
            catch { Stop-BadInvocation "batch item [$bi] ($pSlug): $($_.Exception.Message)" }
        }
        $pAwait = ($it.PSObject.Properties['awaitApproval'] -and [bool]$it.awaitApproval) -or [bool]$AwaitApproval
        $pSum = if ($it.PSObject.Properties['approvalSummary']) { [string]$it.approvalSummary } else { '' }
        if ($pSum -and -not $pAwait) { Stop-BadInvocation "batch item [$bi] ($pSlug): approvalSummary requires awaitApproval" }
        if ($pSum -match '[\x00-\x1f]') { Stop-BadInvocation "batch item [$bi] ($pSlug): invalid approvalSummary" }
        $prepared.Add([pscustomobject]@{
            slug = $pSlug; text = $pText; name = $pName; priority = $pPri; tier = $pTier
            complexity = $pCx; attach = $pAttach; awaitApproval = $pAwait; approvalSummary = $pSum
        })
    }

    $root = Get-SzaProjectRoot
    $env:SZA_PROJECT_ROOT = $root
    if (-not $WhatIfPreference) { . (Join-Path $PSScriptRoot '_row-project.ps1'); Initialize-SzaRowTicketFiles }
    $templatePath = Join-Path (Get-SzaPath 'specsDir') 'TICKET_TEMPLATE.md'
    if (-not (Test-SzaFileDoPath -Path $templatePath -PathType Leaf)) {
        $fallback = Join-Path $Script:SzaHarnessRoot 'scaffold/templates/ticket-template.md'
        if (-not (Test-SzaFileDoPath -Path $fallback -PathType Leaf)) {
            Stop-BadInvocation "no ticket template at $templatePath and no canon form at $fallback - the harness install is missing its scaffold template"
        }
        Write-Host "capture-draft: no ticket template at $templatePath - laying the ticket out from the canon scaffold template ($fallback); init-task-flow gives the project its own form" -ForegroundColor Yellow
        $templatePath = $fallback
    }
    $template = Get-SzaFileDoText -Path $templatePath -PreserveEol
    if (-not $template.Contains('{{TEXT}}')) {
        Stop-BadInvocation "the ticket template $templatePath has no {{TEXT}} token, so the owner's words would be lost"
    }
    if (-not $PSCmdlet.ShouldProcess("$($prepared.Count) ticket(s)", 'create')) {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
        exit 0
    }

    . (Join-Path $PSScriptRoot '_lib.ps1')
    . (Join-Path $PSScriptRoot '_ticket-source.ps1')
    . (Join-Path $PSScriptRoot '_robot-throttle.ps1')
    $script:SzaWriteSync = [bool]$Sync
    Repair-PendingOverviewRefresh
    $ticketSource = Resolve-TicketSource -Explicit ''
    <# TASK-FLOW section 71. The whole batch is charged at once, before the lock, so a batch
       cannot bypass the per-pass or daily cap by splitting into rows. #>
    $batchGate = Test-RobotFilingAllowed -RepoRoot $root -EffectiveSource $ticketSource `
        -FollowUpKind $FollowUpKind -CriticalDefect $CriticalDefect -BatchCount $prepared.Count
    if (-not [bool]$batchGate.Allowed) {
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 4
        Write-Host "capture-draft: $($batchGate.Diagnostic)" -ForegroundColor Red
        exit 4
    }
    $specTemplate = [string](Get-SzaProfileValue 'grammar.specFileTemplate')
    $specSpec = Get-SzaTicketIdSpec
    $maxId = [int][Math]::Pow(10, $specSpec.width) - 1
    $today = Get-Today
    $now = Get-Now
    $createdOut = New-Object System.Collections.Generic.List[object]
    $writtenFiles = New-Object System.Collections.Generic.List[string]

    Enter-CatalogLock
    try {
        $active = Read-Catalog
        $archived = Read-JsonlFile -Path (Get-ArchivePath)
        $burned = Read-BurnedIds
        $max = 0
        foreach ($r in $active) { $n = ConvertTo-SzaTicketNumber ([string]$r.id); if ($null -ne $n -and $n -gt $max) { $max = $n } }
        foreach ($r in $archived) { $n = ConvertTo-SzaTicketNumber ([string]$r.id); if ($null -ne $n -and $n -gt $max) { $max = $n } }
        foreach ($b in $burned) { $n = ConvertTo-SzaTicketNumber ([string]$b.id); if ($null -ne $n -and $n -gt $max) { $max = $n } }
        $activeNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($r in $active) { [void]$activeNames.Add([string]$r.name) }
        foreach ($it in $prepared) {
            if ($activeNames.Contains($it.name)) {
                throw "Active record with name '$($it.name)' already exists."
            }
        }

        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($r in $active) { $list.Add($r) }
        $next = $max
        foreach ($it in $prepared) {
            $next++
            if ($next -gt $maxId) { throw "Id space exhausted ($(Format-SzaTicketId $maxId) reached)." }
            $id = Format-SzaTicketId $next
            $fileRel = ($specTemplate -f $id, $it.slug) -replace '\\', '/'
            $filePath = Join-Path $root $fileRel
            if ([IO.File]::Exists($filePath)) { throw "the spec file already exists: $filePath" } # native-guard: hot-path capture-draft target check

            $record = [pscustomobject]@{
                id       = $id
                name     = $it.name
                status   = $(if ($it.awaitApproval) { 'BlockQuestions' } else { 'Draft' })
                priority = $it.priority
                file     = $fileRel
                created  = $today
                updated  = $now
                source   = $ticketSource
            }
            $born = Resolve-TicketKind -Source $ticketSource -Name $it.name
            foreach ($field in 'origin', 'kind') {
                if ($born[$field]) { $record | Add-Member -NotePropertyName $field -NotePropertyValue $born[$field] }
            }
            if ($CriticalDefect -ne '') {
                $record | Add-Member -NotePropertyName 'criticalDefect' -NotePropertyValue $CriticalDefect
            }
            if ($FollowUpKind -ceq 'split') {
                if ($null -eq $record.PSObject.Properties['kind']) {
                    $record | Add-Member -NotePropertyName 'kind' -NotePropertyValue 'split'
                } else { $record.kind = 'split' }
            }
            if ($it.tier -ge 0) { $record | Add-Member -NotePropertyName 'tier' -NotePropertyValue $it.tier }
            if ($it.awaitApproval) {
                if (-not (Test-SzaFunction Format-DraftApprovalSummary) -or $null -eq (Get-Variable -Name QuizEntryPattern -Scope Script -ErrorAction Ignore)) {
                    . (Join-Path $PSScriptRoot '_quiz-questions.ps1')
                }
                $sumText = Format-DraftApprovalSummary -Summary $it.approvalSummary -FallbackSlug $it.slug
                $noteText = "APPROVE: $sumText"
                $record | Add-Member -NotePropertyName 'statusNote' -NotePropertyValue $noteText
            }
            Assert-Record -Record $record

            $body = $template.Replace('{{ID}}', $id).Replace('{{SLUG}}', $it.slug).Replace('{{NAME}}', $it.name).Replace('{{DATE}}', $today).Replace('{{COMPLEXITY}}', $it.complexity)
            $eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
            if ($it.awaitApproval) {
                $body = Set-DraftApprovalBody -Body $body -Summary $sumText -Note $noteText -Today $today -Newline $eol
            }
            $attachmentBlock = Copy-DraftAttachments -Paths $it.attach -SpecPath $filePath -Newline $eol
            $body = Add-DraftOwnerText -Body $body -Value ($it.text + $attachmentBlock)
            Set-SzaFileDoText -Path $filePath -Content $body
            $writtenFiles.Add($filePath)
            $list.Add($record)
            $createdOut.Add([pscustomobject]@{ id = $id; fileRel = $fileRel; complexity = $it.complexity })
        }
        Write-Catalog -Records $list.ToArray()
    } catch {
        foreach ($wf in $writtenFiles) {
            try { if (Test-SzaFileDoPath -Path $wf) { Remove-SzaFileDoItem -Path $wf -Permanent -NoUndo -IgnoreErrors } } catch { }
        }
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
        Write-Host "capture-draft: batch failed - $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    } finally {
        Exit-CatalogLock
    }
    foreach ($co in $createdOut) {
        Write-Host "capture-draft: $($co.fileRel)"
        Write-Host "Complexity: $($co.complexity)"
        Write-Output $co.id
    }
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
    exit 0
}

# Case-sensitive on purpose: -notmatch is case-insensitive in PowerShell, so [a-z] would let `Bad_Slug` through.
if ($Slug -cnotmatch '^[a-z0-9][a-z0-9_-]*$' -or $Slug -match '^spec_') {
    Stop-BadInvocation "invalid -Slug '$Slug' - lowercase [a-z0-9_-], starting alphanumeric, not starting with 'spec_'"
}
$Complexity = Normalize-CaptureComplexity $Complexity
if ($hasText -eq [bool] $TextFile) { Stop-BadInvocation 'give exactly one of -Text and -TextFile' }
if ($TextFile) {
    $draftCtx = Get-Variable -Name SzaDraftContext -ValueOnly -ErrorAction Ignore
    if ($null -ne $draftCtx -and $draftCtx.TextPath -ceq $TextFile -and $null -ne $draftCtx.Text) {
        $Text = [string]$draftCtx.Text
    } else {
        if (-not (Test-SzaFileDoPath -Path $TextFile -PathType Leaf)) { Stop-BadInvocation "text file '$TextFile' does not exist" }
        $Text = Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $TextFile) -PreserveEol
    }
}
if ([string]::IsNullOrWhiteSpace($Text)) { Stop-BadInvocation 'the text is empty - a ticket with no words has nothing to be worked from' }
$attachmentPaths = @()
if ($Attach) {
    try { $attachmentPaths = @(Resolve-DraftAttachments $Attach) }
    catch { Stop-BadInvocation $_.Exception.Message }
}
if ($ApprovalSummary -and -not $AwaitApproval) { Stop-BadInvocation '-ApprovalSummary requires -AwaitApproval' }
if ($ApprovalSummary -match '[\x00-\x1f]') { Stop-BadInvocation 'invalid -ApprovalSummary - one line only, no line break or control character' }
if (-not $Name) { $Name = $Slug }

$root = Get-SzaProjectRoot
$env:SZA_PROJECT_ROOT = $root                                # the children resolve the same root
if (-not $WhatIfPreference) { . (Join-Path $PSScriptRoot '_row-project.ps1'); Initialize-SzaRowTicketFiles }
# The project's own form wins; a profiled project with no form is captured from the canon's (S0098), the same
# fallback the plain-capture path takes. The scaffold skill never runs here - its file is read and nothing is
# created in the project besides the ticket, so gaining an own form stays init-task-flow's call.
$templatePath = Join-Path (Get-SzaPath 'specsDir') 'TICKET_TEMPLATE.md'
if (-not [IO.File]::Exists($templatePath)) { # native-guard: hot-path capture-draft template check
    $fallback = Join-Path $Script:SzaHarnessRoot 'scaffold/templates/ticket-template.md'
    if (-not [IO.File]::Exists($fallback)) { # native-guard: hot-path capture-draft fallback template check
        Stop-BadInvocation "no ticket template at $templatePath and no canon form at $fallback - the harness install is missing its scaffold template"
    }
    Write-Host "capture-draft: no ticket template at $templatePath - laying the ticket out from the canon scaffold template ($fallback); init-task-flow gives the project its own form" -ForegroundColor Yellow
    $templatePath = $fallback
}
$template = Get-SzaFileDoText -Path $templatePath -PreserveEol
# S0099: unconditional - with no attachments the text had nowhere to land and the capture went
# through anyway, writing the ticket without the owner's words and without one error line.
if (-not $template.Contains('{{TEXT}}')) {
    Stop-BadInvocation "the ticket template $templatePath has no {{TEXT}} token, so the owner's words would be lost"
}

if ($DedupQuery) {
    $raw = (& (Join-Path $PSScriptRoot 'search.ps1') -Query $DedupQuery -IncludeArchived -Format json | Out-String).Trim()
    # The outer @() is what keeps an empty result an array: an `if` expression that yields @() unrolls to $null,
    # and under StrictMode `$null.Count` below then throws (found by the FMS_Web help ticket, 2026-10-16).
    $found = @(if ($raw) { $raw | ConvertFrom-Json })
    foreach ($hit in $found | Select-Object -First 5) { Write-Host ("dedup: {0}  {1,-12} {2}" -f $hit.id, $hit.status, $hit.name) }
    if ($found.Count -eq 0) { Write-Host "dedup: no hit for '$DedupQuery'" }
    # A closed hit means the symptom was already dealt with; the profile may name its own closed set.
    $grammar = Get-SzaProfileValue 'grammar'
    $closedSet = if (Test-SzaHasProperty -Object $grammar -Name 'closedStatuses') { @($grammar.closedStatuses) } else { @('Verified', 'Archived') }
    $closed = @($found | Where-Object { $closedSet -contains $_.status })
    if ($closed.Count -gt 0 -and -not $AllowClosedDuplicate) {
        Write-Host ("capture-draft: {0} is already {1} - the defect behind this symptom is dealt with. Pass -AllowClosedDuplicate if it is a genuine regression." -f $closed[0].id, $closed[0].status) -ForegroundColor Yellow
        Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 3
        exit 3
    }
}

if (-not $PSCmdlet.ShouldProcess("ticket '$Slug'", 'create')) {
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
    exit 0
}

$insertHash = @{ Name = $Name; Slug = $Slug; Priority = $Priority; FollowUpKind = $FollowUpKind }
if ($CriticalDefect -ne '') { $insertHash['CriticalDefect'] = $CriticalDefect }
if ($Tier -ge 0) { $insertHash['Tier'] = $Tier }
if ($Sync) { $insertHash['Sync'] = $true }
$approvalSummaryText = ''
$approvalNote = ''
if ($AwaitApproval) {
    if (-not (Test-SzaFunction Format-DraftApprovalSummary) -or $null -eq (Get-Variable -Name QuizEntryPattern -Scope Script -ErrorAction Ignore)) {
        . (Join-Path $PSScriptRoot '_quiz-questions.ps1')
    }
    $approvalSummaryText = Format-DraftApprovalSummary -Summary $ApprovalSummary -FallbackSlug $Slug
    $approvalNote = "APPROVE: $approvalSummaryText"
    $insertHash['Status'] = 'BlockQuestions'
    $insertHash['StatusNote'] = $approvalNote
}
<# TASK-FLOW section 71. The single ticket is charged before insert.ps1 runs; the guard tells
   the nested insert that this call already evaluated the gate once. #>
if (-not (Test-Path -LiteralPath 'Function:\Test-RobotFilingAllowed') -or $null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot '_robot-throttle.ps1') }
$singleGate = Test-RobotFilingAllowed -RepoRoot $root -FollowUpKind $FollowUpKind -CriticalDefect $CriticalDefect -BatchCount 1
if (-not [bool]$singleGate.Allowed) {
    Write-Host "capture-draft: $($singleGate.Diagnostic)" -ForegroundColor Red
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 4
    exit 4
}
$savedThrottleGuard = $env:SZA_ROBOT_THROTTLE_GUARD
$env:SZA_ROBOT_THROTTLE_GUARD = '1'
try {
    # insert.ps1 loads the whole catalog library but keeps the profile this script has read (CANONR-1207).
    $out = & { Set-StrictMode -Off; $SzaNewTicketHere = $true; $SzaSpecCatalogReuse = New-SzaReuseToken; $global:LASTEXITCODE = 0; & (Join-Path $PSScriptRoot 'insert.ps1') @insertHash 2>&1 }
} finally {
    if ($null -eq $savedThrottleGuard) { Remove-Item Env:SZA_ROBOT_THROTTLE_GUARD -ErrorAction SilentlyContinue -WhatIf:$false }
    else { $env:SZA_ROBOT_THROTTLE_GUARD = $savedThrottleGuard }
}
if ($LASTEXITCODE -eq 4) {
    Write-Host ($out | Out-String).TrimEnd() -ForegroundColor Red
    Write-Host 'capture-draft: the robot filing throttle refused the request; nothing was created.' -ForegroundColor Red
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 4
    exit 4
}
if ($LASTEXITCODE -ne 0) {
    Write-Host ($out | Out-String).TrimEnd() -ForegroundColor Red
    Write-Host 'capture-draft: the catalog refused the insert; nothing was created.' -ForegroundColor Red
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
    exit 1
}
$idPattern = Get-SzaProfileValue 'grammar.ticketIdPattern'
$id = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match $idPattern }) | Select-Object -Last 1
if (-not $id) {
    Write-Host "capture-draft: insert.ps1 exited 0 but printed no ticket id:`n$($out | Out-String)" -ForegroundColor Red
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
    exit 1
}

$fileRel = ([string](Get-SzaProfileValue 'grammar.specFileTemplate')) -f $id, $Slug
$filePath = Join-Path $root $fileRel
try {
    if ([IO.File]::Exists($filePath)) { throw "the spec file already exists: $filePath" } # native-guard: hot-path capture-draft target check
    $today = Get-Date -Format 'yyyy-MM-dd'
    $body = $template.Replace('{{ID}}', $id).Replace('{{SLUG}}', $Slug).Replace('{{NAME}}', $Name).Replace('{{DATE}}', $today)
    $body = $body.Replace('{{COMPLEXITY}}', $Complexity)
    # The template's own line ending; the attachment block below follows it. The owner's words go in after the
    # tokens, so a token inside them is never expanded.
    $eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
    if ($AwaitApproval) {
        $body = Set-DraftApprovalBody -Body $body -Summary $approvalSummaryText -Note $approvalNote -Today $today -Newline $eol
    }
    $attachmentBlock = Copy-DraftAttachments -Paths $attachmentPaths -SpecPath $filePath -Newline $eol
    $body = Add-DraftOwnerText -Body $body -Value ($Text + $attachmentBlock)
    Set-SzaFileDoText -Path $filePath -Content $body
} catch {
    Write-Host "capture-draft: ledger row $id was written but its spec file was not: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "capture-draft: write $fileRel by hand, or retire the row with delete.ps1 -Id $id -Confirm -Reason 'not needed: <why>'." -ForegroundColor Red
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 1
    exit 1
}
Write-Host "capture-draft: $fileRel"
Write-Host "Complexity: $Complexity"
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode 0
Write-Output $id
exit 0
