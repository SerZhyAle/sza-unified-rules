#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-0426 (TASK-FLOW 0.64): owner-approval form (`APPROVE:`) for proposed specifications.

.DESCRIPTION
    Runs over throwaway repositories and a throwaway portfolio root in temp; the real registry and ledgers are never
    read or written. Starts no agent.

      1. Atomic parked capture and picker exclusion: capture-draft.ps1 -AwaitApproval and spec-draft.ps1 -AwaitApproval
         create the ticket directly in BlockQuestions with APPROVE: <summary> and - **APPROVE:** in Owner inputs,
         preserve verbatim owner text containing **Status:** Draft and $10, validate clean, stay excluded from
         Invoke-SpecNextRankProjection, and refuse invalid flag combinations (exit 2).
      2. Status-transition gates: check-block-note.ps1 admits APPROVE: and refuses lowercase/prefixed/empty variants;
         update.ps1 and Get-OpenQuizItems refuse unmarked, dropped, done, or stale-dated APPROVE: tickets leaving
         BlockQuestions, accept inline reaffirmation in BlockQuestions, refuse BlockQuestions (APPROVE:) -> Draft even
         after approval, accept Approved once marked - approved <today>, and accept Archived with a valid archive reason.
      3. quiz-list.ps1 per-ticket isolation: identical APPROVE: items across two repositories never collapse into
         shared: lines (Q: and DO: still share), appear under approvals in JSON and text, and write nothing.
      4. pq brief compact summary: Write-PqBriefQuestions folds approval-only tickets into Pending approvals: <N>
         (<repo>: <k>, ..) - run /sq while listing ordinary Q: and DO: tickets, and omits the line when none exist.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$PortfolioLib = Join-Path $HarnessRoot 'portfolio\lib'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $Label) {
    if ("$Actual" -cne "$Expected") { throw "$Label`: expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function Invoke-ParallelBatch([System.Collections.IDictionary] $Tasks) {
    $out = @{}
    $Tasks.GetEnumerator() | ForEach-Object -ThrottleLimit 16 -Parallel {
        $t = $_.Value
        $psi = [Diagnostics.ProcessStartInfo]::new($using:pwshExe)
        foreach ($x in (@('-NoProfile', '-File', $t.s) + $t.a)) { $psi.ArgumentList.Add([string]$x) }
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
        $psi.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
        $psi.WorkingDirectory = $t.w
        $psi.Environment['SZA_PROJECT_ROOT'] = $t.w
        $psi.Environment['SZA_PQ_NO_PROJECTION'] = '1'
        if ($t.ContainsKey('p') -and $t.p) { $psi.Environment['SZA_PORTFOLIO_ROOT'] = $t.p }
        $proc = [Diagnostics.Process]::Start($psi)
        $o = $proc.StandardOutput.ReadToEndAsync()
        $e = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(60000)) { try { $proc.Kill($true) } catch { } }
        $proc.WaitForExit()
        if ($t.ContainsKey('s2') -and $t.s2) {
            $psi2 = [Diagnostics.ProcessStartInfo]::new($using:pwshExe)
            foreach ($x in (@('-NoProfile', '-File', $t.s2) + $t.a2)) { $psi2.ArgumentList.Add([string]$x) }
            $psi2.UseShellExecute = $false
            $psi2.RedirectStandardOutput = $true
            $psi2.RedirectStandardError = $true
            $psi2.WorkingDirectory = $t.w
            $psi2.Environment['SZA_PROJECT_ROOT'] = $t.w
            $psi2.Environment['SZA_PQ_NO_PROJECTION'] = '1'
            $proc2 = [Diagnostics.Process]::Start($psi2)
            $o2 = $proc2.StandardOutput.ReadToEndAsync(); $e2 = $proc2.StandardError.ReadToEndAsync()
            if (-not $proc2.WaitForExit(60000)) { try { $proc2.Kill($true) } catch { } }
            $proc2.WaitForExit()
            return [pscustomobject]@{ key = $_.Key; code = $proc.ExitCode; code2 = $proc2.ExitCode; stdout = $o.Result; stderr = $e.Result; out = ($o.Result + $e.Result); out2 = ($o2.Result + $e2.Result) }
        }
        [pscustomobject]@{ key = $_.Key; code = $proc.ExitCode; code2 = 0; stdout = $o.Result; stderr = $e.Result; out = ($o.Result + $e.Result); out2 = '' }
    } | ForEach-Object { $out[$_.key] = $_ }
    return $out
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('owner-approval-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedProject = $env:SZA_PROJECT_ROOT
$savedNoProj = $env:SZA_PQ_NO_PROJECTION

try {
    $today = Get-Date -Format 'yyyy-MM-dd'
    $captureScript = Join-Path $HarnessRoot 'spec_catalog\capture-draft.ps1'
    $specDraftScript = Join-Path $HarnessRoot 'portfolio\spec-draft.ps1'
    $validateScript = Join-Path $HarnessRoot 'spec_catalog\validate.ps1'
    $checkNoteScript = Join-Path $HarnessRoot 'spec_catalog\check-block-note.ps1'
    $updateScript = Join-Path $HarnessRoot 'spec_catalog\update.ps1'
    $quizListScript = Join-Path $HarnessRoot 'portfolio\quiz-list.ps1'

    $repo = Join-Path $scratch 'repo'
    $repo2 = Join-Path $scratch 'repo2'
    $repo3 = Join-Path $scratch 'repo3'
    $port = Join-Path $scratch 'portfolio'
    foreach ($rDir in @($repo, $repo2, $repo3)) {
        Write-Utf8 (Join-Path $rDir '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $rDir 'PLAN\spec-catalog.jsonl') ''
    }
    $ownerText = "Proposal: add export button.`nLiteral marker **Status:** Draft and cost `$10 must stay verbatim."
    $textFile = Join-Path $scratch 'proposal.txt'
    Write-Utf8 $textFile $ownerText

    # Pre-seed separate gate repos so independent update.ps1 calls do not serialize on one catalog lock.
    $gateRepo = Join-Path $scratch 'gate-repo'
    $gateSpec1 = "# S0001_g1`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate one`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Gate one - dropped $today`: nope`n"
    $gateSpec2 = "# S0002_g2`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate two`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Gate two - approved $today`: ok`n"
    $gateSpec3 = "# S0003_g3`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate three`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Gate three`n"
    $gateSpec4 = "# S0004_g4`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate four`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Gate four`n"
    $gateSpec5 = "# S0005_g5`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate five`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Revised summary`n"
    $gateSpec6 = "# S0006_g6`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Gate six`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Gate six - approved $today`: ok`n"
    $gateSpecs = @(
        @{ dir = $gateRepo; id = 'S0001'; name = 'g1'; file = 'PLAN/S0001_g1.md'; note = 'APPROVE: Gate one'; text = $gateSpec1 },
        @{ dir = (Join-Path $scratch 'gate-repo-2'); id = 'S0002'; name = 'g2'; file = 'PLAN/S0002_g2.md'; note = 'APPROVE: Gate two'; text = $gateSpec2 },
        @{ dir = (Join-Path $scratch 'gate-repo-3'); id = 'S0003'; name = 'g3'; file = 'PLAN/S0003_g3.md'; note = 'APPROVE: Gate three'; text = $gateSpec3 },
        @{ dir = (Join-Path $scratch 'gate-repo-4'); id = 'S0004'; name = 'g4'; file = 'PLAN/S0004_g4.md'; note = 'APPROVE: Gate four'; text = $gateSpec4 },
        @{ dir = (Join-Path $scratch 'gate-repo-5'); id = 'S0005'; name = 'g5'; file = 'PLAN/S0005_g5.md'; note = 'APPROVE: Gate five'; text = $gateSpec5 },
        @{ dir = (Join-Path $scratch 'gate-repo-6'); id = 'S0006'; name = 'g6'; file = 'PLAN/S0006_g6.md'; note = 'APPROVE: Gate six'; text = $gateSpec6 },
        @{ dir = (Join-Path $scratch 'gate-repo-7'); id = 'S0007'; name = 'g7'; file = 'PLAN/S0007_g7.md'; note = 'APPROVE: Gate seven'; text = $gateSpec3 }
    )
    foreach ($g in $gateSpecs) {
        Write-Utf8 (Join-Path $g.dir '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $g.dir 'PLAN\spec-catalog.jsonl') (([ordered]@{
            id = $g.id; name = $g.name; status = 'BlockQuestions'; priority = 50; file = $g.file
            created = $today; updated = "$today 10:00"; statusNote = $g.note
        } | ConvertTo-Json -Compress) + "`n")
        Write-Utf8 (Join-Path $g.dir ($g.file -replace '/', '\')) $g.text
    }
    $gateRepo2 = $gateSpecs[1].dir
    $gateRepo3 = $gateSpecs[2].dir
    $gateRepo4 = $gateSpecs[3].dir
    $gateRepo5 = $gateSpecs[4].dir
    $gateRepo6 = $gateSpecs[5].dir
    $gateRepo7 = $gateSpecs[6].dir

    $alpha = Join-Path $scratch 'alpha'
    $beta = Join-Path $scratch 'beta'
    foreach ($p in @(
        @{ dir = $alpha; id = 'ALPHAX-0001'; spec = "# ALPHAX-0001`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Unified dark mode`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Unified dark mode`n" },
        @{ dir = $alpha; id = 'ALPHAX-0002'; spec = "# ALPHAX-0002`n`n**Status:** BlockQuestions`n**Status note:** Q: Ship dark mode first? DO: Sign in to console`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **DO:** Sign in to console`n`n### Questions (v1, $today)`n- Q: Ship dark mode first?`n  - yes - faster (recommended)`n  - no - wait`n" },
        @{ dir = $beta; id = 'BETAXX-0001'; spec = "# BETAXX-0001`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Unified dark mode`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **Related tickets:** none`n- **APPROVE:** Unified dark mode`n" },
        @{ dir = $beta; id = 'BETAXX-0002'; spec = "# BETAXX-0002`n`n**Status:** BlockQuestions`n**Status note:** Q: Ship dark mode first? DO: Sign in to console`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n- **DO:** Sign in to console`n`n### Questions (v1, $today)`n- Q: Ship dark mode first?`n  - yes - faster (recommended)`n  - no - wait`n" }
    )) {
        Write-Utf8 (Join-Path $p.dir '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $p.dir "PLAN\$($p.id)_x.md") $p.spec
    }
    Write-Utf8 (Join-Path $alpha 'PLAN\spec-catalog.jsonl') ((@(
        ([ordered]@{ id = 'ALPHAX-0001'; name = 'dark-mode'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/ALPHAX-0001_x.md'; created = $today; updated = "$today 10:00"; statusNote = 'APPROVE: Unified dark mode' } | ConvertTo-Json -Compress),
        ([ordered]@{ id = 'ALPHAX-0002'; name = 'shared-q'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/ALPHAX-0002_x.md'; created = $today; updated = "$today 10:00"; statusNote = 'Q: Ship dark mode first? DO: Sign in to console' } | ConvertTo-Json -Compress)
    ) -join "`n") + "`n")
    Write-Utf8 (Join-Path $beta 'PLAN\spec-catalog.jsonl') ((@(
        ([ordered]@{ id = 'BETAXX-0001'; name = 'dark-mode'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/BETAXX-0001_x.md'; created = $today; updated = "$today 10:00"; statusNote = 'APPROVE: Unified dark mode' } | ConvertTo-Json -Compress),
        ([ordered]@{ id = 'BETAXX-0002'; name = 'shared-q'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/BETAXX-0002_x.md'; created = $today; updated = "$today 10:00"; statusNote = 'Q: Ship dark mode first? DO: Sign in to console' } | ConvertTo-Json -Compress)
    ) -join "`n") + "`n")
    Write-Utf8 (Join-Path $port 'repos.json') (ConvertTo-Json -Depth 5 -InputObject ([ordered]@{
        schemaVersion = '1.0'
        repos = @(
            [ordered]@{ key = 'alpha'; path = $alpha; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 },
            [ordered]@{ key = 'beta';  path = $beta;  enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 20 }
        )
    }))
    $quizHashesBefore = @(Get-ChildItem -Path (Join-Path $alpha 'PLAN'), (Join-Path $beta 'PLAN') -File | Sort-Object FullName | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName).Hash }) -join ','

    $par = Invoke-ParallelBatch ([ordered]@{
        cap1       = @{ s = $captureScript; a = @('-Slug', 'export-btn', '-TextFile', $textFile, '-AwaitApproval', '-ApprovalSummary', 'Add export button'); w = $repo; s2 = $validateScript; a2 = @('-Strict') }
        cap2       = @{ s = $captureScript; a = @('-Slug', 'default-sum-proposal', '-Text', 'Second proposal waiting for approval.', '-AwaitApproval'); w = $repo2 }
        cap3       = @{ s = $specDraftScript; a = @('-Project', $repo3, '-Slug', 'ui-cards', '-TextFile', $textFile, '-AwaitApproval', '-ApprovalSummary', 'Compact UI cards', '-NoQueueReport'); w = $scratch; p = $port }
        capBadSum  = @{ s = $captureScript; a = @('-Slug', 'bad-sum', '-Text', 'x', '-ApprovalSummary', 'only summary'); w = $repo }
        capBadMl   = @{ s = $captureScript; a = @('-Slug', 'bad-ml', '-Text', 'x', '-AwaitApproval', '-ApprovalSummary', "line1`nline2"); w = $repo }
        draftBadPin = @{ s = $specDraftScript; a = @('-Project', $repo, '-Slug', 'bad-pin', '-TextFile', $textFile, '-AwaitApproval', '-Pin'); w = $scratch }
        noteOk     = @{ s = $checkNoteScript; a = @('-Id', 'S0001', '-NewStatus', 'BlockQuestions', '-StatusNote', 'APPROVE: New feature', '-NoteSupplied'); w = $gateRepo }
        noteLower  = @{ s = $checkNoteScript; a = @('-Id', 'S0001', '-NewStatus', 'BlockQuestions', '-StatusNote', 'approve: New feature', '-NoteSupplied'); w = $gateRepo }
        notePrefix = @{ s = $checkNoteScript; a = @('-Id', 'S0001', '-NewStatus', 'BlockQuestions', '-StatusNote', 'REAPPROVE: New feature', '-NoteSupplied'); w = $gateRepo }
        noteEmpty  = @{ s = $checkNoteScript; a = @('-Id', 'S0001', '-NewStatus', 'BlockQuestions', '-StatusNote', 'APPROVE:   ', '-NoteSupplied'); w = $gateRepo }
        uDrop      = @{ s = $updateScript; a = @('-Id', 'S0001', '-Status', 'Approved'); w = $gateRepo }
        uDraft     = @{ s = $updateScript; a = @('-Id', 'S0002', '-Status', 'Draft'); w = $gateRepo2 }
        uArchBad   = @{ s = $updateScript; a = @('-Id', 'S0003', '-Status', 'Archived'); w = $gateRepo3 }
        uUnmarked  = @{ s = $updateScript; a = @('-Id', 'S0004', '-Status', 'Approved'); w = $gateRepo4 }
        uChange    = @{ s = $updateScript; a = @('-Id', 'S0005', '-Status', 'BlockQuestions', '-StatusNote', 'APPROVE: Revised summary'); w = $gateRepo5 }
        uApprove   = @{ s = $updateScript; a = @('-Id', 'S0006', '-Status', 'Approved'); w = $gateRepo6 }
        uArchOk    = @{ s = $updateScript; a = @('-Id', 'S0007', '-Status', 'Archived', '-StatusNote', 'not needed: rejected by owner'); w = $gateRepo7 }
        quizText   = @{ s = $quizListScript; a = @('-All'); w = $alpha; p = $port }
        quizJson   = @{ s = $quizListScript; a = @('-All', '-Json'); w = $alpha; p = $port }
    })

    Run-Case '1 atomic parked capture and picker exclusion' {
        Assert-Equal $par['capBadSum'].code 2 'ApprovalSummary without AwaitApproval exits 2'
        Assert-Equal $par['capBadMl'].code 2 'multi-line ApprovalSummary exits 2'
        Assert-Equal $par['draftBadPin'].code 2 'spec-draft -AwaitApproval -Pin exits 2'
        Assert-Equal $par['cap1'].code 0 "capture-draft -AwaitApproval failed: $($par['cap1'].out)"
        Assert-Equal $par['cap2'].code 0 "capture-draft -AwaitApproval default summary failed: $($par['cap2'].out)"
        Assert-Equal $par['cap3'].code 0 "spec-draft -AwaitApproval failed: $($par['cap3'].out)"
        Assert-That ($par['cap3'].out -match 'BlockQuestions \(APPROVE\)') "expected BlockQuestions (APPROVE) message, got: $($par['cap3'].out)"

        $row1 = @(Get-Content -LiteralPath (Join-Path $repo 'PLAN\spec-catalog.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
        $row2 = @(Get-Content -LiteralPath (Join-Path $repo2 'PLAN\spec-catalog.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
        $row3 = @(Get-Content -LiteralPath (Join-Path $repo3 'PLAN\spec-catalog.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
        Assert-Equal $row1.status 'BlockQuestions' 'row1 status'
        Assert-Equal $row2.status 'BlockQuestions' 'row2 status'
        Assert-Equal $row3.status 'BlockQuestions' 'row3 status'
        Assert-Equal $row1.statusNote 'APPROVE: Add export button' 'S0001 statusNote'
        Assert-Equal $row2.statusNote 'APPROVE: default-sum-proposal' 'default statusNote from slug'
        Assert-Equal $row3.statusNote 'APPROVE: Compact UI cards' 'spec-draft statusNote'

        $spec1 = [IO.File]::ReadAllText((Join-Path $repo $row1.file), [Text.UTF8Encoding]::new($false))
        Assert-That ($spec1.Contains("**Status:** BlockQuestions")) 'mirrored status'
        Assert-That ($spec1.Contains("**Status note:** APPROVE: Add export button")) 'mirrored status note'
        Assert-That ($spec1.Contains("<!-- BlockQuestions entered: $today -->")) 'entry marker'
        Assert-That ($spec1.Contains("- **APPROVE:** Add export button")) 'Owner inputs APPROVE bullet'
        Assert-That ($spec1.Contains("Literal marker **Status:** Draft and cost `$10 must stay verbatim.")) 'owner text preserved verbatim'

        Assert-Equal $par['cap1'].code2 0 "validate -Strict failed on captured repo: $($par['cap1'].out2)"

        $env:SZA_PROJECT_ROOT = $repo
        $env:SZA_PQ_NO_PROJECTION = '1'
        . (Join-Path $HarnessRoot '_profile.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_lib.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_auto-skip.ps1')
        . (Join-Path $HarnessRoot 'batch\_idle-runs.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_portfolio-order.ps1')
        . (Join-Path $HarnessRoot 'spec_catalog\_rank-projection.ps1')
        $proj = Invoke-SpecNextRankProjection
        Assert-Equal $proj.eligible_count 0 'no APPROVE: ticket is eligible for picker'
        Assert-That ($null -eq $proj.selected) 'selected must be null'
    }

    Run-Case '2 status gates distinguish approve, inline change, reject, and disallow dropped/Draft' {
        Assert-Equal $par['noteOk'].code 0 "check-block-note APPROVE: failed: $($par['noteOk'].out)"
        Assert-Equal $par['noteLower'].code 1 'lowercase approve: must be refused'
        Assert-Equal $par['notePrefix'].code 1 'REAPPROVE: must be refused'
        Assert-Equal $par['noteEmpty'].code 1 'empty APPROVE: must be refused'

        Assert-Equal $par['uUnmarked'].code 1 'unmarked APPROVE: refused'
        Assert-That ($par['uUnmarked'].out -match 'APPROVE:') "refusal names APPROVE:: $($par['uUnmarked'].out)"
        Assert-Equal $par['uDrop'].code 1 'dropped mark must be refused'
        Assert-That ($par['uDrop'].out -match 'dropped/done is not an approval mark') "dropped refusal message: $($par['uDrop'].out)"
        Assert-Equal $par['uDraft'].code 1 'moving APPROVE: ticket to Draft must be refused'
        Assert-That ($par['uDraft'].out -match 'Cannot move ''S0002'' from BlockQuestions \(APPROVE:\) to Draft') "Draft refusal message: $($par['uDraft'].out)"
        Assert-Equal $par['uArchBad'].code 1 'Archive without reason refused'

        . (Join-Path $HarnessRoot 'spec_catalog\_quiz-questions.ps1')
        $doneItems = @(Get-OpenQuizItems -Note 'APPROVE: X' -Updated "$today 10:00" -Lines @("<!-- BlockQuestions entered: $today -->", '### 3.3 Owner inputs', "- **APPROVE:** X - done $today`: ok"))
        Assert-That (@($doneItems | Where-Object { $_ -like '*dropped/done is not an approval mark*' }).Count -eq 1) "done mark rejected: $($doneItems -join '; ')"
        $staleItems = @(Get-OpenQuizItems -Note 'APPROVE: X' -Updated "$today 10:00" -Lines @("<!-- BlockQuestions entered: $today -->", '### 3.3 Owner inputs', '- **APPROVE:** X - approved 2000-01-01: old'))
        Assert-That ($staleItems.Count -ge 1) "stale approval date stays open: $($staleItems -join '; ')"

        Assert-Equal $par['uChange'].code 0 "reaffirm BlockQuestions failed: $($par['uChange'].out)"
        $row5After = @(Get-Content -LiteralPath (Join-Path $gateRepo5 'PLAN\spec-catalog.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
        Assert-Equal $row5After.status 'BlockQuestions' 'reaffirmed status stays BlockQuestions'
        Assert-Equal $row5After.statusNote 'APPROVE: Revised summary' 'reaffirmed statusNote updated'

        Assert-Equal $par['uApprove'].code 0 "promote to Approved failed: $($par['uApprove'].out)"
        $row6After = @(Get-Content -LiteralPath (Join-Path $gateRepo6 'PLAN\spec-catalog.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
        Assert-Equal $row6After.status 'Approved' 'S0006 promoted to Approved'
        Assert-That (-not $row6After.PSObject.Properties['statusNote']) 'statusNote cleared on approval'

        Assert-Equal $par['uArchOk'].code 0 "Reject to Archived failed: $($par['uArchOk'].out)"
    }

    Run-Case '3 quiz-list isolates APPROVE: items per ticket and never merges them into shared:' {
        $qt = $par['quizText']
        $qj = $par['quizJson']
        Assert-Equal $qt.code 0 "quiz-list -All failed: $($qt.out)"
        Assert-Equal $qj.code 0 "quiz-list -All -Json failed: $($qj.out)"
        $lines = @($qt.stdout -split '\r?\n' | Where-Object { $_.Trim() })
        $sharedLines = @($lines | Where-Object { $_ -like 'shared:*' })
        Assert-Equal $sharedLines.Count 2 "expected exactly 2 shared lines (Q and DO), got: $($sharedLines -join ' | ')"
        Assert-That (-not ($sharedLines -match 'Unified dark mode|APPROVE:')) "APPROVE: must never appear in shared:: $($sharedLines -join ' | ')"
        Assert-Equal ([regex]::Matches($qt.stdout, '    approval: Unified dark mode').Count) 2 'two separate approval lines'

        $records = @(ConvertFrom-Json -InputObject $qj.stdout)
        $a1 = @($records | Where-Object { $_.id -eq 'ALPHAX-0001' })[0]
        $b1 = @($records | Where-Object { $_.id -eq 'BETAXX-0001' })[0]
        Assert-Equal (@($a1.shared).Count) 0 'alpha approval ticket has empty shared'
        Assert-Equal (@($b1.shared).Count) 0 'beta approval ticket has empty shared'
        Assert-Equal (@($a1.approvals) -join ',') 'Unified dark mode' 'alpha json approvals'
        Assert-Equal (@($b1.approvals) -join ',') 'Unified dark mode' 'beta json approvals'

        $quizHashesAfter = @(Get-ChildItem -Path (Join-Path $alpha 'PLAN'), (Join-Path $beta 'PLAN') -File | Sort-Object FullName | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName).Hash }) -join ','
        Assert-Equal $quizHashesAfter $quizHashesBefore 'quiz-list wrote nothing'
    }

    Run-Case '4 pq brief folds approval-only tickets into per-project count summary' {
        . (Join-Path $HarnessRoot 'spec_catalog\_quiz-questions.ps1')
        . (Join-Path $PortfolioLib 'paths.ps1')
        . (Join-Path $PortfolioLib 'events.ps1')
        . (Join-Path $PortfolioLib 'delivery.ps1')
        . (Join-Path $PortfolioLib 'registry.ps1')
        . (Join-Path $PortfolioLib 'queue-file.ps1')
        . (Join-Path $PortfolioLib 'health.ps1')
        . (Join-Path $PortfolioLib 'picker.ps1')
        . (Join-Path $PortfolioLib 'agents.ps1')
        . (Join-Path $PortfolioLib 'ledger-watch.ps1')
        . (Join-Path $PortfolioLib 'brief.ps1')

        $bRoot = Join-Path $scratch 'brief-root'
        Write-Utf8 (Join-Path $bRoot 'PLAN\A-0001.md') "# A-0001`n<!-- BlockQuestions entered: $today -->`n### 3.3 Owner inputs`n- **APPROVE:** Proposal one`n"
        Write-Utf8 (Join-Path $bRoot 'PLAN\A-0002.md') "# A-0002`n<!-- BlockQuestions entered: $today -->`n### 3.3 Owner inputs`n- **APPROVE:** Proposal two`n"
        Write-Utf8 (Join-Path $bRoot 'PLAN\A-0003.md') "# A-0003`n<!-- BlockQuestions entered: $today -->`n### Questions (v1, $today)`n- Q: Keep flag?`n"
        Write-Utf8 (Join-Path $bRoot 'PLAN\B-0001.md') "# B-0001`n<!-- BlockQuestions entered: $today -->`n### 3.3 Owner inputs`n- **APPROVE:** Proposal three`n"
        Write-Utf8 (Join-Path $bRoot 'PLAN\B-0002.md') "# B-0002`n<!-- BlockQuestions entered: $today -->`n### 3.3 Owner inputs`n- **DO:** Check store listing`n"
        Write-Utf8 (Join-Path $bRoot 'PLAN\B-0003.md') "# B-0003`n<!-- BlockQuestions entered: $today -->`n### 3.3 Owner inputs`n- **APPROVE:** Mixed proposal`n### Questions (v1, $today)`n- Q: Which region?`n"

        $reg = [pscustomobject]@{
            repos = @(
                [pscustomobject]@{ key = 'alpha'; path = $bRoot },
                [pscustomobject]@{ key = 'beta';  path = $bRoot }
            )
        }
        $questions = [pscustomobject]@{
            count = 6
            tickets = @(
                [pscustomobject]@{ repo = 'alpha'; id = 'A-0001'; updated = "$today 09:00"; file = 'PLAN/A-0001.md'; note = 'APPROVE: Proposal one' },
                [pscustomobject]@{ repo = 'alpha'; id = 'A-0002'; updated = "$today 09:00"; file = 'PLAN/A-0002.md'; note = 'APPROVE: Proposal two' },
                [pscustomobject]@{ repo = 'alpha'; id = 'A-0003'; updated = "$today 09:00"; file = 'PLAN/A-0003.md'; note = 'Q: Keep flag?' },
                [pscustomobject]@{ repo = 'beta';  id = 'B-0001'; updated = "$today 09:00"; file = 'PLAN/B-0001.md'; note = 'APPROVE: Proposal three' },
                [pscustomobject]@{ repo = 'beta';  id = 'B-0002'; updated = "$today 09:00"; file = 'PLAN/B-0002.md'; note = 'DO: Check store listing' },
                [pscustomobject]@{ repo = 'beta';  id = 'B-0003'; updated = "$today 09:00"; file = 'PLAN/B-0003.md'; note = 'Q: Which region? APPROVE: Mixed proposal' }
            )
        }
        $outLines = @(Write-PqBriefQuestions $questions $reg)
        $joined = $outLines -join "`n"
        Assert-Equal $outLines[0] 'Owner questions and actions: 3 ticket(s)' 'regular count excludes approval-only tickets'
        Assert-That (-not $joined.Contains('A-0001') -and -not $joined.Contains('A-0002') -and -not $joined.Contains('B-0001')) "approval-only tickets must be folded:`n$joined"
        Assert-That ($joined.Contains('alpha:A-0003 | Q: Keep flag?')) "ordinary Q kept:`n$joined"
        Assert-That ($joined.Contains('beta:B-0002 | DO: Check store listing')) "ordinary DO kept:`n$joined"
        Assert-That ($joined.Contains('beta:B-0003 | Q: Which region?')) "mixed ticket Q kept:`n$joined"
        Assert-Equal $outLines[-1] 'Pending approvals: 4 (alpha: 2, beta: 2) - run /sq' 'summary count line'

        # Zero approvals -> no Pending approvals line
        $noApprove = [pscustomobject]@{
            count = 1
            tickets = @([pscustomobject]@{ repo = 'alpha'; id = 'A-0003'; updated = "$today 09:00"; file = 'PLAN/A-0003.md'; note = 'Q: Keep flag?' })
        }
        $outNone = @(Write-PqBriefQuestions $noApprove $reg)
        Assert-That (-not (($outNone -join "`n") -match 'Pending approvals:')) 'no summary line when zero approvals'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:SZA_PROJECT_ROOT = $savedProject
    $env:SZA_PQ_NO_PROJECTION = $savedNoProj
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("owner-approval-form tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
