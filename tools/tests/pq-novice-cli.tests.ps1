# Fast end-to-end tests for CANONR-0642 novice-friendly portfolio queue and ticket capture CLI output:
# 1. Pending approvals count consistency across pq status, pq inbox (text + JSON total), and pq brief.
# 2. pq inbox assistant-chat hints on slash commands (/spec-quiz, /spec-to-audit, /sa).
# 3. pq dry-run plain-language labels (text) while preserving raw JSON fields.
# 4. pq hold / pq release project feedback and empty hold heading cleanup.
# 5. pq arrange ticket/project moved-row breakdown and pq order list bare-project placeholder hint.
# 6. spec-draft single clean confirmation line (no redundant echoes, bare id, or position=0/0) + Resolve-InboxDraftedPair.
#
# Touches only a throwaway temp portfolio and two scratch repositories. Pass -KeepScratch to inspect.

[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$pq = Join-Path $repoRoot 'tools\harness\portfolio\pq.ps1'
$specDraft = Join-Path $repoRoot 'tools\harness\portfolio\spec-draft.ps1'
$libDir = Join-Path $repoRoot 'tools\harness\portfolio\lib'
. (Join-Path $libDir 'xrepo.ps1')
$utf8 = [Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-pq-novice-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$alpha = Join-Path $scratch 'alpha'
$beta = Join-Path $scratch 'beta'

$script:Passed = 0
$script:Failed = 0
function Assert-That([bool]$Cond, [string]$Msg) { if (-not $Cond) { throw $Msg } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:Passed++; Write-Host "PASS  $Name" }
    catch { $script:Failed++; Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Write-Utf8([string]$Path, [string]$Text) {
    $d = Split-Path -Parent $Path
    if (-not [IO.Directory]::Exists($d)) { $null = [IO.Directory]::CreateDirectory($d) }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Invoke-InProc([string]$Script, [hashtable]$NamedArgs, [string[]]$PositionalArgs = @()) {
    $global:LASTEXITCODE = 0
    $raw = & {
        Set-StrictMode -Off
        if ($NamedArgs -and $NamedArgs.Count -gt 0) { & $Script @PositionalArgs @NamedArgs 6>&1 2>&1 }
        else { & $Script @PositionalArgs 6>&1 2>&1 }
    }
    $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
    $lines = @($raw | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ })
    return [pscustomobject]@{ code = $code; lines = $lines; text = ($lines -join "`n") }
}

function New-MiniRepo([string]$Dir, [string]$Prefix, [object[]]$Rows, [hashtable]$Specs) {
    $prof = @{
        schema = 1
        paths = @{
            journal = 'PLAN/spec-catalog.jsonl'
            archive = 'PLAN/spec-catalog-archive.jsonl'
            specsDir = 'PLAN'
            releaseQueue = 'PLAN/RELEASE_QUEUE.md'
        }
        grammar = @{
            ticketIdPattern = "^${Prefix}-\d{4}$"
            specFileTemplate = 'PLAN/{0}_{1}.md'
        }
    } | ConvertTo-Json -Depth 6
    Write-Utf8 (Join-Path $Dir '.sza-profile.json') $prof
    $jsonl = (@($Rows | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n") + "`n"
    Write-Utf8 (Join-Path $Dir 'PLAN\spec-catalog.jsonl') $jsonl
    Write-Utf8 (Join-Path $Dir 'PLAN\spec-catalog-archive.jsonl') ''
    Write-Utf8 (Join-Path $Dir 'PLAN\TICKET_TEMPLATE.md') "# {{ID}}_{{SLUG}}`n`n**Status:** Draft`n**Created:** {{DATE}}`n**Complexity:** {{COMPLEXITY}}`n`n## 0. Owner request (verbatim)`n`n{{TEXT}}`n"
    $rq = @('# RELEASE_QUEUE', '', '## Ready')
    foreach ($r in $Rows) { $rq += "$($r.id)_$($r.name)  26-12-21 10:00  $($r.status)" }
    Write-Utf8 (Join-Path $Dir 'PLAN\RELEASE_QUEUE.md') (($rq -join "`n") + "`n")
    foreach ($k in $Specs.Keys) { Write-Utf8 (Join-Path $Dir $k) $Specs[$k] }
}

$today = (Get-Date).ToString('yyyy-MM-dd')
$now = (Get-Date).ToString('yyyy-MM-dd HH:mm')

$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedHarness = $env:SZA_HARNESS_ROOT
$savedProject = $env:SZA_PROJECT_ROOT

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_HARNESS_ROOT = (Join-Path $repoRoot 'tools\harness')

    New-MiniRepo -Dir $alpha -Prefix 'ALPH' -Rows @(
        @{ id = 'ALPH-0001'; name = 'first-task'; status = 'Draft'; priority = 80; file = 'PLAN/ALPH-0001_first-task.md'; created = $today; updated = $now }
        @{ id = 'ALPH-0002'; name = 'pending-approval'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/ALPH-0002_pending-approval.md'; created = $today; updated = $now; statusNote = 'APPROVE: Add new command' }
    ) -Specs @{
        'PLAN\ALPH-0001_first-task.md' = "# ALPH-0001_first-task`n`n**Status:** Draft`n"
        'PLAN\ALPH-0002_pending-approval.md' = "# ALPH-0002_pending-approval`n`n**Status:** BlockQuestions`n<!-- BlockQuestions entered: $today -->`n`n### 3.3 Owner inputs`n- **APPROVE:** Add new command`n"
    }
    New-MiniRepo -Dir $beta -Prefix 'BETA' -Rows @(
        @{ id = 'BETA-0001'; name = 'second-task'; status = 'Draft'; priority = 90; file = 'PLAN/BETA-0001_second-task.md'; created = $today; updated = $now }
        @{ id = 'BETA-0002'; name = 'owner-question'; status = 'BlockQuestions'; priority = 50; file = 'PLAN/BETA-0002_owner-question.md'; created = $today; updated = $now; statusNote = 'Q: Keep old flag?' }
    ) -Specs @{
        'PLAN\BETA-0001_second-task.md' = "# BETA-0001_second-task`n`n**Status:** Draft`n"
        'PLAN\BETA-0002_owner-question.md' = "# BETA-0002_owner-question`n`n**Status:** BlockQuestions`n<!-- BlockQuestions entered: $today -->`n`n### Questions (v1, $today)`n- Q: Keep old flag?`n"
    }

    $regDoc = @{
        schema = 1
        maxWorkers = 2
        fill = 'depth'
        permissionMode = 'acceptEdits'
        repos = @(
            @{ key = 'alpha'; path = $alpha; enabled = $true; rank = 10; maxWorkers = 1 }
            @{ key = 'beta';  path = $beta;  enabled = $true; rank = 20; maxWorkers = 1 }
        )
    } | ConvertTo-Json -Depth 6
    Write-Utf8 (Join-Path $portfolio 'repos.json') $regDoc
    $qFile = Join-Path $portfolio 'PORTFOLIO_QUEUE.md'
    Write-Utf8 $qFile ((@('1', 'alpha', 'alpha:ALPH-0001', 'beta', 'beta:BETA-0001') -join "`n") + "`n")

    Run-Case '1 pending approvals noted consistently in pq status, pq inbox, and pq brief' {
        $st = Invoke-InProc $pq @{} @('status')
        Assert-That ($st.code -eq 0) "status exit $($st.code): $($st.text)"
        Assert-That ($st.text -match 'waiting for you: questions 2 \(incl\. 1 pending approval\)') "status line missing approval note: $($st.text)"

        $ib = Invoke-InProc $pq @{} @('inbox')
        Assert-That ($ib.code -eq 0) "inbox exit $($ib.code): $($ib.text)"
        Assert-That ($ib.text -match 'questions\s+2\s+oldest \S+\s+\(incl\. 1 pending approval\)') "inbox line missing approval note: $($ib.text)"
        Assert-That ($ib.lines[-1] -ceq 'pq inbox: 2 waiting across 2 project(s)') "inbox total double-counted: $($ib.lines[-1])"

        $ibj = Invoke-InProc $pq @{ Json = $true } @('inbox')
        Assert-That ($ibj.code -eq 0) "inbox -Json exit $($ibj.code)"
        $j = ConvertFrom-Json -InputObject $ibj.text
        Assert-That ($j.total -eq 2 -and $j.counts.questions -eq 2 -and $j.counts.approvals -eq 1) "json counts: $($j.counts | ConvertTo-Json -Compress)"
    }

    Run-Case '2 pq inbox clarifies slash commands are typed in assistant chat, not PowerShell' {
        $ib = Invoke-InProc $pq @{} @('inbox')
        Assert-That ($ib.code -eq 0) "inbox exit $($ib.code)"
        Assert-That ($ib.text -match '/spec-quiz <key>:<id> \(type in assistant chat, not PowerShell\)') "questions clear hint: $($ib.text)"
        Assert-That ($ib.text -match '/spec-to-audit <key>:<id> \(type in assistant chat -') "tests/unbuilt clear hint: $($ib.text)"
        Assert-That ($ib.text -match '/sa <key>:<id> \(type in assistant chat, not PowerShell;') "stalled clear hint: $($ib.text)"
    }

    Run-Case '3 pq dry-run prints plain-language labels in text mode and keeps raw JSON fields' {
        $dr = Invoke-InProc $pq @{} @('dry-run')
        Assert-That ($dr.code -eq 0) "dry-run exit $($dr.code): $($dr.text)"
        Assert-That ($dr.text -match 'pq dry-run: project rank order, top project first \| slots 2 \| enabled 2 \| candidates 2') "header: $($dr.lines[0])"
        Assert-That ($dr.text -match '\(from queue file\)') "rule label: $($dr.text)"
        Assert-That ($dr.text -match 'next up: beta:BETA-0001 - waiting behind a higher-ranked project') "why label: $($dr.text)"
        Assert-That ($dr.text -notmatch 'order=rank|fill=depth|rule=queueFile|laterRepoRank') "raw internal token leaked: $($dr.text)"

        $drj = Invoke-InProc $pq @{ Json = $true } @('dry-run')
        Assert-That ($drj.code -eq 0) "dry-run -Json exit $($drj.code)"
        $dj = ConvertFrom-Json -InputObject $drj.text
        Assert-That ($dj.order -ceq 'rank' -and $dj.fill -ceq 'depth' -and $dj.candidates[0].rule -ceq 'queueFile') "json raw tokens broken"
    }

    Run-Case '4 pq hold and pq release explain project hold scope, remove empty hold heading, and note unlisted state' {
        $h = Invoke-InProc $pq @{} @('hold', 'alpha')
        Assert-That ($h.code -eq 0) "hold exit $($h.code): $($h.text)"
        Assert-That ($h.text -match 'pauses all tickets of alpha') "hold output unclear: $($h.text)"

        $rel = Invoke-InProc $pq @{} @('release', 'alpha')
        Assert-That ($rel.code -eq 0) "release exit $($rel.code): $($rel.text)"
        Assert-That ($rel.text -match 'note: alpha is now unlisted in PORTFOLIO_QUEUE\.md') "release reminder missing: $($rel.text)"
        $qAfter = [IO.File]::ReadAllText($qFile)
        Assert-That ($qAfter -notmatch '(?m)^hold\s*$') "empty hold heading left behind:`n$qAfter"
    }

    Run-Case '5 pq arrange splits moved ticket/project counts and pq order list explains bare project placeholders' {
        Write-Utf8 $qFile ((@('1', 'beta', 'beta:BETA-0001', 'alpha', 'alpha:ALPH-0001') -join "`n") + "`n")
        $arr = Invoke-InProc $pq @{} @('arrange')
        Assert-That ($arr.code -eq 0) "arrange exit $($arr.code): $($arr.text)"
        Assert-That ($arr.text -match 'arrange - \d+ rows moved \(\d+ ticket, \d+ project\)') "arrange breakdown missing: $($arr.text)"

        $ord = Invoke-InProc $pq @{} @('order', 'list')
        Assert-That ($ord.code -eq 0) "order list exit $($ord.code): $($ord.text)"
        Assert-That ($ord.text -match 'note: bare project rows stay below their ticket lines as placeholders') "list-order hint missing: $($ord.text)"
    }

    Run-Case '6 spec-draft prints one clean confirmation line without position=0/0 and Resolve-InboxDraftedPair parses it' {
        $txt = Join-Path $scratch 'req.txt'
        Write-Utf8 $txt 'Add a clean terminal confirmation line.'
        $sd = Invoke-InProc $specDraft @{ Project = 'alpha'; Slug = 'clean-line'; TextFile = $txt }
        Assert-That ($sd.code -eq 0) "spec-draft exit $($sd.code): $($sd.text)"
        Assert-That ($sd.lines.Count -eq 1) "expected 1 confirmation line, got $($sd.lines.Count):`n$($sd.text)"
        Assert-That ($sd.lines[0] -cmatch '^drafted alpha:ALPH-0003 file=PLAN/ALPH-0003_clean-line\.md priority=50 pq=dispatchable$') "confirmation line: $($sd.lines[0])"
        Assert-That ($sd.text -notmatch 'position=0/0|capture-draft:|Complexity:') "noisy echo leaked: $($sd.text)"

        . (Join-Path $libDir 'inbox-ingest.ps1')
        $p1 = Resolve-InboxDraftedPair -Lines @($sd.lines[0])
        $p2 = Resolve-InboxDraftedPair -Lines @('drafted alpha:ALPH-0004 file=PLAN/ALPH-0004_old.md priority=50 pq=dispatchable position=1/1')
        Assert-That ($null -ne $p1 -and $p1.pair -ceq 'alpha:ALPH-0003' -and $p1.pq -ceq 'dispatchable') "parser failed on new line"
        Assert-That ($null -ne $p2 -and $p2.pair -ceq 'alpha:ALPH-0004' -and $p2.pq -ceq 'dispatchable') "parser failed on legacy line"
    }
}
finally {
    if ($null -eq $savedPortfolio) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PORTFOLIO_ROOT = $savedPortfolio }
    if ($null -eq $savedHarness) { Remove-Item Env:SZA_HARNESS_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_HARNESS_ROOT = $savedHarness }
    if ($null -eq $savedProject) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $savedProject }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
    elseif ($KeepScratch) { Write-Host "scratch kept: $scratch" }
}

Write-Host "RESULT: $script:Passed passed, $script:Failed failed"
exit $(if ($script:Failed -eq 0) { 0 } else { 1 })
