#requires -Version 7.0
<#
.SYNOPSIS
    End-to-end CLI tests for PQShell.Modern InboxQuiz write-back and action coordinator (CANONR-1032).
.DESCRIPTION
    Compiles the 5 pure-.NET InboxQuiz files (plus Data/PortfolioModels.cs and
    Data/IPortfolioDataService.cs) via .NET 10 Add-Type and drives 12 concurrent throwaway-repo
    operations through the real DefaultInboxCliRunner against real update.ps1, owner-acts.ps1,
    and check-external-blocks.ps1 (with SZA_EXT_BLOCKS_STUB). Cases:
      1  Approve -> Approved, Request Changes (BlockQuestions, zero Draft window), Reject -> Archived
      2  Shared Q: across 2 repos + restore status inference + partial narrowing
      3  DO: Done (full vs partial) + DO: Defer via real owner-acts.ps1 -Defer
      4  Manual Test Pass (Verified vs Implemented) & Fail (Partial) + non-overwriting screenshots
      5  Explicit external Re-check via real check-external-blocks.ps1 -Id <id> -Json stub
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$inboxRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\InboxQuiz'
$dataRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\Data'
$harnessRoot = Join-Path $repoRoot 'tools\harness'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$utf8 = [Text.UTF8Encoding]::new($false)

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-inbox-quiz-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Text([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}
function Write-TextWithFormat([string]$Path, [string]$Content, [bool]$Bom, [bool]$CrLf) {
    $dir = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    $norm = $Content.Replace("`r`n", "`n").Replace("`r", "`n")
    [IO.File]::WriteAllText($Path, $(if ($CrLf) { $norm.Replace("`n", "`r`n") } else { $norm }), [Text.UTF8Encoding]::new($Bom))
}
function Read-LedgerRow([string]$RepoDir, [string]$TicketId) {
    foreach ($p in @((Join-Path $RepoDir 'PLAN\spec-catalog.jsonl'), (Join-Path $RepoDir 'PLAN\spec-catalog-archive.jsonl'))) {
        if (-not [IO.File]::Exists($p)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($p, $utf8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $row = $line | ConvertFrom-Json
            if ($row.id -ceq $TicketId) { return $row }
        }
    }
    return $null
}
function New-ThrowawayRepo([string]$Dir, [string]$Id, [string]$Name, [string]$Status, [string]$StatusNote, [string]$SpecBody, [string]$Today, [bool]$Bom = $false, [bool]$CrLf = $false) {
    Write-Text (Join-Path $Dir '.sza-profile.json') '{"grammar":{"ticketIdPattern":"^(?:ALPA|BETA)-\\d{4}$","specFilePattern":"^PLAN/(DONE/)?(?:ALPA|BETA)-\\d{4}_(?!spec_)"},"probes":{"enabled":false}}'
    $specRel = "PLAN/${Id}_${Name}.md"
    $specFull = Join-Path $Dir ($specRel -replace '/', '\')
    Write-TextWithFormat $specFull $SpecBody $Bom $CrLf
    $row = [ordered]@{ id = $Id; name = $Name; title = $Name; status = $Status; priority = 50; file = $specRel; created = $Today; updated = "$Today 10:00" }
    if ($StatusNote) { $row['statusNote'] = $StatusNote }
    Write-Text (Join-Path $Dir 'PLAN\spec-catalog.jsonl') (($row | ConvertTo-Json -Compress) + "`n")
    return $specFull
}

$savedNoProj = $env:SZA_PQ_NO_PROJECTION
$savedSkipQueue = $env:SZA_SKIP_RELEASE_QUEUE
$savedExtStub = $env:SZA_EXT_BLOCKS_STUB
$savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE

try {
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    $refs = @(
        'System.Text.Json', 'System.Text.RegularExpressions', 'System.Collections', 'System.Linq',
        'System.Runtime', 'System.Memory', 'System.Text.Encoding.Extensions', 'System.Security.Cryptography',
        'System.Threading', 'System.Threading.Thread', 'System.Threading.Tasks', 'System.Diagnostics.Process', 'System.ComponentModel.Primitives',
        'System.Runtime.Extensions', 'System.IO.FileSystem', 'System.ObjectModel', 'netstandard'
    ) + $feSupport.ExtraRefs
    $srcPaths = @(
        (Join-Path $dataRoot 'PortfolioModels.cs'), (Join-Path $dataRoot 'IPortfolioDataService.cs'),
        (Join-Path $inboxRoot 'InboxQuizModels.cs'), (Join-Path $inboxRoot 'InboxQuizSpecParser.cs'),
        (Join-Path $inboxRoot 'InboxQuizScanner.cs'), (Join-Path $inboxRoot 'InboxQuizSpecWriter.cs'),
        (Join-Path $inboxRoot 'InboxQuizDecisionService.cs'),
        $feSupport.BridgeSourcePath
    )
    Add-Type -Path $srcPaths -ReferencedAssemblies $refs -CompilerOptions @('/nullable:enable', '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998') -ErrorAction Stop

    $today = Get-Date -Format 'yyyy-MM-dd'
    $e2ePf = Join-Path $scratch 'e2e-pf'
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_SKIP_RELEASE_QUEUE = '1'

    $rApprove = Join-Path $scratch 'e2e-approve'
    $rChanges = Join-Path $scratch 'e2e-changes'
    $rReject = Join-Path $scratch 'e2e-reject'
    $rSharedA = Join-Path $scratch 'e2e-shared-a'
    $rSharedB = Join-Path $scratch 'e2e-shared-b'
    $rPartialQ = Join-Path $scratch 'e2e-partial-q'
    $rDoFull = Join-Path $scratch 'e2e-do-full'
    $rDoPart = Join-Path $scratch 'e2e-do-part'
    $rDoDefer = Join-Path $scratch 'e2e-do-defer'
    $rManVer = Join-Path $scratch 'e2e-man-ver'
    $rManImp = Join-Path $scratch 'e2e-man-imp'
    $rManFail = Join-Path $scratch 'e2e-man-fail'
    $rExt = Join-Path $scratch 'e2e-ext'

    $sApprove = New-ThrowawayRepo $rApprove 'ALPA-0001' 'app-spec' 'BlockQuestions' 'APPROVE: Ship unified inbox' "# ALPA-0001_app-spec`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Ship unified inbox`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **APPROVE:** Ship unified inbox`n`n### Questions (v1, $today)`n`n- APPROVE: Ship unified inbox`n" $today -Bom $true -CrLf $true
    $sChanges = New-ThrowawayRepo $rChanges 'ALPA-0002' 'chg-spec' 'BlockQuestions' 'APPROVE: Add dark panel' "# ALPA-0002_chg-spec`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Add dark panel`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **APPROVE:** Add dark panel`n" $today
    $sReject = New-ThrowawayRepo $rReject 'ALPA-0003' 'rej-spec' 'BlockQuestions' 'APPROVE: Old widget' "# ALPA-0003_rej-spec`n`n**Status:** BlockQuestions`n**Status note:** APPROVE: Old widget`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **APPROVE:** Old widget`n" $today
    $sSharedA = New-ThrowawayRepo $rSharedA 'ALPA-0010' 'qa' 'BlockQuestions' 'Q: Should ALPA-0010 use strict mode?' "# ALPA-0010_qa`n`n**Status:** BlockQuestions`n**Status note:** Q: Should ALPA-0010 use strict mode?`n<!-- BlockQuestions entered: $today -->`n`n### Phase 1: Impl`n- **Status:** ``[x]`` step one`n`n### Questions (v1, $today)`n`n- Q: Should ALPA-0010 use strict mode?`n" $today
    $sSharedB = New-ThrowawayRepo $rSharedB 'BETA-0020' 'qb' 'BlockQuestions' 'Q: Should BETA-0020 use strict mode?' "# BETA-0020_qb`n`n**Status:** BlockQuestions`n**Status note:** Q: Should BETA-0020 use strict mode?`n<!-- BlockQuestions entered: $today -->`n`n### Phase 1: Plan`n- **Status:** ``[ ]`` step one`n" $today
    $sPartialQ = New-ThrowawayRepo $rPartialQ 'ALPA-0011' 'pq' 'BlockQuestions' 'Q: First choice? Q: Second choice?' "# ALPA-0011_pq`n`n**Status:** BlockQuestions`n**Status note:** Q: First choice? Q: Second choice?`n<!-- BlockQuestions entered: $today -->`n`n### Questions (v1, $today)`n`n- Q: First choice?`n- Q: Second choice?`n" $today
    $sDoFull = New-ThrowawayRepo $rDoFull 'ALPA-0030' 'dof' 'BlockQuestions' 'DO: Sign in to console' "# ALPA-0030_dof`n`n**Status:** BlockQuestions`n**Status note:** DO: Sign in to console`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **DO:** Sign in to console`n" $today
    $sDoPart = New-ThrowawayRepo $rDoPart 'ALPA-0031' 'dop' 'BlockQuestions' 'DO: Sign in to console; Q: Keep legacy?' "# ALPA-0031_dop`n`n**Status:** BlockQuestions`n**Status note:** DO: Sign in to console; Q: Keep legacy?`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **DO:** Sign in to console`n`n### Questions (v1, $today)`n`n- Q: Keep legacy?`n" $today
    $sDoDefer = New-ThrowawayRepo $rDoDefer 'ALPA-0032' 'dod' 'BlockQuestions' 'DO: Sign in to console and verify token' "# ALPA-0032_dod`n`n**Status:** BlockQuestions`n**Status note:** DO: Sign in to console and verify token`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n- **DO:** Sign in to console and verify token`n" $today
    $sManVer = New-ThrowawayRepo $rManVer 'ALPA-0040' 'mv' 'BlockNeedUserTest' 'Check rotation' "# ALPA-0040_mv`n`n**Status:** BlockNeedUserTest`n**Device check:** Verify rotation on device`n`n## Last Audit`n`n**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0`n`n### Checks run`n- ``pwsh -NoProfile -Command `"Write-Output ok`"`` - exit 0 - expected: ok | actual: ok`n`n### Manual / on-target`n- [ ] Verify rotation on device`n" $today
    $sManImp = New-ThrowawayRepo $rManImp 'ALPA-0041' 'mi' 'BlockNeedUserTest' 'Check tray' "# ALPA-0041_mi`n`n**Status:** BlockNeedUserTest`n**Device check:** Verify tray scaling`n`n## Last Audit`n`n**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 1`n`n### Checks run`n- ``pwsh -NoProfile -Command `"Write-Output ok`"`` - exit 0 - expected: ok | actual: ok`n`n### Manual / on-target`n- [ ] Verify tray scaling`n- RELEASE: Full build check`n" $today
    $sManFail = New-ThrowawayRepo $rManFail 'ALPA-0042' 'mf' 'BlockNeedUserTest' 'Check badge' "# ALPA-0042_mf`n`n**Status:** BlockNeedUserTest`n**Device check:** Verify badge contrast`n`n## Last Audit`n`n**Date:** 26-12-25 10:00 | **Mode:** static | **Outcome:** Implemented`n**Counts:** PASS 1 | WARN 0 | FAIL 0 | MANUAL 1 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0`n`n### Checks run`n- ``pwsh -NoProfile -Command `"Write-Output ok`"`` - exit 0 - expected: ok | actual: ok`n`n### Manual / on-target`n- [ ] Verify badge contrast`n" $today
    $sExt = New-ThrowawayRepo $rExt 'ALPA-0050' 'ext' 'BlockExternal' 'Waiting on winget-pkgs PR #99999 for v1.0.0' "# ALPA-0050_ext`n`n**Status:** BlockExternal`n**Status note:** Waiting on winget-pkgs PR #99999 for v1.0.0`n" $today

    $extStubPath = Join-Path $scratch 'ext-stub.json'
    Write-Text $extStubPath '{"winget:99999":{"state":"OPEN","labels":["Needs-Author-Feedback"],"url":"https://github.com/microsoft/winget-pkgs/pull/99999","title":"test"}}'
    $env:SZA_EXT_BLOCKS_STUB = $extStubPath

    $repoList = @(
        @{ k = 'app'; p = $rApprove }, @{ k = 'chg'; p = $rChanges }, @{ k = 'rej'; p = $rReject },
        @{ k = 'sha'; p = $rSharedA }, @{ k = 'shb'; p = $rSharedB }, @{ k = 'prq'; p = $rPartialQ },
        @{ k = 'dof'; p = $rDoFull }, @{ k = 'dop'; p = $rDoPart }, @{ k = 'dod'; p = $rDoDefer },
        @{ k = 'mnv'; p = $rManVer }, @{ k = 'mni'; p = $rManImp }, @{ k = 'mnf'; p = $rManFail },
        @{ k = 'ext'; p = $rExt }
    )
    $rk = 0
    $reposArr = @($repoList | ForEach-Object { $rk++; [ordered]@{ key = $_.k; path = $_.p; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = $rk } })
    Write-Text (Join-Path $e2ePf 'repos.json') ([ordered]@{ schemaVersion = '1.0'; repos = $reposArr } | ConvertTo-Json -Depth 4)

    $pngBytes = [byte[]](0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A,0x00,0x00,0x00,0x0D,0x49,0x48,0x44,0x52,0x01,0x02,0x03,0x04)
    $shot1 = Join-Path $scratch 'shot.png'
    $shot2Dir = Join-Path $scratch 'dup'
    $null = [IO.Directory]::CreateDirectory($shot2Dir)
    $shot2 = Join-Path $shot2Dir 'shot.png'
    [IO.File]::WriteAllBytes($shot1, $pngBytes)
    [IO.File]::WriteAllBytes($shot2, [byte[]]($pngBytes + 0x05))

    $writer = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::new($null)
    $cliRunner = [PQShell.Modern.InboxQuiz.DefaultInboxCliRunner]::new($pwshExe)
    $svc = [PQShell.Modern.InboxQuiz.InboxQuizDecisionService]::new($harnessRoot, $e2ePf, $cliRunner, $writer, $null, $null)
    $prefixes = [string[]]@('ALPA-', 'BETA-')

    $appItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'app'; TicketId = 'ALPA-0001'; TicketRef = 'app:ALPA-0001'; SpecPath = $sApprove; SummaryLine = 'Ship unified inbox'; StatusNote = 'APPROVE: Ship unified inbox' }
    $chgItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'chg'; TicketId = 'ALPA-0002'; TicketRef = 'chg:ALPA-0002'; SpecPath = $sChanges; SummaryLine = 'Add dark panel'; StatusNote = 'APPROVE: Add dark panel' }
    $rejItem = [PQShell.Modern.InboxQuiz.SpecApprovalCardItem]@{ Repo = 'rej'; TicketId = 'ALPA-0003'; TicketRef = 'rej:ALPA-0003'; SpecPath = $sReject; SummaryLine = 'Old widget'; StatusNote = 'APPROVE: Old widget' }
    $sharedGroup = [PQShell.Modern.InboxQuiz.SharedQuizQuestionGroup]@{
        ShareKey = 'should <id> use strict mode'; QuestionText = 'Should ALPA-0010 use strict mode?'; AffectedTickets = [string[]]@('sha:ALPA-0010', 'shb:BETA-0020')
        Items = [PQShell.Modern.InboxQuiz.QuizQuestionItem[]]@(
            [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'sha'; TicketId = 'ALPA-0010'; TicketRef = 'sha:ALPA-0010'; SpecPath = $sSharedA; QuestionText = 'Should ALPA-0010 use strict mode?' },
            [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'shb'; TicketId = 'BETA-0020'; TicketRef = 'shb:BETA-0020'; SpecPath = $sSharedB; QuestionText = 'Should BETA-0020 use strict mode?' }
        )
    }
    $partQItem = [PQShell.Modern.InboxQuiz.QuizQuestionItem]@{ Repo = 'prq'; TicketId = 'ALPA-0011'; TicketRef = 'prq:ALPA-0011'; SpecPath = $sPartialQ; QuestionText = 'First choice?' }
    $doFullItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dof'; TicketId = 'ALPA-0030'; TicketRef = 'dof:ALPA-0030'; SpecPath = $sDoFull; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console'; PrimaryActionText = 'Sign in to console'; ActionTexts = [string[]]@('Sign in to console') }
    $doPartItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dop'; TicketId = 'ALPA-0031'; TicketRef = 'dop:ALPA-0031'; SpecPath = $sDoPart; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console; Q: Keep legacy?'; PrimaryActionText = 'Sign in to console'; ActionTexts = [string[]]@('Sign in to console') }
    $doDeferItem = [PQShell.Modern.InboxQuiz.OwnerActionItem]@{ Repo = 'dod'; TicketId = 'ALPA-0032'; TicketRef = 'dod:ALPA-0032'; SpecPath = $sDoDefer; Status = 'BlockQuestions'; StatusNote = 'DO: Sign in to console and verify token'; PrimaryActionText = 'Sign in to console and verify token'; ActionTexts = [string[]]@('Sign in to console and verify token') }
    $manVerItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mnv'; TicketId = 'ALPA-0040'; TicketRef = 'mnv:ALPA-0040'; SpecPath = $sManVer }
    $manImpItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mni'; TicketId = 'ALPA-0041'; TicketRef = 'mni:ALPA-0041'; SpecPath = $sManImp }
    $manFailItem = [PQShell.Modern.InboxQuiz.ManualDeviceTestItem]@{ Repo = 'mnf'; TicketId = 'ALPA-0042'; TicketRef = 'mnf:ALPA-0042'; SpecPath = $sManFail }
    $extItem = [PQShell.Modern.InboxQuiz.ExternalWaitItem]@{ Repo = 'ext'; TicketId = 'ALPA-0050'; TicketRef = 'ext:ALPA-0050'; SpecPath = $sExt }

    $tApprove = $svc.ApproveSpecAsync($appItem, 'Looks good', $null, $rApprove, [Threading.CancellationToken]::None)
    $tChanges = $svc.RequestSpecChangesAsync($chgItem, 'Add keyboard shortcut', $null, $null, $rChanges, [Threading.CancellationToken]::None)
    $tReject = $svc.RejectSpecAsync($rejItem, 'superseded by inbox', $null, $rReject, [Threading.CancellationToken]::None)
    $tShared = $svc.AnswerSharedQuestionGroupAsync($sharedGroup, 'strict', 'safer', $null, $null, $null, $prefixes, [Threading.CancellationToken]::None)
    $tPartQ = $svc.AnswerQuestionAsync($partQItem, 'A', $null, $null, $null, $prefixes, $null, $rPartialQ, [Threading.CancellationToken]::None)
    $tDoFull = $svc.CompleteOwnerActionAsync($doFullItem, 'token verified', $null, $prefixes, $null, $rDoFull, [Threading.CancellationToken]::None)
    $tDoPart = $svc.CompleteOwnerActionAsync($doPartItem, 'signed in', $null, $prefixes, $null, $rDoPart, [Threading.CancellationToken]::None)
    $tDoDefer = $svc.DeferOwnerActionAsync($doDeferItem, [Threading.CancellationToken]::None)
    $tManVer = $svc.RecordManualTestPassAsync($manVerItem, 'rotated cleanly', [string[]]@($shot1), $null, $null, $rManVer, [Threading.CancellationToken]::None)
    $tManImp = $svc.RecordManualTestPassAsync($manImpItem, 'tray ok', $null, $null, $null, $rManImp, [Threading.CancellationToken]::None)
    $tManFail = $svc.RecordManualTestFailAsync($manFailItem, 'badge low contrast', [string[]]@($shot1), $pngBytes, $null, $rManFail, [Threading.CancellationToken]::None)
    $tExt = $svc.RecheckExternalWaitAsync($extItem, $rExt, [Threading.CancellationToken]::None)

    [void][Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@($tApprove, $tChanges, $tReject, $tShared, $tPartQ, $tDoFull, $tDoPart, $tDoDefer, $tManVer, $tManImp, $tManFail, $tExt)).GetAwaiter().GetResult()

    Run-Case '1. E2E Approve -> Approved, Request Changes (no Draft), Reject -> Archived' {
        Assert-That $tApprove.Result.Success "Approve failed: $($tApprove.Result.Message)"
        Assert-That $tChanges.Result.Success "RequestChanges failed: $($tChanges.Result.Message)"
        Assert-That $tReject.Result.Success "Reject failed: $($tReject.Result.Message)"
        Assert-That ((Read-LedgerRow $rApprove 'ALPA-0001').status -ceq 'Approved') 'Expected Approved'
        Assert-That ((Read-LedgerRow $rChanges 'ALPA-0002').status -ceq 'BlockQuestions') 'RequestChanges must stay BlockQuestions'
        $rowR = Read-LedgerRow $rReject 'ALPA-0003'
        Assert-That ($rowR.status -ceq 'Archived' -and $rowR.statusNote -ceq 'not needed: superseded by inbox') 'Reject archive mismatch'
    }

    Run-Case '2. E2E Shared Q: across 2 repos + restore inference + partial narrowing' {
        Assert-That $tShared.Result.AllSucceeded "Shared Q failed: $($tShared.Result.Message)"
        Assert-That ((Read-LedgerRow $rSharedA 'ALPA-0010').status -ceq 'In Progress') 'Expected In Progress'
        Assert-That ((Read-LedgerRow $rSharedB 'BETA-0020').status -ceq 'Tactical') 'Expected Tactical'
        Assert-That $tPartQ.Result.Success "Partial Q failed: $($tPartQ.Result.Message)"
        $rowPQ = Read-LedgerRow $rPartialQ 'ALPA-0011'
        Assert-That ($rowPQ.status -ceq 'BlockQuestions' -and $rowPQ.statusNote -ceq 'Q: Second choice?') 'Expected narrowed note'
    }

    Run-Case '3. E2E DO: Done (full vs partial) & DO: Defer via real owner-acts.ps1' {
        Assert-That $tDoFull.Result.Success "DO full failed: $($tDoFull.Result.Message)"
        Assert-That ((Read-LedgerRow $rDoFull 'ALPA-0030').status -ceq 'Approved') 'Expected Approved'
        Assert-That $tDoPart.Result.Success "DO partial failed: $($tDoPart.Result.Message)"
        $rowDP = Read-LedgerRow $rDoPart 'ALPA-0031'
        Assert-That ($rowDP.status -ceq 'BlockQuestions' -and $rowDP.statusNote -ceq 'Q: Keep legacy?') 'Expected narrowed DO note'
        Assert-That $tDoDefer.Result.Success "DO defer failed: $($tDoDefer.Result.Message)"
        $laterJson = [IO.File]::ReadAllText((Join-Path $e2ePf 'owner-acts-later.json'), $utf8) | ConvertFrom-Json -AsHashtable
        Assert-That ($laterJson.ContainsKey('dod:ALPA-0032')) 'Deferred ticket missing from owner-acts-later.json'
    }

    Run-Case '4. E2E Manual Test Pass (Verified vs Implemented) & Fail + non-overwriting shots' {
        Assert-That $tManVer.Result.Success "Manual Verified failed: $($tManVer.Result.Message)"
        Assert-That $tManImp.Result.Success "Manual Implemented failed: $($tManImp.Result.Message)"
        Assert-That $tManFail.Result.Success "Manual Fail failed: $($tManFail.Result.Message)"
        $rowV = Read-LedgerRow $rManVer 'ALPA-0040'
        Assert-That ($rowV.status -ceq 'Verified') 'Expected Verified'
        Assert-That ((Read-LedgerRow $rManImp 'ALPA-0041').status -ceq 'Implemented') 'Expected Implemented'
        Assert-That ((Read-LedgerRow $rManFail 'ALPA-0042').status -ceq 'Partial') 'Expected Partial'
        $vSpecDir = Split-Path -Parent (Join-Path $rManVer $rowV.file)
        $att1 = Join-Path $vSpecDir 'ALPA-0040_mv\attachments\01__shot.png'
        Assert-That ([IO.File]::Exists($att1)) '01__shot.png missing'
        $fpNow = [PQShell.Modern.InboxQuiz.InboxQuizSpecWriter]::CaptureFingerprint((Join-Path $rManVer $rowV.file))
        $w2 = $writer.RecordManualTestResult((Join-Path $rManVer $rowV.file), $true, 'second', [string[]]@($shot2), $null, $null, $fpNow)
        Assert-That ($w2.Success -and [IO.File]::Exists((Join-Path $vSpecDir 'ALPA-0040_mv\attachments\02__shot.png'))) '02__shot.png collision copy failed'
    }

    Run-Case '5. E2E External Re-check via real check-external-blocks.ps1 stub' {
        Assert-That $tExt.Result.Success "External recheck failed: $($tExt.Result.Reason)"
        Assert-That ($tExt.Result.Action -ceq 'moved' -and $tExt.Result.TargetStatus -ceq 'Partial') 'Expected moved -> Partial'
        Assert-That ((Read-LedgerRow $rExt 'ALPA-0050').status -ceq 'Partial') 'Ledger must move to Partial'
    }
}
finally {
    $env:SZA_PQ_NO_PROJECTION = $savedNoProj
    $env:SZA_SKIP_RELEASE_QUEUE = $savedSkipQueue
    $env:SZA_EXT_BLOCKS_STUB = $savedExtStub
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ("pqshell-inbox-quiz-e2e: {0} case(s), {1} passed, {2} failed, {3} s" -f $run, $passed, $failed, [math]::Round($clock.Elapsed.TotalSeconds, 2))
if ($failed -gt 0) { exit 1 }
exit 0
