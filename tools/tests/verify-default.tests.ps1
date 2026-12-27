<#
    CANONR-0365 (TASK-FLOW 0.60 rule 62): Get-PqTicketVerify defaults to `edit` between releases
    and takes `build`/`emulator` tokens only when explicitly declared or on release-type tickets.
    Cases, over a throwaway repository and throwaway portfolio root:
      1. non-release ticket without **Verify:** defaults to `edit` and takes no resource tokens;
      2. explicit **Verify:** edit | build | emulator | device are honoured; unknown explicit value defaults to `build`;
      3. release-type tickets without **Verify:** (ledger `type: "release"`, ledger `tags` containing `"release"`,
         including lone/mixed single-tag arrays, or spec header `**Type:** release`) default to `build`, while
         multiple tags keep their order and empty/malformed tags produce no tags;
      4. explicit **Verify:** on a release-type ticket (including lone-tag release) takes precedence over the release default;
      5. unknown ticket id and missing spec on non-release default to `edit`, missing spec on release ticket defaults to `build`;
      6. Request-PqResources admits `edit` tickets with zero token files even when build tokens are saturated,
         while release tickets still take and contend on the `build` token.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$lib = Join-Path $repoRoot 'tools\harness\portfolio\lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'loop.ps1')
. (Join-Path $lib 'resources.ps1')

$scratchRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$scratch = Join-Path $scratchRoot ('pq-verify-default-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
$origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch
$null = Initialize-PqRoot

function Assert-That([bool]$Condition, [string]$Expectation) {
    if (-not $Condition) { throw "FAIL $Expectation" }
}

try {
    $repo = Join-Path $scratch 'demo-repo'
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN'))
    [void][IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{}', [Text.UTF8Encoding]::new($false))

    $specs = @{
        'PLAN\S0001_plain.md'             = "# S0001`n`n**Status:** Draft`n`nbody`n"
        'PLAN\S0002_explicit-build.md'    = "# S0002`n`n**Verify:** build - targeted compile`n"
        'PLAN\S0003_explicit-emulator.md' = "# S0003`n`n**Verify:** emulator - emulator run`n"
        'PLAN\S0004_explicit-device.md'   = "# S0004`n`n**Verify:** device - phone test`n"
        'PLAN\S0005_explicit-edit.md'     = "# S0005`n`n**Verify:** edit - docs only`n"
        'PLAN\S0006_unknown-verify.md'    = "# S0006`n`n**Verify:** compile - typo`n"
        'PLAN\S0007_rel-type.md'          = "# S0007`n`n**Status:** Draft`n`nrelease prep`n"
        'PLAN\S0008_rel-tag.md'           = "# S0008`n`n**Status:** Draft`n`nrelease tag`n"
        'PLAN\S0009_rel-header.md'        = "# S0009`n`n**Type:** release`n`nrelease header`n"
        'PLAN\S0010_rel-explicit-edit.md' = "# S0010`n`n**Verify:** edit - notes only`n"
        'PLAN\S0011_rel-explicit-emu.md'  = "# S0011`n`n**Type:** release`n**Verify:** emulator - smoke`n"
        'PLAN\S0015_rel-tag-edit.md'      = "# S0015`n`n**Verify:** edit - docs only`n"
    }
    foreach ($kv in $specs.GetEnumerator()) {
        [IO.File]::WriteAllText((Join-Path $repo $kv.Key), $kv.Value, [Text.UTF8Encoding]::new($false))
    }

    $rows = @(
        '{"id":"S0001","name":"plain","status":"Draft","priority":50,"file":"PLAN/S0001_plain.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0002","name":"explicit-build","status":"Draft","priority":50,"file":"PLAN/S0002_explicit-build.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0003","name":"explicit-emulator","status":"Draft","priority":50,"file":"PLAN/S0003_explicit-emulator.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0004","name":"explicit-device","status":"Draft","priority":50,"file":"PLAN/S0004_explicit-device.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0005","name":"explicit-edit","status":"Draft","priority":50,"file":"PLAN/S0005_explicit-edit.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0006","name":"unknown-verify","status":"Draft","priority":50,"file":"PLAN/S0006_unknown-verify.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0007","name":"rel-type","status":"Draft","priority":50,"type":"release","file":"PLAN/S0007_rel-type.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0008","name":"rel-tag","status":"Draft","priority":50,"tags":["release","store"],"file":"PLAN/S0008_rel-tag.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0009","name":"rel-header","status":"Draft","priority":50,"file":"PLAN/S0009_rel-header.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0010","name":"rel-explicit-edit","status":"Draft","priority":50,"type":"release","file":"PLAN/S0010_rel-explicit-edit.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0011","name":"rel-explicit-emu","status":"Draft","priority":50,"file":"PLAN/S0011_rel-explicit-emu.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0012","name":"missing-spec","status":"Draft","priority":50,"file":"PLAN/S0012_missing.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0013","name":"missing-rel-spec","status":"Draft","priority":50,"type":"release","file":"PLAN/S0013_missing.md","created":"2026-12-07","updated":"2026-12-07 01:00"}'
        '{"id":"S0014","status":"Draft","tags":["release"]}'
        '{"id":"S0015","status":"Draft","tags":["release"],"file":"PLAN/S0015_rel-tag-edit.md"}'
        '{"id":"S0016","status":"Draft","tags":[1,"","release",null,{}]}'
        '{"id":"S0017","status":"Draft","tags":[]}'
        '{"id":"S0018","status":"Draft","tags":"release"}'
        '{"id":"S0019","status":"Draft","tags":{"a":1}}'
        '{"id":"S0020","status":"Draft","tags":123}'
        '{"id":"S0021","status":"Draft","tags":null}'
        '{"id":"S0022","status":"Draft","tags":[1,"",null,{}]}'
    )
    [IO.File]::WriteAllText((Join-Path $repo 'PLAN\spec-catalog.jsonl'), (($rows -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

    # Case 1: plain non-release ticket defaults to edit and takes no tokens.
    $v1 = Get-PqTicketVerify -RepoPath $repo -TicketId 'S0001'
    Assert-That ($v1 -ceq 'edit') "S0001 without Verify defaults to edit (got $v1)"
    Assert-That (@(Get-PqVerifyTokens $v1).Count -eq 0) 'edit takes no resource tokens'
    Write-Host 'PASS non-release ticket without Verify defaults to edit'

    # Case 2: explicit declarations and unrecognized explicit value.
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0002') -ceq 'build') 'explicit build -> build'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0003') -ceq 'emulator') 'explicit emulator -> emulator'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0004') -ceq 'device') 'explicit device -> device'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0005') -ceq 'edit') 'explicit edit -> edit'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0006') -ceq 'build') 'explicit unrecognized Verify -> build'
    Write-Host 'PASS explicit Verify levels and unknown explicit fallback'

    # Case 3: release-type tickets without Verify default to build.
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0007') -ceq 'build') 'ledger type=release -> build'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0008') -ceq 'build') 'ledger tags contains release -> build'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0009') -ceq 'build') 'spec header **Type:** release -> build'
    $full = Get-PqLedgerSnapshot -RepoPath $repo
    $single = (Get-PqLedgerSnapshot -RepoPath $repo -OnlyId 'S0014').tickets['S0014']
    $singleFull = $full.tickets['S0014']
    $mixed = (Get-PqLedgerSnapshot -RepoPath $repo -OnlyId 'S0016').tickets['S0016']
    $mixedFull = $full.tickets['S0016']
    $multi = (Get-PqLedgerSnapshot -RepoPath $repo -OnlyId 'S0008').tickets['S0008']
    $multiFull = $full.tickets['S0008']
    Assert-That ($single.tags -is [string] -and $single.tags -ceq 'release') 'PowerShell preserves a single release tag'
    Assert-That ($singleFull.tags -is [string] -and $singleFull.tags -ceq 'release') 'full snapshot preserves a single release tag'
    Assert-That ($mixed.tags -is [string] -and $mixed.tags -ceq 'release' -and $mixedFull.tags -is [string] -and $mixedFull.tags -ceq 'release') 'mixed array with one valid tag matches single-tag representation'
    Assert-That ((@($multi.tags) -join ',') -ceq 'release,store' -and (@($multiFull.tags) -join ',') -ceq 'release,store') 'multiple tags keep their order in both readers'
    Assert-That (@(Get-PqValue $singleFull 'tags' @()).Count -eq 1 -and @(Get-PqValue $singleFull 'tags' @())[0] -ceq 'release') 'queue projection wraps a single tag as a one-element list'
    foreach ($badId in @('S0017', 'S0018', 'S0019', 'S0020', 'S0021', 'S0022')) {
        $bf = $full.tickets[$badId]
        $bo = (Get-PqLedgerSnapshot -RepoPath $repo -OnlyId $badId).tickets[$badId]
        Assert-That ($null -eq $bf.tags -and $null -eq $bo.tags) "$badId empty/malformed tags produce no tags in both readers"
        Assert-That (@(Get-PqValue $bf 'tags' @()).Count -eq 0 -and @(Get-PqValue $bo 'tags' @()).Count -eq 0) "$badId queue projection stays empty"
        Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId $badId) -ceq 'edit') "$badId empty/malformed tags -> edit"
    }
    $reader = Get-PqLedgerRowReader
    Assert-That ($null -ne $reader) 'compiled ledger row reader is available'
    $tickets = @{}
    $next = $reader::Read($rows, 13, $false, $tickets, $null, $null)
    Assert-That ($next -eq $rows.Count -and $tickets['S0014'].tags -ceq $single.tags -and $tickets['S0016'].tags -ceq 'release') 'compiled reader preserves single and mixed single tags without fallback'
    foreach ($badId in @('S0017', 'S0018', 'S0019', 'S0020', 'S0021', 'S0022')) {
        Assert-That ($null -eq $tickets[$badId].tags) "compiled reader produces no tags for $badId"
    }
    $multiTickets = @{}
    $multiNext = $reader::Read($rows, 7, $false, $multiTickets, $null, $null)
    Assert-That ($multiNext -eq $rows.Count -and (@($multiTickets['S0008'].tags) -join ',') -ceq 'release,store') 'compiled reader keeps multiple-tag order without fallback'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0014') -ceq 'build') 'single release tag -> build'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0016') -ceq 'build') 'mixed single release tag -> build'
    Write-Host 'PASS release-type tickets default to build'

    # Case 4: explicit Verify on release-type ticket takes precedence.
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0010') -ceq 'edit') 'release ticket with explicit Verify: edit -> edit'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0011') -ceq 'emulator') 'release ticket with explicit Verify: emulator -> emulator'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0015') -ceq 'edit') 'single release tag with explicit Verify: edit -> edit'
    Write-Host 'PASS explicit Verify overrides release default'

    # Case 5: unknown ticket id and missing spec files.
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S9999') -ceq 'edit') 'unknown ticket -> edit'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0012') -ceq 'edit') 'missing spec on non-release -> edit'
    Assert-That ((Get-PqTicketVerify -RepoPath $repo -TicketId 'S0013') -ceq 'build') 'missing spec on ledger type=release -> build'
    Write-Host 'PASS unknown ticket and missing spec fallbacks'

    # Case 6: resource contention - edit takes no token even at build cap 1, release ticket contends.
    $reg = [ordered]@{ schemaVersion = '1.0'; resources = @{ build = 1; emulator = 1 }; repos = @(@{ key = 'demo'; path = $repo; enabled = $true }) }
    $rRel = Request-PqResources -Registry $reg -RepoKey 'demo' -TicketId 'S0007' -Verify (Get-PqTicketVerify -RepoPath $repo -TicketId 'S0007') -PassId 'p-rel'
    Assert-That ($rRel.ok -and ($rRel.held -join ',') -ceq 'build') 'release ticket acquires build token'
    $rPlain = Request-PqResources -Registry $reg -RepoKey 'demo' -TicketId 'S0001' -Verify (Get-PqTicketVerify -RepoPath $repo -TicketId 'S0001') -PassId 'p-plain'
    Assert-That ($rPlain.ok -and @($rPlain.held).Count -eq 0) 'plain edit ticket succeeds with no token while build cap is full'
    $rRel2 = Request-PqResources -Registry $reg -RepoKey 'demo' -TicketId 'S0014' -Verify (Get-PqTicketVerify -RepoPath $repo -TicketId 'S0014') -PassId 'p-rel2'
    Assert-That (-not $rRel2.ok -and $rRel2.resource -ceq 'build') 'second release ticket waits on build cap 1'
    $null = Remove-PqResources -RepoKey 'demo' -TicketId 'S0007'
    Write-Host 'PASS edit default avoids build token contention while release tickets contend'
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        $resolved = (Resolve-Path -LiteralPath $scratch).Path
        $prefix = $scratchRoot + [IO.Path]::DirectorySeparatorChar
        if ($resolved.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
