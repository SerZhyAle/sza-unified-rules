<#
    CANONR-1282 (TASK-FLOW 0.91 section 66, EVENTS.md section 28):
    with-build-permit.ps1 holds a `build` resource token only while one command runs.
    Cases, over a scratch SZA_PORTFOLIO_ROOT:
      1. claims the `build` token with the owner PID and procStart before running the command,
         releases it after exit 0, and emits valid resource.acquire + resource.release events;
      2. passes through a non-zero exit code from the wrapped command and still releases the token;
      3. without SZA_PQ_PERMIT_* identity variables, runs the command with no token and no event log;
      4. when a live `build` token of the same repo and id already exists on disk (dispatcher reservation),
         runs the command without claiming, releasing, or emitting acquire/release events;
      5. when live tokens reach resources.build, waits up to -WaitSec, emits resource.wait, leaves the
         holder's token untouched, does not run the command, and exits 3 with a named reason;
      6. clears a stale `build` token of a dead owner before claiming at cap 1 and records stale release;
      7. CLI invocation via `pwsh -NoProfile -File` passes through `pwsh -Command` without parameter collision;
      8. wrapped command stdout and exit code both pass through (no-identity and with-identity paths).
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$wrapper = Join-Path $repoRoot 'tools\harness\portfolio\with-build-permit.ps1'
$lib = Join-Path $repoRoot 'tools\harness\portfolio\lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')

$scratchRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$scratch = Join-Path $scratchRoot ('pq-build-permit-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)

$envNames = @(
    'SZA_PORTFOLIO_ROOT',
    'SZA_PQ_PERMIT_OWNER_PID',
    'SZA_PQ_PERMIT_REPO',
    'SZA_PQ_PERMIT_ID',
    'SZA_PQ_PERMIT_PASS'
)
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL $Message" }
}

function Set-PermitEnv([string]$Root, [string]$OwnerPid, [string]$Repo, [string]$Id, [string]$Pass) {
    $env:SZA_PORTFOLIO_ROOT = $Root
    $env:SZA_PQ_PERMIT_OWNER_PID = $OwnerPid
    $env:SZA_PQ_PERMIT_REPO = $Repo
    $env:SZA_PQ_PERMIT_ID = $Id
    $env:SZA_PQ_PERMIT_PASS = $Pass
}

function Clear-PermitEnv {
    foreach ($n in @('SZA_PQ_PERMIT_OWNER_PID', 'SZA_PQ_PERMIT_REPO', 'SZA_PQ_PERMIT_ID', 'SZA_PQ_PERMIT_PASS')) {
        Remove-Item -LiteralPath "Env:\$n" -ErrorAction Ignore
    }
}

function Read-AllEvents([string]$Root) {
    $logDir = Join-Path $Root 'log'
    if (-not [IO.Directory]::Exists($logDir)) { return @() }
    $out = [Collections.Generic.List[object]]::new()
    foreach ($f in @(Get-ChildItem -LiteralPath $logDir -Filter 'events-*.jsonl' -File | Sort-Object Name)) {
        $day = Read-PqDay -Path $f.FullName
        Assert-That ($day.bad -eq 0) "event file $($f.Name) has zero bad lines (got $($day.bad))"
        Assert-That ($day.unsupported -eq 0) "event file $($f.Name) has zero unsupported lines"
        foreach ($ev in @($day.events)) {
            $codes = @(Test-PqEnvelope -Line $ev)
            Assert-That ($codes.Count -eq 0) "event envelope valid ($($codes -join ','))"
            $out.Add($ev)
        }
    }
    return @($out)
}

function Write-CaseRegistry([string]$Root, [int]$BuildCap) {
    [void][IO.Directory]::CreateDirectory($Root)
    $json = @{ schemaVersion = '1.0'; resources = @{ build = $BuildCap; emulator = 1 }; repos = @() } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $Root 'repos.json'), $json, [Text.UTF8Encoding]::new($false))
}

function Write-TokenFile([string]$Root, [string]$Repo, [string]$Id, [int]$TokenPid, [string]$ProcStart, [string]$Pass) {
    $dir = Join-Path (Join-Path $Root 'resources') 'build'
    [void][IO.Directory]::CreateDirectory($dir)
    $path = Join-Path $dir "${Repo}__${Id}.json"
    $obj = [ordered]@{
        token     = 'build'
        repo      = $Repo
        id        = $Id
        pid       = $TokenPid
        procStart = $ProcStart
        pass      = $Pass
        at        = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    }
    [IO.File]::WriteAllText($path, ($obj | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    return $path
}

function New-ProbeScript([string]$Name, [string]$Body) {
    $p = Join-Path $scratch $Name
    [IO.File]::WriteAllText($p, $Body, [Text.UTF8Encoding]::new($false))
    return $p
}

try {
    $ownStart = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')

    # Case 1: claim, run, release, exit 0, acquire + release events
    $r1 = Join-Path $scratch 'c1'
    Write-CaseRegistry -Root $r1 -BuildCap 2
    $snap1 = Join-Path $scratch 'c1-seen.json'
    $tok1 = Join-Path $r1 'resources\build\demo__T101.json'
    $probe1 = New-ProbeScript 'probe1.ps1' @"
if (Test-Path -LiteralPath '$tok1') {
    Copy-Item -LiteralPath '$tok1' -Destination '$snap1' -Force
}
exit 0
"@
    Set-PermitEnv -Root $r1 -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T101' -Pass 'run1.1'
    & $wrapper -WaitSec 2 -- $probe1
    $code1 = $LASTEXITCODE
    Assert-That ($code1 -eq 0) "case 1 exit 0 (got $code1)"
    Assert-That (Test-Path -LiteralPath $snap1) 'case 1 token existed while command ran'
    $seen1 = Get-Content -LiteralPath $snap1 -Raw | ConvertFrom-Json -DateKind String
    Assert-That ($seen1.token -ceq 'build' -and $seen1.repo -ceq 'demo' -and $seen1.id -ceq 'T101') 'case 1 token identity fields match'
    Assert-That ([int]$seen1.pid -eq $PID -and $seen1.procStart -ceq $ownStart -and $seen1.pass -ceq 'run1.1') 'case 1 token records owner pid, procStart, pass'
    Assert-That (-not (Test-Path -LiteralPath $tok1)) 'case 1 token released after command'
    $ev1 = @(Read-AllEvents -Root $r1)
    Assert-That ($ev1.Count -eq 2) "case 1 emitted 2 events (got $($ev1.Count))"
    Assert-That ($ev1[0].ev -ceq 'resource.acquire' -and $ev1[0].repo -ceq 'demo' -and $ev1[0].id -ceq 'T101' -and $ev1[0].pass -ceq 'run1.1' -and $ev1[0].run -ceq 'run1' -and $ev1[0].d.held -eq 1 -and $ev1[0].d.cap -eq 2) 'case 1 resource.acquire payload'
    Assert-That ($ev1[1].ev -ceq 'resource.release' -and $ev1[1].repo -ceq 'demo' -and $ev1[1].id -ceq 'T101' -and $ev1[1].pass -ceq 'run1.1' -and $ev1[1].d.held -eq 0 -and $ev1[1].d.cap -eq 2) 'case 1 resource.release payload'
    Write-Host 'PASS case 1 claim, run, release, acquire/release events'

    # Case 2: non-zero exit code passed through, token still released
    $r2 = Join-Path $scratch 'c2'
    Write-CaseRegistry -Root $r2 -BuildCap 1
    $tok2 = Join-Path $r2 'resources\build\demo__T102.json'
    $probe2 = New-ProbeScript 'probe2.ps1' 'exit 7'
    Set-PermitEnv -Root $r2 -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T102' -Pass 'run2.3'
    & $wrapper -WaitSec 2 -- $probe2
    $code2 = $LASTEXITCODE
    Assert-That ($code2 -eq 7) "case 2 exit code 7 passed through (got $code2)"
    Assert-That (-not (Test-Path -LiteralPath $tok2)) 'case 2 token released after failure'
    $ev2 = @(Read-AllEvents -Root $r2)
    Assert-That (@($ev2 | Where-Object { $_.ev -ceq 'resource.release' }).Count -eq 1) 'case 2 resource.release written'
    Write-Host 'PASS case 2 non-zero exit code passed through and token released'

    # Case 3: without identity env vars, runs with no token and no event log
    $r3 = Join-Path $scratch 'c3'
    $env:SZA_PORTFOLIO_ROOT = $r3
    Clear-PermitEnv
    $probe3 = New-ProbeScript 'probe3.ps1' 'exit 5'
    & $wrapper -WaitSec 2 -- $probe3
    $code3 = $LASTEXITCODE
    Assert-That ($code3 -eq 5) "case 3 exit code 5 passed through (got $code3)"
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $r3 'resources'))) 'case 3 no resources dir created'
    Assert-That (-not (Test-Path -LiteralPath (Join-Path $r3 'log'))) 'case 3 no log dir created'
    Write-Host 'PASS case 3 no identity env vars runs without token'

    # Case 4: live dispatcher token of same repo and id already on disk -> pass-through
    $r4 = Join-Path $scratch 'c4'
    Write-CaseRegistry -Root $r4 -BuildCap 1
    $tok4 = Write-TokenFile -Root $r4 -Repo 'demo' -Id 'T104' -TokenPid $PID -ProcStart $ownStart -Pass 'dispatcher-pass'
    $probe4 = New-ProbeScript 'probe4.ps1' 'exit 4'
    Set-PermitEnv -Root $r4 -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T104' -Pass 'wrap.1'
    & $wrapper -WaitSec 0 -- $probe4
    $code4 = $LASTEXITCODE
    Assert-That ($code4 -eq 4) "case 4 exit code 4 passed through (got $code4)"
    Assert-That (Test-Path -LiteralPath $tok4) 'case 4 dispatcher token kept on disk'
    $after4 = Get-Content -LiteralPath $tok4 -Raw | ConvertFrom-Json -DateKind String
    Assert-That ($after4.pass -ceq 'dispatcher-pass') 'case 4 dispatcher token untouched'
    $ev4 = @(Read-AllEvents -Root $r4)
    Assert-That ($ev4.Count -eq 0) "case 4 emitted no acquire/release events (got $($ev4.Count))"
    Write-Host 'PASS case 4 live dispatcher token pass-through'

    # Case 5: full cap -> wait expires, emits resource.wait, exits 3, command not run
    $r5 = Join-Path $scratch 'c5'
    Write-CaseRegistry -Root $r5 -BuildCap 1
    $otherTok5 = Write-TokenFile -Root $r5 -Repo 'other' -Id 'T999' -TokenPid $PID -ProcStart $ownStart -Pass 'other.1'
    $marker5 = Join-Path $scratch 'c5-ran.flag'
    $probe5 = New-ProbeScript 'probe5.ps1' "Set-Content -LiteralPath '$marker5' -Value 'ran'; exit 0"
    Set-PermitEnv -Root $r5 -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T105' -Pass 'run5.1'
    $pwshExe = (Get-Process -Id $PID).Path
    $psi5 = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-File', $wrapper, '-WaitSec', '0', '--', $probe5)) { $psi5.ArgumentList.Add($a) }
    $psi5.UseShellExecute = $false
    $psi5.RedirectStandardError = $true
    $psi5.RedirectStandardOutput = $true
    $proc5 = [Diagnostics.Process]::Start($psi5)
    $err5 = $proc5.StandardError.ReadToEnd()
    $null = $proc5.StandardOutput.ReadToEnd()
    $null = $proc5.WaitForExit(10000)
    $code5 = $proc5.ExitCode
    $proc5.Dispose()
    Assert-That ($code5 -eq 3) "case 5 exit 3 at full cap (got $code5, stderr: $err5)"
    Assert-That ($err5 -match 'build permit') "case 5 stderr names reason (got: $err5)"
    Assert-That (-not (Test-Path -LiteralPath $marker5)) 'case 5 wrapped command did not run'
    Assert-That (Test-Path -LiteralPath $otherTok5) 'case 5 other holder token untouched'
    $ev5 = @(Read-AllEvents -Root $r5)
    Assert-That ($ev5.Count -eq 1 -and $ev5[0].ev -ceq 'resource.wait' -and $ev5[0].d.held -eq 1 -and $ev5[0].d.cap -eq 1) 'case 5 resource.wait event recorded'
    Write-Host 'PASS case 5 full cap waits and exits 3 with named reason'

    # Case 6: stale token cleared before claim at cap 1
    $r6 = Join-Path $scratch 'c6'
    Write-CaseRegistry -Root $r6 -BuildCap 1
    $staleStart = '2020-01-01T00:00:00.0000000Z'
    $tok6 = Write-TokenFile -Root $r6 -Repo 'stale' -Id 'T001' -TokenPid $PID -ProcStart $staleStart -Pass 'old.1'
    $probe6 = New-ProbeScript 'probe6.ps1' 'exit 0'
    Set-PermitEnv -Root $r6 -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T106' -Pass 'run6.1'
    & $wrapper -WaitSec 0 -- $probe6
    $code6 = $LASTEXITCODE
    Assert-That ($code6 -eq 0) "case 6 exit 0 after clearing stale token (got $code6)"
    Assert-That (-not (Test-Path -LiteralPath $tok6)) 'case 6 stale token removed'
    $ev6 = @(Read-AllEvents -Root $r6)
    Assert-That (@($ev6 | Where-Object { $_.ev -ceq 'resource.release' -and $_.d.stale -ceq 'build/stale__T001' }).Count -eq 1) 'case 6 stale release event recorded'
    Assert-That (@($ev6 | Where-Object { $_.ev -ceq 'resource.acquire' -and $_.id -ceq 'T106' }).Count -eq 1) 'case 6 new acquire event recorded'
    Write-Host 'PASS case 6 stale token cleared and replaced'

    # Case 7: CLI `-Command` does not collide with wrapper parameters
    $r7 = Join-Path $scratch 'c7'
    $env:SZA_PORTFOLIO_ROOT = $r7
    Clear-PermitEnv
    $psi7 = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-File', $wrapper, '-WaitSec', '1', $pwshExe, '-NoProfile', '-Command', 'exit 9')) { $psi7.ArgumentList.Add($a) }
    $psi7.UseShellExecute = $false
    $psi7.RedirectStandardError = $true
    $psi7.RedirectStandardOutput = $true
    $proc7 = [Diagnostics.Process]::Start($psi7)
    $err7 = $proc7.StandardError.ReadToEnd()
    $null = $proc7.StandardOutput.ReadToEnd()
    $null = $proc7.WaitForExit(10000)
    $code7 = $proc7.ExitCode
    $proc7.Dispose()
    Assert-That ($code7 -eq 9) "case 7 pwsh -Command exit 9 passed through (got $code7, stderr: $err7)"
    Write-Host 'PASS case 7 CLI pwsh -Command passthrough without collision'

    # Case 8: wrapped command stdout line and non-zero exit code both pass through (with and without identity)
    $r8a = Join-Path $scratch 'c8a'
    $env:SZA_PORTFOLIO_ROOT = $r8a
    Clear-PermitEnv
    $psi8a = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-File', $wrapper, '-WaitSec', '1', '--', $pwshExe, '-NoProfile', '-Command', "'x'; exit 7")) { $psi8a.ArgumentList.Add($a) }
    $psi8a.UseShellExecute = $false
    $psi8a.RedirectStandardError = $true
    $psi8a.RedirectStandardOutput = $true
    $proc8a = [Diagnostics.Process]::Start($psi8a)
    $out8a = $proc8a.StandardOutput.ReadToEnd()
    $err8a = $proc8a.StandardError.ReadToEnd()
    $null = $proc8a.WaitForExit(10000)
    $code8a = $proc8a.ExitCode
    $proc8a.Dispose()
    Assert-That ($code8a -eq 7) "case 8a no-identity exit code 7 passed through (got $code8a, stdout: $out8a, stderr: $err8a)"
    Assert-That ($out8a.Trim() -ceq 'x') "case 8a no-identity stdout 'x' passed through (got: [$out8a])"

    $r8b = Join-Path $scratch 'c8b'
    Write-CaseRegistry -Root $r8b -BuildCap 1
    $tok8b = Join-Path $r8b 'resources\build\demo__T108.json'
    Set-PermitEnv -Root $r8b -OwnerPid ([string]$PID) -Repo 'demo' -Id 'T108' -Pass 'run8.1'
    $psi8b = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-File', $wrapper, '-WaitSec', '1', '--', $pwshExe, '-NoProfile', '-Command', "'x'; exit 7")) { $psi8b.ArgumentList.Add($a) }
    $psi8b.UseShellExecute = $false
    $psi8b.RedirectStandardError = $true
    $psi8b.RedirectStandardOutput = $true
    $proc8b = [Diagnostics.Process]::Start($psi8b)
    $out8b = $proc8b.StandardOutput.ReadToEnd()
    $err8b = $proc8b.StandardError.ReadToEnd()
    $null = $proc8b.WaitForExit(10000)
    $code8b = $proc8b.ExitCode
    $proc8b.Dispose()
    Assert-That ($code8b -eq 7) "case 8b with-identity exit code 7 passed through (got $code8b, stdout: $out8b, stderr: $err8b)"
    Assert-That ($out8b.Trim() -ceq 'x') "case 8b with-identity stdout 'x' passed through (got: [$out8b])"
    Assert-That (-not (Test-Path -LiteralPath $tok8b)) 'case 8b token released after command'
    Write-Host 'PASS case 8 stdout and exit code pass through (no-identity and with-identity)'
}
finally {
    foreach ($kv in $savedEnv.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, 'Process')
    }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}
