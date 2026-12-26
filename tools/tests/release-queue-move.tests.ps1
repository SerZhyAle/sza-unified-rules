#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0969: release-queue.ps1 -MoveTicket (catalog-locked byte-preserving reorder/move),
  -Validate -Json diagnostics, lock-order projection refresh, and PqCli.RunReleaseQueueAsync.
.DESCRIPTION
  Cases:
    1  in-process unit: Invoke-ReleaseQueueMoveOnText covers -Delta, -BeforeTicket, -AfterTicket,
       -Position Top|Bottom, -ToPackage numeric and --, LF/CRLF and comment/blank/heading preservation,
       legacy row format stripping on cross-package move, and invalid/refused inputs
    2  cli move: real release-queue.ps1 -MoveTicket runs covering reorder, cross-package move, -- move,
       byte-for-byte preservation of preamble/# comments/blank lines/headings, and exit 1 refusals
    3  lock-order and projection: MoveTicket holds catalog lock across read/write and calls
       Sync-PortfolioProjection after Exit-CatalogLock; real registered portfolio refreshes PORTFOLIO_QUEUE.md
    4  cli validate json: clean (exit 0), drift + syntax warnings (exit 1), and missing queue (exit 2)
       emit valid JSON with expected typed items and counts
    5  PqCli.vb static contract: ReleaseQueueScriptPath and RunReleaseQueueAsync target release-queue.ps1
       with SZA_PROJECT_ROOT set to the project folder and clean override handling
  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$LibPath = Join-Path $Harness 'spec_catalog\_lib.ps1'
$Tool = Join-Path $Harness 'spec_catalog\release-queue.ps1'
$PqCliPath = Join-Path $Harness 'portfolio\gui\src\PqCli.vb'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('queue-move-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}
function New-Row([string] $Id, [string] $Slug, [string] $Status, [string] $Updated = '2026-12-20 10:00') {
    return ([ordered]@{ id = $Id; name = $Slug; status = $Status; priority = 50; file = "PLAN/${Id}_$Slug.md"; created = '2026-12-01'; updated = $Updated } | ConvertTo-Json -Compress)
}
function Start-Tool([string] $Root, [string[]] $Arguments, [string] $PortfolioRoot = (Join-Path $scratch 'unregistered-portfolio'), [bool] $InSync = $true) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in (@('-NoProfile', '-File', $Tool) + $Arguments)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $Root
    $psi.Environment['SZA_PROJECT_ROOT'] = $Root
    $psi.Environment['SZA_PORTFOLIO_ROOT'] = $PortfolioRoot
    if ($InSync) { $psi.Environment['SZA_PQ_IN_SYNC'] = '1' } else { [void]$psi.Environment.Remove('SZA_PQ_IN_SYNC') }
    foreach ($n in 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_PQ_NO_PROJECTION', 'SZA_DEFER_OVERVIEW', 'SZA_DEFER_LOCAL_QUEUE') {
        [void]$psi.Environment.Remove($n)
    }
    $p = [Diagnostics.Process]::Start($psi)
    return @{ proc = $p; o = $p.StandardOutput.ReadToEndAsync(); e = $p.StandardError.ReadToEndAsync() }
}
function Wait-Tool($Handle) {
    $p = $Handle.proc
    if (-not $p.WaitForExit(30000)) { try { $p.Kill($true) } catch { }; throw 'release-queue.ps1 timed out' }
    $p.WaitForExit()
    return @{ code = $p.ExitCode; out = [string]$Handle.o.Result; err = [string]$Handle.e.Result }
}
function Get-TicketOrder([string] $Text) {
    $out = [Collections.Generic.List[string]]::new()
    $pkg = '--'
    foreach ($line in ($Text -split '\r?\n')) {
        $t = $line.Trim()
        if ($t -match '^(\d+|--)$') { $pkg = $Matches[1] }
        elseif ($t -match '^(S\d{4}_\S+)\s') { $out.Add("$pkg`:$($Matches[1])") }
    }
    return ($out -join '|')
}

$savedProjectRoot = $env:SZA_PROJECT_ROOT
$savedCatalogDir = $env:SZA_SPEC_CATALOG_DIR
$savedSyncMode = $env:SZA_SYNC_MODE
# Case 3 reads the queue file right after MoveTicket; the async default has its own suites.
$env:SZA_SYNC_MODE = 'sync'
try {
    # Setup fixtures for parallel CLI runs in Cases 2, 3, and 4.
    $ledgerBase = (@(
        (New-Row 'S0001' 'alpha' 'Draft'),
        (New-Row 'S0002' 'beta' 'Approved'),
        (New-Row 'S0003' 'gamma' 'In Progress')
    ) -join "`n") + "`n"

    $baseQueueBody = @(
        '# Release Queue'
        'current-next-release: 1'
        ''
        'Preamble line kept verbatim.'
        ''
        'ticket                                                         changed         status'
        '1'
        '# group one comment'
        'S0001_alpha                                                    26-12-20 10:00  Draft'
        ''
        'S0002_beta                                                     26-12-20 10:00  Approved'
        '2'
        '# package two note'
        'S0003_gamma                                                    26-12-20 10:00  In Progress'
    )
    $baseQueueCrlf = ($baseQueueBody -join "`r`n") + "`r`n"

    # Case 2 repos (one per parallel CLI move check so each starts cleanly from the exact same bytes)
    $rMoveDelta = Join-Path $scratch 'cli-delta'
    $rMoveBefore = Join-Path $scratch 'cli-before'
    $rMoveAfter = Join-Path $scratch 'cli-after'
    $rMoveTop = Join-Path $scratch 'cli-top'
    $rMovePkg = Join-Path $scratch 'cli-pkg'
    $rMoveBacklog = Join-Path $scratch 'cli-backlog'
    $rMoveBacklogEnc = Join-Path $scratch 'cli-backlog-enc'
    $rRefuseTicket = Join-Path $scratch 'cli-refuse-ticket'
    $rRefusePkg = Join-Path $scratch 'cli-refuse-pkg'
    foreach ($dir in $rMoveDelta, $rMoveBefore, $rMoveAfter, $rMoveTop, $rMovePkg, $rMoveBacklog, $rMoveBacklogEnc, $rRefuseTicket, $rRefusePkg) {
        Write-Utf8 (Join-Path $dir '.sza-profile.json') '{}'
        Write-Utf8 (Join-Path $dir 'PLAN\spec-catalog.jsonl') $ledgerBase
        Write-Utf8 (Join-Path $dir 'PLAN\RELEASE_QUEUE.md') $baseQueueCrlf
    }

    # Case 3 registered portfolio fixture (WITHOUT SZA_PQ_IN_SYNC=1)
    $rProj = Join-Path $scratch 'cli-proj'
    $portfolioRoot = Join-Path $scratch 'portfolio'
    Write-Utf8 (Join-Path $rProj '.sza-profile.json') '{}'
    Write-Utf8 (Join-Path $rProj 'PLAN\spec-catalog.jsonl') $ledgerBase
    Write-Utf8 (Join-Path $rProj 'PLAN\RELEASE_QUEUE.md') $baseQueueCrlf
    Write-Utf8 (Join-Path $portfolioRoot 'repos.json') ((@{ repos = @(@{ key = 'mv'; path = $rProj }) } | ConvertTo-Json -Depth 4))
    Write-Utf8 (Join-Path $portfolioRoot 'PORTFOLIO_QUEUE.md') "# Portfolio Queue`n1`nmv:S0001_alpha`nmv:S0002_beta`n"

    # Case 4 validate -Json fixtures
    $rValClean = Join-Path $scratch 'val-clean'
    Write-Utf8 (Join-Path $rValClean '.sza-profile.json') '{}'
    Write-Utf8 (Join-Path $rValClean 'PLAN\spec-catalog.jsonl') (
        (@(
            (New-Row 'S0001' 'alpha' 'Draft'),
            (New-Row 'S0004' 'shipped-or-unseeded' 'Implemented')
        ) -join "`n") + "`n"
    )
    Write-Utf8 (Join-Path $rValClean 'PLAN\RELEASE_QUEUE.md') (
        @('# Release Queue', 'current-next-release: 1', '1', 'S0001_alpha                                                    26-12-20 10:00  Draft') -join "`n"
    ) + "`n"

    $rValDrift = Join-Path $scratch 'val-drift'
    Write-Utf8 (Join-Path $rValDrift '.sza-profile.json') '{}'
    Write-Utf8 (Join-Path $rValDrift 'PLAN\spec-catalog.jsonl') (
        (@(
            (New-Row 'S0001' 'alpha' 'Approved'),
            (New-Row 'S0002' 'beta-renamed' 'Draft'),
            (New-Row 'S0003' 'gamma-missing' 'Draft')
        ) -join "`n") + "`n"
    )
    Write-Utf8 (Join-Path $rValDrift 'PLAN\RELEASE_QUEUE.md') (
        @(
            '# Release Queue'
            'current-next-release: 1'
            '1'
            'S0001_alpha                                                    26-12-20 10:00  Draft'
            'S0001_alpha                                                    26-12-20 10:00  Draft'
            'S0002_beta                                                     26-12-20 10:00  Draft'
            'S0099_badline'
            '1'
        ) -join "`n"
    ) + "`n"

    $rValMissing = Join-Path $scratch 'val-missing'
    Write-Utf8 (Join-Path $rValMissing '.sza-profile.json') '{}'
    Write-Utf8 (Join-Path $rValMissing 'PLAN\spec-catalog.jsonl') ((New-Row 'S0001' 'alpha' 'Draft') + "`n")

    # Launch all CLI subprocesses in parallel to keep total wall time comfortably <= 5 s.
    $handles = [ordered]@{
        delta        = Start-Tool $rMoveDelta @('-MoveTicket', 'S0002', '-Delta', '-1')
        before       = Start-Tool $rMoveBefore @('-MoveTicket', 'S0003', '-BeforeTicket', 'S0001')
        after        = Start-Tool $rMoveAfter @('-MoveTicket', 'S0001', '-AfterTicket', 'S0003')
        top          = Start-Tool $rMoveTop @('-MoveTicket', 'S0002', '-Position', 'Top')
        pkg          = Start-Tool $rMovePkg @('-MoveTicket', 'S0001', '-ToPackage', '2', '-Position', 'Top')
        backlog      = Start-Tool $rMoveBacklog @('-MoveTicket', 'S0003', '-ToPackage:--')
        backlogEnc   = & {
            $encCmd = "& '" + $Tool.Replace("'", "''") + "' -MoveTicket 'S0003' -ToPackage '--'; exit `$LASTEXITCODE"
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($encCmd))
            $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
            foreach ($a in @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded)) { $psi.ArgumentList.Add($a) }
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.WorkingDirectory = $rMoveBacklogEnc
            $psi.Environment['SZA_PROJECT_ROOT'] = $rMoveBacklogEnc
            $psi.Environment['SZA_PORTFOLIO_ROOT'] = (Join-Path $scratch 'unregistered-portfolio')
            $psi.Environment['SZA_PQ_IN_SYNC'] = '1'
            foreach ($n in 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR', 'SZA_SKIP_RELEASE_QUEUE', 'SZA_PQ_NO_PROJECTION', 'SZA_DEFER_OVERVIEW', 'SZA_DEFER_LOCAL_QUEUE') {
                [void]$psi.Environment.Remove($n)
            }
            $p = [Diagnostics.Process]::Start($psi)
            @{ proc = $p; o = $p.StandardOutput.ReadToEndAsync(); e = $p.StandardError.ReadToEndAsync() }
        }
        refuseTicket = Start-Tool $rRefuseTicket @('-MoveTicket', 'S9999', '-Delta', '-1')
        refusePkg    = Start-Tool $rRefusePkg @('-MoveTicket', 'S0001', '-ToPackage', '99')
        proj         = Start-Tool $rProj @('-MoveTicket', 'S0002', '-Delta', '-1') $portfolioRoot $false
        valClean     = Start-Tool $rValClean @('-Validate', '-Json')
        valDrift     = Start-Tool $rValDrift @('-Validate', '-Json')
        valMissing   = Start-Tool $rValMissing @('-Validate', '-Json')
    }

    # Case 1 runs in-process while the CLI subprocesses execute.
    Run-Case '1. in-process unit: Invoke-ReleaseQueueMoveOnText reorder, cross-package, --, preservation, refusals' {
        $unitRepo = Join-Path $scratch 'unit-repo'
        Write-Utf8 (Join-Path $unitRepo '.sza-profile.json') '{}'
        $env:SZA_PROJECT_ROOT = $unitRepo
        [void](Remove-Item Env:SZA_SPEC_CATALOG_DIR -ErrorAction SilentlyContinue)
        . $LibPath

        $lfText = @(
            '# Queue header'
            'current-next-release: 1'
            ''
            'Owner preamble prose.'
            '1'
            '# top comment'
            'S0001_one                                                      26-12-20 10:00  Draft'
            '# middle comment'
            'S0002_two                                                      26-12-20 10:00  Approved'
            ''
            'S0003_three                                                    26-12-20 10:00  Draft'
            '2'
            '# pkg 2 comment'
            'S0004_four                                                     26-12-20 10:00  Draft'
        ) -join "`n"
        $lfText += "`n"

        # Delta up & down, clamping at boundaries
        $u1 = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0002' -Delta -1
        Assert-That ($u1.Ok -and $u1.Changed) 'delta -1 should succeed and change'
        Assert-Equal (Get-TicketOrder $u1.Text) '1:S0002_two|1:S0001_one|1:S0003_three|2:S0004_four' 'delta -1 order'
        Assert-That (-not $u1.Text.Contains("`r`n")) 'LF EOL must be preserved'
        Assert-That ($u1.Text.Contains('# top comment') -and $u1.Text.Contains('# middle comment') -and $u1.Text.Contains('Owner preamble prose.')) 'comments/preamble preserved'

        $uDown = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Delta 1
        Assert-That ($uDown.Ok -and $uDown.Changed) 'delta +1 should succeed and change'
        Assert-Equal (Get-TicketOrder $uDown.Text) '1:S0002_two|1:S0001_one|1:S0003_three|2:S0004_four' 'delta +1 order'

        $uClamp = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Delta -1
        Assert-That ($uClamp.Ok -and -not $uClamp.Changed -and $uClamp.Text -ceq $lfText) 'delta -1 at top must be unchanged'

        # Before/After and Position Top/Bottom
        $uBefore = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0003' -BeforeTicket 'S0001'
        Assert-Equal (Get-TicketOrder $uBefore.Text) '1:S0003_three|1:S0001_one|1:S0002_two|2:S0004_four' 'BeforeTicket'
        $uAfter = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -AfterTicket 'S0004'
        Assert-Equal (Get-TicketOrder $uAfter.Text) '1:S0002_two|1:S0003_three|2:S0004_four|2:S0001_one' 'AfterTicket cross-package'
        Assert-Equal $uAfter.FromPackage '1' 'FromPackage'
        Assert-Equal $uAfter.ToPackage '2' 'ToPackage'

        $uPosBot = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Position Bottom
        Assert-Equal (Get-TicketOrder $uPosBot.Text) '1:S0002_two|1:S0003_three|1:S0001_one|2:S0004_four' 'Position Bottom'
        $uPosTop = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0003' -Position Top
        Assert-Equal (Get-TicketOrder $uPosTop.Text) '1:S0003_three|1:S0001_one|1:S0002_two|2:S0004_four' 'Position Top'

        # Emptying package 2 keeps its heading and comment verbatim; creating missing -- then appending to existing --
        $uEmpty2 = Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0004' -ToPackage '--'
        Assert-That ($uEmpty2.Ok -and $uEmpty2.Changed) 'move to new -- must succeed'
        Assert-That ($uEmpty2.Text.Contains("`n2`n# pkg 2 comment`n")) 'empty package 2 heading and comment must remain verbatim'
        Assert-Equal (Get-TicketOrder $uEmpty2.Text) '1:S0001_one|1:S0002_two|1:S0003_three|--:S0004_four' 'new -- order'
        $uAppendBacklog = Invoke-ReleaseQueueMoveOnText -RawText $uEmpty2.Text -TicketId 'S0003' -ToPackage '--' -Position Bottom
        Assert-That ($uAppendBacklog.Ok -and $uAppendBacklog.Changed) 'append to existing -- must succeed'
        Assert-Equal (Get-TicketOrder $uAppendBacklog.Text) '1:S0001_one|1:S0002_two|--:S0004_four|--:S0003_three' 'existing -- order'

        # Legacy row loses stale package prefix on cross-package move while keeping [taken ...] marker
        $legacyText = "1`r`n1 S0001_one 26-12-20 10:00 Draft [taken 12:00, test, abcd1234]`r`n2`r`nS0002_two 26-12-20 10:00 Draft`r`n"
        $uLeg = Invoke-ReleaseQueueMoveOnText -RawText $legacyText -TicketId 'S0001' -ToPackage '2' -Position Top
        Assert-That ($uLeg.Ok -and $uLeg.Text.Contains("`r`n")) 'legacy CRLF preserved'
        Assert-That ($uLeg.Text -notmatch '(?m)^1\s+S0001_one') 'legacy prefix must be stripped when moved to package 2'
        Assert-That ($uLeg.Text.Contains('[taken 12:00, test, abcd1234]')) 'lease marker preserved across legacy row move'

        # Refusals
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001').Ok) 'no move target refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Delta 0).Ok) 'delta 0 refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Delta -1 -ToPackage '2').Ok) 'delta + ToPackage refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Delta -1 -Position Top).Ok) 'multiple placement modes refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -Position 'Middle').Ok) 'invalid Position refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -ToPackage 'abc').Ok) 'invalid ToPackage refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S9999' -Delta -1).Ok) 'unknown ticket refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -ToPackage '99').Ok) 'missing numeric package refused'
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $lfText -TicketId 'S0001' -BeforeTicket 'S0004' -ToPackage '1').Ok) 'conflicting BeforeTicket + ToPackage refused'
        $dupText = "1`nS0001_one 26-12-20 10:00 Draft`nS0001_one 26-12-20 10:00 Draft`n"
        Assert-That (-not (Invoke-ReleaseQueueMoveOnText -RawText $dupText -TicketId 'S0001' -Delta -1).Ok) 'duplicate ticket refused'
    }

    $results = @{}
    foreach ($k in $handles.Keys) { $results[$k] = Wait-Tool $handles[$k] }

    Run-Case '2. cli move: reorder, cross-package, --, comment/blank/heading byte preservation, and refusals' {
        Assert-Equal $results['delta'].code 0 "delta: $($results['delta'].out) $($results['delta'].err)"
        $dText = [IO.File]::ReadAllText((Join-Path $rMoveDelta 'PLAN\RELEASE_QUEUE.md'))
        Assert-Equal (Get-TicketOrder $dText) '1:S0002_beta|1:S0001_alpha|2:S0003_gamma' 'cli delta -1'
        Assert-That ($dText.Contains("`r`n") -and $dText.Contains('# group one comment') -and $dText.Contains('# package two note') -and $dText.Contains("`r`n`r`n") -and $dText.Contains('Preamble line kept verbatim.')) 'cli delta byte preservation'

        Assert-Equal $results['before'].code 0 "before: $($results['before'].out) $($results['before'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rMoveBefore 'PLAN\RELEASE_QUEUE.md')))) '1:S0003_gamma|1:S0001_alpha|1:S0002_beta' 'cli before'

        Assert-Equal $results['after'].code 0 "after: $($results['after'].out) $($results['after'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rMoveAfter 'PLAN\RELEASE_QUEUE.md')))) '1:S0002_beta|2:S0003_gamma|2:S0001_alpha' 'cli after'

        Assert-Equal $results['top'].code 0 "top: $($results['top'].out) $($results['top'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rMoveTop 'PLAN\RELEASE_QUEUE.md')))) '1:S0002_beta|1:S0001_alpha|2:S0003_gamma' 'cli top'

        Assert-Equal $results['pkg'].code 0 "pkg: $($results['pkg'].out) $($results['pkg'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rMovePkg 'PLAN\RELEASE_QUEUE.md')))) '1:S0002_beta|2:S0001_alpha|2:S0003_gamma' 'cli ToPackage 2 Top'

        Assert-Equal $results['backlog'].code 0 "backlog: $($results['backlog'].out) $($results['backlog'].err)"
        $bText = [IO.File]::ReadAllText((Join-Path $rMoveBacklog 'PLAN\RELEASE_QUEUE.md'))
        Assert-Equal (Get-TicketOrder $bText) '1:S0001_alpha|1:S0002_beta|--:S0003_gamma' 'cli ToPackage:--'
        Assert-That ($bText.Contains("`r`n2`r`n# package two note`r`n")) 'empty package 2 heading kept after -- move'

        Assert-Equal $results['backlogEnc'].code 0 "backlogEnc: $($results['backlogEnc'].out) $($results['backlogEnc'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rMoveBacklogEnc 'PLAN\RELEASE_QUEUE.md')))) '1:S0001_alpha|1:S0002_beta|--:S0003_gamma' 'cli EncodedCommand ToPackage --'

        Assert-Equal $results['refuseTicket'].code 1 "refuseTicket: $($results['refuseTicket'].err)"
        Assert-Equal ([IO.File]::ReadAllText((Join-Path $rRefuseTicket 'PLAN\RELEASE_QUEUE.md'))) $baseQueueCrlf 'unknown ticket leaves file untouched'

        Assert-Equal $results['refusePkg'].code 1 "refusePkg: $($results['refusePkg'].err)"
        Assert-Equal ([IO.File]::ReadAllText((Join-Path $rRefusePkg 'PLAN\RELEASE_QUEUE.md'))) $baseQueueCrlf 'missing numeric package leaves file untouched'
    }

    Run-Case '3. lock-order and projection: MoveTicket releases catalog lock before Sync-PortfolioProjection' {
        $toolText = [IO.File]::ReadAllText($Tool)
        $mBranch = [regex]::Match($toolText, "(?s)'MoveTicket' \{(?<body>.*?)\r?\n    \}\r?\n")
        Assert-That $mBranch.Success 'MoveTicket branch not found'
        $body = $mBranch.Groups['body'].Value
        $mEnter = [regex]::Match($body, '(?m)^\s*Enter-CatalogLock\b')
        $mExit = [regex]::Match($body, '(?m)^\s*finally\s*\{\s*Exit-CatalogLock\s*\}')
        $mSync = [regex]::Match($body, '(?m)^\s*Sync-PortfolioProjection\b')
        Assert-That ($mEnter.Success -and $mExit.Success -and $mSync.Success -and $mExit.Index -gt $mEnter.Index -and $mSync.Index -gt $mExit.Index) "MoveTicket must call Enter-CatalogLock -> finally { Exit-CatalogLock } -> Sync-PortfolioProjection (got enter=$($mEnter.Index) exit=$($mExit.Index) sync=$($mSync.Index))"

        Assert-Equal $results['proj'].code 0 "proj move: $($results['proj'].out) $($results['proj'].err)"
        Assert-Equal (Get-TicketOrder ([IO.File]::ReadAllText((Join-Path $rProj 'PLAN\RELEASE_QUEUE.md')))) '1:S0002_beta|1:S0001_alpha|2:S0003_gamma' 'proj queue updated'
        $pqAfter = [IO.File]::ReadAllText((Join-Path $portfolioRoot 'PORTFOLIO_QUEUE.md'))
        Assert-That ($pqAfter.Contains('mv:S0003_gamma')) "PORTFOLIO_QUEUE.md was not refreshed by Sync-PortfolioProjection: $pqAfter"
    }

    Run-Case '4. cli validate json: clean (0), drift+syntax (1), missing (2)' {
        $vc = $results['valClean']
        Assert-Equal $vc.code 0 "valClean: $($vc.out) $($vc.err)"
        $jc = $vc.out | ConvertFrom-Json
        Assert-That ($jc.ok -eq $true -and $jc.status -ceq 'ok' -and [int]$jc.exitCode -eq 0 -and $jc.missingFile -eq $false) 'clean json status fields'
        Assert-Equal ([int]$jc.unlistedReadyCount) 1 'clean unlistedReadyCount'
        Assert-Equal (@($jc.problems).Count) 0 'clean problems count'
        Assert-Equal (@($jc.syntaxWarnings).Count) 0 'clean syntaxWarnings count'

        $vd = $results['valDrift']
        Assert-Equal $vd.code 1 "valDrift: $($vd.out) $($vd.err)"
        $jd = $vd.out | ConvertFrom-Json
        Assert-That ($jd.ok -eq $false -and $jd.status -ceq 'drift' -and [int]$jd.exitCode -eq 1 -and $jd.missingFile -eq $false) 'drift json status fields'
        Assert-Equal ([int]$jd.counts.duplicateLines) 1 'duplicateLines count'
        Assert-Equal ([int]$jd.counts.statusDrift) 1 'statusDrift count'
        Assert-Equal ([int]$jd.counts.renamedSpec) 1 'renamedSpec count'
        Assert-Equal ([int]$jd.counts.missingFromQueue) 1 'missingFromQueue count'
        Assert-That ([int]$jd.counts.syntaxWarnings -ge 2) "expected >= 2 syntax warnings, got $($jd.counts.syntaxWarnings)"
        $warnKinds = @($jd.syntaxWarnings | ForEach-Object { [string]$_.kind })
        Assert-That ($warnKinds -contains 'malformedTicketRow') 'malformedTicketRow syntax warning missing'
        Assert-That ($warnKinds -contains 'duplicateHeading') 'duplicateHeading syntax warning missing'

        $vm = $results['valMissing']
        Assert-Equal $vm.code 2 "valMissing: $($vm.out) $($vm.err)"
        $jm = $vm.out | ConvertFrom-Json
        Assert-That ($jm.ok -eq $false -and $jm.status -ceq 'missing' -and [int]$jm.exitCode -eq 2 -and $jm.missingFile -eq $true) 'missing json status fields'
    }

    Run-Case '5. PqCli.vb static contract: ReleaseQueueScriptPath and RunReleaseQueueAsync' {
        $cliText = [IO.File]::ReadAllText($PqCliPath)
        Assert-That ($cliText.Contains('Public Shared Property ReleaseQueueScriptPath As String')) 'missing ReleaseQueueScriptPath property'
        Assert-That ($cliText.Contains('"spec_catalog", "release-queue.ps1"')) 'ReleaseQueueScriptPath must resolve spec_catalog/release-queue.ps1'
        Assert-That ($cliText.Contains('Public Shared Function RunReleaseQueueAsync(projectRoot As String, ParamArray arguments As String()) As Task(Of CliResult)')) 'missing RunReleaseQueueAsync signature'
        Assert-That ($cliText.Contains('{"SZA_PROJECT_ROOT", fullRoot}')) 'RunReleaseQueueAsync must set SZA_PROJECT_ROOT'
        Assert-That ($cliText.Contains('{"SZA_PROFILE_PATH", Nothing}') -and $cliText.Contains('{"SZA_SPEC_CATALOG_DIR", Nothing}')) 'RunReleaseQueueAsync must clear inherited profile/catalog overrides'
        Assert-That ($cliText.Contains('Return RunScriptSilentCoreAsync(ReleaseQueueScriptPath, fullRoot, env, arguments)')) 'RunReleaseQueueAsync must delegate to RunScriptSilentCoreAsync'
        Assert-That ($cliText.Contains('psi.Environment("NO_COLOR") = "1"') -and $cliText.Contains('res.Output = StripAnsi(Await outTask)') -and $cliText.Contains('res.ErrorOutput = StripAnsi(Await errTask)')) 'RunScriptSilentCoreAsync must keep ANSI suppression and stripping'
    }
}
finally {
    if ($null -eq $savedProjectRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue } else { $env:SZA_PROJECT_ROOT = $savedProjectRoot }
    if ($null -eq $savedCatalogDir) { Remove-Item Env:SZA_SPEC_CATALOG_DIR -ErrorAction SilentlyContinue } else { $env:SZA_SPEC_CATALOG_DIR = $savedCatalogDir }
    $env:SZA_SYNC_MODE = $savedSyncMode
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ''
Write-Host ("run={0} passed={1} failed={2}" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
