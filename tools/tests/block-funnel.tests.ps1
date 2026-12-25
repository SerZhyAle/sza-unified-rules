<#
.SYNOPSIS
    CANONR-0869: the blockers no robot will take and the release funnel, in block-links -Sweep and in pq.

.DESCRIPTION
    Throwaway repositories and a throwaway portfolio root; the real block-links.ps1, pq.ps1 and lib/doctor.ps1 of this
    tree. ra waits on a ticket under a queue-file ticket row (rb), under a queue-file project row (rc), under registry
    hold (rd) and in a disabled project (re); it also waits on a takeable ticket and on a released one under hold,
    which are not reported.

    Cases: the single-repository sweep; the portfolio inbox report over every repository; the pq doctor lines. With
    -AllRepos also the combined sweep (dry and not dry, one child process per repository) and the text and -Json of
    pq inbox and pq status.
#>
[CmdletBinding()]
param([switch] $AllRepos)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$lib = Join-Path $harness 'portfolio\lib'
$links = Join-Path $harness 'spec_catalog\block-links.ps1'
$pq = Join-Path $harness 'portfolio\pq.ps1'

$run = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('block-funnel-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$pf = Join-Path $scratch 'portfolio'
$saved = @{}
foreach ($n in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PORTFOLIO_ROOT') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

# $Tickets maps a ticket id to @(status, statusNote). -> the registry record of the repository.
function New-Repo([string] $Key, [Collections.IDictionary] $Tickets, [bool] $Enabled = $true, [bool] $Hold = $false) {
    $root = Join-Path $scratch $Key
    New-Item -ItemType Directory -Path (Join-Path $root 'PLAN') -Force | Out-Null
    $rows = foreach ($id in $Tickets.Keys) {
        $status, $note = $Tickets[$id]
        [IO.File]::WriteAllText((Join-Path $root "PLAN\${id}_t.md"), "# Spec: $id`n`n**Status:** $status`n")
        @{ id = $id; name = 't'; status = $status; statusNote = $note; priority = 50; created = '2026-01-01'; updated = '2026-01-01'; file = "PLAN/${id}_t.md" } | ConvertTo-Json -Compress
    }
    [IO.File]::WriteAllText((Join-Path $root 'PLAN\spec-catalog.jsonl'), (($rows -join "`n") + "`n"))
    [IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), '{"schema":1}')
    return [pscustomobject]@{ key = $Key; path = $root; enabled = $Enabled; hold = $Hold; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 }
}

try {
    New-Item -ItemType Directory -Path $pf -Force | Out-Null
    $env:SZA_PORTFOLIO_ROOT = $pf; $env:SZA_PROFILE_PATH = $null

    $ra = New-Repo 'ra' ([ordered]@{
            S0001 = @('BlockByOtherTask', 'Blocker: rb:S0001, rc:S0001'); S0002 = @('BlockByOtherTask', 'Blocker: S0001')
            S0003 = @('BlockByOtherTask', 'Blocker: rd:S0001'); S0004 = @('BlockByOtherTask', 'Blocker: re:S0001')
            S0005 = @('BlockByOtherTask', 'Blocker: rb:S0002'); S0006 = @('BlockByOtherTask', 'Blocker: rb:S0003') })
    $rb = New-Repo 'rb' ([ordered]@{ S0001 = @('Draft', ''); S0002 = @('Draft', ''); S0003 = @('Archived', ''); S0004 = @('BlockByOtherTask', 'Blocker: ra:S0001') })
    $rc = New-Repo 'rc' ([ordered]@{ S0001 = @('Draft', '') })
    $rd = New-Repo 'rd' ([ordered]@{ S0001 = @('Draft', '') }) -Hold $true
    $re = New-Repo 're' ([ordered]@{ S0001 = @('Draft', '') }) -Enabled $false
    $registry = [pscustomobject]@{ schemaVersion = '1.0'; repos = @($ra, $rb, $rc, $rd, $re) }
    ConvertTo-Json -InputObject $registry -Depth 4 | Set-Content -LiteralPath (Join-Path $pf 'repos.json')
    "1`nrb:S0002`n`nhold`nrb:S0001`nrb:S0003`nrc`n" | Set-Content -LiteralPath (Join-Path $pf 'PORTFOLIO_QUEUE.md') -NoNewline

    # The most held first, then by ref. rc:S0001 is the second blocker of ra:S0001: a first-blocker walk misses it.
    # rb:S0001 holds ra:S0001, ra:S0002 and rb:S0004; only the two of ra belong to another project.
    $want = @(
        'rb:S0001 (Draft, queue hold) holds 3, 2 in other projects'
        'rc:S0001 (Draft, project under queue hold) holds 3, 3 in other projects'
        'rd:S0001 (Draft, registry hold) holds 1, 1 in other projects'
        're:S0001 (Draft, project disabled) holds 1, 1 in other projects'
    )

    . (Join-Path $lib 'paths.ps1')
    . (Join-Path $lib 'queue-file.ps1')
    . (Join-Path $lib 'health.ps1')
    . (Join-Path $lib 'xrepo.ps1')
    . (Join-Path $lib 'inbox.ps1')
    . (Join-Path $lib 'doctor.ps1')

    function Get-HeldLines([string] $Out) { @($Out -split '\r?\n' | Where-Object { $_ -match '^block-links: HELD ' } | ForEach-Object { $_ -replace '^block-links: HELD ', '' }) -join ';' }
    function Format-Held($List) { @($List | ForEach-Object { "$($_.pair) ($($_.status), $($_.why)) holds $($_.holds), $($_.otherProjects) in other projects" }) -join ';' }

    Run-Case 'block-links -Sweep prints the held blockers and the funnel of each root' {
        $env:SZA_PROJECT_ROOT = $ra.path
        $out = & $links -Sweep -DryRun *>&1 | Out-String
        # One repository: only what waits in ra is counted, so rb:S0004 is not behind rb:S0001.
        $own = 'rb:S0001 (Draft, queue hold) holds 2, 2 in other projects;rc:S0001 (Draft, project under queue hold) holds 2, 2 in other projects;' +
            'rd:S0001 (Draft, registry hold) holds 1, 1 in other projects;re:S0001 (Draft, project disabled) holds 1, 1 in other projects'
        Assert-That ((Get-HeldLines $out) -ceq $own) $out
        Assert-That ($out -match '(?m)^block-links: ROOT rb:S0002 \(Draft\) holds 1, 1 in other projects\r?$') $out
        Assert-That ($out -notmatch 'BLOCKLINKS-GRAPH') $out
        # A repository outside the registry names its tickets without a key: they are not other projects.
        . (Join-Path $harness 'spec_catalog\_block-funnel.ps1')
        $bare = (Get-BlockBehind @{ S0002 = [string[]]@('S0001') })['S0001']
        Assert-That ($bare.holds -eq 1 -and $bare.otherProjects -eq 0) "bare ids: $bare"
    }

    Run-Case 'the inbox report names every held blocker and the funnel of each root' {
        $inbox = Get-PqInboxReport -Registry $registry -QueuePath (Join-Path $pf 'PORTFOLIO_QUEUE.md')
        Assert-That ((Format-Held $inbox.heldBlockers) -ceq ($want -join ';')) (Format-Held $inbox.heldBlockers)
        $root = @($inbox.kinds.chain.roots | Where-Object { $_.pair -ceq 'rb:S0001' })
        Assert-That ($root.Count -eq 1 -and $root[0].otherProjects -eq 2) "root rb:S0001: $($inbox.kinds.chain.roots | ConvertTo-Json -Depth 4)"
    }

    Run-Case 'pq doctor warns once per held blocker' {
        $lines = @(Get-PqDoctorBlockerLines $registry)
        $expected = @($want | ForEach-Object { "WARN blockers - $_" })
        Assert-That (($lines -join ';') -ceq ($expected -join ';')) ($lines -join '; ')
    }

    if ($AllRepos) {
        Run-Case 'the combined sweep counts across repositories, dry and not dry' {
            $env:SZA_PROJECT_ROOT = $ra.path
            foreach ($dry in $true, $false) {
                $out = & $links -Sweep -AllRepos -DryRun:$dry *>&1 | Out-String
                Assert-That ((Get-HeldLines $out) -ceq ($want -join ';')) $out
                Assert-That ($out -notmatch 'BLOCKLINKS-GRAPH') $out
                if ($dry) { Assert-That ($out -match '(?m)^block-links: ROOT rb:S0001 \(Draft\) holds 3, 2 in other projects\r?$') $out }
            }
        }

        Run-Case 'pq inbox and pq status report the same held blockers, text and -Json' {
            $probe = Join-Path $scratch 'probe.ps1'
            Set-Content -LiteralPath $probe -Value @'
param($Pq)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
[ordered]@{
    inboxJson  = (& $Pq inbox -Json 2>$null | Out-String)
    inboxText  = (& $Pq inbox *>&1 | Out-String)
    statusJson = (& $Pq status -Json 2>$null | Out-String)
    statusText = (& $Pq status *>&1 | Out-String)
} | ConvertTo-Json -Compress
'@
            $env:SZA_PROJECT_ROOT = $null
            $r = & pwsh -NoProfile -File $probe $pq | ConvertFrom-Json
            foreach ($json in $r.inboxJson, $r.statusJson) {
                $got = Format-Held ($json | ConvertFrom-Json).heldBlockers
                Assert-That ($got -ceq ($want -join ';')) $got
            }
            foreach ($line in $want) {
                Assert-That ($r.inboxText.Contains("  $line")) "pq inbox lacks '$line':`n$($r.inboxText)"
                Assert-That ($r.statusText.Contains("  $line")) "pq status lacks '$line':`n$($r.statusText)"
            }
            Assert-That ($r.inboxText -match '(?m)^  rb:S0001 .* frees \d+, 2 in other projects\r?$') $r.inboxText
        }
    }

}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ("{0} cases: {1} passed, {2} failed" -f $run, ($run - $failed), $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
