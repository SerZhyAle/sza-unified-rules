#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0918: verifies that tools/harness/portfolio/spec-draft.ps1 never leaks command-timing depth on exit.
.DESCRIPTION
    Runs in-process under Set-StrictMode -Version Latest against an isolated temp folder and throwaway
    SZA_CMD_TIMINGS_PATH. Checks:
      1. AST: every ExitStatementAst after Start-SzaCommandTiming (outside Stop-Draft) is preceded by
         Complete-DraftTiming or Complete-SzaCommandTiming.
      2. Plain capture normal and plain dedup closed hit (exit 3) each leave depth at 0 so the next
         Start-SzaCommandTiming returns active = $true, and both consecutive in-session calls record timing rows.
      3. Tracking -WhatIf and TrackingTicket -WhatIf each leave depth at 0.
      4. Campaign -WhatIf leaves depth at 0.
      5. Unhandled exception inside spec-draft.ps1 (malformed .sza-canon.json with -ReleasePrep) triggers the
         trap handler and leaves depth at 0.
      6. Nested caller guard: when a parent timer is already active (depth 1), invoking spec-draft.ps1 leaves
         depth at 1, and completing the parent timer returns depth to 0.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $SourceRoot 'tools\harness'
$draftScript = Join-Path $harness 'portfolio\spec-draft.ps1'

. (Join-Path $harness 'lib\command-timing.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    $csw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:passed++; $csw.Stop(); Write-Host "PASS ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Green }
    catch { $script:failed++; $csw.Stop(); Write-Host "FAIL ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Assert-TopLevelTimerAvailable([string] $Context) {
    $depth = Get-SzaCommandTimingDepth
    Assert-Equal $depth 0 "$Context left command-timing depth raised"
    $probe = Start-SzaCommandTiming -Command 'probe'
    try {
        Assert-That ([bool]$probe.active) "$Context - next Start-SzaCommandTiming returned active=$($probe.active)"
        Assert-That (-not [bool]$probe.nested) "$Context - next Start-SzaCommandTiming returned nested=$($probe.nested)"
    } finally {
        Complete-SzaCommandTiming -Timer $probe -ExitCode 0
    }
    Assert-Equal (Get-SzaCommandTimingDepth) 0 "$Context - depth after probe complete"
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('cmd-timing-depth-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

$savedEnv = @{}
foreach ($ek in @('SZA_PORTFOLIO_ROOT', 'SZA_CMD_TIMINGS_PATH', 'SZA_PROJECT_ROOT', 'SZA_PQ_SCRIPT', 'SZA_HARNESS_ROOT')) {
    $savedEnv[$ek] = [Environment]::GetEnvironmentVariable($ek)
}

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $canonRepo = Join-Path $scratch 'canon'
    $plainRepo = Join-Path $scratch 'plain'
    $badStampRepo = Join-Path $scratch 'bad-stamp'
    $timingsFile = Join-Path $scratch 'cmd-timings.jsonl'
    New-Item -ItemType Directory -Path $pqRoot, (Join-Path $canonRepo 'PLAN'), (Join-Path $plainRepo 'PLAN'), (Join-Path $badStampRepo 'PLAN') | Out-Null

    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_CMD_TIMINGS_PATH = $timingsFile
    $env:SZA_PROJECT_ROOT = $null
    $env:SZA_PQ_SCRIPT = $null
    $env:SZA_HARNESS_ROOT = $harness

    $ownerText = Join-Path $scratch 'owner.txt'
    [IO.File]::WriteAllText($ownerText, "Timing depth leak check`n", [Text.UTF8Encoding]::new($false))

    # Closed ticket fixture for plain dedup exit 3
    [IO.File]::WriteAllText(
        (Join-Path $plainRepo 'PLAN\S0001_closed-defect.md'),
        "# S0001_closed-defect`n`n**Status:** Verified`n`nunique-dedup-symptom-918`n",
        [Text.UTF8Encoding]::new($false)
    )

    # Minimal tracking checklist ticket in canon repo ledger
    $trackingSpec = Join-Path $canonRepo 'PLAN\CANONR-0001_track.md'
    [IO.File]::WriteAllText(
        $trackingSpec,
        @(
            '# CANONR-0001_track',
            '',
            '**Status:** Draft',
            '',
            '## Campaign checklist',
            '',
            '| Repo | Needs work? | Check | Done |',
            '| --- | --- | --- | --- |',
            '| canon | no | pending | no |',
            ''
        ) -join "`n",
        [Text.UTF8Encoding]::new($false)
    )
    $ledgerRow = ([ordered]@{
        id = 'CANONR-0001'; name = 'track'; status = 'Draft'; priority = 50
        file = 'PLAN/CANONR-0001_track.md'; created = '2026-12-25'; updated = '2026-12-25 00:00'
    } | ConvertTo-Json -Compress) + "`n"
    [IO.File]::WriteAllText((Join-Path $canonRepo 'PLAN\spec-catalog.jsonl'), $ledgerRow, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $canonRepo '.sza-profile.json'), (@{
        version = '1'
        projectName = 'canon'
        paths = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'; journal = 'PLAN/spec-catalog.jsonl' }
        grammar = @{ ticketIdPattern = '^CANONR-\d{4}$'; specFileTemplate = 'PLAN/{0}_{1}.md' }
    } | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $pqRoot 'repos.json'), (@{
        schemaVersion = '1.0'
        repos = @(
            @{ key = 'canon'; path = $canonRepo; enabled = $true; role = 'canon-home'; permissionMode = 'bypassPermissions' }
            @{ key = 'plain'; path = $plainRepo; enabled = $true; permissionMode = 'bypassPermissions' }
        )
    } | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))

    $checkScript = Join-Path $scratch 'check-ok.ps1'
    [IO.File]::WriteAllText($checkScript, "exit 0`n", [Text.UTF8Encoding]::new($false))

    # Malformed .sza-canon.json triggers unhandled ConvertFrom-Json exception under -ReleasePrep
    [IO.File]::WriteAllText((Join-Path $badStampRepo '.sza-canon.json'), '{not-json', [Text.UTF8Encoding]::new($false))

    Run-Case 'AST: every exit after Start-SzaCommandTiming completes timing' {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($draftScript, [ref]$tokens, [ref]$errors)
        Assert-Equal $errors.Count 0 'spec-draft.ps1 parse errors'
        $startCall = $ast.Find({
            param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq 'Start-SzaCommandTiming'
        }, $true)
        Assert-That ($null -ne $startCall) 'Start-SzaCommandTiming call not found'
        $startLine = $startCall.Extent.StartLineNumber

        $exits = @($ast.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.ExitStatementAst] -and $n.Extent.StartLineNumber -gt $startLine
        }, $true))
        Assert-That ($exits.Count -ge 10) "Expected >= 10 post-start exits, got $($exits.Count)"
        $missing = [Collections.Generic.List[string]]::new()
        foreach ($ex in $exits) {
            $block = $ex.Parent
            if ($block -isnot [System.Management.Automation.Language.StatementBlockAst] -and $block -isnot [System.Management.Automation.Language.NamedBlockAst]) {
                $missing.Add("line $($ex.Extent.StartLineNumber): unexpected parent $($block.GetType().Name)")
                continue
            }
            $idx = $block.Statements.IndexOf($ex)
            if ($idx -le 0) {
                $missing.Add("line $($ex.Extent.StartLineNumber): exit is first statement in block")
                continue
            }
            $preceded = $false
            for ($si = $idx - 1; $si -ge 0; $si--) {
                if ($block.Statements[$si].Extent.Text -match '\b(Complete-DraftTiming|Complete-SzaCommandTiming)\b') {
                    $preceded = $true
                    break
                }
            }
            if (-not $preceded) {
                $missing.Add("line $($ex.Extent.StartLineNumber): no prior Complete-DraftTiming/Complete-SzaCommandTiming in block")
            }
        }
        Assert-Equal $missing.Count 0 ("Exits without timing completion: " + ($missing -join '; '))
    }

    Run-Case 'plain capture normal and dedup closed hit leave depth at 0 and log both calls' {
        Set-SzaCommandTimingDepth 0
        $null = & $draftScript -Project $plainRepo -Slug 'plain-first' -TextFile $ownerText *>&1
        Assert-Equal $LASTEXITCODE 0 'plain first exit'
        Assert-TopLevelTimerAvailable 'plain first'

        $null = & $draftScript -Project $plainRepo -Slug 'plain-dedup' -TextFile $ownerText -DedupQuery 'unique-dedup-symptom-918' *>&1
        Assert-Equal $LASTEXITCODE 3 'plain dedup exit'
        Assert-TopLevelTimerAvailable 'plain dedup exit 3'

        $rows = @([IO.File]::ReadAllLines($timingsFile) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
        $sdRows = @($rows | Where-Object cmd -ceq 'spec-draft')
        Assert-Equal $sdRows.Count 2 "expected 2 spec-draft timing rows (first + dedup), got $($sdRows.Count)"
        Assert-Equal (@($sdRows | Where-Object exit -eq 3).Count) 1 'dedup exit 3 recorded in timings'
    }

    Run-Case 'tracking -WhatIf and trackingTicket -WhatIf leave depth at 0' {
        Set-SzaCommandTimingDepth 0
        $null = & $draftScript -Projects 'canon' -Tracking -NeedsWork 'canon' -Slug 'track-whatif' -TextFile $ownerText -WhatIf *>&1
        Assert-Equal $LASTEXITCODE 0 'tracking -WhatIf exit'
        Assert-TopLevelTimerAvailable 'tracking -WhatIf'

        $null = & $draftScript -TrackingTicket 'canon:CANONR-0001' -Check $checkScript -WhatIf *>&1
        Assert-Equal $LASTEXITCODE 0 'trackingTicket -WhatIf exit'
        Assert-TopLevelTimerAvailable 'trackingTicket -WhatIf'
    }

    Run-Case 'campaign -WhatIf leaves depth at 0' {
        Set-SzaCommandTimingDepth 0
        $null = & $draftScript -Projects 'plain' -Slug 'camp-whatif' -TextFile $ownerText -WhatIf *>&1
        Assert-Equal $LASTEXITCODE 0 'campaign -WhatIf exit'
        Assert-TopLevelTimerAvailable 'campaign -WhatIf'
    }

    Run-Case 'unhandled exception triggers trap and leaves depth at 0' {
        Set-SzaCommandTimingDepth 0
        $threw = $false
        try {
            $null = & $draftScript -Project $badStampRepo -Slug 'bad-stamp' -TextFile $ownerText -ReleasePrep *>&1
        } catch {
            $threw = $true
        }
        Assert-That $threw 'expected malformed .sza-canon.json to throw'
        Assert-TopLevelTimerAvailable 'unhandled exception trap'
    }

    Run-Case 'nested call preserves parent depth exactly' {
        Set-SzaCommandTimingDepth 0
        $parent = Start-SzaCommandTiming -Command 'parent'
        Assert-Equal (Get-SzaCommandTimingDepth) 1 'parent depth before nested call'
        try {
            $null = & $draftScript -Project $plainRepo -Slug 'nested-whatif' -TextFile $ownerText -WhatIf *>&1
            Assert-Equal $LASTEXITCODE 0 'nested plain -WhatIf exit'
            Assert-Equal (Get-SzaCommandTimingDepth) 1 'depth after nested plain -WhatIf'
        } finally {
            Complete-SzaCommandTiming -Timer $parent -ExitCode 0
        }
        Assert-Equal (Get-SzaCommandTimingDepth) 0 'depth after parent complete'
    }
} finally {
    Set-SzaCommandTimingDepth 0
    foreach ($ek in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($ek, $savedEnv[$ek]) }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "SUMMARY: $passed/$run passed"
exit $(if ($failed -eq 0) { 0 } else { 1 })
