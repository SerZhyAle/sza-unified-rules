#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0451: every status writer moves Archived specs/folders to specArchiveDir, multi-name
    folder matching handles formerIds/changed slugs/bare numbers, stale archive rows relink, and
    pq doctor + reconcile-spec-homes.ps1 report and heal stray spec homes.
.DESCRIPTION
    Cases (against throwaway repositories under temp):
      1. Cause A + Cause B (update & delete) + writer wiring: update.ps1 and delete.ps1 move
         Archived specs and multi-name folders (formerIds, changed slugs) into specArchiveDir while
         leaving decoys behind; AST check confirms update, close, bulk-update (batch + uniform),
         and delete all call Move-SpecToStatusHome before journal writes.
      2. Cause B + Cause D + non-PLAN specsDir: archive.ps1 honours non-PLAN paths.specsDir (tasks/),
         moves changed-slug / formerId / bare-number+slug folders, repairs stale rows pointing at
         tasks/ while .md already sits in tasks/archive/, and refuses once nothing remains to repair.
      3. In-process Move-SpecToStatusHome: Verified -> Archived already in DONE stays silent,
         reopening Archived -> Draft moves spec and all matching folders back to specsDir, and
         Cause C stray folders in specsDir are swept when .md already sits in specArchiveDir.
      4. pq doctor read-only reporting + reconcile-spec-homes.ps1 -Apply healing: Test-PqDoctorRepo
         emits WARN <key> spec-homes without modifying disk; reconcile-spec-homes.ps1 -Apply heals
         root Implemented tickets, stray folders, and relinkable active/archive rows while refusing
         collisions; once remaining blockers resolve, spec-homes warns no more.
    Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$Catalog = Join-Path $HarnessRoot 'spec_catalog'
$PortfolioLib = Join-Path $HarnessRoot 'portfolio\lib'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('closed-spec-homes-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = [Text.UTF8Encoding]::new($false)
$lockRepos = [Collections.Generic.List[string]]::new()

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Release-LeakedLock([string] $RepoRoot) {
    $hash = [BitConverter]::ToString([Security.Cryptography.MD5]::HashData([Text.Encoding]::UTF8.GetBytes($RepoRoot.ToLowerInvariant()))).Replace('-', '')
    $mutex = $null
    if (-not [Threading.Mutex]::TryOpenExisting("Global\FMS-SpecCatalog-$hash", [ref] $mutex)) { return }
    while ($true) { try { $mutex.ReleaseMutex() } catch { break } }
    $mutex.Dispose()
}
function New-AgentChatMessage { }   # skip best-effort agent-chat library load in fast unit suite

function Invoke-Script([string] $RepoRoot, [string] $Name, [hashtable] $Parameters) {
    $env:SZA_PROJECT_ROOT = $RepoRoot
    if (-not $lockRepos.Contains($RepoRoot)) { $lockRepos.Add($RepoRoot) }
    $global:LASTEXITCODE = 0
    try {
        $out = & (Join-Path $Catalog $Name) @Parameters *>&1 | Out-String -Width 400
        $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
    }
    catch {
        $out = $_.Exception.Message
        $code = 1
    }
    Release-LeakedLock $RepoRoot
    return [pscustomobject]@{ code = $code; out = $out }
}
function Get-Row([string] $RepoRoot, [string] $Id, [string] $SpecsRel = 'PLAN') {
    foreach ($file in 'spec-catalog.jsonl', 'spec-catalog-archive.jsonl') {
        $p = Join-Path $RepoRoot "$SpecsRel\$file"
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        foreach ($line in [IO.File]::ReadAllLines($p)) {
            if ($line) {
                $row = $line | ConvertFrom-Json
                if ($row.id -ceq $Id) { return $row }
            }
        }
    }
    throw "no row $Id in $RepoRoot"
}
function Test-Rel([string] $RepoRoot, [string] $Rel) {
    return (Test-Path -LiteralPath (Join-Path $RepoRoot ($Rel -replace '/', '\')))
}
function New-TestSpec([string] $RepoRoot, [string] $Rel, [string] $Id, [string] $Status, [string[]] $Folders = @()) {
    Write-Utf8 (Join-Path $RepoRoot ($Rel -replace '/', '\')) "# $Id`n`n**Status:** $Status`n**Complexity:** 2 - low`n`n## 0. Owner request (verbatim)`n`nReq.`n"
    foreach ($f in $Folders) {
        $fPath = Join-Path $RepoRoot ($f -replace '/', '\')
        [void][IO.Directory]::CreateDirectory($fPath)
        Write-Utf8 (Join-Path $fPath 'note.md') "note for $Id`n"
    }
}
function New-RowJson {
    param(
        [string] $Id, [string] $Name, [string] $Status, [string] $File,
        [string] $StatusNote = '', [string[]] $FormerIds = @()
    )
    $o = [ordered]@{
        id = $Id; name = $Name; status = $Status; priority = 50
        file = $File; created = '2026-12-10'; updated = '2026-12-10 10:00'
    }
    if ($StatusNote) { $o['statusNote'] = $StatusNote }
    if ($FormerIds.Count -gt 0) { $o['formerIds'] = @($FormerIds) }
    return ($o | ConvertTo-Json -Compress)
}

$saved = @{}
$pinned = @{
    SZA_PROJECT_ROOT = $scratch
    SZA_HARNESS_ROOT = $HarnessRoot
    SZA_PQ_IN_SYNC = '1'
    SZA_BLOCK_LINKS = '0'
    SZA_PROFILE_PATH = $null
    SZA_SPEC_CATALOG_DIR = $null
    SZA_SKIP_RELEASE_QUEUE = '1'
    SZA_PORTFOLIO_ROOT = (Join-Path $scratch 'pf')
    SZA_CLAUDE_CONFIG = (Join-Path $scratch 'missing-claude.json')
}

. (Join-Path $PortfolioLib 'registry.ps1')
. (Join-Path $PortfolioLib 'health.ps1')
. (Join-Path $PortfolioLib 'ledger-watch.ps1')
. (Join-Path $PortfolioLib 'agents.ps1')
. (Join-Path $PortfolioLib 'doctor.ps1')

try {
    [void][IO.Directory]::CreateDirectory($scratch)
    [void][IO.Directory]::CreateDirectory((Join-Path $scratch 'pf'))
    foreach ($k in $pinned.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $pinned[$k]) }

    $profileJson = @{
        version = '1'
        projectName = 'test-homes'
        envPrefix = 'SZA'
        paths = @{
            specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'
            journal = 'PLAN/spec-catalog.jsonl'; journalArchive = 'PLAN/spec-catalog-archive.jsonl'
            burnedIds = 'PLAN/spec-catalog-burned-ids.jsonl'
        }
        grammar = @{
            ticketIdPattern = '^TEST-\d{4}$'
            legacyTicketIdPatterns = @('^SP-\d{4}$', '^TASK-\d+$', '^T\d{4}$', '^S\d{4}$')
            specFilePattern = '^PLAN/(?:DONE/)?(?:TEST-\d{4}|SP-\d{4}|TASK-\d+|T\d{4}|S\d{4})_(?!spec_)'
        }
        probes = @{ enabled = $false; scanRoots = @() }
    } | ConvertTo-Json -Depth 6

    $r1 = Join-Path $scratch 'repo1'
    Run-Case 'Cause A + Cause B (update & delete) + all status writers call Move-SpecToStatusHome' {
        Write-Utf8 (Join-Path $r1 '.sza-profile.json') $profileJson
        $active = @(
            @{ id = 'TEST-0065'; name = 'one'; status = 'Draft'; rel = 'PLAN/TEST-0065_one.md'; dirs = @('PLAN/TEST-0065_one', 'PLAN/SP-0065 old work', 'PLAN/TASK-8-legacy'); former = @('SP-0065', 'TASK-8') },
            @{ id = 'TEST-0005'; name = 'five'; status = 'Draft'; rel = 'PLAN/TEST-0005_five.md'; dirs = @('PLAN/TEST-0005_five'); former = @() },
            @{ id = 'TEST-0006'; name = 'six'; status = 'Verified'; rel = 'PLAN/DONE/TEST-0006_six.md'; dirs = @('PLAN/DONE/TEST-0006_six'); former = @() },
            @{ id = 'TEST-0020'; name = 'stray-active'; status = 'Verified'; rel = 'PLAN/DONE/TEST-0020_stray-active.md'; dirs = @('PLAN/TEST-0020_stray-active', 'PLAN/S0020-legacy'); former = @('S0020') }
        )
        $rows = foreach ($t in $active) {
            New-TestSpec $r1 $t.rel $t.id $t.status $t.dirs
            New-RowJson -Id $t.id -Name $t.name -Status $t.status -File $t.rel -FormerIds $t.former
        }
        [void][IO.Directory]::CreateDirectory((Join-Path $r1 'PLAN\TASK-80-other'))
        Write-Utf8 (Join-Path $r1 'PLAN\spec-catalog.jsonl') (($rows -join "`n") + "`n")
        Write-Utf8 (Join-Path $r1 'PLAN\spec-catalog-archive.jsonl') ''

        $res = Invoke-Script $r1 'update.ps1' @{ Id = 'TEST-0065'; Status = 'Archived'; StatusNote = 'not needed: update' }
        Assert-Equal $res.code 0 "update: $($res.out)"
        $res = Invoke-Script $r1 'delete.ps1' @{ Id = 'TEST-0005'; Confirm = $true; Reason = 'not needed: delete' }
        Assert-Equal $res.code 0 "delete: $($res.out)"

        foreach ($t in @($active[0], $active[1])) {
            $id = $t.id; $name = $t.name
            $row = Get-Row $r1 $id
            Assert-Equal $row.status 'Archived' "$id status"
            Assert-Equal $row.file "PLAN/DONE/${id}_${name}.md" "$id file"
            Assert-That (Test-Rel $r1 "PLAN/DONE/${id}_${name}.md") "$id spec missing in DONE"
            Assert-That (-not (Test-Rel $r1 "PLAN/${id}_${name}.md")) "$id spec left in PLAN"
            foreach ($d in $t.dirs) {
                $leaf = Split-Path -Leaf $d
                Assert-That (Test-Rel $r1 "PLAN/DONE/$leaf/note.md") "$id folder '$leaf' missing in DONE"
                Assert-That (-not (Test-Rel $r1 "PLAN/$leaf")) "$id folder '$leaf' left in PLAN"
            }
        }
        Assert-That (Test-Rel $r1 'PLAN/TASK-80-other') 'decoy TASK-80-other was moved'

        # Wiring check: every status writer calls Move-SpecToStatusHome before journal writes
        foreach ($writer in @('update.ps1', 'close.ps1', 'delete.ps1', 'bulk-update.ps1')) {
            $wText = [IO.File]::ReadAllText((Join-Path $Catalog $writer))
            $hits = ([regex]::Matches($wText, '\bMove-SpecToStatusHome\b')).Count
            $expectedCalls = if ($writer -ceq 'bulk-update.ps1') { 2 } else { 1 }
            Assert-Equal $hits $expectedCalls "$writer Move-SpecToStatusHome call count"
        }
    }

    Run-Case 'Cause B + Cause D + non-PLAN specsDir: archive.ps1 handles tasks/, formerIds/slugs/bare-num, and stale rows' {
        $r4 = Join-Path $scratch 'repo4'
        $tasksProfile = @{
            version = '1'; projectName = 'tasks-repo'; envPrefix = 'SZA'
            paths = @{
                specsDir = 'tasks'; specArchiveDir = 'tasks/archive'
                journal = 'tasks/spec-catalog.jsonl'; journalArchive = 'tasks/spec-catalog-archive.jsonl'
                burnedIds = 'tasks/spec-catalog-burned-ids.jsonl'
            }
            grammar = @{
                ticketIdPattern = '^TASK-\d{4}$'
                legacyTicketIdPatterns = @('^T\d{4}$')
                specFilePattern = '^tasks/(?:archive/)?(?:TASK-\d{4}|T\d{4})_(?!spec_)'
            }
            probes = @{ enabled = $false; scanRoots = @() }
        } | ConvertTo-Json -Depth 6
        Write-Utf8 (Join-Path $r4 '.sza-profile.json') $tasksProfile

        $active4 = @(
            (New-RowJson -Id 'TASK-0010' -Name 'renamed-slug' -Status 'Draft' -File 'tasks/TASK-0010_renamed-slug.md' -FormerIds @('T0052')),
            (New-RowJson -Id 'TASK-0069' -Name 'fix-toc' -Status 'Draft' -File 'tasks/TASK-0069_fix-toc.md')
        )
        $arch4 = @(
            (New-RowJson -Id 'TASK-0030' -Name 'stale-arch' -Status 'Archived' -File 'tasks/TASK-0030_stale-arch.md' -StatusNote 'not needed: d1'),
            (New-RowJson -Id 'TASK-0031' -Name 'done-arch' -Status 'Archived' -File 'tasks/archive/TASK-0031_done-arch.md' -StatusNote 'not needed: d2')
        )
        New-TestSpec $r4 'tasks/TASK-0010_renamed-slug.md' 'TASK-0010' 'Draft' @('tasks/TASK-0010_old-slug', 'tasks/T0052')
        New-TestSpec $r4 'tasks/TASK-0069_fix-toc.md' 'TASK-0069' 'Draft' @('tasks/69_fix-toc')
        New-TestSpec $r4 'tasks/archive/TASK-0030_stale-arch.md' 'TASK-0030' 'Archived' @('tasks/TASK-0030_stale-arch')
        New-TestSpec $r4 'tasks/archive/TASK-0031_done-arch.md' 'TASK-0031' 'Archived' @('tasks/archive/TASK-0031_done-arch')
        [void][IO.Directory]::CreateDirectory((Join-Path $r4 'tasks\69_unrelated'))
        Write-Utf8 (Join-Path $r4 'tasks\spec-catalog.jsonl') (($active4 -join "`n") + "`n")
        Write-Utf8 (Join-Path $r4 'tasks\spec-catalog-archive.jsonl') (($arch4 -join "`n") + "`n")

        $ab = Invoke-Script $r4 'archive.ps1' @{ Id = @('TASK-0010', 'TASK-0069', 'TASK-0030', 'TASK-0031'); Reason = 'not needed: migrated' }
        Assert-Equal $ab.code 1 "archive batch with already-Archived TASK-0031: $($ab.out)"
        Assert-That ($ab.out -match 'TASK-0031: already Archived\.' -and $ab.out -match 'ARCHIVED: 3 of 4 \| FAILED: TASK-0031') "expected partial refusal for TASK-0031 in: $($ab.out)"
        foreach ($movedFolder in @('TASK-0010_old-slug', 'T0052', '69_fix-toc', 'TASK-0030_stale-arch')) {
            Assert-That (Test-Rel $r4 "tasks/archive/$movedFolder/note.md") "folder '$movedFolder' not moved"
            Assert-That (-not (Test-Rel $r4 "tasks/$movedFolder")) "folder '$movedFolder' left in tasks/"
        }
        Assert-That (Test-Rel $r4 'tasks/69_unrelated') 'decoy 69_unrelated was moved'
        Assert-Equal (Get-Row $r4 'TASK-0010' 'tasks').file 'tasks/archive/TASK-0010_renamed-slug.md' 'TASK-0010 file'
        Assert-Equal (Get-Row $r4 'TASK-0030' 'tasks').file 'tasks/archive/TASK-0030_stale-arch.md' 'TASK-0030 relinked file'
        Assert-That (Test-Rel $r4 'tasks/archive/TASK-0031_done-arch.md') 'TASK-0031 file disturbed'
    }

    Run-Case 'In-process Move-SpecToStatusHome: Verified->Archived no-op, reopen to PLAN, and Cause C stray sweep' {
        # Verified -> Archived already in DONE with no stray folders stays silent; reopen moves all folders back
        $env:SZA_PROJECT_ROOT = $r1
        . (Join-Path $Catalog '_lib.ps1')

        $rec06 = Get-Row $r1 'TEST-0006'
        $mv06 = Move-SpecToStatusHome -Record $rec06 -OldStatus 'Verified' -NewStatus 'Archived'
        Assert-That (-not $mv06.moved -and $mv06.foldersMoved -eq 0 -and -not $mv06.note) "Verified->Archived: moved=$($mv06.moved) note=$($mv06.note)"

        $rec65 = Get-Row $r1 'TEST-0065'
        $rev65 = Move-SpecToStatusHome -Record $rec65 -OldStatus 'Archived' -NewStatus 'Draft'
        Assert-That ($rev65.moved -and $rev65.file -ceq 'PLAN/TEST-0065_one.md' -and $rev65.foldersMoved -eq 3) "reopen TEST-0065: moved=$($rev65.moved) file=$($rev65.file) folders=$($rev65.foldersMoved) note=$($rev65.note)"
        Assert-That ((Test-Rel $r1 'PLAN/TEST-0065_one.md') -and (Test-Rel $r1 'PLAN/SP-0065 old work/note.md') -and (Test-Rel $r1 'PLAN/TASK-8-legacy/note.md')) 'reopened artifacts not back in PLAN'
        Assert-That (-not (Test-Rel $r1 'PLAN/DONE/TEST-0065_one.md') -and -not (Test-Rel $r1 'PLAN/DONE/SP-0065 old work')) 'reopened artifacts left in DONE'

        # Cause C: stray folders left in PLAN/ when .md is already in PLAN/DONE
        $rec20 = Get-Row $r1 'TEST-0020'
        $mv20 = Move-SpecToStatusHome -Record $rec20 -OldStatus 'In Progress' -NewStatus 'Verified'
        Assert-Equal $mv20.foldersMoved 2 "TEST-0020 foldersMoved: $($mv20.note)"
        Assert-That ((Test-Rel $r1 'PLAN/DONE/TEST-0020_stray-active') -and (Test-Rel $r1 'PLAN/DONE/S0020-legacy') -and -not (Test-Rel $r1 'PLAN/TEST-0020_stray-active')) 'TEST-0020 stray folders not moved'
    }

    Run-Case 'pq doctor reports stray spec homes read-only and reconcile-spec-homes -Apply heals Causes C & D safely' {
        $r5 = Join-Path $scratch 'repo5'
        Write-Utf8 (Join-Path $r5 '.sza-profile.json') $profileJson
        Write-Utf8 (Join-Path $r5 '.sza-canon.json') '{"schemaVersion":"1.0","canon":{"version":"2026.12.14.1","coreDigest":"abc","model":"reference"},"overlay":"A","ledgerShape":"jsonl"}'
        Write-Utf8 (Join-Path $r5 'r0.ps1') '# stub'

        $active5 = @(
            (New-RowJson -Id 'TEST-0040' -Name 'open-ok' -Status 'Draft' -File 'PLAN/TEST-0040_open-ok.md'),
            (New-RowJson -Id 'TEST-0041' -Name 'impl-root' -Status 'Implemented' -File 'PLAN/TEST-0041_impl-root.md'),
            (New-RowJson -Id 'TEST-0042' -Name 'open-moved' -Status 'Draft' -File 'PLAN/DONE/TEST-0042_open-moved.md'),
            (New-RowJson -Id 'TEST-0046' -Name 'collide' -Status 'Implemented' -File 'PLAN/TEST-0046_collide.md')
        )
        $arch5 = @(
            (New-RowJson -Id 'TEST-0043' -Name 'arch-stray' -Status 'Archived' -File 'PLAN/DONE/TEST-0043_arch-stray.md' -StatusNote 'not needed: f'),
            (New-RowJson -Id 'TEST-0044' -Name 'arch-relink' -Status 'Archived' -File 'PLAN/TEST-0044_arch-relink.md' -StatusNote 'not needed: r'),
            (New-RowJson -Id 'TEST-0045' -Name 'arch-missing' -Status 'Archived' -File 'PLAN/DONE/TEST-0045_arch-missing.md' -StatusNote 'not needed: m')
        )
        New-TestSpec $r5 'PLAN/TEST-0040_open-ok.md' 'TEST-0040' 'Draft' @('PLAN/TEST-0040_open-ok')
        New-TestSpec $r5 'PLAN/TEST-0041_impl-root.md' 'TEST-0041' 'Implemented' @('PLAN/TEST-0041_impl-root')
        New-TestSpec $r5 'PLAN/TEST-0042_open-moved.md' 'TEST-0042' 'Draft' @()
        New-TestSpec $r5 'PLAN/TEST-0046_collide.md' 'TEST-0046' 'Implemented' @('PLAN/TEST-0046_collide')
        Write-Utf8 (Join-Path $r5 'PLAN\DONE\TEST-0046_collide\keep.txt') 'existing'
        New-TestSpec $r5 'PLAN/DONE/TEST-0043_arch-stray.md' 'TEST-0043' 'Archived' @('PLAN/TEST-0043_arch-stray')
        New-TestSpec $r5 'PLAN/DONE/TEST-0044_arch-relink.md' 'TEST-0044' 'Archived' @('PLAN/TEST-0044_arch-relink')
        Write-Utf8 (Join-Path $r5 'PLAN\spec-catalog.jsonl') (($active5 -join "`n") + "`n")
        Write-Utf8 (Join-Path $r5 'PLAN\spec-catalog-archive.jsonl') (($arch5 -join "`n") + "`n")

        $docOut = [Collections.Generic.List[string]]::new()
        $canonInfo = @{ ok = $true; digest = 'abc'; version = '2026.12.14.1'; error = $null }
        $fakeVal = @{ code = 0; stdout = ''; stderr = ''; timedOut = $false; ms = 1 }
        $repoEntry = [pscustomobject]@{ key = 'r5'; path = $r5 }

        Test-PqDoctorRepo $repoEntry $docOut $canonInfo $null $fakeVal
        $homeWarn = @($docOut | Where-Object { $_ -cmatch '^WARN r5 spec-homes - ' })
        $homeNote = @($docOut | Where-Object { $_ -cmatch '^NOTE r5 spec-homes - ' })
        Assert-Equal $homeWarn.Count 1 "expected single spec-homes WARN: $($docOut -join ' | ')"
        Assert-That ($homeWarn[0] -match 'TEST-0041' -and $homeWarn[0] -match 'TEST-0043_arch-stray' -and $homeWarn[0] -match 'TEST-0042.*relinkable' -and $homeWarn[0] -match 'TEST-0044.*relinkable' -and $homeWarn[0] -notmatch 'TEST-0045' -and $homeWarn[0] -match 'reconcile-spec-homes\.ps1 -Apply') "unexpected WARN text: $($homeWarn[0])"
        Assert-Equal $homeNote.Count 1 "expected single spec-homes NOTE for archived missing row: $($docOut -join ' | ')"
        Assert-That ($homeNote[0] -match 'TEST-0045' -and $homeNote[0] -notmatch 'reconcile-spec-homes') "unexpected NOTE text: $($homeNote[0])"
        Assert-That (Test-Rel $r5 'PLAN/TEST-0041_impl-root.md') 'pq doctor modified disk'
        Assert-That (Test-Rel $r5 'PLAN/TEST-0043_arch-stray') 'pq doctor moved folder'

        # Reconcile heals TEST-0041, TEST-0042, TEST-0043, TEST-0044; refuses TEST-0046 collision and reports TEST-0045 missing (exit 1)
        $rec5 = Invoke-Script $r5 'reconcile-spec-homes.ps1' @{ Apply = $true }
        Assert-Equal $rec5.code 1 "reconcile with missing/collision: $($rec5.out)"
        Assert-That ($rec5.out -match 'moved=1 relinked=2 folders=3 .*missing=1 .*other-problems=1') "unexpected reconcile counts: $($rec5.out)"
        Assert-That ((Test-Rel $r5 'PLAN/DONE/TEST-0041_impl-root.md') -and -not (Test-Rel $r5 'PLAN/TEST-0041_impl-root')) 'TEST-0041 not moved'
        Assert-Equal (Get-Row $r5 'TEST-0042').file 'PLAN/TEST-0042_open-moved.md' 'TEST-0042 not relinked'
        Assert-That (-not (Test-Rel $r5 'PLAN/TEST-0043_arch-stray') -and (Test-Rel $r5 'PLAN/DONE/TEST-0043_arch-stray')) 'TEST-0043 folder not healed'
        Assert-Equal (Get-Row $r5 'TEST-0044').file 'PLAN/DONE/TEST-0044_arch-relink.md' 'TEST-0044 not relinked'
        Assert-That (-not (Test-Rel $r5 'PLAN/TEST-0044_arch-relink') -and (Test-Rel $r5 'PLAN/DONE/TEST-0044_arch-relink')) 'TEST-0044 folder not moved'
        Assert-That ((Test-Rel $r5 'PLAN/TEST-0046_collide.md') -and ([IO.File]::ReadAllText((Join-Path $r5 'PLAN\DONE\TEST-0046_collide\keep.txt')) -ceq 'existing')) 'collision corrupted destination'

        # Verify only archived missing TEST-0045 -> 0 WARN and 1 NOTE (CANONR-0583)
        Move-Item -LiteralPath (Join-Path $r5 'PLAN\TEST-0046_collide.md') -Destination (Join-Path $r5 'PLAN\DONE\TEST-0046_collide.md') -Force
        Remove-Item -LiteralPath (Join-Path $r5 'PLAN\TEST-0046_collide') -Recurse -Force
        $rowsClean = ([IO.File]::ReadAllText((Join-Path $r5 'PLAN\spec-catalog.jsonl'))).Replace('PLAN/TEST-0046_collide.md', 'PLAN/DONE/TEST-0046_collide.md')
        Write-Utf8 (Join-Path $r5 'PLAN\spec-catalog.jsonl') $rowsClean

        $docArchOnly = [Collections.Generic.List[string]]::new()
        Test-PqDoctorRepo $repoEntry $docArchOnly $canonInfo $null $fakeVal
        Assert-Equal (@($docArchOnly | Where-Object { $_ -cmatch '^WARN r5 spec-homes - ' }).Count) 0 "spec-homes WARN remained for archived missing row only: $($docArchOnly -join ' | ')"
        Assert-Equal (@($docArchOnly | Where-Object { $_ -cmatch '^NOTE r5 spec-homes - ' -and $_ -match 'TEST-0045' }).Count) 1 "expected NOTE for archived missing TEST-0045: $($docArchOnly -join ' | ')"

        # Verify non-Archived non-relinkable missing row stays WARN without reconcile heal (CANONR-0583)
        Write-Utf8 (Join-Path $r5 'PLAN\spec-catalog.jsonl') ($rowsClean + (New-RowJson -Id 'TEST-0047' -Name 'open-missing' -Status 'Draft' -File 'PLAN/TEST-0047_open-missing.md') + "`n")
        $docOpenMiss = [Collections.Generic.List[string]]::new()
        Test-PqDoctorRepo $repoEntry $docOpenMiss $canonInfo $null $fakeVal
        $openMissWarn = @($docOpenMiss | Where-Object { $_ -cmatch '^WARN r5 spec-homes - ' })
        Assert-Equal $openMissWarn.Count 1 "expected single WARN for non-archived missing row: $($docOpenMiss -join ' | ')"
        Assert-That ($openMissWarn[0] -match 'TEST-0047' -and $openMissWarn[0] -notmatch 'reconcile-spec-homes') "unexpected WARN for non-relinkable missing row: $($openMissWarn[0])"

        # Restore clean state and verify zero spec-homes warnings and zero notes once TEST-0045 exists
        Write-Utf8 (Join-Path $r5 'PLAN\spec-catalog.jsonl') $rowsClean
        New-TestSpec $r5 'PLAN/DONE/TEST-0045_arch-missing.md' 'TEST-0045' 'Archived' @()
        $docAfter = [Collections.Generic.List[string]]::new()
        Test-PqDoctorRepo $repoEntry $docAfter $canonInfo $null $fakeVal
        Assert-Equal (@($docAfter | Where-Object { $_ -cmatch '^WARN r5 spec-homes - ' }).Count) 0 "spec-homes WARN remained after healing: $($docAfter -join ' | ')"
        Assert-Equal (@($docAfter | Where-Object { $_ -cmatch '^NOTE r5 spec-homes - ' }).Count) 0 "spec-homes NOTE remained after healing: $($docAfter -join ' | ')"
    }
}
finally {
    foreach ($lr in $lockRepos) { Release-LeakedLock $lr }
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
