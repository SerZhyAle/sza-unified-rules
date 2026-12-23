#requires -Version 7.0
<#
  TASK-FLOW 0.84 section 59: the parts of a split ticket stand above it.
     1. The project queue file: a ledger write (release-queue.ps1 -Reconcile) moves the parts of a waiting ticket above
        it, in their order and into its package; a part of a part follows; a blocker that is not a part, and a finding
        of the same origin that the ticket does not wait on, stay; a second write changes nothing.
     2. The portfolio arrangement: a pin passes to what the pinned row waits on, each blocker directly above it; the
        arranged order is a fixed point.
     3. The portfolio sync counts a row that has just become BlockByOtherTask (parked), once.
  Case 1 runs one child pwsh against a throwaway repository; nothing real is read or written.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$lib = Join-Path $SourceRoot 'tools/harness/portfolio/lib'
foreach ($f in 'paths', 'events', 'delivery', 'registry', 'queue-file', 'health', 'picker', 'rank', 'ledger-watch', 'xrepo', 'inbox', 'queue-order') { . (Join-Path $lib "$f.ps1") }
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-split-order-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
function Write-Utf8([string]$Path, [string]$Text) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

Test-Case 'a ledger write moves the parts of a waiting ticket above it' {
    $repo = Join-Path $scratch 'repo'
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{ "version": "1", "projectName": "split" }'
    # id, status, origin, statusNote; the queue file below holds them in id order, S0007 one package later.
    $tickets = @(
        @('S0001', 'Draft', '', ''),
        @('S0002', 'BlockByOtherTask', '', 'Blocker: S0004, S0005, S0003'),
        @('S0003', 'Draft', '', ''),
        @('S0004', 'BlockByOtherTask', 'S0002', 'Blocker: S0007'),
        @('S0005', 'Draft', 'S0002', ''),
        @('S0006', 'Draft', 'S0002', ''),
        @('S0007', 'Draft', 'S0004', ''))
    $ledger = foreach ($t in $tickets) {
        $id, $status, $origin, $note = $t
        Write-Utf8 (Join-Path $repo "PLAN\${id}_t.md") "# ${id}_t`n`n**Status:** $status`n"
        $row = [ordered]@{ id = $id; name = 't'; status = $status; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        if ($origin) { $row.origin = $origin }
        if ($note) { $row.statusNote = $note }
        $row | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') (($ledger -join "`n") + "`n")
    $queue = Join-Path $repo 'PLAN\RELEASE_QUEUE.md'
    $lines = @('current-next-release: 1', '', '1', '# owner group') + @(foreach ($t in $tickets[0..5]) { "$($t[0])_t  26-11-01 10:00  $($t[1])" }) + @('', '2', 'S0007_t  26-11-01 10:00  Draft')
    Write-Utf8 $queue (($lines -join "`r`n") + "`r`n")
    $saved = @{}
    $set = @{ SZA_PROJECT_ROOT = $repo; SZA_PQ_IN_SYNC = '1'; SZA_PQ_NO_PROJECTION = '1'; SZA_PROFILE_PATH = $null; SZA_SPEC_CATALOG_DIR = $null; SZA_SKIP_RELEASE_QUEUE = $null }
    try {
        foreach ($k in $set.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $set[$k]) }
        $tool = Join-Path $SourceRoot 'tools/harness/spec_catalog/release-queue.ps1'
        $out = & pwsh -NoProfile -File $tool -Reconcile *>&1 | Out-String -Width 400
        Assert-That ($LASTEXITCODE -eq 0) "-Reconcile exit $LASTEXITCODE : $out"
        $ids = { (@(Get-Content $queue | ForEach-Object { if ($_ -match '^(S\d{4})_') { $Matches[1] } elseif ($_ -match '^(\d+|#.*)$') { $_ } }) -join ' ') }
        $got = & $ids
        Assert-That ($got -ceq '1 # owner group S0001 S0007 S0004 S0005 S0002 S0003 S0006') "queue is $got : $out"
        $before = [IO.File]::ReadAllText($queue)
        $out = & pwsh -NoProfile -File $tool -Reconcile *>&1 | Out-String -Width 400
        Assert-That ([IO.File]::ReadAllText($queue) -ceq $before) "a second write changed the queue: $(& $ids)"
    }
    finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
}

Test-Case 'a pin passes to what the pinned row waits on, each blocker directly above it' {
    $rows = @(foreach ($s in 'a:P!', 'a:Q!', 'a:x', 'a:c1', 'a:c2', 'b:g') {
            [pscustomobject]@{ key = $s.TrimEnd('!'); repo = $s.Substring(0, 1); kind = 'ticket'; pinned = $s.EndsWith('!'); release = $false }
        })
    $edges = @{ 'a:P' = @('a:c2', 'a:c1'); 'a:c1' = @('b:g') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges
    $got = @($r.order | ForEach-Object { $rows[$_].key }) -join ' '
    Assert-That ($got -ceq 'b:g a:c1 a:c2 a:P a:Q a:x') "order is $got"
    Assert-That ($r.violations -eq 0 -and (@($r.bands) -join '') -ceq '000002') "violations $($r.violations), bands $(@($r.bands) -join '')"
    $again = @($r.order | ForEach-Object { $rows[$_] })
    $r2 = Get-PqDependencyOrder -Rows $again -Edges $edges
    Assert-That ((@($r2.order) -join ' ') -ceq '0 1 2 3 4 5') "not a fixed point: $(@($r2.order) -join ' ')"
}

Test-Case 'the sync counts a row that has just become BlockByOtherTask, once' {
    $queue = Join-Path $scratch 'PORTFOLIO_QUEUE.md'
    Write-Utf8 $queue "1`na:S0001_t  26-11-01 10:00  Draft`n"
    $sources = [ordered]@{ a = @([pscustomobject]@{ id = 'S0001'; token = 'S0001_t'; tail = '26-11-01 11:00  BlockByOtherTask' }) }
    $row = $sources.a[0]
    $first = Sync-PqQueueFile -Path $queue -Sources $sources
    $second = Sync-PqQueueFile -Path $queue -Sources $sources
    Assert-That ($first.ok -and $first.parked -eq 1) "first sync: parked $($first.parked), $(Get-Content $queue -Raw) from $($row.id)"
    Assert-That ($second.parked -eq 0) "second sync: parked $($second.parked)"
}

if ($KeepScratch) { "scratch: $scratch" } else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "$passed/$run passed"
if ($failed) { exit 1 }
exit 0
