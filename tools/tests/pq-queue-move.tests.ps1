#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-1146: mutex-locked pq move and pq unpin queue verbs.

.DESCRIPTION
    1. All 6 move modes (-Up, -Down, -Top, -Bottom, -Before, -After) plus boundary no-ops.
    2. Hold-boundary refusals: held target, held anchor, and active boundaries never cross into hold.
    3. Input/flag refusals: unknown repo, missing target/anchor, invalid syntax, self-anchor, missing/conflicting flags (exit 2).
    4. Preservation: comments, blank lines, multiple package headings (1, 2, --), # pin markers, trailing comments, CRLF and LF.
    5. pq unpin: strips # pin and #pin, keeps other trailing comments, ignores # pinned, exit 0 when already unpinned, CRLF/LF, and owner.action events for unpin and move.
    6. formerIds resolution for move (target and anchor), self-anchor refusal across alias, and unpin.
    7. Mutex lock contention: Move-PqQueueRow and Remove-PqQueuePin wait on Enter-PqQueueLock and succeed on the first write attempt.

    Uses only throwaway folders under the system temp directory; takes -KeepScratch to keep them for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$PortfolioDir = Join-Path $SourceRoot 'tools\harness\portfolio'
$PqScript = Join-Path $PortfolioDir 'pq.ps1'
$PortfolioLib = Join-Path $PortfolioDir 'lib'

. (Join-Path $PortfolioLib 'paths.ps1')
. (Join-Path $PortfolioLib 'events.ps1')
. (Join-Path $PortfolioLib 'ledger-watch.ps1')
. (Join-Path $PortfolioLib 'queue-file.ps1')

$utf8NoBom = [Text.UTF8Encoding]::new($false)
$run = 0; $passed = 0; $failed = 0

function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Write-RawText([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Read-RawText([string]$Path) {
    return [IO.File]::ReadAllText($Path, $utf8NoBom)
}

function Invoke-Pq([string]$PortfolioRoot, [hashtable]$ArgsMap = @{}) {
    $oldRoot = $env:SZA_PORTFOLIO_ROOT
    $oldErr = [Console]::Error
    $errWriter = [IO.StringWriter]::new()
    $global:LASTEXITCODE = 0
    try {
        $env:SZA_PORTFOLIO_ROOT = $PortfolioRoot
        [Console]::SetError($errWriter)
        $out = @(& $PqScript @ArgsMap)
        $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
        return [pscustomobject]@{
            code   = $code
            stdout = (@($out | ForEach-Object { "$_" }) -join "`n")
            stderr = $errWriter.ToString().Trim()
        }
    }
    finally {
        [Console]::SetError($oldErr)
        $errWriter.Dispose()
        if ($null -eq $oldRoot) { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction Ignore }
        else { $env:SZA_PORTFOLIO_ROOT = $oldRoot }
    }
}

function Read-OwnerActionVerbs([string]$PortfolioRoot) {
    $logDir = Join-Path $PortfolioRoot 'log'
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    $verbs = [Collections.Generic.List[string]]::new()
    foreach ($f in [IO.Directory]::GetFiles($logDir, 'events-*.jsonl')) {
        foreach ($line in [IO.File]::ReadAllLines($f, $utf8NoBom)) {
            if (-not $line.Trim()) { continue }
            $ev = $line | ConvertFrom-Json
            if ($ev.ev -ceq 'owner.action' -and $null -ne $ev.d -and $null -ne $ev.d.verb) {
                $verbs.Add([string]$ev.d.verb)
            }
        }
    }
    return , $verbs.ToArray()
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-pq-move-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

function New-Fixture([string]$Name, [string]$QueueText) {
    $root = Join-Path $scratch $Name
    $repoA = Join-Path $root 'repo-a'
    $repoB = Join-Path $root 'repo-b'
    foreach ($d in $root, $repoA, $repoB) { $null = [IO.Directory]::CreateDirectory($d) }
    $regObj = [ordered]@{
        schemaVersion = '1.0'
        repos         = @(
            [ordered]@{ key = 'a'; path = $repoA; enabled = $true; hold = $false; rank = 10; maxWorkers = 1; concurrent = $false; permissionMode = 'acceptEdits' }
            [ordered]@{ key = 'b'; path = $repoB; enabled = $true; hold = $false; rank = 20; maxWorkers = 1; concurrent = $false; permissionMode = 'acceptEdits' }
        )
    }
    Write-RawText (Join-Path $root 'repos.json') ($regObj | ConvertTo-Json -Depth 8)
    $qp = Join-Path $root 'PORTFOLIO_QUEUE.md'
    Write-RawText $qp $QueueText
    return [pscustomobject]@{ root = $root; queue = $qp; repoA = $repoA; repoB = $repoB }
}

function Get-RowOrder([string]$QueuePath) {
    $lines = (Read-RawText $QueuePath) -split '\r?\n' | Where-Object { $_ -cmatch '^[ab]:[A-Z0-9-]+' }
    return (@($lines | ForEach-Object { ($_ -split '\s+', 2)[0] }) -join ' ')
}

$savedFileDoDisable = $env:FILEDO_CLI_DISABLE
$savedFileDoStats = $env:FILEDO_CLI_STATS_LOG
# Repeated throwaway writes use the native fallback to keep the suite fast; Case 4 exercises the real FileDO path.
$env:FILEDO_CLI_STATS_LOG = '0'
$env:FILEDO_CLI_DISABLE = '1'

try {
    Test-Case 'all 6 move modes (Up, Down, Top, Bottom, Before, After) and boundary no-ops' {
        $fx = New-Fixture 'modes' "1`na:T1`na:T2`nb:T3`na:T4`n"
        $known = @('a', 'b')

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T2' -Mode 'Up' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T2 a:T1 b:T3 a:T4') "Up failed: err=$($r.error) order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T2' -Mode 'Up' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T2 a:T1 b:T3 a:T4') "Top Up no-op failed"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T2' -Mode 'Down' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T1 a:T2 b:T3 a:T4') "Down failed: err=$($r.error) order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T4' -Mode 'Down' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T1 a:T2 b:T3 a:T4') "Bottom Down no-op failed"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T4' -Mode 'Top' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T4 a:T1 a:T2 b:T3') "Top failed: order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T4' -Mode 'Top' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed) "Top no-op failed"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T4' -Mode 'Bottom' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T1 a:T2 b:T3 a:T4') "Bottom failed: order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T4' -Mode 'Bottom' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed) "Bottom no-op failed"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T3' -Mode 'Before' -Anchor 'a:T1' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'b:T3 a:T1 a:T2 a:T4') "Before failed: order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T3' -Mode 'Before' -Anchor 'a:T1' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed) "Before no-op failed"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T3' -Mode 'After' -Anchor 'a:T2' -KnownRepos $known
        Assert-That ($r.ok -and $r.changed -and (Get-RowOrder $fx.queue) -ceq 'a:T1 a:T2 b:T3 a:T4') "After failed: order=$(Get-RowOrder $fx.queue)"

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T3' -Mode 'After' -Anchor 'a:T2' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed) "After no-op failed"
    }

    Test-Case 'hold-boundary refusals: held target, held anchor, and last active row stays above hold' {
        $orig = "1`na:T1`nb:T2`n`nhold`na:H1`nb:H2`n"
        $fx = New-Fixture 'hold' $orig
        $known = @('a', 'b')

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:H1' -Mode 'Up' -KnownRepos $known
        Assert-That (-not $r.ok -and $r.error -ceq 'TargetHeld') "held target not refused: $($r.error)"
        Assert-That ((Read-RawText $fx.queue) -ceq $orig) 'file changed after TargetHeld refusal'

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T1' -Mode 'Before' -Anchor 'a:H1' -KnownRepos $known
        Assert-That (-not $r.ok -and $r.error -ceq 'AnchorHeld') "held before anchor not refused: $($r.error)"
        Assert-That ((Read-RawText $fx.queue) -ceq $orig) 'file changed after AnchorHeld (Before) refusal'

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'a:T1' -Mode 'After' -Anchor 'b:H2' -KnownRepos $known
        Assert-That (-not $r.ok -and $r.error -ceq 'AnchorHeld') "held after anchor not refused: $($r.error)"
        Assert-That ((Read-RawText $fx.queue) -ceq $orig) 'file changed after AnchorHeld (After) refusal'

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T2' -Mode 'Down' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed -and (Read-RawText $fx.queue) -ceq $orig) 'Down crossed into hold'

        $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T2' -Mode 'Bottom' -KnownRepos $known
        Assert-That ($r.ok -and -not $r.changed -and (Read-RawText $fx.queue) -ceq $orig) 'Bottom crossed into hold'
    }

    Test-Case 'input and flag refusals exit 2 and leave queue untouched' {
        $orig = "1`na:T1`nb:T2`n"
        $fx = New-Fixture 'errors' $orig
        $known = @('a', 'b')

        $libCases = @(
            @{ name = 'unknown target repo'; params = @{ Path = $fx.queue; Ticket = 'zzz:T1'; Mode = 'Up'; KnownRepos = $known }; err = 'UnknownRepoKey' }
            @{ name = 'unknown anchor repo'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'After'; Anchor = 'zzz:T2'; KnownRepos = $known }; err = 'UnknownRepoKey' }
            @{ name = 'missing target'; params = @{ Path = $fx.queue; Ticket = 'a:NOPE'; Mode = 'Up'; KnownRepos = $known }; err = 'TargetNotFound' }
            @{ name = 'missing anchor'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'Before'; Anchor = 'b:NOPE'; KnownRepos = $known }; err = 'AnchorNotFound' }
            @{ name = 'invalid target syntax'; params = @{ Path = $fx.queue; Ticket = 'a'; Mode = 'Up'; KnownRepos = $known }; err = 'TargetInvalid' }
            @{ name = 'invalid anchor syntax'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'Before'; Anchor = 'b'; KnownRepos = $known }; err = 'AnchorInvalid' }
            @{ name = 'empty before anchor'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'Before'; Anchor = ''; KnownRepos = $known }; err = 'AnchorInvalid' }
            @{ name = 'self anchor'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'Before'; Anchor = 'a:T1'; KnownRepos = $known }; err = 'AnchorInvalid' }
            @{ name = 'invalid mode'; params = @{ Path = $fx.queue; Ticket = 'a:T1'; Mode = 'Sideways'; KnownRepos = $known }; err = 'ModeInvalid' }
        )
        foreach ($c in $libCases) {
            $p = $c.params
            $r = Move-PqQueueRow @p
            Assert-That (-not $r.ok -and $r.error -ceq $c.err) "$($c.name): expected $($c.err), got $($r.error)"
            Assert-That ((Read-RawText $fx.queue) -ceq $orig) "$($c.name): queue file was modified"
        }

        $cliMissing = Invoke-Pq $fx.root @{ Verb = 'move'; Target = 'a:T1' }
        Assert-That ($cliMissing.code -eq 2 -and $cliMissing.stderr -match 'ArgumentMissing') "missing direction flag: expected exit 2 / ArgumentMissing, got code=$($cliMissing.code) err=$($cliMissing.stderr)"
        Assert-That ((Read-RawText $fx.queue) -ceq $orig) 'missing direction flag: queue file was modified'

        $cliConflict = Invoke-Pq $fx.root @{ Verb = 'move'; Target = 'a:T1'; Up = $true; Down = $true }
        Assert-That ($cliConflict.code -eq 2 -and $cliConflict.stderr -match 'ArgumentConflict') "conflicting Up and Down: expected exit 2 / ArgumentConflict, got code=$($cliConflict.code) err=$($cliConflict.stderr)"
        Assert-That ((Read-RawText $fx.queue) -ceq $orig) 'conflicting flags: queue file was modified'
    }

    Test-Case 'preserves comments, blank lines, headings (1, 2, --), # pin markers, and both CRLF and LF' {
        $known = @('a', 'b')
        $lfOrig = "# header comment`n`n1`na:T1_one  # keep one`n`n2`nb:T2_two  # pin  # owner note`n`n--`na:T3_three  # tail`n`nhold`nb:H1_held`n"
        $fxLf = New-Fixture 'preserve-lf' $lfOrig
        $crlfOrig = "# header comment`r`n`r`n1`r`na:T1_one  # keep one`r`n`r`n2`r`nb:T2_two  # pin  # owner note`r`n`r`n--`r`na:T3_three  # tail`r`n`r`nhold`r`nb:H1_held`r`n"
        $fxCrlf = New-Fixture 'preserve-crlf' $crlfOrig
        # Exercise the real FileDO write path on both LF and CRLF preservation.
        if ($null -eq $savedFileDoDisable) { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction Ignore }
        else { $env:FILEDO_CLI_DISABLE = $savedFileDoDisable }
        Reset-SzaFileDoCliCache
        try {
            $r = Move-PqQueueRow -Path $fxLf.queue -Ticket 'a:T3' -Mode 'Top' -KnownRepos $known
            Assert-That ($r.ok -and $r.changed) "LF move failed: $($r.error)"
            $r = Move-PqQueueRow -Path $fxCrlf.queue -Ticket 'a:T3' -Mode 'Top' -KnownRepos $known
            Assert-That ($r.ok -and $r.changed) "CRLF move failed: $($r.error)"
        }
        finally {
            $env:FILEDO_CLI_DISABLE = '1'
            Reset-SzaFileDoCliCache
        }
        $lfWant = "# header comment`n`n1`na:T3_three  # tail`na:T1_one  # keep one`n`n2`nb:T2_two  # pin  # owner note`n`n--`n`nhold`nb:H1_held`n"
        $lfGot = Read-RawText $fxLf.queue
        Assert-That ($lfGot -ceq $lfWant -and -not $lfGot.Contains("`r")) "LF content mismatch:`n$lfGot"
        $crlfWant = "# header comment`r`n`r`n1`r`na:T3_three  # tail`r`na:T1_one  # keep one`r`n`r`n2`r`nb:T2_two  # pin  # owner note`r`n`r`n--`r`n`r`nhold`r`nb:H1_held`r`n"
        $crlfGot = Read-RawText $fxCrlf.queue
        Assert-That ($crlfGot -ceq $crlfWant) "CRLF content mismatch"
    }

    Test-Case 'pq unpin strips # pin and #pin, keeps other comments, ignores # pinned, handles unpinned, CRLF/LF, and logs owner.action' {
        Assert-That ((Remove-PqPinMarker 'a:P1_one  # pin') -ceq 'a:P1_one') 'strip # pin'
        Assert-That ((Remove-PqPinMarker 'a:P2_two #pin') -ceq 'a:P2_two') 'strip #pin'
        Assert-That ((Remove-PqPinMarker 'a:P3_three  # pin  # owner note') -ceq 'a:P3_three  # owner note') 'strip # pin before comment'
        Assert-That ((Remove-PqPinMarker 'a:P4_four  # owner note  # pin') -ceq 'a:P4_four  # owner note') 'strip # pin after comment'
        Assert-That ((Remove-PqPinMarker 'a:P5_five  # pin - urgent') -ceq 'a:P5_five  # urgent') 'strip # pin prefix'
        Assert-That ((Remove-PqPinMarker 'a:P6_six  # pinned') -ceq 'a:P6_six  # pinned') 'ignore # pinned'
        Assert-That ((Remove-PqPinMarker 'a:P7_seven') -ceq 'a:P7_seven') 'keep unpinned'

        $orig = "# note`r`n1`r`na:P1_one  # pin`r`na:P3_three  # pin  # owner note`r`na:P6_six  # pinned`r`na:P7_seven`r`n"
        $fx = New-Fixture 'unpin' $orig
        $known = @('a', 'b')

        $r1 = Remove-PqQueuePin -Path $fx.queue -Ticket 'a:P1' -KnownRepos $known
        Assert-That ($r1.ok -and $r1.changed) "unpin a:P1 failed: $($r1.error)"
        $r3 = Remove-PqQueuePin -Path $fx.queue -Ticket 'a:P3' -KnownRepos $known
        Assert-That ($r3.ok -and $r3.changed) "unpin a:P3 failed: $($r3.error)"
        $r7 = Remove-PqQueuePin -Path $fx.queue -Ticket 'a:P7' -KnownRepos $known
        Assert-That ($r7.ok -and -not $r7.changed) "unpin a:P7 no-op failed: $($r7.error)"
        $want = "# note`r`n1`r`na:P1_one`r`na:P3_three  # owner note`r`na:P6_six  # pinned`r`na:P7_seven`r`n"
        $got = Read-RawText $fx.queue
        Assert-That ($got -ceq $want) "unpin result mismatch:`n$got"
    }

    Test-Case 'formerIds resolution works for move (target and anchor), self-anchor refusal, unpin, and owner.action events' {
        $orig = "1`na:ALPHA-0001_first  # pin`na:ALPHA-0002_second`nb:B1_other`n"
        $fx = New-Fixture 'former' $orig
        Write-RawText (Join-Path $fx.repoA '.sza-profile.json') '{"paths":{"journal":"PLAN/spec-catalog.jsonl","specsDir":"PLAN","specArchiveDir":"PLAN/DONE"},"grammar":{"ticketIdPattern":"^ALPHA-\\d{4}$","legacyTicketIdPatterns":["^S\\d{4}$"]}}'
        $ledger = @(
            '{"id":"ALPHA-0001","name":"first","status":"Draft","file":"PLAN/ALPHA-0001_first.md","formerIds":["S0001"]}'
            '{"id":"ALPHA-0002","name":"second","status":"Draft","file":"PLAN/ALPHA-0002_second.md","formerIds":["S0002"]}'
        ) -join "`n"
        Write-RawText (Join-Path $fx.repoA 'PLAN\spec-catalog.jsonl') ($ledger + "`n")

        $r = Invoke-Pq $fx.root @{ Verb = 'move'; Target = 'a:S0001'; After = 'a:S0002' }
        Assert-That ($r.code -eq 0 -and (Get-RowOrder $fx.queue) -ceq 'a:ALPHA-0002_second a:ALPHA-0001_first b:B1_other') "formerIds move failed: code=$($r.code) err=$($r.stderr) order=$(Get-RowOrder $fx.queue)"

        $reg = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'a'; path = $fx.repoA }) }
        $resolvedTarget = Resolve-PqCurrentTicketId -Registry $reg -Repo 'a' -Id 'S0001'
        $selfCheck = Move-PqQueueRow -Path $fx.queue -Ticket "a:$resolvedTarget" -Mode 'Before' -Anchor 'a:ALPHA-0001' -KnownRepos @('a', 'b')
        Assert-That (-not $selfCheck.ok -and $selfCheck.error -ceq 'AnchorInvalid') "formerIds self-anchor not refused: $($selfCheck.error)"

        $r = Invoke-Pq $fx.root @{ Verb = 'unpin'; Target = 'a:S0001' }
        Assert-That ($r.code -eq 0) "formerIds unpin failed: code=$($r.code) err=$($r.stderr)"
        $text = Read-RawText $fx.queue
        Assert-That ($text -match 'a:ALPHA-0001_first\r?\n' -and $text -notmatch '#\s*pin\b') "formerIds unpin did not strip marker:`n$text"

        $verbs = Read-OwnerActionVerbs $fx.root
        Assert-That (($verbs -ccontains 'unpin') -and ($verbs -ccontains 'move')) "expected owner.action for unpin and move, got: $($verbs -join ', ')"
    }

    Test-Case 'mutex lock contention: Move-PqQueueRow and Remove-PqQueuePin wait on Enter-PqQueueLock' {
        $fx = New-Fixture 'lock' "1`na:T1  # pin`na:T2`n"
        $held = [Threading.ManualResetEventSlim]::new($false)
        $job = Start-ThreadJob -ArgumentList $fx.queue, $held -ScriptBlock {
            param($QueuePath, $Held)
            $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($QueuePath).ToLowerInvariant())
            $m = [Threading.Mutex]::new($false, 'sza-pq-sync-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
            $null = $m.WaitOne()
            $Held.Set()
            try {
                Start-Sleep -Milliseconds 80
                [IO.File]::WriteAllText($QueuePath, "1`na:T1  # pin`na:T2`nb:T3`n", [Text.UTF8Encoding]::new($false))
            }
            finally {
                $m.ReleaseMutex()
                $m.Dispose()
            }
        }
        try {
            Assert-That ($held.Wait(5000)) 'background lock holder never acquired mutex'
            $script:renames = 0
            $r = Move-PqQueueRow -Path $fx.queue -Ticket 'b:T3' -Mode 'Top' -BeforeRename { $script:renames++ }
            Assert-That ($r.ok -and $r.changed) "Move-PqQueueRow under lock failed: error=$($r.error) $($r.message)"
            Assert-That ($script:renames -eq 1) "expected 1 rename attempt, got $($script:renames)"
            Assert-That ((Get-RowOrder $fx.queue) -ceq 'b:T3 a:T1 a:T2') "order after locked move: $(Get-RowOrder $fx.queue)"
        }
        finally {
            $null = Wait-Job $job -Timeout 10
            Remove-Job $job -Force -ErrorAction Ignore
            $held.Dispose()
        }

        $held2 = [Threading.ManualResetEventSlim]::new($false)
        $job2 = Start-ThreadJob -ArgumentList $fx.queue, $held2 -ScriptBlock {
            param($QueuePath, $Held)
            $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($QueuePath).ToLowerInvariant())
            $m = [Threading.Mutex]::new($false, 'sza-pq-sync-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
            $null = $m.WaitOne()
            $Held.Set()
            try {
                Start-Sleep -Milliseconds 80
                [IO.File]::WriteAllText($QueuePath, "1`nb:T3`na:T1  # pin  # keep`na:T2`n", [Text.UTF8Encoding]::new($false))
            }
            finally {
                $m.ReleaseMutex()
                $m.Dispose()
            }
        }
        try {
            Assert-That ($held2.Wait(5000)) 'background lock holder 2 never acquired mutex'
            $script:renames2 = 0
            $r2 = Remove-PqQueuePin -Path $fx.queue -Ticket 'a:T1' -BeforeRename { $script:renames2++ }
            Assert-That ($r2.ok -and $r2.changed) "Remove-PqQueuePin under lock failed: error=$($r2.error) $($r2.message)"
            Assert-That ($script:renames2 -eq 1) "expected 1 unpin rename attempt, got $($script:renames2)"
            Assert-That ((Read-RawText $fx.queue) -ceq "1`nb:T3`na:T1  # keep`na:T2`n") "unexpected text after locked unpin: $(Read-RawText $fx.queue)"
        }
        finally {
            $null = Wait-Job $job2 -Timeout 10
            Remove-Job $job2 -Force -ErrorAction Ignore
            $held2.Dispose()
        }
    }
}
finally {
    if ($null -eq $savedFileDoDisable) { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction Ignore }
    else { $env:FILEDO_CLI_DISABLE = $savedFileDoDisable }
    if ($null -eq $savedFileDoStats) { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction Ignore }
    else { $env:FILEDO_CLI_STATS_LOG = $savedFileDoStats }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Ignore
    }
}

Write-Host ''
Write-Host ("pq-queue-move: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
