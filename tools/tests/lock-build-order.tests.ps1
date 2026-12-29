#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0516: an edit lock is ordered against the build that compiles it.

.DESCRIPTION
    The lock library against a scratch root whose profile declares the reference Android project's
    domains (Build.Phone, Build.Wear, Code.Phone, Code.Wear, Code.Scripts, Code.Fixture). A foreign
    build is a hand-written lock file naming this test's parent process (alive for the whole run) and
    another agent identity; nothing outside the scratch root is touched.

      1. Pairing: Build.<Name> compiles Code.<Name>; the bare Build compiles both; Scripts and Fixture
         are compiled by nothing.
      2. Edit waits: a foreign live Build.Phone refuses Code.Phone (BlockedBy build), writes no lock,
         and refuses a full set while holding none of it; -Wait runs out as WaitTimedOut on the build.
      3. Never waits: Code.Scripts, Code.Fixture and Code.Wear under that build.
      4. Never blocks: the caller's own build, a nested child of the build (inherited
         BUILD_LOCK_HELD_BY), a dead build.
      5. Waiter: wait-for-lock-turn.ps1 does not grant Code.Phone while the build runs (timeout 0).
      6. enter-code-lock.ps1 exits 4 naming the build and the waiter.
      7. Drain: a starting build sees another session's live edit over what it compiles, not its own,
         and not one over a domain it does not compile; the override variable sets the window.
      8. Report: a failed build names a file written during it and a code-lock post in the window, not a
         file written before it or outside what it compiles; Exit-AgentLock prints it on a non-zero exit
         only and still releases.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
# An entry script runs in THIS process: `exit` in a script called with `&` ends that script and sets
# $LASTEXITCODE, and a fresh pwsh per case would cost more than the rest of the suite together.
function Invoke-EntryScript([string] $Script, [hashtable] $ScriptArgs) {
    $global:LASTEXITCODE = 0
    $out = & { Set-StrictMode -Off; & $Script @ScriptArgs } *>&1 | Out-String
    [pscustomobject]@{ code = $global:LASTEXITCODE; output = $out.Trim() }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('lock-build-order-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null
$saved = @{}
foreach ($name in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'CLAUDE_CODE_SESSION_ID', 'CODEX_SESSION_ID', 'SZA_AGENT_ID', 'FMS_AGENT_ID',
    'SZA_BUILD_LOCK_HELD_BY', 'SZA_BUILD_EDIT_DRAIN_SECONDS', 'SZA_HARNESS_ROOT') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
}

try {
    $profileBody = [ordered]@{
        locks = [ordered]@{
            domains   = @(
                [ordered]@{ name = 'Build.Phone'; type = 'Build'; rank = 1 }
                [ordered]@{ name = 'Build.Wear'; type = 'Build'; rank = 2 }
                [ordered]@{ name = 'Code.Phone'; type = 'Code'; rank = 3 }
                [ordered]@{ name = 'Code.Wear'; type = 'Code'; rank = 4 }
                [ordered]@{ name = 'Code.Scripts'; type = 'Code'; rank = 5 }
                [ordered]@{ name = 'Code.Fixture'; type = 'Code'; rank = 6 }
            )
            pathRules = @(
                [ordered]@{ pattern = '^PLAN/'; domain = $null }
                [ordered]@{ pattern = '^phone/'; domain = 'Code.Phone' }
                [ordered]@{ pattern = '^wear/'; domain = 'Code.Wear' }
                [ordered]@{ pattern = '^scripts/'; domain = 'Code.Scripts' }
                [ordered]@{ pattern = '^fixture/'; domain = 'Code.Fixture' }
            )
        }
    }
    $profileBody | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $scratch '.sza-profile.json') -Encoding utf8NoBOM
    New-Item -ItemType Directory -Path (Join-Path $scratch 'temp') | Out-Null

    $env:SZA_PROJECT_ROOT = $scratch
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_HARNESS_ROOT = $null
    $env:CLAUDE_CODE_SESSION_ID = $null; $env:CODEX_SESSION_ID = $null; $env:FMS_AGENT_ID = $null
    $env:SZA_AGENT_ID = 'lock-build-order-self'
    $env:SZA_BUILD_LOCK_HELD_BY = $null; $env:SZA_BUILD_EDIT_DRAIN_SECONDS = $null

    . (Join-Path $harness 'locks\agent-lock.ps1')

    $tempDir = Join-Path $scratch 'temp'
    $parent = (Get-Process -Id $PID).Parent
    Assert-That ($null -ne $parent) 'this test needs a live parent process to stand in for a foreign build'
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

    function Write-LockFile([string] $Domain, [int] $HolderPid, [int64] $ProcStart, [string] $Session, [int64] $AcquiredAt = $nowMs) {
        $body = [ordered]@{
            schema = 2; lockType = $Domain; pid = $HolderPid; procStart = $ProcStart; acquiredAt = $AcquiredAt
            reason = "test $Domain"; host = $env:COMPUTERNAME; sessionId = $Session; transcriptPath = $null
        } | ConvertTo-Json -Compress
        Set-Content -LiteralPath (Join-Path $tempDir "$($Domain.ToUpper()).LOCK") -Value $body -NoNewline -Encoding utf8NoBOM
    }
    function Remove-LockFiles { Get-ChildItem -LiteralPath $tempDir -Filter '*.LOCK' -File | Remove-Item -Force }
    function Write-ForeignBuild([string] $Domain = 'Build.Phone') {
        Write-LockFile -Domain $Domain -HolderPid $parent.Id -ProcStart $parent.StartTime.Ticks -Session 'other-session'
    }
    function Test-LockFile([string] $Domain) { Test-Path -LiteralPath (Join-Path $tempDir "$($Domain.ToUpper()).LOCK") }

    Run-Case 'pairing: Build.<Name> compiles Code.<Name>, bare Build both, Scripts and Fixture none' {
        Assert-That ((@(Get-AgentLockCompiledCodeDomains -BuildDomain 'Build.Phone') -join ',') -eq 'Code.Phone') 'Build.Phone'
        Assert-That ((@(Get-AgentLockCompiledCodeDomains -BuildDomain 'Build.Wear') -join ',') -eq 'Code.Wear') 'Build.Wear'
        Assert-That ((@(Get-AgentLockCompiledCodeDomains -BuildDomain 'Build') -join ',') -eq 'Code.Phone,Code.Wear') 'bare Build'
        $threw = $false
        try { [void](Get-AgentLockCompiledCodeDomains -BuildDomain 'Code.Phone') } catch { $threw = $true }
        Assert-That $threw 'a code domain was accepted as a build domain'
    }

    Run-Case 'edit waits: a foreign live Build.Phone refuses Code.Phone and writes no lock' {
        Remove-LockFiles; Write-ForeignBuild
        $r = Enter-AgentLock -Name 'Code' -Domains @('Code.Phone') -Reason 'edit under a build'
        Assert-That (-not $r.Acquired) 'Code.Phone was granted under a foreign build'
        Assert-That ($r.BlockedBy -eq 'build') "BlockedBy is '$($r.BlockedBy)', expected build"
        # Domain stays a code domain: callers hand it to wait-for-lock-turn, and a Build-domain waiter
        # would park a ticket at the head of the build queue.
        Assert-That ($r.Domain -eq 'Code.Phone') "Domain is '$($r.Domain)', expected the covered code domain"
        Assert-That ($r.BuildDomain -eq 'Build.Phone') "BuildDomain is '$($r.BuildDomain)'"
        Assert-That ((@($r.Covered) -join ',') -eq 'Code.Phone') "Covered is '$(@($r.Covered) -join ',')'"
        Assert-That (-not (Test-LockFile 'Code.Phone')) 'a CODE.PHONE.LOCK was written'
    }

    Run-Case 'edit waits: a full set is refused whole, and -Wait runs out on the build' {
        Remove-LockFiles; Write-ForeignBuild
        $r = Enter-AgentLock -Name 'Code' -Reason 'full set under a build'
        Assert-That (-not $r.Acquired -and $r.BlockedBy -eq 'build') 'the full set was not refused by the build'
        foreach ($d in 'Code.Phone', 'Code.Wear', 'Code.Scripts', 'Code.Fixture') { Assert-That (-not (Test-LockFile $d)) "$d is held after the refusal" }
        $w = Enter-AgentLock -Name 'Code' -Domains @('Code.Phone') -Reason 'wait' -Wait -WaitTimeoutSeconds 0
        Assert-That (-not $w.Acquired -and $w.WaitTimedOut -and $w.BlockedBy -eq 'build') 'the wait did not time out on the build'
    }

    Run-Case 'never waits: Code.Scripts, Code.Fixture and Code.Wear under a Build.Phone build' {
        Remove-LockFiles; Write-ForeignBuild
        # The gate the acquire runs, asked directly; one real acquire proves the gate lets it through.
        foreach ($d in 'Code.Fixture', 'Code.Wear') {
            Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @($d))) "$d is held by a Build.Phone build"
        }
        $r = Enter-AgentLock -Name 'Code' -Domains @('Code.Scripts') -Reason 'edit scripts'
        Assert-That $r.Acquired 'Code.Scripts was refused under a Build.Phone build'
        Exit-AgentLock -Name 'Code' -Domains @('Code.Scripts') -ExitCode 0
        Assert-That (-not (Test-LockFile 'Code.Scripts')) 'Code.Scripts was not released'
    }

    Run-Case 'never blocks: own build, nested child of the build, dead build' {
        Remove-LockFiles
        $selfProc = Get-Process -Id $PID
        Write-LockFile -Domain 'Build.Phone' -HolderPid $PID -ProcStart $selfProc.StartTime.Ticks -Session 'lock-build-order-self'
        Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'the process was blocked by its own build'

        # CANONR-1472: another live process of the same session MUST still block edits.
        Remove-LockFiles
        Write-LockFile -Domain 'Build.Phone' -HolderPid $parent.Id -ProcStart $parent.StartTime.Ticks -Session 'lock-build-order-self'
        Assert-That ($null -ne (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'a sibling process of the same session did not block edits'

        Remove-LockFiles; Write-ForeignBuild
        Assert-That ($null -ne (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'control: the foreign build is not seen'
        $env:SZA_BUILD_LOCK_HELD_BY = "$($parent.Id):$($parent.StartTime.Ticks)"
        try { Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'a child of the build was blocked by its own ancestor' }
        finally { $env:SZA_BUILD_LOCK_HELD_BY = $null }

        Remove-LockFiles
        Write-LockFile -Domain 'Build.Phone' -HolderPid $parent.Id -ProcStart 12345 -Session 'other-session'
        Assert-That ($null -eq (Get-AgentLockCompilingBuild -CodeDomains @('Code.Phone'))) 'a dead build (process start mismatch) still blocked the edit'
    }

    Run-Case 'waiter: no turn for Code.Phone while the build runs' {
        Remove-LockFiles; Write-ForeignBuild
        $w = Invoke-EntryScript (Join-Path $harness 'locks\wait-for-lock-turn.ps1') @{ Name = 'Code.Phone'; Reason = 'waiter under a build'; WaitTimeoutSeconds = 0 }
        Assert-That ($w.code -eq 2) "the waiter exited $($w.code), expected 2 (timed out): $($w.output)"
        Assert-That ($w.output -match 'compiled by the running build of Build\.Phone') "the waiter did not name the build: $($w.output)"
        $marker = Get-ChildItem -LiteralPath $tempDir -Filter 'CODE.PHONE.TURN-*.json' | Select-Object -First 1
        Assert-That ($null -ne $marker) 'no turn marker was written'
        $verdict = Get-Content -LiteralPath $marker.FullName -Raw | ConvertFrom-Json
        Assert-That ($verdict.outcome -eq 'timeout' -and $verdict.detail -match 'Build\.Phone') "marker: $($verdict.outcome) / $($verdict.detail)"
        Remove-Item -LiteralPath $marker.FullName -Force
    }

    Run-Case 'enter-code-lock.ps1 exits 4 naming the build and the waiter' {
        Remove-LockFiles; Write-ForeignBuild
        $e = Invoke-EntryScript (Join-Path $harness 'locks\enter-code-lock.ps1') @{ Reason = 'robot edit'; Files = @('phone/Gadget.kt', 'scripts/x.ps1') }
        Assert-That ($e.code -eq 4) "exit $($e.code), expected 4: $($e.output)"
        Assert-That ($e.output -match 'Code\.Phone is being compiled by a running build - Build\.Phone') "no build refusal: $($e.output)"
        Assert-That ($e.output -match 'wait-for-lock-turn\.ps1 -Name Code\.Phone') "no waiter command: $($e.output)"
        Assert-That (-not (Test-LockFile 'Code.Phone') -and -not (Test-LockFile 'Code.Scripts')) 'a domain was taken by the refused acquire'
        Get-ChildItem -LiteralPath $tempDir -Recurse -Filter '*.ticket*' -File -ErrorAction SilentlyContinue | Remove-Item -Force
    }

    Run-Case 'drain: another session''s edit over what the build compiles, not its own, not another module' {
        Remove-LockFiles
        Write-LockFile -Domain 'Code.Phone' -HolderPid 1 -ProcStart 0 -Session 'other-session'
        $out = & { $script:drainLeft = @(Wait-AgentBuildEditDrain -BuildDomains @('Build.Phone') -Seconds 0) } 6>&1 | Out-String
        Assert-That ($script:drainLeft.Count -eq 1 -and $script:drainLeft[0].Name -eq 'Code.Phone') 'the foreign Code.Phone edit was not seen'
        Assert-That ($out -match 'CODE\.PHONE\.LOCK still held by session other-session') "no warning: $out"
        Assert-That (@(Wait-AgentBuildEditDrain -BuildDomains @('Build.Wear') -Seconds 0 6>$null).Count -eq 0) 'a wear build drained a phone edit'
        Remove-LockFiles
        Write-LockFile -Domain 'Code.Phone' -HolderPid 1 -ProcStart 0 -Session 'lock-build-order-self'
        Assert-That (@(Wait-AgentBuildEditDrain -BuildDomains @('Build.Phone') -Seconds 0 6>$null).Count -eq 0) 'the build drained its own session''s edit'
        Assert-That ((Get-AgentBuildEditDrainSeconds -BuildDomains @('Build.Phone')) -eq 120) 'default window is not 120 s'
        $env:SZA_BUILD_EDIT_DRAIN_SECONDS = '7'
        try { Assert-That ((Get-AgentBuildEditDrainSeconds -BuildDomains @('Build.Phone')) -eq 7) 'the override was not read' }
        finally { $env:SZA_BUILD_EDIT_DRAIN_SECONDS = $null }
    }

    Run-Case 'report: a failed build names the edits made under it, Exit-AgentLock prints it on failure only' {
        Remove-LockFiles
        & git -C $scratch init -q 2>$null | Out-Null
        Assert-That ($LASTEXITCODE -eq 0) 'git init failed'
        foreach ($dir in 'phone', 'scripts') { New-Item -ItemType Directory -Path (Join-Path $scratch $dir) -Force | Out-Null }
        $buildStart = [DateTimeOffset]::UtcNow.AddSeconds(-60)
        Set-Content -LiteralPath (Join-Path $scratch 'phone/Old.kt') -Value 'old'
        (Get-Item (Join-Path $scratch 'phone/Old.kt')).LastWriteTimeUtc = $buildStart.UtcDateTime.AddMinutes(-30)
        Set-Content -LiteralPath (Join-Path $scratch 'phone/Gadget.kt') -Value 'interface Gadget'
        Set-Content -LiteralPath (Join-Path $scratch 'scripts/tool.ps1') -Value '# tool'
        [void](Send-AgentChatMessage -Kind lock -Domains @('Code.Phone') -Note 'acquired Code.Phone: TEST-0001')

        $out = & { Write-AgentBuildEditReport -BuildDomains @('Build.Phone') -AcquiredAtMs $buildStart.ToUnixTimeMilliseconds() -ExitCode 1 -Root $scratch } 6>&1 | Out-String
        Assert-That ($out -match 'Build exited 1 - what changed under it') "no report header: $out"
        Assert-That ($out -match 'phone/Gadget\.kt') "the mid-build file is missing: $out"
        Assert-That ($out -notmatch 'phone/Old\.kt') "a file written before the build is listed: $out"
        Assert-That ($out -notmatch 'scripts/tool\.ps1') "a file outside what the build compiles is listed: $out"
        Assert-That ($out -match 'acquired Code\.Phone: TEST-0001') "the code-lock post is missing: $out"

        Write-LockFile -Domain 'Build.Phone' -HolderPid $PID -ProcStart (Get-Process -Id $PID).StartTime.Ticks -Session 'lock-build-order-self' -AcquiredAt $buildStart.ToUnixTimeMilliseconds()
        $ok = & { Exit-AgentLock -Name 'Build' -Domains @('Build.Phone') -ExitCode 0 } 6>&1 | Out-String
        Assert-That ($ok -notmatch 'Build exited') "a passing build printed the report: $ok"
        Assert-That (-not (Test-LockFile 'Build.Phone')) 'the passing build did not release'
        Write-LockFile -Domain 'Build.Phone' -HolderPid $PID -ProcStart (Get-Process -Id $PID).StartTime.Ticks -Session 'lock-build-order-self' -AcquiredAt $buildStart.ToUnixTimeMilliseconds()
        $bad = & { Exit-AgentLock -Name 'Build' -Domains @('Build.Phone') -ExitCode 2 } 6>&1 | Out-String
        Assert-That ($bad -match 'Build exited 2' -and $bad -match 'phone/Gadget\.kt') "the failed build printed no report: $bad"
        Assert-That (-not (Test-LockFile 'Build.Phone')) 'the failed build did not release'
    }

    # CANONR-0730: a caller that has run no native command has no $global:LASTEXITCODE at all.
    Run-Case 'release: an unset last exit code never throws' {
        Remove-LockFiles
        foreach ($exitArgs in @{}, @{ ExitCode = 2 }) {
            Write-LockFile -Domain 'Build.Phone' -HolderPid $PID -ProcStart (Get-Process -Id $PID).StartTime.Ticks -Session 'lock-build-order-self'
            Remove-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore
            Exit-AgentLock -Name 'Build' -Domains @('Build.Phone') @exitArgs 6>$null
            Assert-That (-not (Test-LockFile 'Build.Phone')) "not released ($($exitArgs.Count) extra argument(s))"
        }
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "lock-build-order: $passed/$run passed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
if ($failed -gt 0) { exit 1 }
exit 0
