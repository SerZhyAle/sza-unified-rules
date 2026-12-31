#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0675: the status writer answers once - the -Note alias, all refusals together, the added question
    line, and a bare scratch folder with and without an evidence word. CANONR-1180: the -Check run.

.DESCRIPTION
    One throwaway repository with a minimal profile and spec catalog.
    -KeepScratch leaves it for inspection.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$catalog = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\spec_catalog'))
$utf8 = New-Object Text.UTF8Encoding($false)
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('status-writer-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'r'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

function Write-CaseSpec([string] $Id, [string] $Body) {
    $rel = "PLAN/${Id}_t.md"
    [IO.File]::WriteAllText((Join-Path $repo $rel), "# ${Id}_t`n`n**Status:** In Progress`n`n$Body`n", $utf8)
    $row = [ordered]@{ id = $Id; name = "${Id}_t"; status = 'In Progress'; priority = 50; file = $rel; created = '2026-01-01 00:00'; updated = '2026-01-01 00:00' }
    [IO.File]::AppendAllText((Join-Path $repo 'PLAN\spec-catalog.jsonl'), (($row | ConvertTo-Json -Compress) + "`n"), $utf8)
}

function Invoke-Gate([string] $Id) {
    $out = & (Join-Path $catalog 'check-evidence-durable.ps1') -Id $Id *>&1 | Out-String
    return [pscustomobject]@{ exitCode = $LASTEXITCODE; output = $out }
}

function Invoke-Update([string] $Id, [string] $Status, [string] $Note) {
    $out = & (Join-Path $catalog 'update.ps1') -Id $Id -Status $Status -Note $Note *>&1 | Out-String
    return [pscustomobject]@{ exitCode = $LASTEXITCODE; output = $out }
}

try {
    New-Item -ItemType Directory -Path (Join-Path $repo 'PLAN') -Force | Out-Null
    $profileBody = [ordered]@{
        version = '1'; projectName = 'scratch'; envPrefix = 'SZA'
        paths   = [ordered]@{ specsDir = 'PLAN'; tempDir = 'temp' }
        grammar = [ordered]@{ specFilePattern = '^PLAN/S\d{4}_(?!spec_)' }
        probes  = [ordered]@{ enabled = $false }
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), ($profileBody | ConvertTo-Json -Depth 5), $utf8)
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_SPEC_CATALOG_DIR = $null

    Run-Case '-Note is -StatusNote, and two refusing gates answer in one call' {
        Write-CaseSpec 'S1001' '## 1. Problem'
        $res = Invoke-Update 'S1001' 'BlockNeedUserTest' 'watch the screen'
        Assert-That ($res.exitCode -eq 1) "expected exit 1, got $($res.exitCode): $($res.output)"
        Assert-That ($res.output -notmatch 'parameter cannot be found') $res.output
        Assert-That ($res.output -notmatch 'carries no reason') "the note did not arrive: $($res.output)"
        foreach ($gate in 'check-block-note.ps1', 'check-audit-recorded.ps1') {
            Assert-That ($res.output -match [regex]::Escape("($gate)")) "missing $gate in: $($res.output)"
        }
    }

    Run-Case '-Check lists every refusing gate, writes nothing, and allows a movable scratch file' {
        New-Item -ItemType Directory -Path (Join-Path $repo 'temp\S1006') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $repo 'temp\S1006\o.txt'), 'x', $utf8)
        Write-CaseSpec 'S1006' "## 2. Plan`n`n- Output: temp/S1006/o.txt`n- Run log: temp/S1006/missing.log"
        $path = Join-Path $repo 'PLAN\S1006_t.md'
        $catalogPath = Join-Path $repo 'PLAN\spec-catalog.jsonl'
        $before = [IO.File]::ReadAllText($path) + [IO.File]::ReadAllText($catalogPath)
        $out = & (Join-Path $catalog 'update.ps1') -Id 'S1006' -Status Implemented -Check *>&1 | Out-String
        Assert-That ($LASTEXITCODE -eq 1) "expected exit 1, got ${LASTEXITCODE}: $out"
        foreach ($gate in 'check-evidence-durable.ps1', 'check-audit-recorded.ps1') {
            Assert-That ($out -match [regex]::Escape("($gate)")) "missing $gate in: $out"
        }
        Assert-That ($out -match '- Run log:' -and $out -notmatch '- Output:') $out
        $after = [IO.File]::ReadAllText($path) + [IO.File]::ReadAllText($catalogPath)
        Assert-That ($before -ceq $after) 'the check wrote the spec or the catalog'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $repo 'PLAN\S1006_t'))) 'the check moved evidence'
    }

    Run-Case 'the writer appends the missing - Q: line to the open block' {
        Write-CaseSpec 'S1002' "### Questions (v1, 2026-01-01)`n`n- Q: Keep the old name?`n  - yes (recommended)`n`n## 1. Problem"
        $res = Invoke-Update 'S1002' 'BlockQuestions' 'Q: Ship it now?'
        Assert-That ($res.exitCode -eq 0) "expected exit 0, got $($res.exitCode): $($res.output)"
        Assert-That ($res.output -match 'added: - Q: Ship it now\?') $res.output
        $text = [IO.File]::ReadAllText((Join-Path $repo 'PLAN\S1002_t.md'))
        Assert-That ($text -match '(?s)\(recommended\)\n- Q: Ship it now\?\n\n## 1\. Problem') $text
    }

    Run-Case 'a bare folder or glob in a backup or plan line is advice' {
        Write-CaseSpec 'S1003' "## 2. Plan`n`n- Back up app.ps1 to temp/S1003/`n- Write drafts to temp/S1003/*.md"
        $res = Invoke-Gate 'S1003'
        Assert-That ($res.exitCode -eq 0) "expected exit 0, got $($res.exitCode): $($res.output)"
        Assert-That (([regex]::Matches($res.output, '(?m)^advice:')).Count -eq 2) $res.output
        # CANONR-1528: only the ticket's own scratch file moves; another ticket's stays as written and does not refuse.
        foreach ($owner in 'S1000', 'S1005') {
            New-Item -ItemType Directory -Path (Join-Path $repo "temp\$owner") -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $repo "temp\$owner\$owner.txt"), 'x', $utf8)
        }
        Write-CaseSpec 'S1005' "## 2. Plan`n`n- Own: temp/S1005/S1005.txt`n- Red gate caused by temp/S1000/S1000.txt"
        $null = & (Join-Path $catalog 'relocate-temp-evidence.ps1') -Id 'S1005' *>&1
        $text = [IO.File]::ReadAllText((Join-Path $repo 'PLAN\S1005_t.md'))
        Assert-That ($text -match 'PLAN/S1005_t/attachments/S1005\.txt') 'own file not moved'
        Assert-That ($text -match 'caused by temp/S1000/S1000\.txt') "foreign citation rewritten: $text"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $repo 'PLAN\S1005_t\attachments\S1000.txt'))) 'foreign file copied'
        $res = Invoke-Gate 'S1005'
        Assert-That ($res.exitCode -eq 0 -and $res.output -match "advice: another ticket's scratch") "gate: $($res.output)"
    }

    Run-Case 'an evidence word, a bare claim or a missing file is still refused' {
        Write-CaseSpec 'S1004' "## 2. Plan`n`n- Back up verified in temp/S1004/`n- See temp/S1004/`n- Copy the run to temp/S1004/run.log`n- Diff against temp/S1004/backup-before/ is one line"
        $res = Invoke-Gate 'S1004'
        Assert-That ($res.exitCode -eq 1) "expected exit 1, got $($res.exitCode): $($res.output)"
        Assert-That (([regex]::Matches($res.output, '(?m)^- PLAN/S1004_t\.md:')).Count -eq 4) $res.output
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if ($KeepScratch) { Write-Host "scratch: $scratch" }
    elseif (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

Write-Host ("status-writer-answers: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
