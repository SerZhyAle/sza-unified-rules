# Shared helpers for spec_catalog scripts.
# Compatible with PowerShell 5.1 and 7+.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot '..\_profile.ps1')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$libDir = $PSScriptRoot
if (-not $libDir) { $libDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

# CANONR-1207: under Invoke-WithSpecCatalogReuse every function of this library is already visible from the caller's
# scope. A function's `$script:` variables resolve in the script that calls it, so this script gets its own fresh set,
# exactly the values a full load gives - never the caller's live ones: a held mutex or a pending projection stays with
# the writer that owns it.
$szaReuseToken = Get-Variable -Name SzaSpecCatalogReuse -ValueOnly -ErrorAction Ignore
if ($null -ne $szaReuseToken -and $szaReuseToken.LibDir -ceq $libDir -and $szaReuseToken.Context -ceq (Get-SzaReuseContext)) {
    $repoRoot = (Get-SzaProjectRoot)
    Initialize-SpecCatalogState -ReuseContext $szaReuseToken.CatalogContext
    return
}

function Invoke-WithSpecCatalogReuse {
    # Runs a harness script in this process without a second load of this library and of _profile.ps1. The token is a
    # local of this function, so it is visible to what the block runs and gone when the block returns.
    param([Parameter(Mandatory)][scriptblock] $ScriptBlock)
    $SzaSpecCatalogReuse = New-SzaReuseToken
    $SzaSpecCatalogReuse.LibDir = $libDir
    $SzaSpecCatalogReuse.CatalogContext = @{
        SpecCatalogDir       = (Get-SzaEnv 'SPEC_CATALOG_DIR')
        RepoRoot             = $script:RepoRoot
        CatalogPath          = $script:CatalogPath
        ArchivePath          = $script:ArchivePath
        BurnedIdsPath        = $script:BurnedIdsPath
        ReleaseQueuePath     = $script:ReleaseQueuePath
        ReleaseReadyPath     = $script:ReleaseReadyPath
        ReleaseQueueDonePath = $script:ReleaseQueueDonePath
        SpecsDirPath         = $script:SpecsDirPath
        StatusEnum           = $script:StatusEnum
        IdPattern            = $script:IdPattern
        FilePattern          = $script:FilePattern
    }
    & $ScriptBlock
}

function Initialize-SpecCatalogContext {
    param($ReuseContext = $null)
    if ($null -ne $ReuseContext -and [string]$ReuseContext.SpecCatalogDir -ceq [string](Get-SzaEnv 'SPEC_CATALOG_DIR')) {
        $script:RepoRoot             = $ReuseContext.RepoRoot
        $script:CatalogPath          = $ReuseContext.CatalogPath
        $script:ArchivePath          = $ReuseContext.ArchivePath
        $script:BurnedIdsPath        = $ReuseContext.BurnedIdsPath
        $script:ReleaseQueuePath     = $ReuseContext.ReleaseQueuePath
        $script:ReleaseReadyPath     = $ReuseContext.ReleaseReadyPath
        $script:ReleaseQueueDonePath = $ReuseContext.ReleaseQueueDonePath
        $script:SpecsDirPath         = $ReuseContext.SpecsDirPath
        $script:ReleaseQueueDuplicatesDropped = 0
        $script:ReleaseQueueMissingNoted = $false
        $script:ReleaseQueueLeaseMap = $null
        $script:StatusEnum           = $ReuseContext.StatusEnum
        $script:IdPattern            = $ReuseContext.IdPattern
        $script:FilePattern          = $ReuseContext.FilePattern
        return
    }
    $repoRoot = (Get-SzaProjectRoot)
    $script:RepoRoot = $repoRoot

    $script:CatalogPath = (Get-SzaPath 'journal')
    $script:ArchivePath = (Get-SzaPath 'journalArchive')
    $script:BurnedIdsPath = (Get-SzaPath 'burnedIds')
    if ((Get-SzaEnv 'SPEC_CATALOG_DIR')) {
        $altDir = (Get-SzaEnv 'SPEC_CATALOG_DIR')
        if (-not (Test-SzaFileDoPath -Path $altDir -PathType Container)) {
            throw "$(Get-SzaEnvName 'SPEC_CATALOG_DIR') points at '$altDir', which is not an existing directory."
        }
        $script:CatalogPath = Join-Path $altDir 'spec-catalog.jsonl'
        $script:ArchivePath = Join-Path $altDir 'spec-catalog-archive.jsonl'
        $script:BurnedIdsPath = Join-Path $altDir 'spec-catalog-burned-ids.jsonl'
    }
    $script:ReleaseQueuePath     = (Get-SzaPath 'releaseQueue')
    $script:ReleaseReadyPath     = (Get-SzaPath 'releaseReady')
    $script:ReleaseQueueDonePath = (Get-SzaPath 'releaseQueueDone')
    $script:SpecsDirPath         = (Get-SzaPath 'specsDir')
    $script:ReleaseQueueDuplicatesDropped = 0
    $script:ReleaseQueueMissingNoted = $false
    $script:ReleaseQueueLeaseMap = $null
    $script:StatusEnum       = @(Get-SzaProfileValue 'grammar.statusVocabulary')
    $script:IdPattern        = [string](Get-SzaProfileValue 'grammar.ticketIdPattern')
    $script:FilePattern      = [string](Get-SzaProfileValue 'grammar.specFilePattern')
}

$repoRoot = (Get-SzaProjectRoot)

# CANONR-1294: the write, gate and queue helpers load on the first call. Each name below starts as a stub that
# dot-sources its file into the stub's own scope, puts the real functions in place of the stubs in the script scope
# and calls through. A function a caller has defined over a stub stays the caller's.
function Import-SzaSpecCatalogPart {
    # Dot-source only. $szaPartDir is the folder of this library.
    param([string] $szaPartFile)
    $szaPartNames = switch ($szaPartFile) {
        '_lib-write.ps1' {
            'Get-ReleaseChangedStamp ConvertTo-ReleaseChangedStamp Move-ReplaceFile Write-JsonlFile',
            'Test-SzaWriteAsync Add-SzaDeferredWork Get-CatalogMutexName Add-CatalogLockHeld Enter-CatalogLock',
            'Exit-CatalogLock Invoke-CatalogTransaction Write-Catalog Get-ReleaseQueuePath',
            'Get-ReleaseQueueDuplicatesDropped Get-TicketBaseName Remove-ReleaseQueueLeaseMarker Get-ReleaseQueueIdleMap',
            'Get-ReleaseQueueLeaseMap Get-ReleaseSectionHeading Format-ReleaseQueueSection Format-ReleaseQueueLine',
            'Read-ReleaseQueue Read-ReleaseFile Write-ReleaseQueue Remove-EmptyReleaseHeadings',
            'Format-ReleaseFilePayload Write-ReleaseFile Invoke-ReleaseQueueMoveOnText Get-CurrentRelease',
            'Sync-PortfolioProjection Invoke-PortfolioProjectionChild Get-ReleaseReadyHeaderLines Get-ReleaseDoneHeaderLines',
            'Select-ReleaseLines Test-ReleaseQueueOwnerGatedRow Find-ReleaseBlockInsertIndex Add-ReleaseLines',
            'ConvertTo-ReleaseSeedMoment Get-ReleaseRowGroups Add-ReleaseSeedRows Invoke-ReleaseSeed',
            'Write-ArchiveCatalog Add-ArchiveRecord Get-BurnedIdsPath Read-BurnedIds',
            'Add-BurnedIds Get-MaxTicketNumberInJsonl New-CatalogId Move-PathWithRetry',
            'Update-SpecSelfCitations Find-SpecFolders Move-SpecToStatusHome Invoke-SpecCheckers',
            'Stop-SzaRefusedTransition Add-SzaQuizNoteQuestions Invoke-ProbeRemovalBatch Invoke-ProbeRemovalOnExit',
            'Assert-ClosingGates Invoke-ProbeExitStep Assert-TransitionChecks Sync-SpecHeaderStatus Invoke-SzaSchemeChecks'
        }
        '_research-items.ps1' {
            'Get-ResearchSectionHeadingPattern Get-AuditSectionHeadingPattern Get-OpenStatusPattern Get-CarrierTokenPattern',
            'Resolve-ResearchSpecPath Get-SpecSectionLines Get-ResearchItems'
        }
        '_quiz-questions.ps1' {
            'ConvertTo-QuizFlatText Get-QuizQuestionBlocks Get-QuizNoteQuestions Get-QuizNoteActions',
            'Get-QuizNoteApprovals Format-DraftApprovalSummary Set-DraftApprovalBody Get-QuizDecisionBlocks',
            'Get-QuizDeferredActions Get-QuizEntryDay Get-QuizNewestOpenBlock Get-QuizBlockStaleReason',
            'Get-QuizShareKey Get-OpenQuizItemSources Get-OpenQuizItems'
        }
        '_status-sets.ps1' {
            'Test-ReleaseReadyStatus Test-ArchiveHomeStatus Get-SpecHeaderStatus Test-BlockerReleasedStatus',
            'Get-TacticalPhaseCounter Test-BlockerPlanComplete Get-SpecWaitFor Test-RowPublished',
            'Test-BlockerReleased'
        }
        '_owner-gate.ps1' {
            'Get-OwnerGatePattern Test-OwnerGateText Clear-OwnerGateCache Test-OwnerGatedSpec'
        }
        '_plan-ledger.ps1' {
            'Get-PlanProp Set-PlanProp Remove-PlanProp Remove-PackageFields',
            'Test-HasPackage Get-RecordShipments Add-RecordShipment New-ShipmentEntry',
            'Resolve-ShipVersion Format-ShipTitle ConvertFrom-ShipTitle Get-ReadyLinesFromRecords',
            'Add-ReadyRows Set-PackageFields Get-NextShipBlock Get-HighestShippedRelease',
            'Get-ShipBlocks Get-ShippedArchiveReason Get-RecordIdMap Get-LegacyDoneBlocks',
            'Import-LegacyReleaseFiles Get-LegacyPlanStampPath Get-LegacyPlanFingerprint Test-LegacyPlanImported',
            'Set-LegacyPlanImported Get-QueueIdSet Read-PlanRecords Read-ReleaseReady',
            'Move-SplitPartsAboveParent Update-ReleasePlan Complete-ReleasePlan Save-LegacyPlanImport',
            'Get-ReleaseReadyViewLines Get-ReleaseDoneViewLines'
        }
        '_archive-reason.ps1' {
            'Get-ArchiveReasonForms Test-ArchiveReason Assert-ArchiveReason'
        }
        '_spec-links.ps1' {
            'Get-SpecRelativePath Resolve-RelocatedLinkDestination Update-SpecRelativeLinks'
        }
        '_sync-dirty.ps1' {
            'Get-SzaSyncMode Import-SzaDirtyPathsLib Get-SzaDirtyMutexName Invoke-WithSzaDirtyMutex',
            'Invoke-SzaDirtyMoveReplace Resolve-SzaDirtyDir Get-SzaDirtyObjectProp Test-SzaDirtyObjectHasProp',
            'Resolve-SzaPortfolioDirtyPath ConvertTo-SzaNormalizedBlockLink Read-SzaDirtySpoolEntry Write-SzaDirtySpoolEntry',
            'Get-SzaDirtySpoolEntries Remove-SzaDirtySpoolEntryIfMatch Get-SzaFlusherMutexName Test-SzaFlusherMutexHeld',
            'Test-SzaActivePqWorkerAlive Start-SzaSyncFlusherIfNeeded'
        }
        '../lib/tool-failure-journal.ps1' {
            'Get-SzaToolFailureJournalPath Write-SzaToolFailureRecord'
        }
    }
    $szaPartNames = @($szaPartNames -split ' ')
    $szaPartOverridden = @(foreach ($szaPartName in $szaPartNames) {
            $szaPartItem = Get-Item -LiteralPath "Function:\$szaPartName" -ErrorAction Ignore
            if ($null -ne $szaPartItem -and -not $szaPartItem.ScriptBlock.ToString().Contains('Import-SzaSpecCatalogPart')) { $szaPartName }
        })
    # The leaf files set start values when they load; the values this script holds now stay.
    $szaPartState = @(Get-Variable -Scope Script -Name 'ResearchSpecRoot', 'QuizEntryPattern', 'OwnerGateVerdictCache', 'PackageFields', 'OverviewRepairRunning' -ErrorAction Ignore |
            ForEach-Object { @{ Name = $_.Name; Value = $_.Value } })
    $SzaReuseProfile = $true
    . (Join-Path $libDir $szaPartFile)
    foreach ($szaPartValue in $szaPartState) { Set-Variable -Scope Script -Name $szaPartValue.Name -Value $szaPartValue.Value }
    foreach ($szaPartName in $szaPartNames) {
        if ($szaPartName -in $szaPartOverridden) { Remove-Item -LiteralPath "Function:\$szaPartName" }
        else { Set-Item -LiteralPath "Function:\script:$szaPartName" -Value (Get-Item -LiteralPath "Function:\$szaPartName").ScriptBlock -WhatIf:$false }
    }
}

function Get-ReleaseChangedStamp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseChangedStamp @szaArgs }
function ConvertTo-ReleaseChangedStamp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; ConvertTo-ReleaseChangedStamp @szaArgs }
function Move-ReplaceFile { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Move-ReplaceFile @szaArgs }
function Write-JsonlFile { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Write-JsonlFile @szaArgs }
function Test-SzaWriteAsync { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Test-SzaWriteAsync @szaArgs }
function Add-SzaDeferredWork { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-SzaDeferredWork @szaArgs }
function Get-CatalogMutexName { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-CatalogMutexName @szaArgs }
function Add-CatalogLockHeld { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-CatalogLockHeld @szaArgs }
function Enter-CatalogLock { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Enter-CatalogLock @szaArgs }
function Exit-CatalogLock { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Exit-CatalogLock @szaArgs }
function Invoke-CatalogTransaction { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-CatalogTransaction @szaArgs }
function Write-Catalog { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Write-Catalog @szaArgs }
function Get-ReleaseQueuePath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseQueuePath @szaArgs }
function Get-ReleaseQueueDuplicatesDropped { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseQueueDuplicatesDropped @szaArgs }
function Get-TicketBaseName { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-TicketBaseName @szaArgs }
function Remove-ReleaseQueueLeaseMarker { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Remove-ReleaseQueueLeaseMarker @szaArgs }
function Get-ReleaseQueueIdleMap { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseQueueIdleMap @szaArgs }
function Get-ReleaseQueueLeaseMap { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseQueueLeaseMap @szaArgs }
function Get-ReleaseSectionHeading { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseSectionHeading @szaArgs }
function Format-ReleaseQueueSection { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Format-ReleaseQueueSection @szaArgs }
function Format-ReleaseQueueLine { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Format-ReleaseQueueLine @szaArgs }
function Read-ReleaseQueue { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Read-ReleaseQueue @szaArgs }
function Read-ReleaseFile { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Read-ReleaseFile @szaArgs }
function Write-ReleaseQueue { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Write-ReleaseQueue @szaArgs }
function Remove-EmptyReleaseHeadings { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Remove-EmptyReleaseHeadings @szaArgs }
function Format-ReleaseFilePayload { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Format-ReleaseFilePayload @szaArgs }
function Write-ReleaseFile { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Write-ReleaseFile @szaArgs }
function Invoke-ReleaseQueueMoveOnText { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-ReleaseQueueMoveOnText @szaArgs }
function Get-CurrentRelease { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-CurrentRelease @szaArgs }
function Sync-PortfolioProjection { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Sync-PortfolioProjection @szaArgs }
function Invoke-PortfolioProjectionChild { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-PortfolioProjectionChild @szaArgs }
function Get-ReleaseReadyHeaderLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseReadyHeaderLines @szaArgs }
function Get-ReleaseDoneHeaderLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseDoneHeaderLines @szaArgs }
function Select-ReleaseLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Select-ReleaseLines @szaArgs }
function Test-ReleaseQueueOwnerGatedRow { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Test-ReleaseQueueOwnerGatedRow @szaArgs }
function Find-ReleaseBlockInsertIndex { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Find-ReleaseBlockInsertIndex @szaArgs }
function Add-ReleaseLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-ReleaseLines @szaArgs }
function ConvertTo-ReleaseSeedMoment { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; ConvertTo-ReleaseSeedMoment @szaArgs }
function Get-ReleaseRowGroups { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-ReleaseRowGroups @szaArgs }
function Add-ReleaseSeedRows { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-ReleaseSeedRows @szaArgs }
function Invoke-ReleaseSeed { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-ReleaseSeed @szaArgs }
function Write-ArchiveCatalog { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Write-ArchiveCatalog @szaArgs }
function Add-ArchiveRecord { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-ArchiveRecord @szaArgs }
function Get-BurnedIdsPath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-BurnedIdsPath @szaArgs }
function Read-BurnedIds { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Read-BurnedIds @szaArgs }
function Add-BurnedIds { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-BurnedIds @szaArgs }
function Get-MaxTicketNumberInJsonl { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Get-MaxTicketNumberInJsonl @szaArgs }
function New-CatalogId { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; New-CatalogId @szaArgs }
function Move-PathWithRetry { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Move-PathWithRetry @szaArgs }
function Update-SpecSelfCitations { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Update-SpecSelfCitations @szaArgs }
function Find-SpecFolders { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Find-SpecFolders @szaArgs }
function Move-SpecToStatusHome { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Move-SpecToStatusHome @szaArgs }
function Invoke-SpecCheckers { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-SpecCheckers @szaArgs }
function Stop-SzaRefusedTransition { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Stop-SzaRefusedTransition @szaArgs }
function Add-SzaQuizNoteQuestions { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Add-SzaQuizNoteQuestions @szaArgs }
function Invoke-ProbeRemovalBatch { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-ProbeRemovalBatch @szaArgs }
function Invoke-ProbeRemovalOnExit { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-ProbeRemovalOnExit @szaArgs }
function Assert-ClosingGates { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Assert-ClosingGates @szaArgs }
function Invoke-ProbeExitStep { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-ProbeExitStep @szaArgs }
function Assert-TransitionChecks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Assert-TransitionChecks @szaArgs }
function Sync-SpecHeaderStatus { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Sync-SpecHeaderStatus @szaArgs }
function Invoke-SzaSchemeChecks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_lib-write.ps1'; Invoke-SzaSchemeChecks @szaArgs }
function Get-ResearchSectionHeadingPattern { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-ResearchSectionHeadingPattern @szaArgs }
function Get-AuditSectionHeadingPattern { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-AuditSectionHeadingPattern @szaArgs }
function Get-OpenStatusPattern { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-OpenStatusPattern @szaArgs }
function Get-CarrierTokenPattern { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-CarrierTokenPattern @szaArgs }
function Resolve-ResearchSpecPath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Resolve-ResearchSpecPath @szaArgs }
function Get-SpecSectionLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-SpecSectionLines @szaArgs }
function Get-ResearchItems { $szaArgs = $args; . Import-SzaSpecCatalogPart '_research-items.ps1'; Get-ResearchItems @szaArgs }
function ConvertTo-QuizFlatText { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; ConvertTo-QuizFlatText @szaArgs }
function Get-QuizQuestionBlocks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizQuestionBlocks @szaArgs }
function Get-QuizNoteQuestions { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizNoteQuestions @szaArgs }
function Get-QuizNoteActions { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizNoteActions @szaArgs }
function Get-QuizNoteApprovals { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizNoteApprovals @szaArgs }
function Format-DraftApprovalSummary { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Format-DraftApprovalSummary @szaArgs }
function Set-DraftApprovalBody { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Set-DraftApprovalBody @szaArgs }
function Get-QuizDecisionBlocks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizDecisionBlocks @szaArgs }
function Get-QuizDeferredActions { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizDeferredActions @szaArgs }
function Get-QuizEntryDay { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizEntryDay @szaArgs }
function Get-QuizNewestOpenBlock { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizNewestOpenBlock @szaArgs }
function Get-QuizBlockStaleReason { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizBlockStaleReason @szaArgs }
function Get-QuizShareKey { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-QuizShareKey @szaArgs }
function Get-OpenQuizItemSources { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-OpenQuizItemSources @szaArgs }
function Get-OpenQuizItems { $szaArgs = $args; . Import-SzaSpecCatalogPart '_quiz-questions.ps1'; Get-OpenQuizItems @szaArgs }
function Test-ReleaseReadyStatus { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-ReleaseReadyStatus @szaArgs }
function Test-ArchiveHomeStatus { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-ArchiveHomeStatus @szaArgs }
function Get-SpecHeaderStatus { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Get-SpecHeaderStatus @szaArgs }
function Test-BlockerReleasedStatus { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-BlockerReleasedStatus @szaArgs }
function Get-TacticalPhaseCounter { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Get-TacticalPhaseCounter @szaArgs }
function Test-BlockerPlanComplete { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-BlockerPlanComplete @szaArgs }
function Get-SpecWaitFor { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Get-SpecWaitFor @szaArgs }
function Test-RowPublished { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-RowPublished @szaArgs }
function Test-BlockerReleased { $szaArgs = $args; . Import-SzaSpecCatalogPart '_status-sets.ps1'; Test-BlockerReleased @szaArgs }
function Get-OwnerGatePattern { $szaArgs = $args; . Import-SzaSpecCatalogPart '_owner-gate.ps1'; Get-OwnerGatePattern @szaArgs }
function Test-OwnerGateText { $szaArgs = $args; . Import-SzaSpecCatalogPart '_owner-gate.ps1'; Test-OwnerGateText @szaArgs }
function Clear-OwnerGateCache { $szaArgs = $args; . Import-SzaSpecCatalogPart '_owner-gate.ps1'; Clear-OwnerGateCache @szaArgs }
function Test-OwnerGatedSpec { $szaArgs = $args; . Import-SzaSpecCatalogPart '_owner-gate.ps1'; Test-OwnerGatedSpec @szaArgs }
function Get-PlanProp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-PlanProp @szaArgs }
function Set-PlanProp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Set-PlanProp @szaArgs }
function Remove-PlanProp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Remove-PlanProp @szaArgs }
function Remove-PackageFields { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Remove-PackageFields @szaArgs }
function Test-HasPackage { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Test-HasPackage @szaArgs }
function Get-RecordShipments { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-RecordShipments @szaArgs }
function Add-RecordShipment { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Add-RecordShipment @szaArgs }
function New-ShipmentEntry { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; New-ShipmentEntry @szaArgs }
function Resolve-ShipVersion { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Resolve-ShipVersion @szaArgs }
function Format-ShipTitle { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Format-ShipTitle @szaArgs }
function ConvertFrom-ShipTitle { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; ConvertFrom-ShipTitle @szaArgs }
function Get-ReadyLinesFromRecords { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-ReadyLinesFromRecords @szaArgs }
function Add-ReadyRows { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Add-ReadyRows @szaArgs }
function Set-PackageFields { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Set-PackageFields @szaArgs }
function Get-NextShipBlock { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-NextShipBlock @szaArgs }
function Get-HighestShippedRelease { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-HighestShippedRelease @szaArgs }
function Get-ShipBlocks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-ShipBlocks @szaArgs }
function Get-ShippedArchiveReason { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-ShippedArchiveReason @szaArgs }
function Get-RecordIdMap { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-RecordIdMap @szaArgs }
function Get-LegacyDoneBlocks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-LegacyDoneBlocks @szaArgs }
function Import-LegacyReleaseFiles { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Import-LegacyReleaseFiles @szaArgs }
function Get-LegacyPlanStampPath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-LegacyPlanStampPath @szaArgs }
function Get-LegacyPlanFingerprint { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-LegacyPlanFingerprint @szaArgs }
function Test-LegacyPlanImported { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Test-LegacyPlanImported @szaArgs }
function Set-LegacyPlanImported { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Set-LegacyPlanImported @szaArgs }
function Get-QueueIdSet { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-QueueIdSet @szaArgs }
function Read-PlanRecords { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Read-PlanRecords @szaArgs }
function Read-ReleaseReady { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Read-ReleaseReady @szaArgs }
function Move-SplitPartsAboveParent { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Move-SplitPartsAboveParent @szaArgs }
function Update-ReleasePlan { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Update-ReleasePlan @szaArgs }
function Complete-ReleasePlan { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Complete-ReleasePlan @szaArgs }
function Save-LegacyPlanImport { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Save-LegacyPlanImport @szaArgs }
function Get-ReleaseReadyViewLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-ReleaseReadyViewLines @szaArgs }
function Get-ReleaseDoneViewLines { $szaArgs = $args; . Import-SzaSpecCatalogPart '_plan-ledger.ps1'; Get-ReleaseDoneViewLines @szaArgs }
function Get-ArchiveReasonForms { $szaArgs = $args; . Import-SzaSpecCatalogPart '_archive-reason.ps1'; Get-ArchiveReasonForms @szaArgs }
function Test-ArchiveReason { $szaArgs = $args; . Import-SzaSpecCatalogPart '_archive-reason.ps1'; Test-ArchiveReason @szaArgs }
function Assert-ArchiveReason { $szaArgs = $args; . Import-SzaSpecCatalogPart '_archive-reason.ps1'; Assert-ArchiveReason @szaArgs }
function Get-SpecRelativePath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_spec-links.ps1'; Get-SpecRelativePath @szaArgs }
function Resolve-RelocatedLinkDestination { $szaArgs = $args; . Import-SzaSpecCatalogPart '_spec-links.ps1'; Resolve-RelocatedLinkDestination @szaArgs }
function Update-SpecRelativeLinks { $szaArgs = $args; . Import-SzaSpecCatalogPart '_spec-links.ps1'; Update-SpecRelativeLinks @szaArgs }
function Get-SzaSyncMode { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Get-SzaSyncMode @szaArgs }
function Import-SzaDirtyPathsLib { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Import-SzaDirtyPathsLib @szaArgs }
function Get-SzaDirtyMutexName { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Get-SzaDirtyMutexName @szaArgs }
function Invoke-WithSzaDirtyMutex { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Invoke-WithSzaDirtyMutex @szaArgs }
function Invoke-SzaDirtyMoveReplace { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Invoke-SzaDirtyMoveReplace @szaArgs }
function Resolve-SzaDirtyDir { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Resolve-SzaDirtyDir @szaArgs }
function Get-SzaDirtyObjectProp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Get-SzaDirtyObjectProp @szaArgs }
function Test-SzaDirtyObjectHasProp { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Test-SzaDirtyObjectHasProp @szaArgs }
function Resolve-SzaPortfolioDirtyPath { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Resolve-SzaPortfolioDirtyPath @szaArgs }
function ConvertTo-SzaNormalizedBlockLink { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; ConvertTo-SzaNormalizedBlockLink @szaArgs }
function Read-SzaDirtySpoolEntry { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Read-SzaDirtySpoolEntry @szaArgs }
function Write-SzaDirtySpoolEntry { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Write-SzaDirtySpoolEntry @szaArgs }
function Get-SzaDirtySpoolEntries { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Get-SzaDirtySpoolEntries @szaArgs }
function Remove-SzaDirtySpoolEntryIfMatch { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Remove-SzaDirtySpoolEntryIfMatch @szaArgs }
function Get-SzaFlusherMutexName { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Get-SzaFlusherMutexName @szaArgs }
function Test-SzaFlusherMutexHeld { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Test-SzaFlusherMutexHeld @szaArgs }
function Test-SzaActivePqWorkerAlive { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Test-SzaActivePqWorkerAlive @szaArgs }
function Start-SzaSyncFlusherIfNeeded { $szaArgs = $args; . Import-SzaSpecCatalogPart '_sync-dirty.ps1'; Start-SzaSyncFlusherIfNeeded @szaArgs }
function Get-SzaToolFailureJournalPath { $szaArgs = $args; . Import-SzaSpecCatalogPart '../lib/tool-failure-journal.ps1'; Get-SzaToolFailureJournalPath @szaArgs }
function Write-SzaToolFailureRecord { $szaArgs = $args; . Import-SzaSpecCatalogPart '../lib/tool-failure-journal.ps1'; Write-SzaToolFailureRecord @szaArgs }

# The leaf files below load _profile.ps1 for callers that use them alone; here it is loaded, so its caches stay.
$szaHeldReuseProfile = Get-Variable -Name SzaReuseProfile -Scope Local -ErrorAction Ignore
$SzaReuseProfile = $true
. (Join-Path $libDir '_overview-dirty.ps1')
. (Join-Path $libDir '..\lib\command-timing.ps1')
if ($null -eq $szaHeldReuseProfile) { Remove-Variable -Name SzaReuseProfile -Scope Local }

function Initialize-SpecCatalogState {
    param($ReuseContext = $null)
    # Every `$script:` value this library and its leaf files start with, in the script scope of the caller. Runs at the end
    # of a full load and instead of one (Invoke-WithSpecCatalogReuse). A new library variable gets its start value here;
    # tools/tests/spec-catalog-reuse.tests.ps1 compares the two loads.
    $script:CatalogPath = $null
    # Archived records live in a separate journal so the hot read path scans only
    # active tickets. See PLAN/S0454_spec-catalog-journal-compaction.md.
    $script:ArchivePath = $null
    # S1534: ids that were allocated and then removed from both journals. An id lands here only via
    # purge-probe-records.ps1, and only ever gains rows. It exists because deleting a record is the one
    # way an id can silently return to circulation: New-CatalogId is max+1 over what the journals hold,
    # so removing the highest record would hand its id to the next ticket, and two different tickets
    # would answer to one id in the dev log, the changelog and every commit message already written.
    # Reading it here also lets validate.ps1 tell a deliberate hole from a lost record.
    $script:BurnedIdsPath = $null
    # S1534: redirect BOTH journals to an alternate directory. SCHEMA.md already named
    # "alternate-catalog runs" a supported mode via $env:FMS_SKIP_RELEASE_QUEUE, but the paths
    # themselves were hardcoded, so a test harness spawning CLI children had no way to write
    # anywhere but production - which is how throwaway probes burned 21 real spec ids and raced a
    # genuine insert into "Duplicate id". $script:RepoRoot is deliberately NOT redirected: spec .md
    # files still resolve from the real PLAN/, so a sandboxed run reads live spec bodies.
    # Fails loudly on a missing directory - silently creating a second production journal would
    # split the catalog in two and neither half would know.
    # Owner-facing release queue: which release package each open ticket belongs to, in the
    # owner's hand-kept order. The catalog stays the source of truth for STATUS; the queue owns
    # ORDER and RELEASE ASSIGNMENT of unfinished work, which no script may reshuffle. Finished work and
    # shipments are ledger fields (TASK-FLOW 0.52, _plan-ledger.ps1): the ready and the done path are read
    # once, for the import of what an older tool left there, and never written. See PLAN/RELEASE_QUEUE.md.
    $script:ReleaseQueuePath     = $null
    $script:ReleaseReadyPath     = $null
    $script:ReleaseQueueDonePath = $null
    $script:ReleaseQueueBacklog  = '--'
    # S2921: where a queue row's spec body is read from. A row carries the spec file's base name and
    # nothing else, so placing it above the package's owner-gated boundary row needs the directory the
    # profile declares - never a literal, which assert-portable.ps1 refuses in a shipped script body.
    $script:SpecsDirPath         = $null
    # S1698: how many duplicate ticket lines the last Sync-ReleaseQueue collapsed. Reported by
    # release-queue.ps1 -Reconcile, because a silent repair of a line the owner can see is
    # indistinguishable from the reconcile having done nothing - which is what the defect looked like.
    $script:ReleaseQueueDuplicatesDropped = 0

    $script:ReleaseQueueMissingNoted = $false   # set once the missing-queue-file line was printed: one line per process

    $script:RequiredFields = @('id', 'name', 'status', 'priority', 'file', 'created', 'updated')
    # S2402: the vocabulary and the two grammars come from the project profile; the defaults in
    # _profile.ps1 are the canon's own (Sxxxx ids, PLAN/, the thirteen statuses).
    $script:StatusEnum       = $null
    $script:IdPattern        = $null
    # S1620: an archived record's file lives in the archive directory, so the pattern admits that
    # one optional segment. The `_spec_` ban and the id prefix still apply in both locations -
    # archiving must not become a way to smuggle a non-conforming name into the journal.
    $script:FilePattern      = $null
    $script:PriorityMin      = 0
    $script:PriorityMax      = 100
    $script:PriorityDefault  = 50
    $script:StaleWarnDays    = 14
    $script:StaleAlertDays   = 30
    # The leaf files' own: _research-items.ps1, _quiz-questions.ps1, _owner-gate.ps1, _plan-ledger.ps1.
    $script:ResearchSpecRoot = (Get-SzaProjectRoot)
    $script:QuizEntryPattern = '<!-- BlockQuestions entered: (\d{4}-\d{2}-\d{2}) -->'
    $script:OwnerGateVerdictCache = @{}
    $script:PackageFields = @('package', 'packageOrder', 'packageChanged', 'packageNotes')
    if (-not (Get-Variable -Name OverviewRepairRunning -Scope Script -ErrorAction Ignore)) { $script:OverviewRepairRunning = $false }
    # The catalog mutex this script holds; see Enter-CatalogLock.
    $script:CatalogMutex = $null
    # S0144: a portfolio projection asked for while this process holds the lock is noted here and run by
    # Exit-CatalogLock once the lock is free (see Sync-PortfolioProjection).
    $script:ProjectionPending = $false
    # CANONR-1219: defers Clear-OverviewDirtyMarker -LocalOnly from Write-Catalog to Exit-CatalogLock so one delete clears both flags.
    $script:OverviewDirtyLocalPendingClear = $false
    # CANONR-1207: coalesce deferred block-links ops with the portfolio dirty-spool write after Exit-CatalogLock.
    $script:PendingDeferredBlockLinks = $null
    $script:DeferredBlockLinksHandled = $false
    # CANONR-1192: a writer sets this from its -Sync switch right after dot-sourcing this library.
    $script:SzaWriteSync = $false
    # The occupancy and idle markers of a queue row, and the column they start at: see Remove-ReleaseQueueLeaseMarker.
    $script:ReleaseQueueLeaseMarkerPattern = '\s*\[taken\s[^\]]*\]\s*$'
    $script:ReleaseQueueIdleMarkerPattern = '\s*\[idle\s[^\]]*\]\s*$'
    $script:ReleaseQueueIdleMap = $null
    $script:ReleaseQueueMarkerColumn = 98
    Initialize-SpecCatalogContext -ReuseContext $ReuseContext
}
Initialize-SpecCatalogState

function Get-CatalogPath {
    return $script:CatalogPath
}

function Get-ArchivePath {
    return $script:ArchivePath
}

function Get-Now {
    return (Get-Date -Format 'yyyy-MM-dd HH:mm')
}

function Get-Today {
    return (Get-Date -Format 'yyyy-MM-dd')
}

function Get-SzaJsonlCache {
    # Runspace-scoped via $global: rather than AppDomain so parallel runspaces never share PSCustomObject
    # records (concurrent PSObject.Properties reads race and throw NullArray).
    $cache = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaSpecCatalogJsonlCache')
    if ($null -eq $cache) {
        $cache = [System.Collections.Concurrent.ConcurrentDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        $global:SzaSpecCatalogJsonlCache = $cache
    }
    return $cache
}

function Clear-SzaJsonlCache {
    param([string] $Path = '')
    $cache = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaSpecCatalogJsonlCache')
    if ($null -eq $cache) { return }
    if ([string]::IsNullOrWhiteSpace($Path)) { $cache.Clear(); return }
    $norm = [IO.Path]::GetFullPath($Path)
    $removed = $null
    [void]$cache.TryRemove($norm, [ref]$removed)
}

function Read-JsonlFile {
    # Parse one JSONL journal file into a sorted-by-id object array.
    # Missing file -> empty array. Parse errors carry the file name + line.
    # Returns through `return ,` against unrolling, so never pipe a BARE call into a filter: the
    # pipeline enumerates only the outer wrapper and the next command receives the whole
    # collection as one object, which makes a per-member test pass everything through. Wrapping
    # the call - or the pipeline - in @(..) does not fix it (measured 2026-09-03, S2420).
    # Assign the call to a variable first, which unrolls the wrapper, then pipe that variable.
    # In an assignment the extra layer comes straight back off, so @(..) there is harmless -
    # which is why the safe and the broken form look identical at a call site.
    param([Parameter(Mandatory)][string] $Path)
    $normPath = [IO.Path]::GetFullPath($Path)
    $fi = [IO.FileInfo]::new($normPath)
    if (-not $fi.Exists) {
        return ,@()
    }
    $ticks = $fi.LastWriteTimeUtc.Ticks
    $len = $fi.Length
    $cache = Get-SzaJsonlCache
    $cached = $null
    if ($cache.TryGetValue($normPath, [ref]$cached) -and $cached.Ticks -eq $ticks -and $cached.Length -eq $len) {
        return ,$cached.Records
    }
    # The whole text: its read has the compiled fast path, the line form has not (CANONR-1207).
    $raw = ([string](Get-SzaFileDoText -Path $normPath)).Split([char]10)
    if ($null -eq $raw -or $raw.Length -eq 0) {
        $empty = [object[]]@()
        $cache[$normPath] = @{ Ticks = $ticks; Length = $len; Records = $empty }
        return ,$empty
    }
    $fileName = [IO.Path]::GetFileName($normPath)
    $lines = [Collections.Generic.List[string]]::new($raw.Length)
    foreach ($r in $raw) {
        $t = $r.Trim()
        if ($t.Length -gt 0) { $lines.Add($t) }
    }
    $records = New-Object System.Collections.Generic.List[object]
    # One parse for the whole journal. A per-line ConvertFrom-Json costs ~8x more on a file this
    # size, and every catalog script pays it before it can answer anything. The per-line loop is
    # kept as the FALLBACK, because it is the only thing that can name the offending line number -
    # a bulk failure reports an offset into a string nobody can look at.
    try {
        if ($lines.Count -gt 0) {
            foreach ($record in (ConvertFrom-Json -InputObject ('[' + [string]::Join(',', $lines) + ']') -NoEnumerate -DateKind String)) { $records.Add($record) }
        }
    }
    catch {
        $records.Clear()
        $lineNo = 0
        foreach ($trim in $lines) {
            $lineNo++
            try {
                $records.Add(($trim | ConvertFrom-Json -DateKind String))
            } catch {
                throw "Catalog parse error in ${fileName} at line ${lineNo}: $($_.Exception.Message)"
            }
        }
    }
    $sorted = [object[]]@($records | Sort-Object -Property id)
    $cache[$normPath] = @{ Ticks = $ticks; Length = $len; Records = $sorted }
    return ,$sorted
}

function Read-Catalog {
    # Default: active journal only (non-Archived). -IncludeArchived merges the
    # archive journal so full-catalog reviews still see every record.
    param([switch] $IncludeArchived)
    $active = Read-JsonlFile -Path $script:CatalogPath
    if (-not $IncludeArchived) {
        return ,([object[]]@($active))
    }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    $merged = [object[]]@(@($active) + @($archived) | Sort-Object -Property id)
    return ,$merged
}

function Assert-Record {
    param([Parameter(Mandatory)] $Record)
    $props = $Record.PSObject.Properties
    foreach ($f in $script:RequiredFields) {
        $prop = $props[$f]
        if ($null -eq $prop) {
            throw "Record missing required field '$f'."
        }
        if ($null -eq $prop.Value -or "$($prop.Value)" -eq '') {
            throw "Record field '$f' is empty."
        }
    }
    # TASK-FLOW 0.37: a migrated repository keeps the old ids of its closed tickets, so a legacy shape still validates.
    if (-not (Test-SzaTicketId ([string]$Record.id))) {
        throw "Invalid id '$($Record.id)' - must match $((Get-SzaTicketIdPatterns) -join ' or ')."
    }
    # S1504: a ticket name is a slug or a short title - a quote, a backslash or a control character
    # can only arrive from a mis-bound argument fragment, which is how S1474 was silently renamed
    # by a fragment of its own status note. Every one of the 1504 records at the time of writing
    # passes, so this rejects corruption without rejecting any legitimate name.
    if ([string]$Record.name -match '["\\\x00-\x1f]') {
        throw ("Invalid name '{0}' for {1} - a name must not contain a quote, a backslash or a control character (a mis-bound argument fragment is the usual source)." -f $Record.name, $Record.id)
    }
    if ($script:StatusEnum -notcontains $Record.status) {
        throw "Invalid status '$($Record.status)'. Allowed: $($script:StatusEnum -join ', ')."
    }
    $pri = [int]$Record.priority
    if ($pri -lt $script:PriorityMin -or $pri -gt $script:PriorityMax) {
        throw "Invalid priority '$($Record.priority)' - must be in $script:PriorityMin..$script:PriorityMax."
    }
    $fileNorm = ($Record.file -replace '\\', '/')
    if ($fileNorm -notmatch $script:FilePattern) {
        throw "Invalid file path '$($Record.file)' - must match $script:FilePattern (no '_spec_' segment)."
    }
    if ($fileNorm -match '\.\.') {
        throw "Invalid file path '$($Record.file)' - must not contain '..' segments."
    }
}

function Format-CatalogLines {
    # Validate + shape records into stable-key-order compact JSONL lines.
    # Shared by the active (Write-Catalog) and archive (Write-ArchiveCatalog) writers.
    # S2400: an empty set formats to zero lines; Mandatory rejected it while Write-ArchiveCatalog
    # advertised "empty set allowed", so the claim held only until the first empty write.
    param([AllowEmptyCollection()][object[]] $Records = @())
    $sorted = @($Records | Sort-Object -Property id)
    # CANONR-1545: the warm process of pqtickets keeps the lines this function has produced. A record that serializes to
    # one of them as it stands has that line's keys, order and value types: it is shaped and was validated already.
    # Without the set (every other caller) each record is validated and shaped.
    $known = [AppDomain]::CurrentDomain.GetData('SzaCatalogLines')
    # A row that moves shifts the order of every row after it: the set is emptied before it grows without end.
    if ($null -ne $known -and $known.Count -gt 20000) { $known.Clear() }
    if ($null -eq $known) { foreach ($r in $sorted) { Assert-Record -Record $r } }
    $lines = [System.Collections.Generic.List[string]]::new($sorted.Length)
    # Use ConvertTo-Json's serializer directly to avoid starting a pipeline per row.
    $jsonContext = [Microsoft.PowerShell.Commands.JsonObject+ConvertToJsonContext]::new(5, $false, $true)
    $fixedSet = [System.Collections.Generic.HashSet[string]]::new([string[]]@('id','name','status','priority','tier','file','created','updated'), [StringComparer]::Ordinal)
    foreach ($r in $sorted) {
        if ($null -ne $known) {
            $plain = [Microsoft.PowerShell.Commands.JsonObject]::ConvertToJson($r, [ref]$jsonContext)
            if ($known.Contains($plain)) { $lines.Add($plain); continue }
            Assert-Record -Record $r
        }
        # Re-shape to a fixed key order for stable diffs.
        $props = $r.PSObject.Properties
        $ordered = [ordered]@{
            id       = [string]$r.id
            name     = [string]$r.name
            status   = [string]$r.status
            priority = [int]$r.priority
        }
        $tierProp = $props['tier']
        if ($null -ne $tierProp -and $null -ne $tierProp.Value -and "$($tierProp.Value)" -ne '') {
            $ordered['tier'] = [int]$tierProp.Value
        }
        $ordered['file']    = [string]$r.file
        $ordered['created'] = [string]$r.created
        $ordered['updated'] = [string]$r.updated
        $extraKeys = [System.Collections.Generic.List[string]]::new()
        foreach ($prop in $props) {
            if (-not $fixedSet.Contains($prop.Name)) { $extraKeys.Add($prop.Name) }
        }
        $extraKeys.Sort([StringComparer]::Ordinal)
        foreach ($k in $extraKeys) {
            $ordered[$k] = $props[$k].Value
        }
        $line = [Microsoft.PowerShell.Commands.JsonObject]::ConvertToJson($ordered, [ref]$jsonContext)
        $lines.Add($line)
        if ($null -ne $known) { $null = $known.Add($line) }
    }
    return $lines
}

function Find-Record {
    # Resolve by id against the active journal, falling back to the archive
    # journal on a miss so archived tickets stay reachable transparently.
    # TASK-FLOW 0.37: an id a prefix migration replaced resolves to the record that carries it in `formerIds`.
    param([Parameter(Mandatory)][string] $Id)
    $active = Read-JsonlFile -Path $script:CatalogPath
    foreach ($r in $active) {
        if ($r.id -eq $Id) { return $r }
    }
    foreach ($r in $active) {
        if (Test-RecordFormerId -Record $r -Id $Id) { return $r }
    }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    foreach ($r in $archived) {
        if ($r.id -eq $Id) { return $r }
    }
    foreach ($r in $archived) {
        if (Test-RecordFormerId -Record $r -Id $Id) { return $r }
    }
    return $null
}

function Test-RecordFormerId {
    # Whether a record lists the id among the old ids a prefix migration gave it (the optional field `formerIds`).
    param($Record, [string] $Id)
    if ($null -eq $Record -or -not $Id) { return $false }
    $p = $Record.PSObject.Properties['formerIds']
    if ($null -eq $p -or $null -eq $p.Value) { return $false }
    foreach ($f in @($p.Value)) { if ([string]$f -ieq $Id) { return $true } }
    return $false
}

function Resolve-CatalogId {
    # The current id for an id or a former id (TASK-FLOW 0.37). An id no record carries is returned unchanged, so the
    # caller's own "not found" message still names what was asked for.
    param([Parameter(Mandatory)][string] $Id)
    # Check an already-cached active journal before touching disk again (CANONR-1219).
    if ($script:CatalogPath -and [System.IO.File]::Exists($script:CatalogPath)) {
        $normCat = [IO.Path]::GetFullPath($script:CatalogPath)
        $fiCat = [IO.FileInfo]::new($normCat)
        $catCache = Get-SzaJsonlCache
        $cachedCat = $null
        if ($catCache.TryGetValue($normCat, [ref]$cachedCat) -and $cachedCat.Ticks -eq $fiCat.LastWriteTimeUtc.Ticks -and $cachedCat.Length -eq $fiCat.Length) {
            foreach ($r in $cachedCat.Records) { if ($r.id -eq $Id) { return [string]$r.id } }
            foreach ($r in $cachedCat.Records) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
        } elseif ($Id -cmatch '\A[A-Za-z0-9-]+\z') {
            # The usual answer without a parse: the ledger writer puts the id first, so a line that opens with this very id is
            # its record. The caller parses the journal again under the lock anyway (CANONR-1207).
            $text = "`n" + (Get-SzaFileDoText -Path $script:CatalogPath)
            if ($text.Contains("`n{`"id`":`"$Id`",", [StringComparison]::Ordinal)) { return $Id }
        }
    }
    $active = Read-JsonlFile -Path $script:CatalogPath
    foreach ($r in $active) { if ($r.id -eq $Id) { return [string]$r.id } }
    foreach ($r in $active) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
    $archived = Read-JsonlFile -Path $script:ArchivePath
    foreach ($r in $archived) { if ($r.id -eq $Id) { return [string]$r.id } }
    foreach ($r in $archived) { if (Test-RecordFormerId -Record $r -Id $Id) { return [string]$r.id } }
    return $Id
}

function Resolve-SpecPath {
    # Resolve a record's `file` (repo-relative, e.g. 'PLAN/S0290_*.md') or an
    # already-absolute path to an absolute filesystem path.
    param([Parameter(Mandatory)][string] $PathRef)
    $p = $PathRef -replace '/', '\'
    if ([System.IO.Path]::IsPathRooted($p)) { return $p }
    return (Join-Path $script:RepoRoot $p)
}

function Get-DaysSinceUpdated {
    param([Parameter(Mandatory)][string] $Updated)
    try {
        $dt = [datetime]::ParseExact($Updated, 'yyyy-MM-dd HH:mm', $null)
        $span = (Get-Date) - $dt
        return [int][math]::Floor($span.TotalDays)
    } catch {
        return -1
    }
}

function Get-StaleLevel {
    param([Parameter(Mandatory)][string] $Status, [Parameter(Mandatory)][int] $Days)
    # Frozen states ignore staleness.
    $frozen = @('Verified', 'Archived', 'Implemented')
    if ($frozen -contains $Status) { return 'fresh' }
    if ($Days -lt 0)                          { return 'unknown' }
    if ($Days -ge $script:StaleAlertDays)     { return 'alert' }
    if ($Days -ge $script:StaleWarnDays)      { return 'warn' }
    return 'fresh'
}

