#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0276: TASK-FLOW rule 70 relocation rewrites relative Markdown links whose targets stayed behind.

.DESCRIPTION
    Throwaway repository testing Update-SpecRelativeLinks and Move-SpecToStatusHome end to end.
    Cases:
      1. Move to nested archive deepens links whose targets stayed behind and preserves links that moved together.
      2. Reopening back to an open status restores all relative links symmetrically.
      3. Percent-encoded, angle-bracketed with title, image, and balanced-paren links rewrite and preserve CRLF.
      4. Sibling (non-nested) archive directory adjusts relative links both ways.
      5. Real update.ps1 rewrites both repo-rooted own citations and relative sibling links; refused move touches nothing.

    One pwsh child. -KeepScratch leaves the repository for inspection.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$update = Join-Path $harness 'spec_catalog\update.ps1'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('spec-relocated-links-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'r'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR', 'SZA_BLOCK_LINKS', 'SZA_PQ_NO_PROJECTION') {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n)
}

function Write-Profile([string] $SpecsDir, [string] $ArchiveDir) {
    $specsTrim = $SpecsDir.TrimEnd('/')
    $archTrim = $ArchiveDir.TrimEnd('/')
    $escSpecs = [regex]::Escape($specsTrim)
    $pat = if ($archTrim.StartsWith($specsTrim + '/')) {
        $archLeaf = $archTrim.Substring($specsTrim.Length).TrimStart('/')
        "^$escSpecs/($([regex]::Escape($archLeaf))/)?S\d{4}_(?!spec_)"
    } else {
        "^($escSpecs|$([regex]::Escape($archTrim)))/S\d{4}_(?!spec_)"
    }
    $p = [ordered]@{
        version = '1'; projectName = 'scratch'; envPrefix = 'SZA'
        paths   = [ordered]@{
            specsDir       = $SpecsDir
            specArchiveDir = $ArchiveDir
            journal        = "$SpecsDir/spec-catalog.jsonl"
            journalArchive = "$SpecsDir/spec-catalog-archive.jsonl"
            burnedIds      = "$SpecsDir/spec-catalog-burned-ids.jsonl"
        }
        grammar = [ordered]@{ specFilePattern = $pat }
        probes  = [ordered]@{ enabled = $false }
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), ($p | ConvertTo-Json -Depth 5))
    $script:SzaProfileCache = $null
    $script:FilePattern = $pat
}

function Write-Utf8NoBom([string] $Rel, [string] $Text) {
    $full = Join-Path $repo $Rel
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($full, $Text, [Text.UTF8Encoding]::new($false))
}

function Assert-RelTargetExists([string] $FromFileRel, [string] $LinkTarget) {
    $fromDir = Split-Path -Parent (Join-Path $repo $FromFileRel)
    $clean = ($LinkTarget -split '[#?]')[0]
    $decoded = [System.Uri]::UnescapeDataString($clean)
    $resolved = [IO.Path]::GetFullPath((Join-Path $fromDir $decoded))
    Assert-That (Test-Path -LiteralPath $resolved) "target '$LinkTarget' from '$FromFileRel' does not resolve to '$resolved'"
}

try {
    New-Item -ItemType Directory -Path $repo -Force | Out-Null
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_SPEC_CATALOG_DIR = $null
    $env:SZA_BLOCK_LINKS = '0'
    $env:SZA_PQ_NO_PROJECTION = '1'

    Write-Profile 'docs/specifications' 'docs/specifications/done'
    . (Join-Path $harness 'spec_catalog\_lib.ps1')

    # Shared targets in docs/specifications/ and repo root
    Write-Utf8NoBom 'README.md' "# Repo README`n"
    Write-Utf8NoBom 'docs/specifications/S0409_two-pane.md' "# S0409`n"
    Write-Utf8NoBom 'docs/specifications/S0393_overhaul/WORK_PLAN.md' "# Work Plan`n"
    Write-Utf8NoBom 'docs/specifications/done/S0400_old.md' "# S0400`n"
    Write-Utf8NoBom 'docs/specifications/S0484_file-panelx/extra.md' "# Lookalike`n"

    $specInitial = @(
        '# S0484_file-panel',
        '',
        '**Status:** In Progress',
        '',
        '## 0. Owner request (verbatim)',
        '',
        'Verbatim link must stay: [S0409](S0409_two-pane.md).',
        '',
        '## 1. Problem',
        '',
        '- Sibling spec: [S0409](S0409_two-pane.md) and [anchor](S0409_two-pane.md#details).',
        '- Sibling folder file: [plan](S0393_overhaul/WORK_PLAN.md) and [dir](S0393_overhaul/).',
        '- Repo root: [README](../../README.md).',
        '- Already in archive: [old](done/S0400_old.md).',
        '- Look-alike folder: [extra](S0484_file-panelx/extra.md).',
        '- Backtick label: [`S0409`](S0409_two-pane.md).',
        '- Reference usage: [ref-s0409][].',
        '- Own folder kept: [ev](S0484_file-panel/evidence/log.md) and [dir](S0484_file-panel/).',
        '- Self link kept: [self](S0484_file-panel.md#problem) and [hash](#problem).',
        '- External/root kept: [web](https://example.com/a.md) and [abs](/docs/foo.md).',
        '- Non-existent kept: [missing](does-not-exist.md).',
        '- Repo-rooted string inside link stays for citation rewriter: [repo](docs/specifications/S0409_two-pane.md).',
        '- Inline code untouched: `[S0409](S0409_two-pane.md)`.',
        '',
        '```markdown',
        '[fenced](S0409_two-pane.md)',
        '```',
        '',
        '[ref-s0409]: S0409_two-pane.md "Ref Title"',
        ''
    ) -join "`n"

    $workPlanInitial = @(
        '# Work plan',
        '',
        'Back to [spec](../S0484_file-panel.md), [own ev](evidence/log.md), sibling [S0409](../S0409_two-pane.md).',
        ''
    ) -join "`n"

    $subNotesInitial = @(
        '# Notes',
        '',
        'Own [spec](../../S0484_file-panel.md), own [ev](../evidence/log.md), sibling [S0409](../../S0409_two-pane.md).',
        ''
    ) -join "`n"

    Run-Case 'nested archive deepens links to targets that stayed behind and keeps own-folder links' {
        Write-Utf8NoBom 'docs/specifications/S0484_file-panel.md' $specInitial
        Write-Utf8NoBom 'docs/specifications/S0484_file-panel/evidence/log.md' "log`n"
        Write-Utf8NoBom 'docs/specifications/S0484_file-panel/WORK_PLAN.md' $workPlanInitial
        Write-Utf8NoBom 'docs/specifications/S0484_file-panel/sub/notes.md' $subNotesInitial

        $rec = [pscustomobject]@{ id = 'S0484'; status = 'In Progress'; file = 'docs/specifications/S0484_file-panel.md' }
        $m = Move-SpecToStatusHome -Record $rec -OldStatus 'In Progress' -NewStatus 'BlockNeedUserTest'
        Assert-That $m.moved "not moved: $($m.note)"
        Assert-That ($m.file -ceq 'docs/specifications/done/S0484_file-panel.md') "wrong target file: $($m.file)"
        Assert-That ($m.note -match 'relative link\(s\) rewritten') "note missing rewrite count: $($m.note)"

        $movedSpec = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/done/S0484_file-panel.md'))
        Assert-That ($movedSpec.Contains('[S0409](../S0409_two-pane.md)')) 'sibling link not deepened'
        Assert-That ($movedSpec.Contains('[anchor](../S0409_two-pane.md#details)')) 'anchor link not deepened'
        Assert-That ($movedSpec.Contains('[plan](../S0393_overhaul/WORK_PLAN.md)')) 'sibling folder file not deepened'
        Assert-That ($movedSpec.Contains('[dir](../S0393_overhaul/)')) 'sibling trailing-slash dir not deepened'
        Assert-That ($movedSpec.Contains('[README](../../../README.md)')) 'repo root link not deepened'
        Assert-That ($movedSpec.Contains('[old](S0400_old.md)')) 'already-in-done link not shortened'
        Assert-That ($movedSpec.Contains('[extra](../S0484_file-panelx/extra.md)')) 'look-alike folder not deepened'
        Assert-That ($movedSpec.Contains('[`S0409`](../S0409_two-pane.md)')) 'backtick-label link not deepened'
        Assert-That ($movedSpec.Contains('[ref-s0409]: ../S0409_two-pane.md "Ref Title"')) 'reference link definition not deepened'

        # Must stay untouched
        Assert-That ($movedSpec.Contains('Verbatim link must stay: [S0409](S0409_two-pane.md).')) 'section 0 link was rewritten'
        Assert-That ($movedSpec.Contains('[ev](S0484_file-panel/evidence/log.md)')) 'own folder file was rewritten'
        Assert-That ($movedSpec.Contains('[dir](S0484_file-panel/)')) 'own folder dir was rewritten'
        Assert-That ($movedSpec.Contains('[self](S0484_file-panel.md#problem)')) 'self link was rewritten'
        Assert-That ($movedSpec.Contains('[hash](#problem)')) 'hash link was rewritten'
        Assert-That ($movedSpec.Contains('[web](https://example.com/a.md)')) 'external URL was rewritten'
        Assert-That ($movedSpec.Contains('[abs](/docs/foo.md)')) 'root-relative link was rewritten'
        Assert-That ($movedSpec.Contains('[missing](does-not-exist.md)')) 'non-existent target was rewritten'
        Assert-That ($movedSpec.Contains('[repo](docs/specifications/S0409_two-pane.md)')) 'repo-rooted link text was rewritten'
        Assert-That ($movedSpec.Contains('`[S0409](S0409_two-pane.md)`')) 'inline code span was rewritten'
        Assert-That ($movedSpec.Contains('[fenced](S0409_two-pane.md)')) 'fenced block link was rewritten'

        # Files inside moved folder
        $movedPlan = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/done/S0484_file-panel/WORK_PLAN.md'))
        Assert-That ($movedPlan.Contains('[spec](../S0484_file-panel.md)')) 'folder->spec link was rewritten'
        Assert-That ($movedPlan.Contains('[own ev](evidence/log.md)')) 'folder->own evidence was rewritten'
        Assert-That ($movedPlan.Contains('[S0409](../../S0409_two-pane.md)')) 'folder->sibling link not deepened'

        $movedNotes = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/done/S0484_file-panel/sub/notes.md'))
        Assert-That ($movedNotes.Contains('[spec](../../S0484_file-panel.md)')) 'subfolder->spec link was rewritten'
        Assert-That ($movedNotes.Contains('[ev](../evidence/log.md)')) 'subfolder->own evidence was rewritten'
        Assert-That ($movedNotes.Contains('[S0409](../../../S0409_two-pane.md)')) 'subfolder->sibling link not deepened'

        foreach ($rel in @('../S0409_two-pane.md#details', '../S0393_overhaul/WORK_PLAN.md', '../../../README.md', 'S0400_old.md', '../S0484_file-panelx/extra.md', 'S0484_file-panel/evidence/log.md')) {
            Assert-RelTargetExists 'docs/specifications/done/S0484_file-panel.md' $rel
        }
        Assert-RelTargetExists 'docs/specifications/done/S0484_file-panel/WORK_PLAN.md' '../../S0409_two-pane.md'
        Assert-RelTargetExists 'docs/specifications/done/S0484_file-panel/sub/notes.md' '../../../S0409_two-pane.md'
    }

    Run-Case 'reopening back to open status restores all relative links symmetrically' {
        $rec2 = [pscustomobject]@{ id = 'S0484'; status = 'BlockNeedUserTest'; file = 'docs/specifications/done/S0484_file-panel.md' }
        $back = Move-SpecToStatusHome -Record $rec2 -OldStatus 'BlockNeedUserTest' -NewStatus 'In Progress'
        Assert-That ($back.moved -and $back.file -ceq 'docs/specifications/S0484_file-panel.md') "back move failed: $($back.note)"

        $restoredSpec = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/S0484_file-panel.md'))
        $restoredPlan = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/S0484_file-panel/WORK_PLAN.md'))
        $restoredNotes = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/S0484_file-panel/sub/notes.md'))

        Assert-That ($restoredSpec -ceq $specInitial) "spec did not round-trip identically"
        Assert-That ($restoredPlan -ceq $workPlanInitial) "WORK_PLAN did not round-trip identically"
        Assert-That ($restoredNotes -ceq $subNotesInitial) "sub/notes.md did not round-trip identically"
    }

    Run-Case 'special markdown syntax (percent-encoded, angle brackets + title, parens) rewrites and preserves CRLF' {
        Write-Utf8NoBom 'docs/specifications/my shot.png' 'png'
        Write-Utf8NoBom 'docs/specifications/my doc (1).md' "# Doc 1`n"
        Write-Utf8NoBom 'docs/specifications/note(1).md' "# Note 1`n"

        $crlfBody = @(
            '# S0485_special',
            '',
            '**Status:** In Progress',
            '',
            '## 1. Problem',
            '',
            '![shot](my%20shot.png)',
            '[doc](<my doc (1).md> "Title")',
            '[paren](note(1).md)',
            ''
        ) -join "`r`n"
        Write-Utf8NoBom 'docs/specifications/S0485_special.md' $crlfBody

        $rec = [pscustomobject]@{ id = 'S0485'; status = 'In Progress'; file = 'docs/specifications/S0485_special.md' }
        $m = Move-SpecToStatusHome -Record $rec -OldStatus 'In Progress' -NewStatus 'Implemented'
        Assert-That $m.moved "move failed: $($m.note)"

        $movedPath = Join-Path $repo 'docs/specifications/done/S0485_special.md'
        $movedText = [IO.File]::ReadAllText($movedPath)
        Assert-That ($movedText.Contains('![shot](../my%20shot.png)')) "percent-encoded image failed: $movedText"
        Assert-That ($movedText.Contains('[doc](<../my doc (1).md> "Title")')) "angle-bracket link failed: $movedText"
        Assert-That ($movedText.Contains('[paren](../note(1).md)')) "balanced-paren link failed: $movedText"

        $bytes = [IO.File]::ReadAllBytes($movedPath)
        $cr = ($bytes | Where-Object { $_ -eq 13 }).Count
        $lf = ($bytes | Where-Object { $_ -eq 10 }).Count
        Assert-That ($cr -gt 0 -and $cr -eq $lf) "CRLF not preserved: CR=$cr LF=$lf"

        Assert-RelTargetExists 'docs/specifications/done/S0485_special.md' '../my%20shot.png'
        Assert-RelTargetExists 'docs/specifications/done/S0485_special.md' '../my doc (1).md'
        Assert-RelTargetExists 'docs/specifications/done/S0485_special.md' '../note(1).md'
    }

    Run-Case 'sibling non-nested archive directory adjusts links both ways' {
        Write-Profile 'docs/specs' 'docs/done'
        try {
            Write-Utf8NoBom 'docs/specs/S0501_peer.md' "# S0501`n"
            Write-Utf8NoBom 'docs/specs/S0500_sib.md' "# S0500`n`n**Status:** In Progress`n`n## 1. Problem`n`nSee [peer](S0501_peer.md).`n"
            $rec = [pscustomobject]@{ id = 'S0500'; status = 'In Progress'; file = 'docs/specs/S0500_sib.md' }
            $m = Move-SpecToStatusHome -Record $rec -OldStatus 'In Progress' -NewStatus 'Implemented'
            Assert-That ($m.moved -and $m.file -ceq 'docs/done/S0500_sib.md') "sibling move failed: $($m.note)"
            $moved = [IO.File]::ReadAllText((Join-Path $repo 'docs/done/S0500_sib.md'))
            Assert-That ($moved.Contains('[peer](../specs/S0501_peer.md)')) "sibling archive path wrong: $moved"
            Assert-RelTargetExists 'docs/done/S0500_sib.md' '../specs/S0501_peer.md'

            $recBack = [pscustomobject]@{ id = 'S0500'; status = 'Implemented'; file = $m.file }
            $b = Move-SpecToStatusHome -Record $recBack -OldStatus 'Implemented' -NewStatus 'In Progress'
            Assert-That ($b.moved -and $b.file -ceq 'docs/specs/S0500_sib.md') "sibling back failed: $($b.note)"
            $restored = [IO.File]::ReadAllText((Join-Path $repo 'docs/specs/S0500_sib.md'))
            Assert-That ($restored.Contains('[peer](S0501_peer.md)')) "sibling restore wrong: $restored"
        } finally {
            Write-Profile 'docs/specifications' 'docs/specifications/done'
        }
    }

    Run-Case 'real update.ps1 rewrites repo-rooted own citations and relative sibling links; refused move leaves links untouched' {
        $s600Body = @(
            '# S0600_t',
            '',
            '**Status:** Approved',
            '',
            '## 1. Problem',
            '',
            'See [S0409](S0409_two-pane.md).',
            '',
            '## 4. Evidence',
            '',
            'Plain: docs/specifications/S0600_t/attachments/a.txt and link [att](docs/specifications/S0600_t/attachments/a.txt).',
            '',
            '## Last Audit',
            '',
            '**Counts:** PASS 1 | FAIL 0 | RELEASE 0',
            '- `pwsh -NoProfile -File tools/check-rules.ps1` - exit 0',
            ''
        ) -join "`n"
        Write-Utf8NoBom 'docs/specifications/S0600_t.md' $s600Body
        Write-Utf8NoBom 'docs/specifications/S0600_t/attachments/a.txt' "evidence`n"

        $s601Body = "# S0601_t`n`n**Status:** Approved`n`n## 1. Problem`n`nSee [S0409](S0409_two-pane.md).`n"
        Write-Utf8NoBom 'docs/specifications/S0601_t.md' $s601Body
        Write-Utf8NoBom 'docs/specifications/done/S0601_t.md' 'collision'

        $rows = @(
            (@{ id = 'S0600'; name = 't'; status = 'Approved'; priority = 50; file = 'docs/specifications/S0600_t.md'; created = '2026-12-01'; updated = '2026-12-01 10:00' } | ConvertTo-Json -Compress),
            (@{ id = 'S0601'; name = 't'; status = 'Approved'; priority = 50; file = 'docs/specifications/S0601_t.md'; created = '2026-12-01'; updated = '2026-12-01 10:00' } | ConvertTo-Json -Compress)
        )
        Write-Utf8NoBom 'docs/specifications/spec-catalog.jsonl' (($rows -join "`n") + "`n")

        $out = & pwsh -NoProfile -File $update -Id S0600 -Status Implemented 2>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 0) "update.ps1 failed ($LASTEXITCODE): $($out.Trim())"

        $moved = [IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/done/S0600_t.md'))
        Assert-That ($moved.Contains('See [S0409](../S0409_two-pane.md).')) "relative sibling link not rewritten: $moved"
        Assert-That ($moved.Contains('Plain: docs/specifications/done/S0600_t/attachments/a.txt')) "plain own citation not rewritten: $moved"
        Assert-That ($moved.Contains('[att](docs/specifications/done/S0600_t/attachments/a.txt)')) "link own citation not rewritten: $moved"
        Assert-RelTargetExists 'docs/specifications/done/S0600_t.md' '../S0409_two-pane.md'

        $rec601 = [pscustomobject]@{ id = 'S0601'; status = 'Approved'; file = 'docs/specifications/S0601_t.md' }
        $refused = Move-SpecToStatusHome -Record $rec601 -OldStatus 'Approved' -NewStatus 'Implemented'
        Assert-That (-not $refused.moved -and $refused.note -like '*already exists*') "collision did not refuse: $($refused.note)"
        Assert-That (([IO.File]::ReadAllText((Join-Path $repo 'docs/specifications/S0601_t.md'))).Contains('[S0409](S0409_two-pane.md)')) 'refused move rewrote link'
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" }
    else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
