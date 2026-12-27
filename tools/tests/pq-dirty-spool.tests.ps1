#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-1190: unit tests for per-repo dirty spool, CAS mutex, sync mode, and pure-reader SkipPortfolio.
.DESCRIPTION
  Cases:
    1. paths.ps1 dirtyDir and dirtyRepo path kinds and Assert-PqSegment validation
    2. Get-SzaSyncMode precedence (-Sync, SZA_SYNC_MODE) and 'async' default
    3. Resolve-SzaPortfolioDirtyPath registered spool vs unregistered and SZA_SPEC_CATALOG_DIR fallbacks
    4. Write/Read-SzaDirtySpoolEntry schema v1, firstAtUtc preservation, OR-ed flags, blockLinks dedup, UTF-8 no BOM
    5. Get-SzaDirtySpoolEntries empty-dir fast path, sorting, tmp ignore, higher-schema and corrupt quarantine
    6. Remove-SzaDirtySpoolEntryIfMatch CAS delete protection on seq and nonce
    7. Per-repo mutex Sza-Dirty-<sha256> blocking exclusion and concurrent zero-lost-update writes
    8. Pure ledger readers pass -SkipPortfolio and keep PORTFOLIO_QUEUE.md untouched (static + live)
  Uses an isolated scratch directory under the system temp folder and restores environment variables.
  Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$Harness = Join-Path $SourceRoot 'tools\harness'
$PathsLib = Join-Path $Harness 'portfolio\lib\paths.ps1'
$SyncDirtyLib = Join-Path $Harness 'spec_catalog\_sync-dirty.ps1'
$SpecCatDir = Join-Path $Harness 'spec_catalog'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Assert-Throws([scriptblock] $Body, [string] $Pattern, [string] $What) {
    $threw = $false
    $msg = ''
    try { & $Body | Out-Null }
    catch { $threw = $true; $msg = $_.Exception.Message }
    if (-not $threw) { throw "$What - expected exception matching '$Pattern', but nothing threw" }
    if ($Pattern -and $msg -notmatch $Pattern) { throw "$What - expected exception matching '$Pattern', got '$msg'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    $csw = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:passed++; $csw.Stop(); Write-Host "PASS ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Green }
    catch { $script:failed++; $csw.Stop(); Write-Host "FAIL ($($csw.ElapsedMilliseconds) ms)" -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-dirty-spool-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedEnv = @{}
$envKeys = @(
    'SZA_PROJECT_ROOT', 'SZA_PORTFOLIO_ROOT', 'SZA_HARNESS_ROOT',
    'SZA_SPEC_CATALOG_DIR', 'SZA_SYNC_MODE', 'SZA_SKIP_RELEASE_QUEUE',
    'SZA_PQ_NO_PROJECTION', 'SZA_PQ_IN_SYNC', 'SZA_DEFER_OVERVIEW',
    'SZA_DEFER_LOCAL_QUEUE', 'SZA_CMD_TIMINGS_PATH'
)
foreach ($ek in $envKeys) { $savedEnv[$ek] = [Environment]::GetEnvironmentVariable($ek) }

try {
    $pqRoot = Join-Path $scratch 'portfolio'
    $repoA = Join-Path $scratch 'proj-a'
    $repoUnreg = Join-Path $scratch 'proj-unreg'
    $altCat = Join-Path $scratch 'alt-catalog'
    [void][IO.Directory]::CreateDirectory($pqRoot)
    [void][IO.Directory]::CreateDirectory($repoA)
    [void][IO.Directory]::CreateDirectory($repoUnreg)
    [void][IO.Directory]::CreateDirectory($altCat)

    Write-Utf8 (Join-Path $pqRoot 'repos.json') ([ordered]@{
        schemaVersion = '1.0'
        repos         = @([ordered]@{
            key = 'proj-a'; path = $repoA; enabled = $true; rank = 1
            maxWorkers = 1; permissionMode = 'bypassPermissions'
        })
    } | ConvertTo-Json -Depth 5)
    $pqQueuePath = Join-Path $pqRoot 'PORTFOLIO_QUEUE.md'
    $initialQueue = "1`r`nproj-a:S0001_sample  26-12-26 10:00  Draft`r`n"
    Write-Utf8 $pqQueuePath $initialQueue

    Write-Utf8 (Join-Path $repoA '.sza-profile.json') (@{
        version     = '1'
        projectName = 'proj-a'
        envPrefix   = 'SZA'
        paths       = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
        grammar     = @{ specFilePattern = '^PLAN/(DONE/)?S\d{4}_(?!spec_)'; ticketIdPattern = '^S\d{4}$' }
        probes      = @{ enabled = $false; sourceRoots = @() }
    } | ConvertTo-Json -Depth 5)
    Write-Utf8 (Join-Path $repoA 'PLAN\S0001_sample.md') "# S0001_sample`n`n**Status:** Draft`n**Created:** 2026-12-26`n**Complexity:** 20 - test`n`n## 0. Owner request (verbatim)`n`ntest item`n"
    Write-Utf8 (Join-Path $repoA 'PLAN\spec-catalog.jsonl') (([ordered]@{
        id = 'S0001'; name = 'sample'; status = 'Draft'; priority = 50
        file = 'PLAN/S0001_sample.md'; created = '2026-12-26'; updated = '2026-12-26 10:00'
    } | ConvertTo-Json -Compress) + "`n")
    Write-Utf8 (Join-Path $repoA 'PLAN\spec-catalog-archive.jsonl') ''

    [Environment]::SetEnvironmentVariable('SZA_PORTFOLIO_ROOT', $pqRoot)
    [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $repoA)
    [Environment]::SetEnvironmentVariable('SZA_HARNESS_ROOT', $Harness)
    [Environment]::SetEnvironmentVariable('SZA_SPEC_CATALOG_DIR', $null)
    [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', $null)
    [Environment]::SetEnvironmentVariable('SZA_CMD_TIMINGS_PATH', (Join-Path $pqRoot 'cmd-timings.jsonl'))

    . (Join-Path $Harness '_profile.ps1')
    . $PathsLib
    . $SyncDirtyLib

    Run-Case 'paths.ps1 dirtyDir and dirtyRepo kinds and segment validation' {
        Assert-Equal (Get-PqPath -Kind dirtyDir) (Join-Path $pqRoot 'run\dirty') 'dirtyDir path'
        Assert-Equal (Get-PqPath -Kind dirtyRepo -Repo 'proj-a') (Join-Path $pqRoot 'run\dirty\proj-a.json') 'dirtyRepo path'
        foreach ($bad in @('', '../escape', 'a/b', 'a\b')) {
            Assert-Throws { Get-PqPath -Kind dirtyRepo -Repo $bad } 'PqPathArgumentInvalid' "bad Repo '$bad'"
        }
    }

    Run-Case 'Get-SzaSyncMode precedence and async default' {
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', $null)
        Assert-Equal (Get-SzaSyncMode) 'async' 'unset defaults to async'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', 'async')
        Assert-Equal (Get-SzaSyncMode) 'async' 'SZA_SYNC_MODE=async'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', ' ASYNC ')
        Assert-Equal (Get-SzaSyncMode) 'async' 'SZA_SYNC_MODE trimmed case-insensitive async'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', 'sync')
        Assert-Equal (Get-SzaSyncMode) 'sync' 'SZA_SYNC_MODE=sync'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', 'async')
        Assert-Equal (Get-SzaSyncMode -Sync) 'sync' '-Sync overrides SZA_SYNC_MODE=async'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', 'bogus')
        Assert-Equal (Get-SzaSyncMode) 'async' 'invalid SZA_SYNC_MODE falls back to async'
        [Environment]::SetEnvironmentVariable('SZA_SYNC_MODE', $null)
    }

    Run-Case 'Resolve-SzaPortfolioDirtyPath registered vs unregistered and SZA_SPEC_CATALOG_DIR' {
        $reg = Resolve-SzaPortfolioDirtyPath -ProjectRoot $repoA -PortfolioRoot $pqRoot -Detailed
        Assert-That $reg.IsSpool 'registered repo uses spool'
        Assert-Equal $reg.Repo 'proj-a' 'registered repo key'
        Assert-Equal $reg.Path (Join-Path $pqRoot 'run\dirty\proj-a.json') 'registered spool path'

        $unreg = Resolve-SzaPortfolioDirtyPath -ProjectRoot $repoUnreg -PortfolioRoot $pqRoot -Detailed
        Assert-That (-not $unreg.IsSpool) 'unregistered repo uses fallback'
        Assert-Equal $unreg.Path (Join-Path $repoUnreg 'temp\sza-overview-dirty.json') 'unregistered fallback path'

        [Environment]::SetEnvironmentVariable('SZA_SPEC_CATALOG_DIR', $altCat)
        try {
            $alt = Resolve-SzaPortfolioDirtyPath -ProjectRoot $repoA -PortfolioRoot $pqRoot -Detailed
            Assert-That (-not $alt.IsSpool) 'SPEC_CATALOG_DIR sandbox uses fallback'
            Assert-Equal $alt.Path (Join-Path $altCat '.sza-overview-dirty.json') 'SPEC_CATALOG_DIR fallback path'
        } finally {
            [Environment]::SetEnvironmentVariable('SZA_SPEC_CATALOG_DIR', $null)
        }
    }

    Run-Case 'Write/Read schema v1, firstAtUtc, OR-ed flags, blockLinks dedup, UTF-8 no BOM' {
        $spoolPath = Join-Path $pqRoot 'run\dirty\proj-a.json'
        $w1 = Write-SzaDirtySpoolEntry -Path $spoolPath -Repo 'proj-a' -RepoRoot $repoA `
            -NeedsPortfolio $true -BlockLinks @(
                @{ id = 'S0001'; op = 'link'; oldStatus = 'Draft'; newStatus = 'Approved'; noteChanged = $false }
            )
        Assert-Equal $w1.schema 1 'w1 schema'
        Assert-Equal $w1.seq 1 'w1 seq'
        Assert-That (-not [string]::IsNullOrWhiteSpace($w1.nonce)) 'w1 nonce present'
        Assert-Equal $w1.firstAtUtc $w1.updatedAtUtc 'w1 firstAtUtc == updatedAtUtc'

        $bytes = [IO.File]::ReadAllBytes($spoolPath)
        Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'UTF-8 without BOM'
        $raw1 = [Text.Encoding]::UTF8.GetString($bytes)
        Assert-That ($raw1 -match '"blockLinks":\[\{') "single blockLink serialized as JSON array: $raw1"

        Start-Sleep -Milliseconds 20
        $w2 = Write-SzaDirtySpoolEntry -Path $spoolPath -Repo 'proj-a' -RepoRoot $repoA `
            -NeedsLocal $true -NeedsArrange $true -BlockLinks @(
                @{ id = 'S0001'; op = 'link'; oldStatus = 'Approved'; newStatus = 'BlockByOtherTask'; noteChanged = $true },
                @{ id = 'S0001'; op = 'release'; oldStatus = 'In Progress'; newStatus = 'Verified'; noteChanged = $false }
            )
        Assert-Equal $w2.seq 2 'w2 seq incremented'
        Assert-That ($w2.nonce -cne $w1.nonce) 'w2 nonce rotated'
        Assert-Equal $w2.firstAtUtc $w1.firstAtUtc 'w2 preserved firstAtUtc'
        Assert-That ([string]::CompareOrdinal($w2.updatedAtUtc, $w2.firstAtUtc) -ge 0) 'w2 updatedAtUtc >= firstAtUtc'
        Assert-That ($w2.needsLocal -and $w2.needsPortfolio -and $w2.needsArrange) 'flags OR-ed across writes'

        $r2 = Read-SzaDirtySpoolEntry -Path $spoolPath
        Assert-That ($null -ne $r2 -and $r2.ok) 'read v1 ok'
        Assert-Equal $r2.blockLinks.Count 2 'blockLinks deduplicated by (id, op)'
        $linkItem = $r2.blockLinks | Where-Object { $_.id -ceq 'S0001' -and $_.op -ceq 'link' } | Select-Object -First 1
        Assert-Equal $linkItem.oldStatus 'Draft' 'link kept first oldStatus'
        Assert-Equal $linkItem.newStatus 'BlockByOtherTask' 'link took latest newStatus'
        Assert-That ([bool]$linkItem.noteChanged) 'link OR-ed noteChanged'
        $relItem = $r2.blockLinks | Where-Object { $_.id -ceq 'S0001' -and $_.op -ceq 'release' } | Select-Object -First 1
        Assert-Equal $relItem.newStatus 'Verified' 'release entry preserved'

        Assert-Throws {
            Write-SzaDirtySpoolEntry -Path $spoolPath -Repo 'proj-a' -BlockLinks @(@{ id = 'S0001'; op = 'invalid' })
        } 'SzaDirtyBlockLinkInvalid' 'invalid blockLink op rejected'

        # CANONR-1228: a wrapped list is unrolled; an empty one queues no link.
        $wrapPath = Join-Path $pqRoot 'run\dirty\proj-wrap.json'
        $e1 = Write-SzaDirtySpoolEntry -Path $wrapPath -Repo 'proj-wrap' -BlockLinks ([object[]](, @()))
        Assert-Equal $e1.blockLinks.Count 0 'empty wrapped list queues no link'
        $e2 = Write-SzaDirtySpoolEntry -Path $wrapPath -Repo 'proj-wrap' -BlockLinks ([object[]](, @(@{ id = 'S0002'; op = 'release' })))
        Assert-Equal $e2.blockLinks.Count 1 'wrapped link accepted'
    }

    Run-Case 'Get-SzaDirtySpoolEntries fast path, sorting, tmp ignore, schema>1 and corrupt quarantine' {
        $emptyRoot = Join-Path $scratch 'empty-pq'
        [void][IO.Directory]::CreateDirectory($emptyRoot)
        $missing = Get-SzaDirtySpoolEntries -PortfolioRoot $emptyRoot
        Assert-Equal $missing.Count 0 'missing dirty dir returns empty'

        $emptyDirtyDir = Join-Path $emptyRoot 'run\dirty'
        [void][IO.Directory]::CreateDirectory($emptyDirtyDir)
        $null = Get-SzaDirtySpoolEntries -PortfolioRoot $emptyRoot
        $sw = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt 20; $i++) {
            $res = Get-SzaDirtySpoolEntries -PortfolioRoot $emptyRoot
            if ($res.Count -ne 0) { throw 'expected empty array' }
        }
        $sw.Stop()
        $avgMs = $sw.Elapsed.TotalMilliseconds / 20.0
        Assert-That ($avgMs -lt 1.0) ("empty-dir fast path avg {0:N3} ms >= 1.0 ms" -f $avgMs)

        $multiRoot = Join-Path $scratch 'multi-pq'
        $multiDir = Join-Path $multiRoot 'run\dirty'
        [void][IO.Directory]::CreateDirectory($multiDir)
        $null = Write-SzaDirtySpoolEntry -Path (Join-Path $multiDir 'zeta.json') -Repo 'zeta' -NeedsPortfolio $true
        $null = Write-SzaDirtySpoolEntry -Path (Join-Path $multiDir 'alpha.json') -Repo 'alpha' -NeedsPortfolio $true
        Write-Utf8 (Join-Path $multiDir 'ignored.json.tmp-123') '{partial'
        $v2Path = Join-Path $multiDir 'future.json'
        $v2Raw = '{"schema":2,"repo":"future","seq":9}'
        Write-Utf8 $v2Path $v2Raw
        $corruptPath = Join-Path $multiDir 'broken.json'
        $corruptRaw = '{ not valid json'
        Write-Utf8 $corruptPath $corruptRaw

        $entries = Get-SzaDirtySpoolEntries -PortfolioRoot $multiRoot -QuarantineCorrupt
        Assert-Equal $entries.Count 4 '4 .json files enumerated (tmp ignored)'
        Assert-Equal $entries[0].repo 'alpha' 'sorted 0'
        Assert-Equal $entries[1].repo 'broken' 'sorted 1'
        Assert-Equal $entries[2].repo 'future' 'sorted 2'
        Assert-Equal $entries[3].repo 'zeta' 'sorted 3'

        Assert-That (-not $entries[2].ok) 'schema 2 not ok'
        Assert-Equal $entries[2].status 'unsupported-schema' 'schema 2 status'
        Assert-That ([IO.File]::Exists($v2Path)) 'schema 2 left untouched on disk'
        Assert-Throws {
            Write-SzaDirtySpoolEntry -Path $v2Path -Repo 'future' -NeedsPortfolio $true
        } 'Unsupported dirty spool schema 2' 'write refuses to overwrite schema 2'
        Assert-Equal ([IO.File]::ReadAllText($v2Path)) $v2Raw 'schema 2 bytes unchanged'

        Assert-That (-not $entries[1].ok) 'corrupt not ok'
        Assert-Equal $entries[1].status 'corrupt' 'corrupt status'
        Assert-That ([bool]$entries[1].needsPortfolio) 'corrupt triggers needsPortfolio'
        Assert-That (-not [IO.File]::Exists($corruptPath)) 'corrupt original moved aside'
        Assert-That (-not [string]::IsNullOrWhiteSpace($entries[1].movedTo) -and [IO.File]::Exists($entries[1].movedTo)) 'corrupt quarantine file exists'
        Assert-Equal ([IO.File]::ReadAllText($entries[1].movedTo)) $corruptRaw 'quarantined bytes preserved'
    }

    Run-Case 'Remove-SzaDirtySpoolEntryIfMatch CAS delete protection' {
        $casPath = Join-Path $pqRoot 'run\dirty\cas-repo.json'
        $snap = Write-SzaDirtySpoolEntry -Path $casPath -Repo 'cas-repo' -NeedsPortfolio $true
        Assert-That (-not (Remove-SzaDirtySpoolEntryIfMatch -Path $casPath -Seq ($snap.seq + 1) -Nonce $snap.nonce)) 'wrong seq refused'
        Assert-That (-not (Remove-SzaDirtySpoolEntryIfMatch -Path $casPath -Seq $snap.seq -Nonce ([guid]::NewGuid().ToString()))) 'wrong nonce refused'
        Assert-That ([IO.File]::Exists($casPath)) 'file retained after failed CAS'

        $newer = Write-SzaDirtySpoolEntry -Path $casPath -Repo 'cas-repo' -NeedsArrange $true
        Assert-That (-not (Remove-SzaDirtySpoolEntryIfMatch -Path $casPath -Seq $snap.seq -Nonce $snap.nonce)) 'stale snapshot refused after concurrent write'
        Assert-That ([IO.File]::Exists($casPath)) 'newer write survived stale CAS'

        Assert-That (Remove-SzaDirtySpoolEntryIfMatch -Path $casPath -Seq $newer.seq -Nonce $newer.nonce) 'matching CAS deleted file'
        Assert-That (-not [IO.File]::Exists($casPath)) 'file removed after matching CAS'
        Assert-That (-not (Remove-SzaDirtySpoolEntryIfMatch -Path $casPath -Seq $newer.seq -Nonce $newer.nonce)) 'missing file delete returns false'
    }

    Run-Case 'per-repo mutex Sza-Dirty-<sha256> blocks contention and prevents lost updates' {
        $mtxPath = Join-Path $pqRoot 'run\dirty\mtx-repo.json'
        $null = Write-SzaDirtySpoolEntry -Path $mtxPath -Repo 'mtx-repo' -NeedsPortfolio $true
        $mutexName = Get-SzaDirtyMutexName -Path $mtxPath
        Assert-That ($mutexName -match '^Sza-Dirty-[0-9a-f]{64}$') "mutex name shape: $mutexName"

        $held = [Threading.ManualResetEventSlim]::new($false)
        $holder = [PowerShell]::Create()
        $holder.AddScript({
            param($Name, $Ready)
            $m = [Threading.Mutex]::new($false, $Name)
            $got = $m.WaitOne(5000)
            try {
                $Ready.Set()
                Start-Sleep -Milliseconds 160
            } finally {
                if ($got) { $m.ReleaseMutex() }
                $m.Dispose()
            }
        }).AddArgument($mutexName).AddArgument($held) | Out-Null
        $hAsync = $holder.BeginInvoke()
        try {
            Assert-That ($held.Wait(5000)) 'background holder acquired mutex'
            $wsw = [Diagnostics.Stopwatch]::StartNew()
            $afterHold = Write-SzaDirtySpoolEntry -Path $mtxPath -Repo 'mtx-repo' -NeedsArrange $true
            $wsw.Stop()
            Assert-That ($wsw.ElapsedMilliseconds -ge 100) "write waited for held mutex ($($wsw.ElapsedMilliseconds) ms)"
            Assert-Equal $afterHold.seq 2 'seq after held mutex release'
        } finally {
            $holder.EndInvoke($hAsync)
            $holder.Dispose()
            $held.Dispose()
        }

        $writers = @()
        for ($w = 0; $w -lt 2; $w++) {
            $ps = [PowerShell]::Create()
            $ps.AddScript({
                param($LibPath, $TargetPath)
                Set-StrictMode -Version Latest
                $ErrorActionPreference = 'Stop'
                . $LibPath
                for ($i = 0; $i -lt 3; $i++) {
                    $null = Write-SzaDirtySpoolEntry -Path $TargetPath -Repo 'mtx-repo' -NeedsPortfolio $true
                }
            }).AddArgument($SyncDirtyLib).AddArgument($mtxPath) | Out-Null
            $writers += [pscustomobject]@{ Ps = $ps; Handle = $ps.BeginInvoke() }
        }
        foreach ($wr in $writers) {
            try {
                $wr.Ps.EndInvoke($wr.Handle)
                if ($wr.Ps.Streams.Error.Count -gt 0) {
                    throw "writer error: $($wr.Ps.Streams.Error[0].Exception.Message)"
                }
            } finally {
                $wr.Ps.Dispose()
            }
        }
        $final = Read-SzaDirtySpoolEntry -Path $mtxPath
        Assert-Equal $final.seq 8 '2 + 2*3 concurrent writes produced zero lost updates'
    }

    Run-Case 'pure ledger readers pass -SkipPortfolio and leave PORTFOLIO_QUEUE.md untouched' {
        foreach ($name in @('select.ps1', 'search.ps1', 'stats.ps1', 'spec-preamble.ps1', 'preview.ps1')) {
            $text = [IO.File]::ReadAllText((Join-Path $SpecCatDir $name))
            Assert-That ($text -match 'Repair-PendingOverviewRefresh[^\r\n]*-SkipPortfolio') "$name passes -SkipPortfolio"
        }
        $driftText = [IO.File]::ReadAllText((Join-Path $SpecCatDir 'drift-check.ps1'))
        Assert-That ($driftText -notmatch 'Repair-PendingOverviewRefresh') 'drift-check.ps1 has no Repair-PendingOverviewRefresh'
        Assert-That ($driftText -notmatch 'Sync-PortfolioProjection') 'drift-check.ps1 has no Sync-PortfolioProjection'

        $markerPath = Join-Path $repoA 'temp\sza-overview-dirty.json'
        Write-Utf8 $markerPath ([ordered]@{
            schema         = 1
            repoRoot       = $repoA
            reason         = 'test-dirty'
            updatedAt      = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            needsLocal     = $false
            needsPortfolio = $true
        } | ConvertTo-Json -Compress)

        $cases = @(
            @{ Name = 'select'; Script = (Join-Path $SpecCatDir 'select.ps1'); Args = @{ Id = 'S0001'; Format = 'json' } },
            @{ Name = 'search'; Script = (Join-Path $SpecCatDir 'search.ps1'); Args = @{ Query = 'sample'; Format = 'json' } },
            @{ Name = 'stats'; Script = (Join-Path $SpecCatDir 'stats.ps1'); Args = @{ Format = 'json' } },
            @{ Name = 'spec-preamble'; Script = (Join-Path $SpecCatDir 'spec-preamble.ps1'); Args = @{ Id = 'S0001'; NoLease = $true; NoDrift = $true; Json = $true } },
            @{ Name = 'preview'; Script = (Join-Path $SpecCatDir 'preview.ps1'); Args = @{ Id = 'S0001'; Format = 'json' } },
            @{ Name = 'drift-check'; Script = (Join-Path $SpecCatDir 'drift-check.ps1'); Args = @{ Id = 'S0001'; Format = 'json' } }
        )
        foreach ($c in $cases) {
            $global:LASTEXITCODE = 0
            $sArgs = $c.Args
            $out = @(& { Set-StrictMode -Off; & $c.Script @sArgs } | ForEach-Object { "$_" }) -join "`n"
            Assert-Equal $LASTEXITCODE 0 "$($c.Name) exit code"
            $parsed = $out | ConvertFrom-Json -ErrorAction Stop
            Assert-That ($null -ne $parsed) "$($c.Name) returned valid JSON"
        }

        Assert-Equal ([IO.File]::ReadAllText($pqQueuePath)) $initialQueue 'PORTFOLIO_QUEUE.md untouched'
        Assert-That ([IO.File]::Exists($markerPath)) 'dirty marker still present'
        $mkAfter = [IO.File]::ReadAllText($markerPath) | ConvertFrom-Json
        Assert-That ([bool]$mkAfter.needsPortfolio) 'needsPortfolio remained true'
    }
} finally {
    foreach ($ek in $envKeys) { [Environment]::SetEnvironmentVariable($ek, $savedEnv[$ek]) }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "SUMMARY: $passed/$run passed"
exit $(if ($failed -eq 0) { 0 } else { 1 })
