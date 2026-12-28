<#
  Fast tests for the dependency order of the portfolio queue file (TASK-FLOW 0.68 section 44 items A, D and F; canon
  ticket CANONR-0521): tools/harness/portfolio/lib/queue-order.ps1, the '# pin' marker of Add-PqQueuePin and the
  reader's `pinned` in lib/queue-file.ps1, and the registry switch queueOrder in lib/registry.ps1.
     1. Test-PqReleaseSlug: release, publish and publication name a release; a gate, walk, check, verify, test or audit
        of one does not.
     2. Test-PqPinnedRowText: '# pin' and '#pin' are the marker; '# pinned', '# spin' and a note that mentions a pin are not.
     3. Get-PqDependencyOrder: no edges leave the order alone; pinned rows go first; the heavier blocker goes first and
        release rows after their project's ready rows, a waiting row never above its own blocker.
     4. One list across projects: free blockers first, then ready rows by project order (a head row ends its project),
        waiting rows (a blocker among the rows, or marked blocked) last; bands per place. Arranging an arranged order
        changes nothing: releases that hold another project's rows, and 30 seeded random graphs come back unchanged with
        no violation.
     5. A cycle is reported and its edges ignored; weights count the rows held back directly or through others.
     6. Sort-PqQueueByDependency rewrites only the active part (one package, a blank line between repositories, the
        owner's comment kept, the hold part untouched) and a second run changes nothing.
     7. Add-PqQueuePin marks the row '  # pin' once, and Read-PqQueueFile reads it back as pinned.
     8. queueOrder: an unknown value is a registry error; Set-PqQueueOrder writes list and rank and reports no change
        when the value is already set; Get-PqQueueOrder defaults to rank.
     9. Get-PqQueueDependencies: qualified and local blocker tokens become edges between rows; a released blocker, a
        blocker with no row and a quoted example do not.
    10. Get-PqRank under list: the walk follows the file across projects, fill 'list' gives a slot to the first offerable
        row whose project has a free worker, an alternative in another project is 'laterRow'; rank keeps 0.67.
    11. Under list a head row stands at its project's last ticket row and a project the file does not name comes last.
    12. The result's walk names a held or frozen project's rows and the rows under hold; a named start walks as under rank.
    13. Invoke-PqSyncArrange loads the arrangement in a process that has only paths.ps1 and queue-file.ps1.
    14. Sort-PqQueueByDependency waits for a writer that holds the queue lock; a save outside the lock is read again,
        three tries at most.
  Throwaway files under the system temp folder (queue files, one registry, two stub repositories with spec files and
  stub ledger snapshots); a stub picker; no real registry, queue file, ledger or repository is read. Case 13 spawns one
  pwsh child. #>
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
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-queue-order-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

# Rows in reader order from short specs: 'a:1' a ticket, 'a' a head, a trailing '!' pinned, a trailing '^' a release row.
function New-Rows([string[]]$Specs) {
    return @(foreach ($s in $Specs) {
            $pinned = $s.EndsWith('!'); $release = $s.EndsWith('^')
            $k = $s.TrimEnd('!', '^')
            $repo = ($k -split ':', 2)[0]
            $kind = if ($k.Contains(':')) { 'ticket' } else { 'head' }
            [pscustomobject]@{ key = $k; repo = $repo; kind = $kind; pinned = $pinned; release = $release }
        })
}
function Get-OrderKeys($Rows, $Result) { return (@($Result.order | ForEach-Object { $Rows[$_].key }) -join ' ') }

Test-Case 'release slugs: release, publish and publication name one; a gate, walk, check or test of one does not' {
    foreach ($s in 'release-2026-12', 'publish-store-listing', 'store_publication', 'v3-releases') { Assert-That (Test-PqReleaseSlug $s) "'$s' is not read as a release" }
    foreach ($s in 'release-gate', 'walk-release', 'verify-publish', 'release-check-fix', 'refactor-loop', 'releasenotes', '') { Assert-That (-not (Test-PqReleaseSlug $s)) "'$s' is read as a release" }
}

Test-Case 'the pin marker: # pin and #pin, not # pinned, # spin or a note about a pin' {
    foreach ($t in 'canon:S1_x  # pin', 'canon:S1 #pin', 'canon:S1  # pin  # owner note') { Assert-That (Test-PqPinnedRowText $t) "'$t' is not read as pinned" }
    foreach ($t in 'canon:S1 # pinned', 'canon:S1 # spin', 'canon:S1 # note: pin later', 'canon:S1_pin', '') { Assert-That (-not (Test-PqPinnedRowText $t)) "'$t' is read as pinned" }
}

Test-Case 'no edges leave the order alone; pinned rows go first' {
    $rows = New-Rows @('a:1', 'a:2', 'b:1')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{}
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:1 a:2 b:1') "order is $(Get-OrderKeys $rows $r)"
    Assert-That ($r.violations -eq 0 -and @($r.cycles).Count -eq 0) 'violations or cycles reported'
    $rows = New-Rows @('a:1', 'b:1', 'b:2!')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{}
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'b:2 a:1 b:1') "order is $(Get-OrderKeys $rows $r)"
}

Test-Case 'inside a repository the heavier blocker goes first and release rows last, never above their own blocker' {
    $rows = New-Rows @('a:1', 'a:2', 'a:3')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:1' = @('a:3'); 'a:2' = @('a:3') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:3 a:1 a:2') "order is $(Get-OrderKeys $rows $r)"
    Assert-That ($r.weights['a:3'] -eq 2 -and $r.weights['a:1'] -eq 0) "weights $($r.weights['a:3']) $($r.weights['a:1'])"
    $rows = New-Rows @('a:R^', 'a:2', 'a:3')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{}
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:2 a:3 a:R') "release order is $(Get-OrderKeys $rows $r)"
    # A release hint cannot demote a blocker, even against an equally heavy peer.
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:2' = @('a:R') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:R a:3 a:2') "held release order is $(Get-OrderKeys $rows $r)"
    Assert-That ($r.violations -eq 0) "violations $($r.violations)"
    $rows = New-Rows @('a:R^', 'a:3', 'a:2', 'b:1')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:2' = @('a:R'); 'b:1' = @('a:3') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:R a:3 a:2 b:1') "tied blockers: $(Get-OrderKeys $rows $r)"
}

Test-Case 'one list: blockers first, then ready rows by project, waiting rows last and never above their blocker' {
    $rows = New-Rows @('a:1', 'a:2', 'b:1', 'b:2')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:1' = @('b:2') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'b:2 a:2 b:1 a:1') "order is $(Get-OrderKeys $rows $r)"
    Assert-That ((@($r.bands) -join '') -ceq '1223') "bands are $(@($r.bands) -join '')"
    # A chain: a:1 waits on b:2, b:2 on c:1; the free root first, the ready row, then the waiting ones in their order.
    $rows = New-Rows @('a:1', 'b:1', 'b:2', 'c:1')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:1' = @('b:2'); 'b:2' = @('c:1') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'c:1 b:1 b:2 a:1') "chain order is $(Get-OrderKeys $rows $r)"
    Assert-That ($r.weights['c:1'] -eq 2 -and $r.weights['b:2'] -eq 1 -and $r.violations -eq 0) 'chain weights or violations'
    # The project order decides among ready rows; a row the caller marks blocked waits; a head row ends its project.
    $rows = @(
        [pscustomobject]@{ key = 'a:1'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1; blocked = $false }
        [pscustomobject]@{ key = 'b'; repo = 'b'; kind = 'head'; pinned = $false; release = $false; repoOrder = 0; blocked = $false }
        [pscustomobject]@{ key = 'a:2'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1; blocked = $true }
        [pscustomobject]@{ key = 'b:1'; repo = 'b'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 0; blocked = $false })
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{}
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'b:1 b a:1 a:2') "project order is $(Get-OrderKeys $rows $r)"
    # A pinned row takes its own blocker with it, directly above (TASK-FLOW 0.84 section 59 item B).
    $rows = New-Rows @('a:1', 'b:1', 'c:9!')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'c:9' = @('b:1') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'b:1 c:9 a:1') "pinned order is $(Get-OrderKeys $rows $r)"
    Assert-That ($r.violations -eq 0) "pinned violations $($r.violations)"
}

Test-Case 'arranging an arranged order changes nothing; a release that holds another project goes up after its fixes' {
    # a:2 holds b:1 at the top; a:1 is heavier (it holds c:1 and c:2), so it goes up with a:2 and stays above it.
    $rows = New-Rows @('b:1', 'a:1', 'a:2', 'c:1', 'c:2')
    $edges = @{ 'b:1' = @('a:2'); 'c:1' = @('a:1'); 'c:2' = @('a:1') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:1 a:2 b:1 c:1 c:2') "order is $(Get-OrderKeys $rows $r)"
    # A row of a project waits on a row of its own project through another project: the order of (2) already says so.
    $rows = New-Rows @('a:1', 'a:2', 'b:1')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:1' = @('b:1'); 'b:1' = @('a:2') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:2 b:1 a:1' -and $r.violations -eq 0) "through-order is $(Get-OrderKeys $rows $r)"
    # Each project's release holds a row of the other project, which its own release waits on: both releases yield.
    $rows = New-Rows @('a:11', 'a:1^', 'd:5', 'd:0^')
    $edges = @{ 'a:11' = @('d:0'); 'd:5' = @('a:1') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:1 d:0 a:11 d:5' -and $r.violations -eq 0) "release-yield order is $(Get-OrderKeys $rows $r)"
    $again = @($r.order | ForEach-Object { $rows[$_] })
    Assert-That ((Get-OrderKeys $again (Get-PqDependencyOrder -Rows $again -Edges $edges)) -ceq 'a:1 d:0 a:11 d:5') 'release-yield order moved again'
    # Seeded random graphs without cycles: the result has no violation and is its own result.
    $rnd = [Random]::new(521)
    for ($t = 0; $t -lt 30; $t++) {
        $specs = @(for ($i = 0; $i -lt 10; $i++) { "$([char](97 + $rnd.Next(3))):$i$(if ($rnd.Next(8) -eq 0) { '^' })" })
        $keys = @($specs | ForEach-Object { $_.TrimEnd('^') })
        $edges = @{}
        for ($i = 0; $i -lt 10; $i++) { for ($j = $i + 1; $j -lt 10; $j++) { if ($rnd.Next(6) -eq 0) { $edges[$keys[$j]] = @(@($edges[$keys[$j]]) + $keys[$i] | Where-Object { $_ }) } } }
        $shuffled = @($specs | Sort-Object { $rnd.Next() })
        $rows = New-Rows $shuffled
        $r = Get-PqDependencyOrder -Rows $rows -Edges $edges
        $again = @($r.order | ForEach-Object { $rows[$_] })
        $r2 = Get-PqDependencyOrder -Rows $again -Edges $edges
        $first = Get-OrderKeys $rows $r; $second = Get-OrderKeys $again $r2
        Assert-That ($r.violations -eq 0) "graph $t has $($r.violations) violations: $first"
        Assert-That ($first -ceq $second) "graph $t moved again:`n  $first`n  $second"
    }
}

Test-Case 'a cycle is reported and its edges are ignored' {
    $rows = New-Rows @('a:1', 'b:1', 'c:1')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{ 'a:1' = @('b:1'); 'b:1' = @('a:1'); 'c:1' = @('c:1') }
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:1 b:1 c:1') "order is $(Get-OrderKeys $rows $r)"
    Assert-That ((@($r.cycles) -join ' ') -ceq 'a:1 b:1') "cycles are $(@($r.cycles) -join ' ')"
    Assert-That ($r.violations -eq 0 -and $r.weights['a:1'] -eq 0) 'violations or weights inside a cycle'
}

Test-Case 'the file: only the active part is rewritten, the owner''s comment and the hold part kept, a rerun changes nothing' {
    $q = Join-Path $scratch 'PORTFOLIO_QUEUE.md'
    [IO.File]::WriteAllText($q, "# Portfolio queue`n`n1`na:S1_first`na:S2_second`n`nb:S3_third  # owner note`n`nhold`nc:S9_held`n")
    $r = Sort-PqQueueByDependency -Path $q -Edges @{ 'a:S1' = @('b:S3') }
    Assert-That ($r.ok -and $r.changed -and $r.moved -eq 2) "ok=$($r.ok) changed=$($r.changed) moved=$($r.moved) error=$($r.error)"
    $want = "# Portfolio queue`n`n1`nb:S3_third  # owner note`n`na:S2_second`n`na:S1_first`n`nhold`nc:S9_held`n"
    $got = [IO.File]::ReadAllText($q)
    Assert-That ($got -ceq $want) "file is:`n$got"
    $r = Sort-PqQueueByDependency -Path $q -Edges @{ 'a:S1' = @('b:S3') }
    Assert-That ($r.ok -and -not $r.changed -and $r.moved -eq 0) "rerun changed=$($r.changed) moved=$($r.moved)"

    # Exercise slug parsing and band separators together, with an ordinary release in the same project.
    $sample = 'a:S12_add-previous-release-sample-consumer'
    $waiting = @(1..9 | ForEach-Object { "a:S${_}_consumer" })
    $edges = @{}
    foreach ($line in $waiting) { $edges[($line -split '_')[0]] = @('a:S12') }
    [IO.File]::WriteAllLines($q, @('1', 'a:S10_release-v3', 'a:S11_ready', $sample) + $waiting)
    $r = Sort-PqQueueByDependency -Path $q -Edges $edges
    $want = @('1', $sample, '', 'a:S11_ready', 'a:S10_release-v3', '') + $waiting
    $got = [IO.File]::ReadAllLines($q)
    Assert-That ($r.ok -and ($got -join '|') -ceq ($want -join '|')) "release bands: $($got -join '|')"
    $r = Sort-PqQueueByDependency -Path $q -Edges $edges
    Assert-That ($r.ok -and -not $r.changed) 'release bands changed on rerun'
}

Test-Case 'pq pin marks the row once and the reader reads it back as pinned' {
    $q = Join-Path $scratch 'PIN_QUEUE.md'
    [IO.File]::WriteAllText($q, "1`na:S1_x`na:S2_y`n")
    $r = Add-PqQueuePin -Path $q -Ticket 'a:S2'
    Assert-That ($r.ok -and $r.changed) "pin ok=$($r.ok) error=$($r.error)"
    $null = Add-PqQueuePin -Path $q -Ticket 'a:S2'
    $lines = [IO.File]::ReadAllLines($q)
    Assert-That ($lines[1] -ceq 'a:S2_y  # pin') "the pinned line is '$($lines[1])'"
    $read = Read-PqQueueFile -Path $q
    Assert-That ($read.rows[0].id -ceq 'S2' -and $read.rows[0].pinned -and -not $read.rows[1].pinned) 'the reader does not read the pin'
}

Test-Case 'queueOrder: an unknown value is refused, Set-PqQueueOrder writes it, rank is the default' {
    $bad = Test-PqRegistry -Registry ([pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @(); queueOrder = 'fast' })
    Assert-That (@($bad.errors | Where-Object { $_.name -ceq 'QueueOrderInvalid' }).Count -eq 1) 'no QueueOrderInvalid error'
    $reg = Join-Path $scratch 'repos.json'
    [IO.File]::WriteAllText($reg, '{ "schemaVersion": "1.0", "repos": [] }')
    Assert-That ((Get-PqQueueOrder (Read-PqRegistry -Path $reg).document) -ceq 'rank') 'the default is not rank'
    $r = Set-PqQueueOrder -Order list -RegistryPath $reg
    Assert-That ($r.ok -and $r.changed) "set list ok=$($r.ok) error=$($r.error) $($r.message)"
    $read = Read-PqRegistry -Path $reg
    Assert-That ($read.ok -and (Get-PqQueueOrder $read.document) -ceq 'list') 'list was not written'
    $r = Set-PqQueueOrder -Order list -RegistryPath $reg
    Assert-That ($r.ok -and -not $r.changed) 'setting list again changed the registry'
    $r = Set-PqQueueOrder -Order rank -RegistryPath $reg
    Assert-That ($r.ok -and $r.changed -and (Get-PqQueueOrder (Read-PqRegistry -Path $reg).document) -ceq 'rank') 'rank was not written back'
}

Test-Case 'the graph: qualified and local tokens make edges; released, unlisted and quoted blockers do not' {
    $ra = Join-Path $scratch 'repo-a'; $rb = Join-Path $scratch 'repo-b'
    foreach ($d in $ra, $rb) { $null = [IO.Directory]::CreateDirectory((Join-Path $d 'PLAN')) }
    $spec = @{
        # A local token counts in section 10 or the statusNote (the picker's reading, S0083); a qualified one anywhere.
        "$ra|T0001" = "# T0001`nBlocker: b:T0005`n`n## 10. Links`n`nBlocker: T0002`n"
        "$ra|T0002" = "# T0002`nBlocker: b:T0006`n"
        "$ra|T0003" = "# T0003`nan example: ``Blocker: b:T0005```nBlocker: b:T0007`n"
        "$rb|T0005" = "# T0005`n"
        "$rb|T0006" = "# T0006`n"
        "$rb|T0007" = "# T0007`n"
    }
    foreach ($k in $spec.Keys) { $root, $id = $k -split '\|', 2; [IO.File]::WriteAllText((Join-Path $root "PLAN/${id}_x.md"), $spec[$k]) }
    $snapOf = {
        param($root, [hashtable]$statuses)
        $t = @{}; foreach ($id in $statuses.Keys) { $t[$id] = [pscustomobject]@{ status = $statuses[$id]; file = "PLAN/${id}_x.md" } }
        [pscustomobject]@{ complete = $true; root = $root; tickets = $t; statusNotes = @{} }
    }
    $snaps = @{
        a = & $snapOf $ra @{ T0001 = 'Draft'; T0002 = 'Approved'; T0003 = 'Draft' }
        b = & $snapOf $rb @{ T0005 = 'Draft'; T0006 = 'Archived'; T0007 = 'Draft' }
        'frag|a' = 'T\d{4}'; 'frag|b' = 'T\d{4}'
    }
    $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'a'; path = $ra }, [pscustomobject]@{ key = 'b'; path = $rb }) }
    # b:T0007 has no row: T0003's only real blocker is outside the queue.
    $deps = Get-PqQueueDependencies -Registry $registry -Keys @('a:T0001', 'a:T0002', 'a:T0003', 'b:T0005', 'b:T0006') -Snapshots $snaps
    $edges = $deps.edges
    $one = if ($edges.ContainsKey('a:T0001')) { (@($edges['a:T0001']) | Sort-Object) -join ' ' } else { '' }
    Assert-That ($one -ceq 'a:T0002 b:T0005') "a:T0001 waits on '$one'"
    Assert-That (-not $edges.ContainsKey('a:T0002')) 'a released blocker made an edge'
    Assert-That (-not $edges.ContainsKey('a:T0003')) 'a quoted example or a blocker with no row made an edge'
    Assert-That (@($deps.unreadable).Count -eq 0) "unreadable: $(@($deps.unreadable) -join ' ')"
}

# The walk of Get-PqRank (section 44 items B and C): a stub registry and queue, a provider that offers every named ticket and,
# for a head row, the first id of $Heads[repo] not excluded.
function New-WalkRegistry([string]$Order, [hashtable]$Flags = @{}) {
    $repos = foreach ($k in 'a', 'b', 'c') {
        $r = [ordered]@{ key = $k; path = "C:\none\$k"; enabled = $true; hold = $false; rank = (10 * ([int][char]$k - 96)) }
        if ($Flags.ContainsKey($k)) { foreach ($p in $Flags[$k].Keys) { $r[$p] = $Flags[$k][$p] } }
        [pscustomobject]$r
    }
    return [pscustomobject]@{ repos = @($repos); maxWorkers = 5; fill = 'depth'; queueOrder = $Order }
}
function New-WalkQueue([string[]]$Rows, [string[]]$Held = @()) {
    $mk = { param($r) $script:wn++; $k, $i = $r -split ':', 2; [pscustomobject]@{ repo = $k; kind = $(if ($i) { 'ticket' } else { 'head' }); id = $(if ($i) { $i } else { $null }); line = $script:wn; package = $null; text = $r } }
    $script:wn = 0
    $list = @(foreach ($r in $Rows) { & $mk $r })
    # Not $held: names are case-blind, and the [string[]] parameter $Held would turn the rows back into strings.
    $heldList = @(foreach ($r in $Held) { & $mk $r })
    return [pscustomobject]@{ rows = $list; held = $heldList; bad = @() }
}
function New-WalkProvider([hashtable]$Heads = @{}) {
    return {
        param($Repo, $Ids, $ForceId)
        if ($ForceId) { return @{ ok = $true; head = @{ id = $ForceId; status = 'Draft'; priority = 50; title = "t $ForceId" }; payload = $null; why = $null } }
        $k = [string]$Repo.key
        if ($Heads.ContainsKey($k)) { foreach ($id in $Heads[$k]) { if (@($Ids) -notcontains $id) { return @{ ok = $true; head = @{ id = $id; status = 'Draft'; priority = 50; title = "t $id" }; payload = $null; why = $null } } } }
        return @{ ok = $true; head = $null; payload = $null; why = 'none' }
    }.GetNewClosure()
}
function Get-WalkKeys($Result) { return (@($Result.walk | ForEach-Object { if ($_.id) { "$($_.repo):$($_.id)" } else { $_.repo } }) -join ' ') }

Test-Case 'the list walk follows the file across projects; rank keeps the project order; fill list takes the first row with a slot' {
    $q = New-WalkQueue @('b:B1', 'a:A1', 'b:B2')
    $r = Get-PqRank -Registry (New-WalkRegistry 'list') -Queue $q -HeadProvider (New-WalkProvider) -Slots 3
    Assert-That ((@($r.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ') -ceq 'b:B1 a:A1 b:B2') "list candidates $(@($r.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ')"
    Assert-That ($r.order -ceq 'list' -and $r.fill -ceq 'list') "order=$($r.order) fill=$($r.fill)"
    Assert-That ((@($r.plan | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ') -ceq 'b:B1 a:A1') "plan $(@($r.plan | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ')"
    Assert-That ((@($r.walk | ForEach-Object { $_.state }) -join ' ') -ceq 'planned planned offered notOffered') "walk states $(@($r.walk | ForEach-Object { $_.state }) -join ' ')"
    Assert-That ($r.candidates[0].alt[0].why -ceq 'laterRow') "alt why $($r.candidates[0].alt[0].why)"
    $r = Get-PqRank -Registry (New-WalkRegistry 'rank') -Queue $q -HeadProvider (New-WalkProvider) -Slots 3
    Assert-That ((@($r.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ') -ceq 'a:A1 b:B1 b:B2') "rank candidates $(@($r.candidates | ForEach-Object { "$($_.repo):$($_.id)" }) -join ' ')"
    Assert-That ($r.order -ceq 'rank' -and $r.fill -ceq 'depth') "rank order=$($r.order) fill=$($r.fill)"
    $rr = Get-PqRank -Registry (New-WalkRegistry 'rank') -Queue $q -HeadProvider (New-WalkProvider) -Slots 3 -Order list
    Assert-That ($rr.order -ceq 'list') '-Order list did not override the registry'
}

Test-Case 'under list a head row stands at its project''s last ticket row; an unnamed project comes after every row' {
    $q = New-WalkQueue @('a', 'b:B1', 'a:A1')
    $r = Get-PqRank -Registry (New-WalkRegistry 'list') -Queue $q -HeadProvider (New-WalkProvider @{ a = @('A5'); c = @('C1') }) -Slots 0
    Assert-That ((Get-WalkKeys $r) -ceq 'b:B1 a:A1 a:A5 c:C1') "walk $(Get-WalkKeys $r)"
    Assert-That ($r.walk[3].source -ceq 'repoOrder') "unnamed project source $($r.walk[3].source)"
}

Test-Case 'the walk names a held or frozen project''s rows and the rows under hold; a named start walks as under rank' {
    $q = New-WalkQueue @('a:A1', 'b:B1', 'c:C1') @('c:C9')
    $r = Get-PqRank -Registry (New-WalkRegistry 'list' @{ b = @{ hold = $true } }) -Queue $q -HeadProvider (New-WalkProvider) -Slots 5 -Stopped @('c')
    $tail = @($r.walk | Select-Object -Skip 1 | ForEach-Object { "$($_.repo):$($_.id)=$($_.state)/$($_.why)" }) -join ' '
    Assert-That ($tail -ceq 'b:B1=skipped/hold c:C1=skipped/stopped c:C9=held/holdRow') "walk tail $tail"
    $r = Get-PqRank -Registry (New-WalkRegistry 'list') -Queue $q -HeadProvider (New-WalkProvider) -Slots 1 -NamedTicket 'b:B1'
    Assert-That ($r.order -ceq 'rank' -and $r.fill -ceq 'depth' -and $r.candidates[0].id -ceq 'B1') "named order=$($r.order) fill=$($r.fill)"
}

Test-Case 'the sync''s arrangement loads itself in a process that has only the queue file library (a capture, a status write)' {
    $q = Join-Path $scratch 'SYNC_QUEUE.md'
    [IO.File]::WriteAllText($q, "1`na:S1_x`n`nb:S2_y`n")
    $child = @'
param($LibDir, $QueuePath)
$ErrorActionPreference = 'Stop'
. (Join-Path $LibDir 'paths.ps1'); . (Join-Path $LibDir 'queue-file.ps1')
if (Get-Command Invoke-PqDependencyArrange -ErrorAction Ignore) { 'preloaded'; exit 1 }
$r = Invoke-PqSyncArrange -Path $QueuePath -Registry ([pscustomobject]@{ repos = @() })
"ok=$($r.ok) changed=$($r.changed) unreadable=$($r.unreadable) error=$($r.error) $($r.message)"
'@
    $cf = Join-Path $scratch 'child.ps1'
    [IO.File]::WriteAllText($cf, $child)
    $out = (& pwsh -NoProfile -File $cf $lib $q 2>&1 | Out-String).Trim()
    Assert-That ($LASTEXITCODE -eq 0 -and $out -ceq 'ok=True changed=True unreadable=2 error=') "child said '$out' (exit $LASTEXITCODE)"
    Assert-That ([IO.File]::ReadAllText($q) -ceq "1`na:S1_x`nb:S2_y`n") 'the file was not laid out'
}

Test-Case 'CANONR-0656: directory-scan fallback extracts bare modern and profile IDs and sync preserves # pin and hold' {
    $repoDir = Join-Path $scratch 'modern-repo'
    $planDir = Join-Path $repoDir 'PLAN'
    $null = New-Item -ItemType Directory -Path $planDir -Force
    [IO.File]::WriteAllText((Join-Path $repoDir '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^ALPHA-\\d{4}$"}}')
    $rq = Join-Path $planDir 'RELEASE_QUEUE.md'
    [IO.File]::WriteAllText($rq, "# Release queue`n`nNo numbered sections yet.`n")
    [IO.File]::WriteAllText((Join-Path $planDir 'ALPHA-0001_initial-alpha-task.md'), "# ALPHA-0001`n`n**Status:** Draft`n")
    [IO.File]::WriteAllText((Join-Path $planDir 'ALPHA-0002_second-alpha-task.md'), "# ALPHA-0002`n`n**Status:** Approved`n")

    $rows = Read-PqTicketQueueRows -Path $rq -RepoPath $repoDir
    $ids = @($rows | ForEach-Object { $_.id }) -join ','
    Assert-That ($ids -ceq 'ALPHA-0001,ALPHA-0002') "expected bare IDs ALPHA-0001,ALPHA-0002, got '$ids'"

    $customDir = Join-Path $scratch 'custom-repo'
    $customPlan = Join-Path $customDir 'PLAN'
    $null = New-Item -ItemType Directory -Path $customPlan -Force
    [IO.File]::WriteAllText((Join-Path $customDir '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^L\\d{4}$"}}')
    $crq = Join-Path $customPlan 'RELEASE_QUEUE.md'
    [IO.File]::WriteAllText($crq, "# Release queue`n")
    [IO.File]::WriteAllText((Join-Path $customPlan 'L0042_custom-task.md'), "# L0042`n`n**Status:** Draft`n")
    $cRows = Read-PqTicketQueueRows -Path $crq -RepoPath $customDir
    Assert-That ($cRows.Count -eq 1 -and $cRows[0].id -ceq 'L0042') "expected custom ID L0042, got '$(@($cRows | ForEach-Object { $_.id }) -join ',')'"

    $pqFile = Join-Path $scratch 'MODERN_PORTFOLIO_QUEUE.md'
    [IO.File]::WriteAllText($pqFile, "1`nalpha-app:ALPHA-0001_initial-alpha-task  26-12-21 10:00  Draft  # pin`n`nhold`nalpha-app:ALPHA-0002_second-alpha-task  26-12-21 10:00  Approved`n")
    $sync1 = Sync-PqQueueFile -Path $pqFile -Sources ([ordered]@{ 'alpha-app' = $rows })
    Assert-That ($sync1.ok -and $sync1.added -eq 0 -and $sync1.removed -eq 0) "sync1 added=$($sync1.added) removed=$($sync1.removed)"
    $sync2 = Sync-PqQueueFile -Path $pqFile -Sources ([ordered]@{ 'alpha-app' = $rows })
    Assert-That ($sync2.ok -and $sync2.added -eq 0 -and $sync2.updated -eq 0 -and $sync2.removed -eq 0) "sync2 added=$($sync2.added) updated=$($sync2.updated) removed=$($sync2.removed)"
    $parsed = Read-PqQueueFile -Path $pqFile -KnownRepos @('alpha-app')
    Assert-That ($parsed.rows.Count -eq 1 -and $parsed.rows[0].id -ceq 'ALPHA-0001' -and $parsed.rows[0].pinned -eq $true) 'pin on ALPHA-0001 was lost'
    Assert-That ($parsed.held.Count -eq 1 -and $parsed.held[0].id -ceq 'ALPHA-0002') 'hold on ALPHA-0002 was lost'
}

Test-Case 'CANONR-0656: walk enriches skipped/held ticket rows from TicketSnapshots and suppresses duplicate heldByQueue head row' {
    $q = New-WalkQueue @('a:A1', 'b:B1', 'b:B2') @('b', 'a:A2', 'c')
    $snaps = @{
        a = [pscustomobject]@{
            tickets = [ordered]@{
                A1 = [pscustomobject]@{ id = 'A1'; title = 'Alpha one'; name = 'a1'; status = 'Draft'; priority = 10 }
                A2 = [pscustomobject]@{ id = 'A2'; title = 'Alpha held'; name = 'a2'; status = 'Approved'; priority = 20 }
            }
            aliases = @{}
        }
        b = [pscustomobject]@{
            tickets = [ordered]@{
                B1 = [pscustomobject]@{ id = 'B1'; title = 'Beta one'; name = 'b1'; status = 'Draft'; priority = 30 }
                B2 = [pscustomobject]@{ id = 'B2'; title = ''; name = 'Beta two fallback'; status = 'In Progress'; priority = 40 }
            }
            aliases = @{}
        }
    }
    $r = Get-PqRank -Registry (New-WalkRegistry 'list') -Queue $q -HeadProvider (New-WalkProvider) -Slots 3 -TicketSnapshots $snaps
    $keys = Get-WalkKeys $r
    Assert-That ($keys -ceq 'a:A1 b:B1 b:B2 a:A2 c') "expected no duplicate held head 'b', got '$keys'"
    $wb1 = $r.walk | Where-Object { $_.repo -ceq 'b' -and $_.id -ceq 'B1' } | Select-Object -First 1
    $wb2 = $r.walk | Where-Object { $_.repo -ceq 'b' -and $_.id -ceq 'B2' } | Select-Object -First 1
    $wa2 = $r.walk | Where-Object { $_.repo -ceq 'a' -and $_.id -ceq 'A2' } | Select-Object -First 1
    $wc  = $r.walk | Where-Object { $_.repo -ceq 'c' -and -not $_.id } | Select-Object -First 1
    Assert-That ($wb1.state -ceq 'skipped' -and $wb1.why -ceq 'heldByQueue' -and $wb1.title -ceq 'Beta one' -and $wb1.status -ceq 'Draft') "wb1=$($wb1 | ConvertTo-Json -Compress)"
    Assert-That ($wb2.state -ceq 'skipped' -and $wb2.why -ceq 'heldByQueue' -and $wb2.title -ceq 'Beta two fallback' -and $wb2.status -ceq 'In Progress') "wb2=$($wb2 | ConvertTo-Json -Compress)"
    Assert-That ($wa2.state -ceq 'held' -and $wa2.why -ceq 'holdRow' -and $wa2.title -ceq 'Alpha held' -and $wa2.status -ceq 'Approved') "wa2=$($wa2 | ConvertTo-Json -Compress)"
    Assert-That ($null -ne $wc -and $wc.state -ceq 'held' -and $wc.why -ceq 'holdRow') "head-only held repo 'c' missing"
}

Test-Case 'arrange waits for another writer that holds the queue lock, and its row is in the result' {
    $q = Join-Path $scratch 'LOCK_QUEUE.md'
    [IO.File]::WriteAllText($q, "1`na:S1`n`nb:S2`n")
    $held = [Threading.ManualResetEventSlim]::new($false)
    $job = Start-ThreadJob -ArgumentList $lib, $q, $held -ScriptBlock {
        param($LibDir, $QueuePath, $Held)
        . (Join-Path $LibDir 'paths.ps1'); . (Join-Path $LibDir 'queue-file.ps1')
        $bytes = [Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($QueuePath).ToLowerInvariant())
        $m = [Threading.Mutex]::new($false, 'sza-pq-sync-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
        $null = $m.WaitOne(); $Held.Set()
        try { Start-Sleep -Milliseconds 300; [IO.File]::WriteAllText($QueuePath, "1`na:S1`n`nb:S2`nb:S3`n") } finally { $m.ReleaseMutex(); $m.Dispose() }
    }
    try {
        Assert-That ($held.Wait(10000)) 'the other writer never took the lock'
        $script:renames = 0
        $r = Sort-PqQueueByDependency -Path $q -BeforeRename { $script:renames++; Start-Sleep -Milliseconds 500 }
        Assert-That ($r.ok -and $r.changed) "ok=$($r.ok) error=$($r.error)"
        Assert-That ($script:renames -eq 1) "$($script:renames) write attempts, expected 1: the write did not wait for the lock"
        Assert-That ([IO.File]::ReadAllText($q) -ceq "1`na:S1`nb:S2`nb:S3`n") "file is '$([IO.File]::ReadAllText($q))'"
    }
    finally { $null = $job | Wait-Job | Remove-Job; $held.Dispose() }
}

Test-Case 'arrange reads the file again when the owner saves it meanwhile, and gives up with QueueChangedOnDisk after three tries' {
    $q = Join-Path $scratch 'EDIT_QUEUE.md'
    [IO.File]::WriteAllText($q, "1`na:S1`n`nb:S2`n")
    $script:tries = 0
    $r = Sort-PqQueueByDependency -Path $q -BeforeRename { $script:tries++; if ($script:tries -eq 1) { [IO.File]::WriteAllText($q, "1`na:S1`n`nb:S9`n") } }
    Assert-That ($r.ok -and $r.changed -and $script:tries -eq 2) "ok=$($r.ok) error=$($r.error) tries=$($script:tries)"
    Assert-That ([IO.File]::ReadAllText($q) -ceq "1`na:S1`nb:S9`n") 'the save made meanwhile was lost'
    [IO.File]::WriteAllText($q, "1`na:S1`n`nb:S0`n")
    $script:tries = 0
    $r = Sort-PqQueueByDependency -Path $q -BeforeRename { $script:tries++; [IO.File]::WriteAllText($q, "1`na:S1`n`nb:S$($script:tries)`n") }
    Assert-That (-not $r.ok -and $r.error -ceq 'QueueChangedOnDisk' -and $script:tries -eq 3) "ok=$($r.ok) error=$($r.error) tries=$($script:tries)"
}

Test-Case 'CANONR-1302: finishing context reads each repository''s local blockers with its own ticket-id prefix' {
    $ra = Join-Path $scratch 'fin-a'; $rb = Join-Path $scratch 'fin-b'; $rc = Join-Path $scratch 'fin-c'
    foreach ($d in $ra, $rb, $rc) {
        $null = [IO.Directory]::CreateDirectory((Join-Path $d 'PLAN'))
        [IO.File]::WriteAllText((Join-Path $d 'PLAN/release-prep.json'), '{"schema":1,"open":true,"phase":"runs"}')
    }
    [IO.File]::WriteAllText((Join-Path $ra '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^ALP-\\d{4}$"}}')
    [IO.File]::WriteAllText((Join-Path $rb '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^BET-\\d{4}$"}}')
    [IO.File]::WriteAllText((Join-Path $rc '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"[unclosed"}}')

    [IO.File]::WriteAllText((Join-Path $ra 'PLAN/ALP-0001_release-one.md'), "# ALP-0001`n`n## 10. Links`n`nBlocker: ALP-0002`n")
    [IO.File]::WriteAllText((Join-Path $ra 'PLAN/ALP-0002_helper.md'), "# ALP-0002`n")
    [IO.File]::WriteAllText((Join-Path $ra 'PLAN/ALP-0003_unrelated.md'), "# ALP-0003`n")
    [IO.File]::WriteAllText((Join-Path $rb 'PLAN/BET-0001_release-one.md'), "# BET-0001`n`n**Depends on:** BET-0002`n")
    [IO.File]::WriteAllText((Join-Path $rb 'PLAN/BET-0002_helper.md'), "# BET-0002`n")
    [IO.File]::WriteAllText((Join-Path $rb 'PLAN/BET-0003_unrelated.md'), "# BET-0003`n")
    [IO.File]::WriteAllText((Join-Path $rc 'PLAN/CANONR-0001_release-one.md'), "# CANONR-0001`n`n## 10. Links`n`nBlocker: CANONR-0002`n")
    [IO.File]::WriteAllText((Join-Path $rc 'PLAN/CANONR-0002_caller-prefix.md'), "# CANONR-0002`n")

    $mkSnap = {
        param($root, [hashtable]$rows)
        $t = @{}
        foreach ($id in $rows.Keys) {
            $t[$id] = [pscustomobject]@{ id = $id; name = $rows[$id]; status = 'Draft'; file = "PLAN/${id}_$($rows[$id]).md"; type = ''; tags = @(); source = ''; kind = '' }
        }
        [pscustomobject]@{ complete = $true; root = $root; tickets = $t; statusNotes = @{} }
    }
    $snaps = @{
        a = & $mkSnap $ra @{ 'ALP-0001' = 'release-one'; 'ALP-0002' = 'helper'; 'ALP-0003' = 'unrelated' }
        b = & $mkSnap $rb @{ 'BET-0001' = 'release-one'; 'BET-0002' = 'helper'; 'BET-0003' = 'unrelated' }
        c = & $mkSnap $rc @{ 'CANONR-0001' = 'release-one'; 'CANONR-0002' = 'caller-prefix' }
    }
    $registry = [pscustomobject]@{
        repos = @(
            [pscustomobject]@{ key = 'a'; path = $ra },
            [pscustomobject]@{ key = 'b'; path = $rb },
            [pscustomobject]@{ key = 'c'; path = $rc }
        )
    }
    $prevReuse = [Environment]::GetEnvironmentVariable('SZA_PQ_RANK_REUSE')
    $prevFragDef = if (Test-Path -LiteralPath 'Function:\Get-SzaTicketIdFragment') { (Get-Item -LiteralPath 'Function:\Get-SzaTicketIdFragment').ScriptBlock } else { $null }
    $env:SZA_PQ_RANK_REUSE = '0'
    function Get-SzaTicketIdFragment { 'CANONR-\d{4}' }
    try {
        # No precomputed $Edges: local blockers can join each chain only via that repo's own fragment.
        $ctx = Get-PqFinishingContext -Registry $registry -Edges @{} -Snapshots $snaps
        Assert-That ($ctx.buckets['a:ALP-0002'] -eq 0 -and ($ctx.chainByRepo['a'] -ccontains 'ALP-0002')) "a:ALP-0002 did not join release chain (bucket=$($ctx.buckets['a:ALP-0002']), chain=$($ctx.chainByRepo['a'] -join ','))"
        Assert-That ($ctx.buckets['a:ALP-0003'] -eq 3) "a:ALP-0003 bucket=$($ctx.buckets['a:ALP-0003'])"
        Assert-That ($ctx.buckets['b:BET-0002'] -eq 0 -and ($ctx.chainByRepo['b'] -ccontains 'BET-0002')) "b:BET-0002 did not join release chain (bucket=$($ctx.buckets['b:BET-0002']), chain=$($ctx.chainByRepo['b'] -join ','))"
        Assert-That ($ctx.buckets['b:BET-0003'] -eq 3) "b:BET-0003 bucket=$($ctx.buckets['b:BET-0003'])"
        Assert-That ($ctx.buckets['c:CANONR-0002'] -eq 3 -and ($ctx.chainByRepo['c'] -cnotcontains 'CANONR-0002')) "c:CANONR-0002 wrongly fell back to caller prefix (bucket=$($ctx.buckets['c:CANONR-0002']), chain=$($ctx.chainByRepo['c'] -join ','))"
    }
    finally {
        [Environment]::SetEnvironmentVariable('SZA_PQ_RANK_REUSE', $prevReuse)
        if ($null -ne $prevFragDef) { Set-Item -LiteralPath 'Function:\Get-SzaTicketIdFragment' -Value $prevFragDef }
        else { Remove-Item -LiteralPath 'Function:\Get-SzaTicketIdFragment' -ErrorAction SilentlyContinue }
    }
}

Test-Case 'CANONR-1389: Get-PqNightPriorityTickets reads active red rows fail-softly' {
    . (Join-Path $lib 'night.ps1')
    $npDir = Join-Path $scratch 'night-helper'
    $null = [IO.Directory]::CreateDirectory($npDir)
    $empty = Get-PqNightPriorityTickets -PortfolioRoot $npDir
    Assert-That ($empty.byRepo.Count -eq 0 -and $empty.keys.Count -eq 0) 'absent nightly.json should return empty'
    $nFile = Join-Path $npDir 'nightly.json'
    [IO.File]::WriteAllText($nFile, '{ broken json')
    $bad = Get-PqNightPriorityTickets -PortfolioRoot $npDir
    Assert-That ($bad.byRepo.Count -eq 0 -and $bad.keys.Count -eq 0) 'invalid nightly.json should fail soft'
    $doc = @{
        version = 1
        rows    = @{
            alpha = @{ state = 'red'; at = '2026-12-28T01:00:00Z'; redSince = '2026-12-28T01:00:00Z'; ticket = 'A-1' }
            beta  = @{ state = 'started'; at = '2026-12-28T02:00:00Z'; redSince = '2026-12-27T01:00:00Z'; ticket = 'B-2' }
            gamma = @{ state = 'oldTree'; at = '2026-12-28T02:00:00Z'; redSince = '2026-12-27T01:00:00Z'; ticket = 'G-3' }
            delta = @{ state = 'green'; at = '2026-12-28T02:00:00Z'; ticket = 'D-4' }
            eps   = @{ state = 'red'; at = '2026-12-28T02:00:00Z'; ticket = '' }
        }
    }
    [IO.File]::WriteAllText($nFile, (ConvertTo-Json -InputObject $doc -Depth 6))
    $got = Get-PqNightPriorityTickets -PortfolioRoot $npDir
    Assert-That (($got.keys -join ',') -ceq 'alpha:A-1,beta:B-2,gamma:G-3') "unexpected night priority keys: $($got.keys -join ',')"
    Assert-That ($got.byRepo['alpha'] -ceq 'A-1' -and $got.byRepo['beta'] -ceq 'B-2' -and $got.byRepo['gamma'] -ceq 'G-3') 'byRepo mismatch'
}

Test-Case 'CANONR-1389: list mode night priority covers both bands, inherited pin, waiting fix, heavier foreign blocker, release-like fix, and idempotency' {
    # Band 2: first in its project without jumping higher-ranked project b.
    $rows = @(
        [pscustomobject]@{ key = 'a:1'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
        [pscustomobject]@{ key = 'a:R'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $true; repoOrder = 1 }
        [pscustomobject]@{ key = 'b:1'; repo = 'b'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 0 }
        [pscustomobject]@{ key = 'a:N'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
    )
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{} -NightPriority @('a:N')
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'b:1 a:N a:1 a:R') "band 2 order: $(Get-OrderKeys $rows $r)"
    Assert-That ((@($r.bands) -join '') -ceq '2222' -and $r.violations -eq 0) "band 2 bands/violations: $(@($r.bands) -join '')/$($r.violations)"
    $again = @($r.order | ForEach-Object { $rows[$_] })
    Assert-That ((Get-OrderKeys $again (Get-PqDependencyOrder -Rows $again -Edges @{} -NightPriority @('a:N'))) -ceq 'b:1 a:N a:1 a:R') 'band 2 rerun moved'

    # Band 1 promotion: ahead of same-repo Band 1 blocker a:B1, behind heavier foreign c:B2 and equal-weight higher-ranked b:B1.
    $rows = @(
        [pscustomobject]@{ key = 'a:R1'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
        [pscustomobject]@{ key = 'a:B1'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
        [pscustomobject]@{ key = 'a:W1'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
        [pscustomobject]@{ key = 'a:N'; repo = 'a'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 1 }
        [pscustomobject]@{ key = 'b:B1'; repo = 'b'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 0 }
        [pscustomobject]@{ key = 'b:W1'; repo = 'b'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 0 }
        [pscustomobject]@{ key = 'c:B2'; repo = 'c'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 2 }
        [pscustomobject]@{ key = 'c:W1'; repo = 'c'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 2 }
        [pscustomobject]@{ key = 'c:W2'; repo = 'c'; kind = 'ticket'; pinned = $false; release = $false; repoOrder = 2 }
    )
    $edges = @{ 'a:W1' = @('a:B1'); 'b:W1' = @('b:B1'); 'c:W1' = @('c:B2'); 'c:W2' = @('c:B2') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges -NightPriority @('a:N')
    $got = Get-OrderKeys $rows $r
    Assert-That ($got -ceq 'c:B2 b:B1 a:N a:B1 a:R1 b:W1 a:W1 c:W1 c:W2') "band 1 promotion order: $got"
    Assert-That ((@($r.bands) -join '') -ceq '111123333' -and $r.violations -eq 0) "band 1 bands/violations: $(@($r.bands) -join '')/$($r.violations)"
    $again = @($r.order | ForEach-Object { $rows[$_] })
    Assert-That ((Get-OrderKeys $again (Get-PqDependencyOrder -Rows $again -Edges $edges -NightPriority @('a:N'))) -ceq $got) 'band 1 promotion rerun moved'

    # Inherited pin: Band 0 (# pin and its blocker) stays ahead of red-night fix and does not trigger Band 1 promotion.
    $rows = New-Rows @('a:1', 'a:N', 'a:B', 'a:P!')
    $edges = @{ 'a:P' = @('a:B') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges -NightPriority @('a:N')
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:B a:P a:N a:1') "inherited pin order: $(Get-OrderKeys $rows $r)"
    Assert-That ((@($r.bands) -join '') -ceq '0022' -and $r.violations -eq 0) "inherited pin bands: $(@($r.bands) -join '')"

    # Waiting red-night fix stays in Band 3 behind its own blocker.
    $rows = New-Rows @('a:N', 'a:1', 'a:B')
    $edges = @{ 'a:N' = @('a:B') }
    $r = Get-PqDependencyOrder -Rows $rows -Edges $edges -NightPriority @('a:N')
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:B a:1 a:N' -and $r.violations -eq 0) "waiting fix order: $(Get-OrderKeys $rows $r)"
    Assert-That ((@($r.bands) -join '') -ceq '123') "waiting fix bands: $(@($r.bands) -join '')"

    # Release-like red-night fix does not reverse synthetic release edges or cycle.
    $rows = New-Rows @('a:1', 'a:2', 'a:N^')
    $r = Get-PqDependencyOrder -Rows $rows -Edges @{} -NightPriority @('a:N')
    Assert-That ((Get-OrderKeys $rows $r) -ceq 'a:N a:1 a:2' -and $r.violations -eq 0 -and @($r.cycles).Count -eq 0) "release-like fix order: $(Get-OrderKeys $rows $r)"
    $again = @($r.order | ForEach-Object { $rows[$_] })
    Assert-That ((Get-OrderKeys $again (Get-PqDependencyOrder -Rows $again -Edges @{} -NightPriority @('a:N'))) -ceq 'a:N a:1 a:2') 'release-like fix rerun moved'
}

Test-Case 'CANONR-1389: Sort-PqQueueByRank puts red-night fix first in project, below # pin and preserving project rank' {
    $q = Join-Path $scratch 'RANK_NIGHT_QUEUE.md'
    [IO.File]::WriteAllText($q, "1`nb:S0_pin  # pin`nb:S1_pkg1`na:S1_a`n2`nb:S9_night`n")
    $r = Sort-PqQueueByRank -Path $q -ProjectOrder @('a', 'b') -NightPriority @('b:S9')
    Assert-That ($r.ok -and $r.changed) "rank sort ok=$($r.ok) changed=$($r.changed) err=$($r.error)"
    $got = [IO.File]::ReadAllLines($q) -join '|'
    Assert-That ($got -ceq '1|a:S1_a||b:S0_pin  # pin|b:S9_night|b:S1_pkg1') "rank sort with pin: $got"
    $r2 = Sort-PqQueueByRank -Path $q -ProjectOrder @('a', 'b') -NightPriority @('b:S9')
    Assert-That ($r2.ok -and -not $r2.changed -and $r2.moved -eq 0) 'rank sort rerun changed'

    # Without # pin, red-night fix moves ahead of package 1 rows inside its project while project rank still wins.
    [IO.File]::WriteAllText($q, "1`nb:S1_pkg1`na:S1_a`n2`nb:S9_night`n")
    $r3 = Sort-PqQueueByRank -Path $q -ProjectOrder @('a', 'b') -NightPriority @('b:S9')
    Assert-That ($r3.ok -and $r3.changed) "rank sort no-pin ok=$($r3.ok)"
    Assert-That (([IO.File]::ReadAllLines($q) -join '|') -ceq '1|a:S1_a||b:S9_night|b:S1_pkg1') "rank sort no-pin: $([IO.File]::ReadAllLines($q) -join '|')"
}

Test-Case 'CANONR-1389: direct sync and dirty flush arrange on red-night additions and updates in list and rank modes' {
    . (Join-Path $SourceRoot 'tools/harness/spec_catalog/_sync-dirty.ps1')
    $pqRoot = Join-Path $scratch 'night-sync-pq'
    $repoA = Join-Path $scratch 'night-sync-a'
    $repoB = Join-Path $scratch 'night-sync-b'
    foreach ($d in $pqRoot, (Join-Path $repoA 'PLAN'), (Join-Path $repoB 'PLAN')) { $null = [IO.Directory]::CreateDirectory($d) }
    [IO.File]::WriteAllText((Join-Path $repoA '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^T\\d{4}$"}}')
    [IO.File]::WriteAllText((Join-Path $repoB '.sza-profile.json'), '{"grammar":{"ticketIdPattern":"^T\\d{4}$"}}')
    [IO.File]::WriteAllText((Join-Path $repoA 'PLAN/T0001_a.md'), "# T0001`n`n**Status:** Draft`n")
    [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/T0001_b1.md'), "# T0001`n`n**Status:** Draft`n")
    [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/T0002_b2.md'), "# T0002`n`n**Status:** Draft`n")
    [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/T0009_night.md'), "# T0009`n`n**Status:** Broken`n")
    [IO.File]::WriteAllText((Join-Path $repoA 'PLAN/spec-catalog.jsonl'), '{"id":"T0001","name":"a","status":"Draft","priority":50,"file":"PLAN/T0001_a.md","created":"2026-12-28","updated":"2026-12-28 09:00"}' + "`n")
    [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/spec-catalog.jsonl'),
        '{"id":"T0001","name":"b1","status":"Draft","priority":50,"file":"PLAN/T0001_b1.md","created":"2026-12-28","updated":"2026-12-28 09:00"}' + "`n" +
        '{"id":"T0002","name":"b2","status":"Draft","priority":50,"file":"PLAN/T0002_b2.md","created":"2026-12-28","updated":"2026-12-28 09:00"}' + "`n" +
        '{"id":"T0009","name":"night","status":"Broken","priority":90,"file":"PLAN/T0009_night.md","created":"2026-12-28","updated":"2026-12-28 09:00"}' + "`n")
    [IO.File]::WriteAllText((Join-Path $repoA 'PLAN/RELEASE_QUEUE.md'), "current-next-release: 1`n`n1`nT0001_a  26-12-28 09:00  Draft`n")
    [IO.File]::WriteAllText((Join-Path $pqRoot 'nightly.json'), (ConvertTo-Json -Depth 5 -InputObject @{
        version = 1; rows = @{ beta = @{ state = 'red'; at = '2026-12-28T01:00:00Z'; redSince = '2026-12-28T01:00:00Z'; ticket = 'T0009' } }
    }))

    $qp = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    $dirtyFile = Join-Path $pqRoot 'run/dirty/beta.json'
    $prevPqRoot = [Environment]::GetEnvironmentVariable('SZA_PORTFOLIO_ROOT')
    $prevReuse = [Environment]::GetEnvironmentVariable('SZA_PQ_RANK_REUSE')
    $env:SZA_PORTFOLIO_ROOT = $pqRoot
    $env:SZA_PQ_RANK_REUSE = '0'
    try {
        foreach ($mode in 'rank', 'list') {
            $regObj = [pscustomobject]@{
                schemaVersion = '1.0'
                queueOrder    = $mode
                repos         = @(
                    [pscustomobject]@{ key = 'alpha'; path = $repoA; enabled = $true; rank = 10 },
                    [pscustomobject]@{ key = 'beta'; path = $repoB; enabled = $true; rank = 20 }
                )
            }
            [IO.File]::WriteAllText((Join-Path $pqRoot 'repos.json'), (ConvertTo-Json -InputObject $regObj -Depth 6))

            # 1. Direct sync on addition of active red-night ticket.
            [IO.File]::WriteAllText($qp, "1`nalpha:T0001_a  26-12-28 09:00  Draft`n`nbeta:T0001_b1  26-12-28 09:00  Draft`nbeta:T0002_b2  26-12-28 09:00  Draft`n")
            [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/RELEASE_QUEUE.md'),
                "current-next-release: 1`n`n1`nT0001_b1  26-12-28 09:00  Draft`nT0002_b2  26-12-28 09:00  Draft`n2`nT0009_night  26-12-28 09:00  Broken`n")
            $sAdd = Sync-PqRegisteredQueues -Path $qp -Registry $regObj -Key 'beta' -Fast
            Assert-That ($sAdd.ok -and $sAdd.nightPriorityChanged -and $sAdd.arranged.ok) "$mode direct add failed"
            $betaOrder = (@((Read-PqQueueFile -Path $qp).rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id }) -join ',')
            Assert-That ($betaOrder -ceq 'T0009,T0001,T0002') "$mode direct add beta order: $betaOrder"

            # 2. Direct sync on update of existing active red-night ticket.
            [IO.File]::WriteAllText($qp, "1`nalpha:T0001_a  26-12-28 09:00  Draft`n`nbeta:T0001_b1  26-12-28 09:00  Draft`nbeta:T0002_b2  26-12-28 09:00  Draft`nbeta:T0009_night  26-12-28 09:00  Draft`n")
            [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/RELEASE_QUEUE.md'),
                "current-next-release: 1`n`n1`nT0001_b1  26-12-28 09:00  Draft`nT0002_b2  26-12-28 09:00  Draft`n2`nT0009_night  26-12-28 09:05  Broken`n")
            $sUpd = Sync-PqRegisteredQueues -Path $qp -Registry $regObj -Key 'beta' -Fast
            Assert-That ($sUpd.ok -and $sUpd.nightPriorityChanged -and $sUpd.arranged.ok) "$mode direct update failed"
            $betaOrder = (@((Read-PqQueueFile -Path $qp).rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id }) -join ',')
            Assert-That ($betaOrder -ceq 'T0009,T0001,T0002') "$mode direct update beta order: $betaOrder"

            # 3. Dirty flush on unrelated update in rank mode must NOT reorder rank queue.
            if ($mode -ceq 'rank') {
                $fmtA1 = Format-PqQueueTicketLine 'alpha' @{ id = 'T0001'; token = 'T0001_a'; tail = '26-12-28 09:00  Draft' } $null
                $fmtB1 = Format-PqQueueTicketLine 'beta' @{ id = 'T0001'; token = 'T0001_b1'; tail = '26-12-28 09:00  Draft' } $null
                $fmtB2 = Format-PqQueueTicketLine 'beta' @{ id = 'T0002'; token = 'T0002_b2'; tail = '26-12-28 09:00  Draft' } $null
                $fmtB9 = Format-PqQueueTicketLine 'beta' @{ id = 'T0009'; token = 'T0009_night'; tail = '26-12-28 09:05  Broken' } $null
                [IO.File]::WriteAllText($qp, "1`n$fmtA1`n`n$fmtB2`n$fmtB1`n$fmtB9`n")
                [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/RELEASE_QUEUE.md'),
                    "current-next-release: 1`n`n1`nT0001_b1  26-12-28 09:00  Draft`nT0002_b2  26-12-28 09:10  Approved`n2`nT0009_night  26-12-28 09:05  Broken`n")
                $null = Write-SzaDirtySpoolEntry -Path $dirtyFile -Repo 'beta' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $true
                $fUnrel = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $regObj -HarnessRoot (Join-Path $SourceRoot 'tools/harness') -Immediate
                Assert-That ($fUnrel.ok -and $fUnrel.arrangeCount -eq 0 -and -not $fUnrel.arranged) "rank unrelated flush wrongly arranged: count=$($fUnrel.arrangeCount)"
                $betaOrder = (@((Read-PqQueueFile -Path $qp).rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id }) -join ',')
                Assert-That ($betaOrder -ceq 'T0002,T0001,T0009') "rank unrelated flush reordered beta: $betaOrder"
            }

            # 4. Dirty flush on red-night ticket addition triggers arrange in both modes.
            [IO.File]::WriteAllText($qp, "1`nalpha:T0001_a  26-12-28 09:00  Draft`n`nbeta:T0001_b1  26-12-28 09:00  Draft`nbeta:T0002_b2  26-12-28 09:10  Approved`n")
            [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/RELEASE_QUEUE.md'),
                "current-next-release: 1`n`n1`nT0001_b1  26-12-28 09:00  Draft`nT0002_b2  26-12-28 09:10  Approved`n2`nT0009_night  26-12-28 09:15  Broken`n")
            $null = Write-SzaDirtySpoolEntry -Path $dirtyFile -Repo 'beta' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false
            $fAdd = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $regObj -HarnessRoot (Join-Path $SourceRoot 'tools/harness') -Immediate
            Assert-That ($fAdd.ok -and $fAdd.arrangeCount -eq 1 -and $fAdd.arranged) "$mode dirty flush add failed: count=$($fAdd.arrangeCount)"
            $betaOrder = (@((Read-PqQueueFile -Path $qp).rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id }) -join ',')
            Assert-That ($betaOrder -ceq 'T0009,T0001,T0002') "$mode dirty flush add beta order: $betaOrder"

            # 5. Dirty flush on red-night ticket update (NeedsArrange = false) triggers arrange in both modes.
            [IO.File]::WriteAllText($qp, "1`nalpha:T0001_a  26-12-28 09:00  Draft`n`nbeta:T0001_b1  26-12-28 09:00  Draft`nbeta:T0002_b2  26-12-28 09:10  Approved`nbeta:T0009_night  26-12-28 09:15  Draft`n")
            [IO.File]::WriteAllText((Join-Path $repoB 'PLAN/RELEASE_QUEUE.md'),
                "current-next-release: 1`n`n1`nT0001_b1  26-12-28 09:00  Draft`nT0002_b2  26-12-28 09:10  Approved`n2`nT0009_night  26-12-28 09:20  Broken`n")
            $null = Write-SzaDirtySpoolEntry -Path $dirtyFile -Repo 'beta' -RepoRoot $repoB -NeedsPortfolio $true -NeedsArrange $false
            $fUpd = Invoke-PqDirtyFlush -PortfolioRoot $pqRoot -Path $qp -Registry $regObj -HarnessRoot (Join-Path $SourceRoot 'tools/harness') -Immediate
            Assert-That ($fUpd.ok -and $fUpd.arrangeCount -eq 1 -and $fUpd.arranged) "$mode dirty flush update failed: count=$($fUpd.arrangeCount)"
            $betaOrder = (@((Read-PqQueueFile -Path $qp).rows | Where-Object { $_.repo -ceq 'beta' } | ForEach-Object { $_.id }) -join ',')
            Assert-That ($betaOrder -ceq 'T0009,T0001,T0002') "$mode dirty flush update beta order: $betaOrder"
        }
    }
    finally {
        [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $prevPqRoot)
        [Environment]::SetEnvironmentVariable('SZA_PQ_RANK_REUSE', $prevReuse)
    }
}

if (-not $KeepScratch) { try { [IO.Directory]::Delete($scratch, $true) } catch { } } else { Write-Host "scratch kept: $scratch" }
Write-Host ''
Write-Host "queue-order: $passed of $run passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
