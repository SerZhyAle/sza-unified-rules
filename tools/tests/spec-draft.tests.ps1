#requires -Version 7.0
<#
.SYNOPSIS
    Cases for tools/harness/portfolio/spec-draft.ps1 - the capture-and-report half of the spec-draft skill.

.DESCRIPTION
    Runs the script over throwaway repositories and a throwaway portfolio root; the real registry and the
    real PORTFOLIO_QUEUE.md are never read or written. Starts no agent.

      1. The owner's words land in the spec file byte for byte (Cyrillic, `$`, `{{ID}}`, quotes, `...`), the
         ledger row and the ticket-queue row exist, the ledger validates, the result line is exact.
      2. A second and a third ticket land behind the first, and a hotfix is pinned first without being asked (10
         covers -NoPin).
      3. -Pin writes the ticket into PORTFOLIO_QUEUE.md; under `hold` it is refused and nothing is written.
      4. A project under `hold` is still captured into, and reported as not dispatched; the file is untouched.
      5. An unregistered project is captured into and reported as unregistered; the registry is untouched.
      6. With no -Project the project is found from the current folder.
      7. A project's own scripts/utils/capture-draft.ps1 is used instead of the canon's.
      8. Every refusal (bad slug, a slug that ends in a separator, no text, empty text, unknown project, a profile
         with no ledger, a missing, folder or repeated -Attach path) exits 2 and creates nothing; -WhatIf
         creates nothing.
      9. A project with no task flow at all gets a plain ticket file in its own numbering (SP-0014 after SP-0013 and
         a DONE/ folder), nothing else is written, and the report says pq=no-task-flow; an empty folder starts at
         S0001; a bare complexity level, a closed dedup hit and -WhatIf behave.
     11. -Attach in every capture path - the canon's, a project script without -Attach, a plain capture: each file is
         copied byte for byte beside the spec and linked in section 0 after the untouched request text; a file
         already in the attachments folder is not overwritten; -WhatIf copies nothing; a project script that drops
         the request text leaves the links unwritten and exits 1 naming the ticket.
     15. A profiled project with no TICKET_TEMPLATE.md (S0098): the canon capture falls back to the scaffold form
         with a notice line, creates no project file besides the ticket, and a present project form still wins.
     16. A ticket template with no {{TEXT}} token refuses the capture before anything is created, with and
         without -Attach (S0099); a template given its token back captures as before.
     17. The campaign form (S0107): -Projects files one text into each named project with one `pq sync` for all of
         them, no `pq dry-run` and no pin; -Parent gets one Blocker line per child and no other line, and keeps its
         status; -AllEnabled leaves a sandbox out; an unknown key, -Pin, -Projects with -AllEnabled and a lone -Skip
         exit 2.
     18. -ReleasePrep writes `**Stage:** release-prep` in the canon, project-script, plain and campaign captures, and
         is refused for a project whose role has no releases (CANONR-0710).

    -Only <regex> runs the cases whose name matches it (cases 2-4 build on case 1, so use it for 8 and 9 only).
#>
[CmdletBinding()]
param([switch] $KeepScratch, [string] $Only = '')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $SourceRoot 'tools\harness'
$draftScript = Join-Path $harness 'portfolio\spec-draft.ps1'
$pqScript = Join-Path $harness 'portfolio\pq.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    if ($Only -and $Name -notmatch $Only) { return }
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('spec-draft-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null
$portfolioRoot = Join-Path $scratch 'portfolio'
$saved = @{ SZA_PORTFOLIO_ROOT = $env:SZA_PORTFOLIO_ROOT; USERPROFILE = $env:USERPROFILE; SZA_PROJECT_ROOT = $env:SZA_PROJECT_ROOT; SZA_PROFILE_PATH = $env:SZA_PROFILE_PATH }

# One child process, its own environment; returns code, stdout, stderr, and the last printed line.
function Invoke-Script([string] $Script, [string[]] $Arguments, [string] $WorkDir = $scratch, [hashtable] $Env = @{}) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $Script) + $Arguments)) { $psi.ArgumentList.Add([string] $a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $WorkDir
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $portfolioRoot
    $psi.Environment['USERPROFILE'] = $scratch
    [void] $psi.Environment.Remove('SZA_PROJECT_ROOT')
    [void] $psi.Environment.Remove('SZA_PROFILE_PATH')
    foreach ($k in $Env.Keys) { $psi.Environment[$k] = [string] $Env[$k] }
    $proc = [Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync()
    $err = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(180000)) { $proc.Kill($true); throw "$Script timed out" }
    $proc.WaitForExit()
    $lines = @($out.Result -split '\r?\n' | Where-Object { $_.Trim() })
    return [pscustomobject]@{ code = $proc.ExitCode; stdout = $out.Result; stderr = $err.Result; output = $out.Result + $err.Result; last = $(if ($lines.Count) { $lines[-1] } else { '' }) }
}
function Invoke-Draft([string[]] $Arguments, [string] $WorkDir = $scratch, [hashtable] $Env = @{}) { Invoke-Script $draftScript $Arguments $WorkDir $Env }
function Invoke-PqCli([string[]] $Arguments) { Invoke-Script $pqScript $Arguments }

function New-Repo([string] $Name) {
    $dir = Join-Path $scratch $Name
    New-Item -ItemType Directory -Path $dir | Out-Null
    $null = & $pwshExe -NoProfile -File (Join-Path $harness 'scaffold\init-task-flow.ps1') -Root $dir -NoLaunchers
    $stamp = [ordered]@{ schemaVersion = '1.0'; canon = @{ version = '2026.1'; coreDigest = '0' * 64; model = 'reference' }; overlay = 'powershell-tooling'; ledgerShape = 'spec-catalog' }
    [IO.File]::WriteAllText((Join-Path $dir '.sza-canon.json'), ($stamp | ConvertTo-Json -Depth 5), [Text.Encoding]::UTF8)
    return $dir
}
function Write-Text([string] $Name, [string] $Content) {
    $p = Join-Path $scratch $Name
    [IO.File]::WriteAllText($p, $Content, [Text.UTF8Encoding]::new($false))
    return $p
}
function Get-LedgerCount([string] $Repo) { return @(Get-Content (Join-Path $Repo 'PLAN\spec-catalog.jsonl') | Where-Object { $_.Trim() }).Count }
function Get-FileHashOf([string] $Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

try {
    $env:SZA_PORTFOLIO_ROOT = $portfolioRoot
    $env:USERPROFILE = $scratch
    $env:SZA_PROJECT_ROOT = $null
    $env:SZA_PROFILE_PATH = $null

    $repoA = New-Repo 'repo-a'
    $reg = Invoke-PqCli @('register', '-Path', $repoA, '-Key', 'repo-a', '-Enable', '-PermissionMode', 'bypassPermissions')
    Assert-That ($reg.code -eq 0) "register repo-a failed: $($reg.output)"
    $q = Invoke-PqCli @('queue', '-Init', '-NoOpen')
    Assert-That ($q.code -eq 0) "queue -Init failed: $($q.output)"
    $queueFile = Join-Path $portfolioRoot 'PORTFOLIO_QUEUE.md'

    $tricky = "Приложение падает при открытии сетки.. ёж`r`nШаги: нажать `"Открыть`" и `$env:PATH, {{ID}}, {{TEXT}}, 50% ... готово.`r`n`tхвост без перевода строки"

    Run-Case 'local catalog mutations refresh the portfolio through the last completion and reopen' {
        $repoLife = New-Repo 'repo-life'
        $regLife = Invoke-PqCli @('register', '-Path', $repoLife, '-Key', 'repo-life', '-Enable')
        Assert-That ($regLife.code -eq 0) "register: $($regLife.output)"
        $capture = Invoke-Script (Join-Path $harness 'spec_catalog\capture-draft.ps1') @('-Slug', 'lifecycle', '-Text', 'Lifecycle') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
        Assert-That ($capture.code -eq 0 -and (Get-Content $queueFile -Raw) -match 'repo-life:S0001_lifecycle.*Draft') "local creation: $($capture.output)"
        $updateScript = Join-Path $harness 'spec_catalog\update.ps1'
        $update = Invoke-Script $updateScript @('-Id', 'S0001', '-Status', 'In Progress') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
        Assert-That ($update.code -eq 0 -and (Get-Content $queueFile -Raw) -match 'repo-life:S0001_lifecycle[^\r\n]*In Progress') "status update: $($update.output)"
        # The closing gate (TASK-FLOW 0.72) refuses a ticket that carries no audit verdict.
        Add-Content -LiteralPath (Join-Path $repoLife 'PLAN\S0001_lifecycle.md') -Value "`n## Last Audit`n`n- ``pwsh -NoProfile -File fixture.ps1`` exit 0" -Encoding utf8
        $update = Invoke-Script $updateScript @('-Id', 'S0001', '-Status', 'Implemented') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
        Assert-That ($update.code -eq 0 -and (Get-Content $queueFile -Raw) -notmatch 'repo-life:S0001') "last completion: $($update.output)"
        $update = Invoke-Script $updateScript @('-Id', 'S0001', '-Status', 'Broken') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
        Assert-That ($update.code -eq 0 -and (Get-Content $queueFile -Raw) -match 'repo-life:S0001_lifecycle[^\r\n]*Broken') "reopen: $($update.output)"
        $backup = "$queueFile.test-backup"
        Move-Item -LiteralPath $queueFile -Destination $backup
        try {
            $update = Invoke-Script $updateScript @('-Id', 'S0001', '-Status', 'In Progress') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
            Assert-That ($update.code -eq 0 -and $update.output -match 'portfolio queue not refreshed' -and $update.output -match 'pq sync') "projection failure was not reported: $($update.output)"
            Assert-That ((Get-Content (Join-Path $repoLife 'PLAN\RELEASE_QUEUE.md') -Raw) -match 'S0001_lifecycle[^\r\n]*In Progress') 'local status was lost when portfolio sync failed'
        } finally { Move-Item -LiteralPath $backup -Destination $queueFile -Force }
        $repair = Invoke-PqCli @('sync', '-Path', $repoLife)
        Assert-That ($repair.code -eq 0 -and (Get-Content $queueFile -Raw) -match 'repo-life:S0001_lifecycle[^\r\n]*In Progress') "repair: $($repair.output)"
        $localQueue = Join-Path $repoLife 'PLAN\RELEASE_QUEUE.md'
        Move-Item -LiteralPath $localQueue -Destination "$localQueue.test-backup"
        try {
            $update = Invoke-Script $updateScript @('-Id', 'S0001', '-Status', 'Broken') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
            Assert-That ($update.code -eq 0 -and $update.output -match 'release queue: no file at') "missing local queue was not reported: $($update.output)"
            # With no local queue file the projection reads the ledger, so the portfolio row is current.
            Assert-That ((Get-Content $queueFile -Raw) -match 'repo-life:S0001_lifecycle[^\r\n]*Broken') "ledger projection: $($update.output)"
        } finally { Move-Item -LiteralPath "$localQueue.test-backup" -Destination $localQueue -Force }
        $repair = Invoke-Script (Join-Path $harness 'spec_catalog\release-queue.ps1') @('-Reconcile') $repoLife @{ SZA_PROJECT_ROOT = $repoLife }
        Assert-That ($repair.code -eq 0 -and (Get-Content $localQueue -Raw) -match 'S0001_lifecycle[^\r\n]*Broken') "local repair: $($repair.output)"
    }

    Run-Case '1 words verbatim, ledger and queue rows, exact result line' {
        $f = Write-Text 'owner1.txt' $tricky
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'bugfix-grid-crash', '-TextFile', $f, '-Complexity', 'light - one crash site')
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.last -ceq 'drafted repo-a:S0001 file=PLAN/S0001_bugfix-grid-crash.md priority=90 pq=dispatchable') "result line: $($r.last)"
        $spec = [IO.File]::ReadAllText((Join-Path $repoA 'PLAN\S0001_bugfix-grid-crash.md'))
        Assert-That ($spec.Contains($tricky)) 'the owner text is not in the spec byte for byte'
        Assert-That ($spec -match '(?m)^\*\*Complexity:\*\* light - one crash site\r?$') 'the Complexity line is missing'
        Assert-That ((Get-Content (Join-Path $repoA 'PLAN\RELEASE_QUEUE.md') -Raw) -match 'S0001_bugfix-grid-crash') 'no row in the ticket queue'
        Assert-That ((Get-Content $queueFile -Raw) -match 'repo-a:S0001_bugfix-grid-crash') 'no row in the portfolio queue'
        $v = Invoke-Script (Join-Path $harness 'spec_catalog\validate.ps1') @() $repoA @{ SZA_PROJECT_ROOT = $repoA }
        Assert-That ($v.code -eq 0) "validate.ps1 exit $($v.code): $($v.output)"
    }

    Run-Case '2 later tickets land behind it; a hotfix is pinned first by itself; no queue check runs' {
        $f = Write-Text 'owner2.txt' 'Add CSV export to the list screen.'
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'add-csv-export', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -ceq 'drafted repo-a:S0002 file=PLAN/S0002_add-csv-export.md priority=50 pq=dispatchable') "second: $($r.last) | $($r.output)"
        $f = Write-Text 'owner3.txt' 'Boot loop on cold start.'
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'hotfix-boot-loop', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -ceq 'drafted repo-a:S0003 file=PLAN/S0003_hotfix-boot-loop.md priority=95 pq=dispatchable') "hotfix: $($r.last) | $($r.output)"
        Assert-That ($r.stdout -match 'pq: pinned - repo-a:S0003') "a hotfix was not pinned by itself: $($r.stdout)"
        Assert-That ((Get-Content $queueFile -Raw) -match '(?m)^repo-a:S0003(?:_|\s|$)') 'no pin row for the hotfix in PORTFOLIO_QUEUE.md'
    }

    Run-Case '3 -Pin writes PORTFOLIO_QUEUE.md' {
        $before = Get-FileHashOf $queueFile
        $f = Write-Text 'owner4.txt' 'Urgent: sync crash.'
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'hotfix-sync-crash', '-TextFile', $f, '-Pin')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'pq: pinned - repo-a:S0004') "not pinned: $($r.output)"
        Assert-That ((Get-FileHashOf $queueFile) -cne $before) 'the queue file did not change'
        Assert-That ((Get-Content $queueFile -Raw) -match '(?m)^repo-a:S0004(?:_|\s|$)') 'no pin row in PORTFOLIO_QUEUE.md'
    }

    Run-Case '4 a project under hold is captured into, reported not dispatched, and -Pin is refused' {
        Add-Content -LiteralPath $queueFile -Value "`nhold`nrepo-a   # test hold" -Encoding utf8
        $ledgerBefore = Get-LedgerCount $repoA
        $f = Write-Text 'owner5.txt' 'Held project ticket.'
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'held-one', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -match 'pq=held-by-queue$') "verdict: $($r.last) | $($r.output)"
        Assert-That ($r.stdout -match "NOT dispatched - repo-a sits under 'hold'") "no hold sentence: $($r.stdout)"
        Assert-That ((Get-LedgerCount $repoA) -gt $ledgerBefore) 'the ticket was not captured'
        $f = Write-Text 'owner6.txt' 'Held and pinned.'
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'held-two', '-TextFile', $f, '-Pin')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'pin refused') "pin not refused: $($r.output)"
        $heldQueue = Get-Content $queueFile -Raw
        Assert-That ($heldQueue -match 'repo-a:S0005_held-one' -and $heldQueue -match 'repo-a:S0006_held-two' -and $heldQueue -match 'hold\s+repo-a\s+# test hold') 'tickets or project hold missing from portfolio queue'
    }

    $repoFree = New-Repo 'repo-free'
    Run-Case '5 an unregistered project is captured into and reported; the registry is untouched' {
        $regFile = Join-Path $portfolioRoot 'repos.json'
        $before = Get-FileHashOf $regFile
        $f = Write-Text 'owner7.txt' 'Task for an unregistered project.'
        $r = Invoke-Draft @('-Project', $repoFree, '-Slug', 'first-task', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -ceq 'drafted repo-free:S0001 file=PLAN/S0001_first-task.md priority=50 pq=unregistered') "result: $($r.last) | $($r.output)"
        Assert-That ($r.stdout -match 'NOT registered' -and $r.stdout -match 'register -Path') "no registration advice: $($r.stdout)"
        Assert-That ((Get-FileHashOf $regFile) -ceq $before) 'the registry was written'
    }

    Run-Case '6 no -Project: the project is found from the current folder' {
        $sub = Join-Path $repoFree 'docs\deep'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        $f = Write-Text 'owner8.txt' 'Found from a subfolder.'
        $r = Invoke-Draft @('-Slug', 'from-subfolder', '-TextFile', $f) $sub
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted repo-free:S0002 ') "result: $($r.last) | $($r.output)"
    }

    Run-Case '7 a project''s own scripts/utils/capture-draft.ps1 is used instead of the canon''s' {
        $repoOwn = New-Repo 'repo-own'
        $utils = Join-Path $repoOwn 'scripts\utils'
        New-Item -ItemType Directory -Path $utils -Force | Out-Null
        $stub = @'
param([string]$Slug, [string]$TextFile, [int]$Priority = -1, [string]$Complexity = '', [string]$DedupQuery = '', [switch]$AllowClosedDuplicate, [string]$Attach = '')
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'stub-called.txt'), "$Slug|$Priority|$Attach|$([IO.File]::ReadAllText($TextFile))")
Write-Host "S0001 $Slug - Draft. Captured: 1 chars + 0 attachment(s)."
exit 0
'@
        [IO.File]::WriteAllText((Join-Path $utils 'capture-draft.ps1'), $stub)
        $f = Write-Text 'owner9.txt' 'Handled by the project script.'
        $png = Write-Text 'x.png' 'png'
        # A relative path is handed over resolved: the project script runs in the project folder.
        $r = Invoke-Draft @('-Project', $repoOwn, '-Slug', 'bugfix-own-path', '-TextFile', $f, '-Attach', 'x.png')
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        $called = [IO.File]::ReadAllText((Join-Path $utils 'stub-called.txt'))
        Assert-That ($called -ceq "bugfix-own-path|90|$png|Handled by the project script.") "stub saw: $called"
        Assert-That ($r.last -match '^drafted repo-own:S0001 ') "result: $($r.last)"
    }

    Run-Case '7b a project script that takes only level words gets the band of a grade' {
        $repoWords = New-Repo 'repo-words'
        $utils = Join-Path $repoWords 'scripts\utils'
        New-Item -ItemType Directory -Path $utils -Force | Out-Null
        $stub = @'
param([string]$Slug, [string]$TextFile, [int]$Priority = -1, [string]$Complexity = '')
if ($Complexity -notmatch '^(light|medium|hard) - ') { Write-Host "capture-draft: -Complexity '$Complexity' is not '<light|medium|hard> - <reason>'"; exit 2 }
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'stub-called.txt'), $Complexity)
Write-Host "S0001 $Slug - Draft."
exit 0
'@
        [IO.File]::WriteAllText((Join-Path $utils 'capture-draft.ps1'), $stub)
        $f = Write-Text 'owner9b.txt' 'Graded capture.'
        $r = Invoke-Draft @('-Project', $repoWords, '-Slug', 'graded', '-TextFile', $f, '-Complexity', '7 pinned - three gates')
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        $called = [IO.File]::ReadAllText((Join-Path $utils 'stub-called.txt'))
        Assert-That ($called -ceq 'hard - three gates (grade 75 pinned)') "stub saw: $called"
    }

    Run-Case '8 refusals exit 2 and create nothing; -WhatIf creates nothing' {
        $ledger = Get-LedgerCount $repoFree
        $good = Write-Text 'owner10.txt' 'Some text.'
        $empty = Write-Text 'empty.txt' "  `r`n"
        $half = Join-Path $scratch 'half'; New-Item -ItemType Directory -Path $half | Out-Null
        [IO.File]::WriteAllText((Join-Path $half '.sza-profile.json'), '{ "version": "1", "projectName": "half" }')
        $cases = @(
            @{ n = 'bad slug'; a = @('-Project', $repoFree, '-Slug', 'Bad_Slug', '-TextFile', $good); m = 'invalid -Slug' },
            @{ n = 'spec_ slug'; a = @('-Project', $repoFree, '-Slug', 'spec_x', '-TextFile', $good); m = 'invalid -Slug' },
            @{ n = 'a bare prefix names nothing'; a = @('-Project', $repoFree, '-Slug', 'foo-', '-TextFile', $good); m = 'ends with a separator' },
            @{ n = 'no text file'; a = @('-Project', $repoFree, '-Slug', 'ok-slug'); m = '-TextFile' },
            @{ n = 'empty text'; a = @('-Project', $repoFree, '-Slug', 'ok-slug', '-TextFile', $empty); m = 'text is empty' },
            @{ n = 'unknown project'; a = @('-Project', 'no-such-key', '-Slug', 'ok-slug', '-TextFile', $good); m = 'registered: repo-a' },
            @{ n = 'a profile with no ledger'; a = @('-Project', $half, '-Slug', 'ok-slug', '-TextFile', $good); m = 'task-flow-init' },
            @{ n = 'a missing attachment'; a = @('-Project', $repoFree, '-Slug', 'ok-slug', '-TextFile', $good, '-Attach', 'no-such.png'); m = 'does not exist' },
            @{ n = 'a folder as attachment'; a = @('-Project', $repoFree, '-Slug', 'ok-slug', '-TextFile', $good, '-Attach', $scratch); m = 'is a folder' },
            @{ n = 'an attachment given twice'; a = @('-Project', $repoFree, '-Slug', 'ok-slug', '-TextFile', $good, '-Attach', "$good;$good"); m = 'given twice' }
        )
        foreach ($c in $cases) {
            $r = Invoke-Draft $c.a
            Assert-That ($r.code -eq 2) "$($c.n): expected exit 2, got $($r.code): $($r.output)"
            Assert-That ($r.output -match [regex]::Escape($c.m)) "$($c.n): message lacks '$($c.m)': $($r.output)"
        }
        Assert-That ((Get-LedgerCount $repoFree) -eq $ledger) 'a refusal created a ledger row'
        $r = Invoke-Draft @('-Project', $repoFree, '-Slug', 'would-be', '-TextFile', $good, '-WhatIf')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'nothing was created') "-WhatIf: $($r.output)"
        Assert-That ((Get-LedgerCount $repoFree) -eq $ledger) '-WhatIf created a ledger row'
        Assert-That (@(Get-ChildItem -LiteralPath $half -Force).Count -eq 1) 'a refusal wrote into the half-set-up project'
    }

    Run-Case '9 no task flow at all: a plain ticket file in the project''s own numbering, nothing else written' {
        $plainRepo = Join-Path $scratch 'plain'
        $plan = Join-Path $plainRepo 'PLAN'
        New-Item -ItemType Directory -Path (Join-Path $plan 'DONE') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $plan 'SP-0013_tactical') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $plan 'SP-0007_old-open.md'), "# SP-0007`n`n**Status:** In Progress`n`nsync crash on resume`n")
        [IO.File]::WriteAllText((Join-Path $plan 'DONE\SP-0012_old-closed.md'), "# SP-0012`n`n**Status:** Verified - 2026-01-01`n`nlogin loop on cold start`n")
        $f = Write-Text 'owner11.txt' $tricky
        $before = @(Get-ChildItem -LiteralPath $plainRepo -Recurse -Force).Count

        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'hotfix-plain-one', '-TextFile', $f, '-Complexity', 'medium', '-WhatIf')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'nothing was created' -and $r.stdout -match 'SP-0014') "-WhatIf: $($r.output)"
        Assert-That (@(Get-ChildItem -LiteralPath $plainRepo -Recurse -Force).Count -eq $before) '-WhatIf wrote something'

        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'hotfix-plain-one', '-TextFile', $f, '-Complexity', 'medium')
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.last -ceq 'drafted plain:SP-0014 file=PLAN/SP-0014_hotfix-plain-one.md priority=- pq=no-task-flow') "result line: $($r.last)"
        $spec = [IO.File]::ReadAllText((Join-Path $plan 'SP-0014_hotfix-plain-one.md'))
        Assert-That ($spec.Contains($tricky)) 'the owner text is not in the spec byte for byte'
        Assert-That ($spec -match '(?m)^\*\*Status:\*\* Draft\r?$' -and $spec -match '(?m)^\*\*Complexity:\*\* medium - not assessed at capture\r?$') 'the header is wrong'
        Assert-That (-not (Test-Path (Join-Path $plainRepo '.sza-profile.json')) -and -not (Test-Path (Join-Path $plan 'spec-catalog.jsonl')) -and -not (Test-Path (Join-Path $plan 'RELEASE_QUEUE.md'))) 'a plain capture wrote task-flow files'

        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'second-one', '-TextFile', $f, '-Complexity', 'hard - located nowhere yet')
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted plain:SP-0015 file=PLAN/SP-0015_second-one\.md ') "second: $($r.last) | $($r.output)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $plan 'SP-0015_second-one.md')) -match '(?m)^\*\*Complexity:\*\* hard - located nowhere yet\r?$') 'the full complexity form was not kept'

        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'again', '-TextFile', $f, '-DedupQuery', 'login loop')
        Assert-That ($r.code -eq 3 -and $r.stdout -match 'dedup: SP-0012') "closed hit: exit $($r.code): $($r.output)"
        Assert-That (-not (Test-Path (Join-Path $plan 'SP-0016_again.md'))) 'a closed dedup hit still created the ticket'
        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'again', '-TextFile', $f, '-DedupQuery', 'sync crash')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'dedup: SP-0007' -and (Test-Path (Join-Path $plan 'SP-0016_again.md'))) "open hit goes on: exit $($r.code): $($r.output)"

        $r = Invoke-Draft @('-Project', $plainRepo, '-Slug', 'pinned', '-TextFile', $f, '-Pin')
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'pin refused') "-Pin: $($r.output)"

        $empty = Join-Path $scratch 'plain-empty'; New-Item -ItemType Directory -Path $empty | Out-Null
        $r = Invoke-Draft @('-Project', $empty, '-Slug', 'first-ever', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -ceq 'drafted plain-empty:S0001 file=PLAN/S0001_first-ever.md priority=- pq=no-task-flow') "empty project: $($r.last) | $($r.output)"
    }

    Run-Case '15 a profiled project with no ticket template is captured from the canon form (S0098); a present form still wins' {
        $repoNoTpl = New-Repo 'repo-no-template'
        Remove-Item -LiteralPath (Join-Path $repoNoTpl 'PLAN\TICKET_TEMPLATE.md')
        $f = Write-Text 'owner15.txt' $tricky
        $r = Invoke-Draft @('-Project', $repoNoTpl, '-Slug', 'no-template', '-TextFile', $f)
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.output -match 'no ticket template at' -and $r.output -match 'canon scaffold template') "no fallback notice: $($r.output)"
        Assert-That ($r.last -ceq 'drafted repo-no-template:S0001 file=PLAN/S0001_no-template.md priority=50 pq=unregistered') "result: $($r.last)"
        $spec = [IO.File]::ReadAllText((Join-Path $repoNoTpl 'PLAN\S0001_no-template.md'))
        Assert-That ($spec.Contains($tricky)) 'the owner text is not in the spec byte for byte'
        Assert-That ($spec.Contains('## 0. Owner request (verbatim)') -and $spec.Contains('## 3.3 Owner inputs (Approval gate)')) 'the canon form did not shape the spec'
        Assert-That ($spec -match '(?m)^\*\*Complexity:\*\* medium - not assessed at capture\r?$') 'the Complexity line is missing'
        Assert-That ((Get-Content (Join-Path $repoNoTpl 'PLAN\RELEASE_QUEUE.md') -Raw) -match 'S0001_no-template') 'no row in the ticket queue'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $repoNoTpl 'PLAN\TICKET_TEMPLATE.md'))) 'the fallback wrote a project template'

        $repoMarked = New-Repo 'repo-marked'
        [IO.File]::WriteAllText((Join-Path $repoMarked 'PLAN\TICKET_TEMPLATE.md'), "# {{ID}} marked form`r`n`r`n{{TEXT}}`r`n", [Text.UTF8Encoding]::new($false))
        $r = Invoke-Draft @('-Project', $repoMarked, '-Slug', 'marked-form', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.output -notmatch 'no ticket template at') "a present project form was passed over: $($r.output)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $repoMarked 'PLAN\S0001_marked-form.md')).StartsWith('# S0001 marked form')) 'the marker form was not used'
    }

    Run-Case '16 a ticket template with no {{TEXT}} token refuses the capture unconditionally; a token returned captures' {
        $repoNoText = New-Repo 'repo-no-text-token'
        $template = Join-Path $repoNoText 'PLAN\TICKET_TEMPLATE.md'
        # A template a hand edit left without the token - every other token intact, the owner's words with no line to land on.
        [IO.File]::WriteAllText($template, "# {{ID}}_{{SLUG}} hand-edited form`r`n`r`n## 0. Owner request (verbatim)`r`n`r`n", [Text.UTF8Encoding]::new($false))
        $f = Write-Text 'owner-16.txt' $tricky
        $shot = Write-Text 'shot16.png' 'png'
        $ledger = Get-LedgerCount $repoNoText
        foreach ($extra in @(@(), @('-Attach', $shot))) {
            $r = Invoke-Draft (@('-Project', 'repo-no-text-token', '-Slug', 'tokenless-capture', '-TextFile', $f) + $extra)
            $with = if (-not $extra.Count) { ' no' } else { ' ' + ($extra -join ' ') }
            Assert-That ($r.code -eq 2) "with$with -Attach: expected exit 2, got $($r.code): $($r.output)"
            Assert-That ($r.output -match [regex]::Escape('{{TEXT}}') -and $r.output -match "owner's words would be lost") "no lost-words refusal: $($r.output)"
        }
        Assert-That ((Get-LedgerCount $repoNoText) -eq $ledger) 'a refusal created a ledger row'
        Assert-That (-not (Test-Path (Join-Path $repoNoText 'PLAN\S0001_tokenless-capture.md'))) 'a refusal wrote the spec file'
        # The token back: the same capture lands, and the owner's words are in the spec byte for byte.
        [IO.File]::WriteAllText($template, "# {{ID}}_{{SLUG}} hand-edited form`r`n`r`n## 0. Owner request (verbatim)`r`n`r`n{{TEXT}}`r`n", [Text.UTF8Encoding]::new($false))
        $r = Invoke-Draft @('-Project', 'repo-no-text-token', '-Slug', 'tokenless-capture', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted repo-no-text-token:S0001 ') "token restored: $($r.output)"
        $spec = [IO.File]::ReadAllText((Join-Path $repoNoText 'PLAN\S0001_tokenless-capture.md'))
        Assert-That ($spec.Contains($tricky)) 'the owner text is not in the spec byte for byte'
    }

    Run-Case '10 a hotfix is pinned first without being asked; -NoPin leaves it in place; -Pin with -NoPin is refused' {
        $repoB = New-Repo 'repo-b'
        $regB = Invoke-PqCli @('register', '-Path', $repoB, '-Key', 'repo-b', '-Enable', '-PermissionMode', 'bypassPermissions')
        Assert-That ($regB.code -eq 0) "register repo-b: $($regB.output)"
        $f = Write-Text 'owner12.txt' 'Urgent: nothing starts.'
        $r = Invoke-Draft @('-Project', 'repo-b', '-Slug', 'hotfix-nothing-starts', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.stdout -match 'pq: pinned - repo-b:S0001') "default: $($r.output)"
        # The sync that follows a capture lists every local ticket at the bottom, so a row alone proves nothing: a pin
        # is the first repo-b row of the file.
        $firstRow = { (Get-Content $queueFile | Where-Object { $_ -match '^repo-b:S\d{4}' } | Select-Object -First 1) }
        Assert-That ((& $firstRow) -match '^repo-b:S0001') "repo-b:S0001 is not first: $(& $firstRow)"
        $r = Invoke-Draft @('-Project', 'repo-b', '-Slug', 'hotfix-stays-put', '-TextFile', $f, '-NoPin')
        Assert-That ($r.code -eq 0 -and $r.stdout -notmatch 'pq: pinned' -and $r.stdout -match '-NoPin left it in place') "-NoPin: $($r.output)"
        Assert-That ((& $firstRow) -match '^repo-b:S0001') "a -NoPin hotfix took the first place: $(& $firstRow)"
        $r = Invoke-Draft @('-Project', 'repo-b', '-Slug', 'hotfix-both', '-TextFile', $f, '-Pin', '-NoPin')
        Assert-That ($r.code -eq 2 -and $r.stdout -match 'contradict') "-Pin -NoPin: exit $($r.code): $($r.output)"
        $r = Invoke-Draft @('-Project', 'repo-b', '-Slug', 'bugfix-plain-bug', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.stdout -notmatch 'pq: pinned') "a bugfix- was pinned: $($r.output)"
    }

    Run-Case '11 no ticket name, or a bare bugfix-/hotfix- (what the dialog pre-fills): named from the text' {
        $plain = Join-Path $scratch 'unnamed'; New-Item -ItemType Directory -Path $plain | Out-Null
        $ru = Write-Text 'owner13.txt' 'Не работает кнопка "следующий файл" в плеере'
        $none = Write-Text 'owner14.txt' '!!! ??? 12'
        $cmdKey = Write-Text 'owner17.txt' '/spec-draft repo_a the grid is slow on first open'
        $cmdOnly = Write-Text 'owner18.txt' '/sd unknown-key the grid is slow'
        $keyOnly = Write-Text 'owner19.txt' 'repo-a grid is slow'
        $cases = @(
            @{ n = 'bare bugfix-'; a = @('-Slug', 'bugfix-', '-TextFile', $ru); m = "named it 'bugfix-rabotaet-knopka-sleduyushchiy-fayl-pleere'" },
            @{ n = 'bare hotfix-'; a = @('-Slug', 'hotfix-', '-TextFile', $ru); m = "named it 'hotfix-rabotaet-knopka-sleduyushchiy-fayl-pleere'" },
            @{ n = 'no slug at all'; a = @('-TextFile', $ru); m = "named it 'rabotaet-knopka-sleduyushchiy-fayl-pleere'" },
            @{ n = 'no words to name it from'; a = @('-Slug', 'bugfix-', '-TextFile', $none); m = 'bugfix-captured-' },
            @{ n = 'a slash command and the key after it are skipped'; a = @('-TextFile', $cmdKey); m = "named it 'the-grid-slow-first-open'" },
            @{ n = 'a word after the command that is no key stays'; a = @('-TextFile', $cmdOnly); m = "named it 'unknown-key-the-grid-slow'" },
            @{ n = 'a key with no command before it stays'; a = @('-TextFile', $keyOnly); m = "named it 'repo-grid-slow'" }
        )
        foreach ($c in $cases) {
            $r = Invoke-Draft (@('-Project', $plain, '-WhatIf') + $c.a)
            Assert-That ($r.code -eq 0) "$($c.n): exit $($r.code): $($r.output)"
            Assert-That ($r.stdout.Contains($c.m)) "$($c.n): lacks '$($c.m)': $($r.output)"
        }
        # A real capture into a project with a ledger carries the derived name into the file, and a derived bugfix- keeps its priority.
        $r = Invoke-Draft @('-Project', 'repo-a', '-Slug', 'bugfix-', '-TextFile', $ru)
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted repo-a:S\d{4} file=PLAN/S\d{4}_bugfix-rabotaet-knopka-sleduyushchiy-fayl-pleere\.md priority=90 ') "real capture: exit $($r.code): $($r.output)"
        # Any other slug ending in a separator is still refused: only the dialog's own pre-fill is read as "name it".
        $r = Invoke-Draft @('-Project', $plain, '-Slug', 'foo-', '-TextFile', $ru, '-WhatIf')
        Assert-That ($r.code -eq 2) "foo-: exit $($r.code): $($r.output)"
    }

    Run-Case '14 concurrent captures finish within deadline without hung processes' {
        $cRepo1 = New-Repo 'repo-conc-1'
        $reg1 = Invoke-PqCli @('register', '-Path', $cRepo1, '-Key', 'repo-conc-1', '-Enable', '-PermissionMode', 'bypassPermissions')
        Assert-That ($reg1.code -eq 0) "register repo-conc-1: $($reg1.output)"

        $cRepo2 = New-Repo 'repo-conc-2'
        $reg2 = Invoke-PqCli @('register', '-Path', $cRepo2, '-Key', 'repo-conc-2', '-Enable', '-PermissionMode', 'bypassPermissions')
        Assert-That ($reg2.code -eq 0) "register repo-conc-2: $($reg2.output)"

        $cRepo3 = New-Repo 'repo-conc-3'
        $reg3 = Invoke-PqCli @('register', '-Path', $cRepo3, '-Key', 'repo-conc-3', '-Enable', '-PermissionMode', 'bypassPermissions')
        Assert-That ($reg3.code -eq 0) "register repo-conc-3: $($reg3.output)"

        $f1 = Write-Text 'owner17_1.txt' 'Concurrent ticket 1'
        $f2 = Write-Text 'owner17_2.txt' 'Concurrent ticket 2'
        $f3 = Write-Text 'owner17_3.txt' 'Concurrent ticket 3'
        $tasks = @(
            @{ repo = 'repo-conc-1'; slug = 'conc-one'; file = $f1 },
            @{ repo = 'repo-conc-2'; slug = 'conc-two'; file = $f2 },
            @{ repo = 'repo-conc-3'; slug = 'conc-three'; file = $f3 }
        )
        $procs = @()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        foreach ($t in $tasks) {
            $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
            $psi.ArgumentList.Add('-NoProfile')
            $psi.ArgumentList.Add('-File')
            $psi.ArgumentList.Add($draftScript)
            $psi.ArgumentList.Add('-Project')
            $psi.ArgumentList.Add($t.repo)
            $psi.ArgumentList.Add('-Slug')
            $psi.ArgumentList.Add($t.slug)
            $psi.ArgumentList.Add('-TextFile')
            $psi.ArgumentList.Add($t.file)
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.WorkingDirectory = $scratch
            $psi.Environment['SZA_PORTFOLIO_ROOT'] = $portfolioRoot
            $psi.Environment['USERPROFILE'] = $scratch
            $p = [Diagnostics.Process]::Start($psi)
            $outTask = $p.StandardOutput.ReadToEndAsync()
            $errTask = $p.StandardError.ReadToEndAsync()
            $procs += @{ proc = $p; out = $outTask; err = $errTask; slug = $t.slug }
        }
        foreach ($item in $procs) {
            $exited = $item.proc.WaitForExit(30000)
            Assert-That $exited "capture process for $($item.slug) timed out after 30s"
            $code = $item.proc.ExitCode
            $stdout = $item.out.Result
            Assert-That ($code -eq 0) "capture for $($item.slug) failed with exit ${code}: $stdout"
            Assert-That ($stdout -match 'drafted repo-conc-\d:S\d{4}') "no drafted result line for $($item.slug): $stdout"
        }
        $sw.Stop()
        Assert-That ($sw.ElapsedMilliseconds -lt 30000) "concurrent captures took longer than 30s ($($sw.ElapsedMilliseconds)ms)"
    }

    Run-Case '11 -Attach copies byte for byte and links in section 0 in every capture path' {
        $shot = Join-Path $scratch 'shot [1].png'
        [IO.File]::WriteAllBytes($shot, [byte[]](0..255))
        $log = Write-Text 'phone.log' "E/crash`r`n"
        $f = Write-Text 'owner12.txt' $tricky
        $check = {
            param([string] $Repo, [string] $SpecRel)
            $specPath = Join-Path $Repo $SpecRel
            $spec = [IO.File]::ReadAllText($specPath)
            $at = $spec.IndexOf($tricky, [StringComparison]::Ordinal)
            Assert-That ($at -ge 0) "$SpecRel lost the owner text"
            Assert-That ($spec.IndexOf('**Attachments:**', [StringComparison]::Ordinal) -gt $at) "$SpecRel has no attachment block after the request"
            $dir = Join-Path (Join-Path (Split-Path -Parent $specPath) ([IO.Path]::GetFileNameWithoutExtension($specPath))) 'attachments'
            Assert-That ((Get-FileHashOf (Join-Path $dir '01__shot [1].png')) -eq (Get-FileHashOf $shot)) "$SpecRel png differs"
            Assert-That ((Get-FileHashOf (Join-Path $dir '01__phone.log')) -eq (Get-FileHashOf $log)) "$SpecRel log differs"
            Assert-That ($spec.Contains('/attachments/01__shot%20%5B1%5D.png)')) "$SpecRel png link is not escaped"
        }

        $repoAtt = New-Repo 'repo-att'
        $files = @(Get-ChildItem -LiteralPath $repoAtt -Recurse -Force).Count
        $r = Invoke-Draft @('-Project', $repoAtt, '-Slug', 'with-files', '-TextFile', $f, '-Attach', "$shot;$log", '-WhatIf')
        Assert-That ($r.code -eq 0 -and @(Get-ChildItem -LiteralPath $repoAtt -Recurse -Force).Count -eq $files) "-WhatIf wrote something: $($r.output)"
        # A folder left by an earlier ticket of the same name: its file keeps its bytes, the copy takes the next number.
        $stale = Join-Path $repoAtt 'PLAN\S0001_with-files\attachments'
        New-Item -ItemType Directory -Path $stale -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $stale '01__phone.log'), 'older')
        $r = Invoke-Draft @('-Project', $repoAtt, '-Slug', 'with-files', '-TextFile', $f, '-Attach', "$shot;$log")
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted repo-att:S0001 ') "canon capture: $($r.output)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $stale '01__phone.log')) -ceq 'older') 'an existing attachment was overwritten'
        Assert-That ((Get-FileHashOf (Join-Path $stale '02__phone.log')) -eq (Get-FileHashOf $log)) 'the colliding copy is missing'
        Assert-That ([IO.File]::ReadAllText((Join-Path $repoAtt 'PLAN\S0001_with-files.md')).Contains('/attachments/02__phone.log)')) 'the link does not name the renumbered copy'

        $repoBare = New-Repo 'repo-bare'
        $utils = Join-Path $repoBare 'scripts\utils'
        New-Item -ItemType Directory -Path $utils -Force | Out-Null
        $stub = @"
param([string]`$Slug, [string]`$TextFile, [int]`$Priority = -1, [string]`$Complexity = '', [string]`$DedupQuery = '', [switch]`$AllowClosedDuplicate)
`$text = if (`$Slug -like '*drop*') { 'rewritten' } else { [IO.File]::ReadAllText(`$TextFile) }
[IO.File]::WriteAllText("PLAN/S0001_`$Slug.md", "# S0001``n``n## 0. Request``n``n`$text``n``n## 1. Problem``n")
Write-Host "S0001 `$Slug - Draft."
exit 0
"@
        [IO.File]::WriteAllText((Join-Path $utils 'capture-draft.ps1'), $stub)
        $r = Invoke-Draft @('-Project', $repoBare, '-Slug', 'bare-own', '-TextFile', $f, '-Attach', "$shot;$log")
        Assert-That ($r.code -eq 0) "own script without -Attach: $($r.output)"
        & $check $repoBare 'PLAN\S0001_bare-own.md'
        $r = Invoke-Draft @('-Project', $repoBare, '-Slug', 'drop-text', '-TextFile', $f, '-Attach', $log)
        Assert-That ($r.code -eq 1 -and $r.output -match 'S0001' -and $r.output -match 'not linked') "lost text: exit $($r.code): $($r.output)"

        $plainAtt = Join-Path $scratch 'plain-att'; New-Item -ItemType Directory -Path $plainAtt | Out-Null
        $r = Invoke-Draft @('-Project', $plainAtt, '-Slug', 'plain-files', '-TextFile', $f, '-Attach', "$shot;$log")
        Assert-That ($r.code -eq 0) "plain capture: $($r.output)"
        & $check $plainAtt 'PLAN\S0001_plain-files.md'
    }

    Run-Case '17 the campaign form: one text into several projects, one sync and no dry-run, Blocker lines in the parent' {
        foreach ($n in 'camp-one', 'camp-two', 'camp-sandbox', 'camp-parent') {
            $reg = Invoke-PqCli @('register', '-Path', (New-Repo $n), '-Key', $n, '-Enable', '-PermissionMode', 'bypassPermissions')
            Assert-That ($reg.code -eq 0) "register ${n}: $($reg.output)"
        }
        $f = Write-Text 'owner17.txt' 'One text for several projects.'
        $r = Invoke-Draft @('-Project', 'camp-parent', '-Slug', 'campaign-parent', '-TextFile', $f)
        Assert-That ($r.code -eq 0 -and $r.last -match '^drafted camp-parent:S0001 ') "parent: $($r.output)"
        $countPq = Join-Path $scratch 'count-pq.ps1'
        $verbLog = Join-Path $scratch 'count-pq.log'
        $stub = @(
            "[IO.File]::AppendAllText('$($verbLog.Replace("'", "''"))', [string]`$args[0] + [Environment]::NewLine)",
            "& (Get-Process -Id `$PID).Path -NoProfile -File '$($pqScript.Replace("'", "''"))' @args",
            'exit $LASTEXITCODE') -join "`n"
        [IO.File]::WriteAllText($countPq, $stub)
        $r = Invoke-Draft @('-Projects', 'camp-one,CAMP-TWO', '-Slug', 'campaign-item', '-TextFile', $f, '-Parent', 'camp-parent:S0001') $scratch @{ SZA_PQ_SCRIPT = $countPq }
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        foreach ($k in 'camp-one', 'camp-two') {
            Assert-That ($r.stdout -match "(?m)^drafted ${k}:S0001 file=PLAN/S0001_campaign-item\.md priority=50 pq=dispatchable\r?$") "no drafted line for ${k}: $($r.stdout)"
            Assert-That ((Get-Content $queueFile -Raw) -match "${k}:S0001_campaign-item") "no portfolio row for $k"
        }
        Assert-That ($r.last -ceq 'campaign campaign-item: 2 drafted, 0 failed, parent camp-parent:S0001') "last line: $($r.last)"
        $verbs = @(Get-Content -LiteralPath $verbLog)
        Assert-That (@($verbs -ceq 'sync').Count -eq 1 -and @($verbs -ceq 'dry-run').Count -eq 0 -and @($verbs -ceq 'pin').Count -eq 0) "pq verbs: $($verbs -join ' ')"
        $parentSpec = [IO.File]::ReadAllText((Join-Path $scratch 'camp-parent\PLAN\S0001_campaign-parent.md'))
        foreach ($k in 'camp-one', 'camp-two') { Assert-That ($parentSpec -match ('(?m)^Blocker:[ ]' + $k + ':S0001\r?$')) "the parent spec has no Blocker line for $k" }
        Assert-That ($parentSpec -match '(?m)^\*\*Status:\*\* Draft') 'the parent status changed'
        Assert-That ($parentSpec -notmatch 'Accepts Implemented') 'the parent got the withdrawn accept line'
        $r = Invoke-Draft @('-AllEnabled', '-Slug', 'campaign-all', '-TextFile', $f, '-WhatIf')
        Assert-That ($r.stdout -match 'left out camp-sandbox' -and $r.stdout -match 'target\(s\) checked \([^)]*camp-one' -and $r.stdout -notmatch '\[camp-sandbox\]') "-AllEnabled -WhatIf: $($r.output)"
        Assert-That (-not (Test-Path (Join-Path $scratch 'camp-sandbox\PLAN\S0001_campaign-all.md'))) 'the sandbox received a ticket'
        foreach ($c in @(
                @{ a = @('-Projects', 'camp-one,no-such'); m = 'unknown project key(s): no-such' },
                @{ a = @('-Projects', 'camp-one', '-Pin'); m = 'never pins' },
                @{ a = @('-Projects', 'camp-one', '-AllEnabled'); m = 'contradict' },
                @{ a = @('-Skip', 'camp-one'); m = '-Skip only narrows' })) {
            $r = Invoke-Draft (@('-Slug', 'campaign-refused', '-TextFile', $f) + $c.a)
            Assert-That ($r.code -eq 2 -and $r.output -match [regex]::Escape($c.m)) "refusal '$($c.m)': exit $($r.code): $($r.output)"
        }
        Assert-That (@(Get-ChildItem (Join-Path $scratch 'camp-one\PLAN') -Filter '*campaign-refused*').Count -eq 0) 'a refused campaign wrote a ticket'
    }
    Run-Case '18 -ReleasePrep writes the Stage header in every capture path and refuses a project without releases' {
        $f = Write-Text 'owner18.txt' 'A load run.'
        $header = '(?s)\A(?:(?!\n##[ \t]).)*?\n\*\*Stage:\*\* release-prep\r?\n'
        foreach ($n in 'rp-one', 'rp-own', 'rp-hub') {
            $repo = New-Repo $n
            if ($n -eq 'rp-own') {
                New-Item -ItemType Directory -Path (Join-Path $repo 'scripts\utils') -Force | Out-Null
                [IO.File]::WriteAllText((Join-Path $repo 'scripts\utils\capture-draft.ps1'), "param([string]`$Slug, [string]`$TextFile, [int]`$Priority, [string]`$Complexity)`n[IO.File]::WriteAllText(`"PLAN/S0001_`$Slug.md`", `"# S0001``n``n**Status:** Draft``n``n## 0. Request``n`")`nWrite-Host 'S0001'`nexit 0`n")
            }
            if ($n -eq 'rp-hub') {
                $stampFile = Join-Path $repo '.sza-canon.json'
                [IO.File]::WriteAllText($stampFile, ([IO.File]::ReadAllText($stampFile).TrimEnd().TrimEnd('}') + ', "role": "portfolio" }'))
            }
            $reg = Invoke-PqCli @('register', '-Path', $repo, '-Key', $n, '-Enable', '-PermissionMode', 'bypassPermissions')
            Assert-That ($reg.code -eq 0) "register ${n}: $($reg.output)"
        }
        $r = Invoke-Draft @('-Projects', 'rp-one,rp-own', '-Slug', 'load-run', '-TextFile', $f, '-ReleasePrep')
        Assert-That ($r.code -eq 0) "campaign: exit $($r.code): $($r.output)"
        foreach ($n in 'rp-one', 'rp-own') {
            Assert-That ([IO.File]::ReadAllText((Join-Path $scratch "$n\PLAN\S0001_load-run.md")) -match $header) "$n has no Stage header"
        }
        $plain = Join-Path $scratch 'rp-plain'; New-Item -ItemType Directory -Path $plain | Out-Null
        $r = Invoke-Draft @('-Project', $plain, '-Slug', 'plain-run', '-TextFile', $f, '-ReleasePrep')
        Assert-That ($r.code -eq 0 -and [IO.File]::ReadAllText((Join-Path $plain 'PLAN\S0001_plain-run.md')) -match $header) "plain: $($r.output)"
        $r = Invoke-Draft @('-Project', 'rp-hub', '-Slug', 'hub-run', '-TextFile', $f, '-ReleasePrep')
        Assert-That ($r.code -eq 2 -and $r.output -match 'rp-hub has no releases \(role portfolio\)') "refusal: exit $($r.code): $($r.output)"
        Assert-That (@(Get-ChildItem (Join-Path $scratch 'rp-hub\PLAN') -Filter '*hub-run*').Count -eq 0) 'a refused capture wrote a ticket'
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host "spec-draft: $passed/$run passed, $failed failed"
exit $(if ($failed -gt 0 -or $run -eq 0) { 1 } else { 0 })
