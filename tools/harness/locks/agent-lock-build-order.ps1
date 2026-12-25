<#
.SYNOPSIS
    Orders an edit lock against the build that compiles it (CANONR-0516). Dot-sourced by agent-lock.ps1.

.DESCRIPTION
    Build and Code were independent lock kinds: nothing stopped a session from writing sources while
    another session's build compiled them, and that build then compiled a half-written tree. Measured on
    the reference Android project 2026-12-16: a build holding Build.Phone failed in KSP with "ensure that
    type ... is on your classpath" because a robot holding Code.Phone wrote the new interface and eight
    more files 37 s into the build. The only signal was a printed notice an unattended robot never reads.

    Three mechanisms, all built on the pairing below:
      1. An edit waits for the build that compiles it - the set-level acquire refuses a code set while a
         live build of ANOTHER session compiles one of its domains (Get-AgentLockCompilingBuild).
      2. A build that starts while a matching edit of another session is live waits for that edit,
         bounded, then proceeds with the old warning (Wait-AgentBuildEditDrain). Bounded so a session
         that holds an edit lock and asks for a build can never deadlock against it.
      3. A failed build names what changed under it (Write-AgentBuildEditReport) - this also catches an
         edit made with no lock at all, which 1 cannot.

    The pairing is by domain NAME: Build.<Name> compiles Code.<Name>, and the bare Build compiles every
    paired code domain. A code domain with no build domain of its name (Code.Scripts, a fixture domain)
    is compiled by nothing and never waits. A change set that does not decompose already resolves to the
    full code set (agent-lock-domains.ps1, ADR-2), so it covers every build. No profile key is read: every
    portfolio profile pairs by name, and a new key would be a HARNESS-PROFILE amendment.

    Deadlock: a running build waits on no lock; a starting build waits for edits only for the bounded
    drain; an edit refused here holds no domain of the refused set (all-or-nothing). The caller's own
    session, the build's own process and a child that inherited the build's BUILD_LOCK_HELD_BY stamp are
    never "another session", so a build script that writes a code-domain file under its own build, or a
    session that builds in a child while holding an edit lock, never waits on itself.

.NOTES
    Exit codes: 0 dot-sourced successfully; 2 invoked as a script instead of being dot-sourced.
#>

. (Join-Path $PSScriptRoot '..\_profile.ps1')
if ($MyInvocation.InvocationName -ne '.') {
    Write-Error ("agent-lock-build-order.ps1 is a dot-source library and has no command-line interface.`n" +
        "Load it through agent-lock.ps1:  . `"`$PSScriptRoot\agent-lock.ps1`"") -ErrorAction Continue
    exit 2
}

function Get-AgentLockCompiledCodeDomains {
    <#
    .SYNOPSIS
        The code domains a build domain (or the bare Build) compiles, in canonical order. Empty when the
        profile declares no code domain of a build domain's name.
    #>
    param([Parameter(Mandatory)][string]$BuildDomain)

    $table = @(Get-AgentLockDomainTable)
    $codeNames = @($table | Where-Object { $_.Type -eq 'Code' } | ForEach-Object { $_.Domain })
    $compiled = [System.Collections.Generic.List[string]]::new()
    foreach ($buildName in @(Resolve-AgentLockDomains -Name $BuildDomain)) {
        $entry = $table | Where-Object { $_.Domain -eq $buildName } | Select-Object -First 1
        if (-not $entry -or $entry.Type -ne 'Build') {
            throw "agent-lock-build-order: '$BuildDomain' is not a Build domain."
        }
        $codeName = 'Code.' + $buildName.Substring('Build.'.Length)
        if ($codeNames -contains $codeName -and -not $compiled.Contains($codeName)) { $compiled.Add($codeName) }
    }
    return @($table | Where-Object { $compiled.Contains($_.Domain) } | ForEach-Object { $_.Domain })
}

function Test-AgentLockBuildHeldBySelf {
    <#
    .SYNOPSIS
        True when a live build lock belongs to the caller: the same agent identity, the same process, or
        an ancestor whose BUILD_LOCK_HELD_BY stamp (pid:start ticks) this process inherited.
    .DESCRIPTION
        The owner's session id and process start are read from the lock file itself: Get-AgentLockStatus
        deliberately leaves SessionId empty on a build lock (the head-of-queue reservation and the
        self-ownership checks read it), so it is not widened here.
    #>
    param([Parameter(Mandatory)]$Status)

    if ($null -ne $Status.Pid -and [int]$Status.Pid -eq $PID) { return $true }
    $owner = ''
    $holderTicks = [int64]0
    try {
        $raw = Get-SzaFileDoText -Path $Status.Path | ConvertFrom-Json -ErrorAction Stop
        $fields = @($raw.PSObject.Properties.Name)
        if ($fields -contains 'sessionId') { $owner = [string]$raw.sessionId }
        if ($fields -contains 'procStart') { $holderTicks = [int64]$raw.procStart }
    }
    catch { return $false }
    if ($owner -and $owner -eq (Get-AgentSessionId)) { return $true }
    if ((Get-SzaEnv 'BUILD_LOCK_HELD_BY') -match '^(\d+):(\d+)$') {
        if ($holderTicks -ne 0 -and [int]$Matches[1] -eq [int]$Status.Pid -and [int64]$Matches[2] -eq $holderTicks) { return $true }
    }
    return $false
}

function Get-AgentLockBuildOwner {
    <#
    .SYNOPSIS
        The agent identity stamped in a build lock file, or '' - for naming the holder in a message.
    #>
    param([Parameter(Mandatory)]$Status)
    try {
        $raw = Get-SzaFileDoText -Path $Status.Path | ConvertFrom-Json -ErrorAction Stop
        if (@($raw.PSObject.Properties.Name) -contains 'sessionId') { return [string]$raw.sessionId }
    }
    catch { }
    return ''
}

function Get-AgentLockCompilingBuild {
    <#
    .SYNOPSIS
        The first live build of another session that compiles one of the given code domains, or $null.
        Returns @{ Domain; Status; Covered } - Covered is the part of the request that build compiles.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$CodeDomains)

    $requested = @($CodeDomains | Where-Object { $_ })
    if ($requested.Count -eq 0) { return $null }
    foreach ($entry in @(Get-AgentLockDomainTable | Where-Object { $_.Type -eq 'Build' })) {
        $compiled = @(Get-AgentLockCompiledCodeDomains -BuildDomain $entry.Domain)
        $covered = @($requested | Where-Object { $compiled -contains $_ })
        if ($covered.Count -eq 0) { continue }
        $status = Get-AgentLockStatus -Name $entry.Domain
        if (-not $status.Exists -or $status.Stale) { continue }
        if (Test-AgentLockBuildHeldBySelf -Status $status) { continue }
        return [pscustomobject]@{ Domain = $entry.Domain; Status = $status; Covered = $covered }
    }
    return $null
}

function Get-AgentLockForeignCodeHolders {
    <#
    .SYNOPSIS
        Live code locks of other sessions among the given code domains: what a starting build drains.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$CodeDomains)

    $self = Get-AgentSessionId
    $holders = @()
    foreach ($domain in @($CodeDomains | Where-Object { $_ })) {
        $status = Get-AgentLockStatus -Name $domain
        if (-not $status.Exists -or $status.Stale) { continue }
        if ([string]$status.SessionId -and [string]$status.SessionId -eq $self) { continue }
        $holders += $status
    }
    return $holders
}

function Get-AgentBuildEditDrainSeconds {
    <#
    .SYNOPSIS
        How long a starting build waits for edits in flight: the <prefix>_BUILD_EDIT_DRAIN_SECONDS
        override when it is a whole number >= 0, else the longest EditDrainSeconds of the build domains.
    #>
    param([Parameter(Mandatory)][string[]]$BuildDomains)

    $override = [string](Get-SzaEnv 'BUILD_EDIT_DRAIN_SECONDS')
    if ($override -match '^\s*\d+\s*$') { return [int]$override }
    $seconds = 0
    foreach ($domain in $BuildDomains) {
        $timing = Get-AgentLockTimings -Name $domain
        if ($timing.PSObject.Properties['EditDrainSeconds'] -and [int]$timing.EditDrainSeconds -gt $seconds) {
            $seconds = [int]$timing.EditDrainSeconds
        }
    }
    return $seconds
}

function Wait-AgentBuildEditDrain {
    <#
    .SYNOPSIS
        Called with the build domains already held: wait up to -Seconds for other sessions' edit locks
        over what those builds compile to clear, then warn about any still held. Returns the holders
        still live when it gave up (empty = the tree is quiet).
    .DESCRIPTION
        The build lock is taken first on purpose: new edits over the compiled domains now queue behind
        this build (Get-AgentLockCompilingBuild), so the drain only waits for edits already in flight and
        always ends. A project whose build domains pair with no code domain keeps the pre-CANONR-0516
        behaviour - a warning about every live code lock, no wait.
    #>
    param(
        [Parameter(Mandatory)][string[]]$BuildDomains,
        [int]$Seconds = 0,
        [int]$PollSeconds = 2
    )

    $compiled = @($BuildDomains | ForEach-Object { Get-AgentLockCompiledCodeDomains -BuildDomain $_ } | Select-Object -Unique)
    if ($compiled.Count -eq 0) {
        $everyCode = @(Resolve-AgentLockDomains -Name 'Code')
        $live = @(Get-AgentLockForeignCodeHolders -CodeDomains $everyCode)
        foreach ($status in $live) {
            Write-Host "Warning: $($status.Name.ToUpper()).LOCK present (age $([int]$status.AgeSeconds)s, reason: '$($status.Reason)') - a code edit may be in progress elsewhere. This build may reflect a half-written state." -ForegroundColor Yellow
        }
        return $live
    }

    $deadline = (Get-Date).AddSeconds([math]::Max(0, $Seconds))
    $announced = $false
    while ($true) {
        $live = @(Get-AgentLockForeignCodeHolders -CodeDomains $compiled)
        if ($live.Count -eq 0) {
            if ($announced) { Write-Host "Edits over $($compiled -join ', ') finished - building." -ForegroundColor DarkGray }
            return @()
        }
        if ((Get-Date) -ge $deadline) {
            foreach ($status in $live) {
                Write-Host "Warning: $($status.Name.ToUpper()).LOCK still held by session $($status.SessionId) (age $([int]$status.AgeSeconds)s, reason: '$($status.Reason)') after ${Seconds}s - building anyway; this build may reflect a half-written state." -ForegroundColor Yellow
            }
            return $live
        }
        if (-not $announced) {
            $names = ($live | ForEach-Object { "$($_.Name) (session $($_.SessionId), reason '$($_.Reason)')" }) -join '; '
            Write-Host "Waiting up to ${Seconds}s for edits in progress over what this build compiles: $names. New edits there queue behind this build (CANONR-0516)." -ForegroundColor DarkGray
            $announced = $true
        }
        Wait-SzaFileDoDuration -Duration "${PollSeconds}s"
    }
}

function Get-AgentBuildChangedPaths {
    <#
    .SYNOPSIS
        Repo-relative paths git reports as changed (tracked or untracked, not ignored), each with its
        last write time, written at or after -SinceUtc. Empty when git is unavailable.
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][datetime]$SinceUtc
    )

    $raw = & git -C $Root status --porcelain=v1 -z --untracked-files=all 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $raw) { return @() }
    $fields = @(([string]($raw -join "`0")) -split "`0" | Where-Object { $_ })
    $out = @()
    $changed = @()
    for ($i = 0; $i -lt $fields.Count; $i++) {
        $field = $fields[$i]
        if ($field.Length -lt 4) { continue }
        $code = $field.Substring(0, 2)
        $rel = $field.Substring(3)
        # A rename or copy carries its source path as the next field; skip it.
        if ($code -match '[RC]') { $i++ }
        if ($code -match 'D') { continue }
        $changed += [pscustomobject]@{ Rel = $rel; Full = (Join-Path $Root $rel) }
    }
    $isFile = @(if ($changed.Count) { Test-SzaFileDoPaths -Path @($changed | ForEach-Object { $_.Full }) -PathType Leaf })
    $changed = @(for ($i = 0; $i -lt $changed.Count; $i++) {
            if ($isFile[$i]) { [pscustomobject]@{ Rel = $changed[$i].Rel; Full = [IO.Path]::GetFullPath($changed[$i].Full) } }
        })
    # One listing per parent folder for the whole set.
    $times = Get-SzaFileDoWriteTimeMap -Path ([string[]]@($changed | ForEach-Object { $_.Full }))
    foreach ($item in $changed) {
        $written = $times[$item.Full]
        if ($null -eq $written -or $written -lt $SinceUtc) { continue }
        $out += [pscustomobject]@{ Path = $item.Rel.Replace('\', '/'); WrittenUtc = $written }
    }
    return @($out | Sort-Object WrittenUtc)
}

function Write-AgentBuildEditReport {
    <#
    .SYNOPSIS
        After a failed build: print the changed files under what it compiled written at or after the
        build lock was taken, and the code-lock acquisitions posted to the agent chat in that window.
        Never throws - a report failure must not change the release it decorates.
    #>
    param(
        [Parameter(Mandatory)][string[]]$BuildDomains,
        [Parameter(Mandatory)][int64]$AcquiredAtMs,
        [int]$ExitCode = 1,
        [string]$Root = '',
        [int]$Last = 20
    )

    try {
        $sinceUtc = [DateTimeOffset]::FromUnixTimeMilliseconds($AcquiredAtMs).UtcDateTime
        $compiled = @($BuildDomains | ForEach-Object { Get-AgentLockCompiledCodeDomains -BuildDomain $_ } | Select-Object -Unique)
        if ($compiled.Count -eq 0) { $compiled = @(Resolve-AgentLockDomains -Name 'Code') }
        if (-not $Root) { $Root = Get-SzaProjectRoot }

        $files = @(Get-AgentBuildChangedPaths -Root $Root -SinceUtc $sinceUtc | Where-Object {
                $domains = @(Resolve-CodeDomainsForPaths -Path @($_.Path))
                @($domains | Where-Object { $compiled -contains $_ }).Count -gt 0
            })

        $windowMinutes = [int][math]::Ceiling(([DateTime]::UtcNow - $sinceUtc).TotalMinutes) + 1
        $posts = @()
        try {
            $posts = @(Get-AgentChatMessages -Stream progress -Kind lock -SinceMinutes $windowMinutes -Last 0 | Where-Object {
                    # ConvertFrom-Json may already have turned the ISO stamp into a DateTime.
                    $atValue = Get-AgentChatProp $_ 'at' ''
                    $at = if ($atValue -is [datetime]) { $atValue.ToUniversalTime() }
                          else { [DateTime]::Parse([string]$atValue, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() }
                    $note = [string](Get-AgentChatProp $_ 'note' '')
                    $doms = @(Get-AgentChatProp $_ 'domains' @())
                    $at -ge $sinceUtc -and $note -like 'acquired *' -and @($doms | Where-Object { $compiled -contains "$_" }).Count -gt 0
                })
        }
        catch { $posts = @() }

        $sinceLocal = $sinceUtc.ToLocalTime().ToString('HH:mm:ss')
        if ($files.Count -eq 0 -and $posts.Count -eq 0) {
            Write-Host "Build exited $ExitCode. No file in what it compiles ($($compiled -join ', ')) changed after $sinceLocal, and no code lock was taken there during the build." -ForegroundColor DarkGray
            return
        }
        Write-Host "Build exited $ExitCode - what changed under it since the build lock was taken at $sinceLocal (CANONR-0516):" -ForegroundColor Yellow
        if ($files.Count -gt 0) {
            Write-Host "  Files written during the build in $($compiled -join ', ') ($($files.Count)):" -ForegroundColor Yellow
            foreach ($file in @($files | Select-Object -First $Last)) {
                Write-Host ("    {0}  {1}" -f $file.WrittenUtc.ToLocalTime().ToString('HH:mm:ss'), $file.Path) -ForegroundColor Yellow
            }
            if ($files.Count -gt $Last) { Write-Host "    .. and $($files.Count - $Last) more" -ForegroundColor Yellow }
        }
        if ($posts.Count -gt 0) {
            Write-Host "  Code locks taken there during the build ($($posts.Count)):" -ForegroundColor Yellow
            foreach ($post in @($posts | Select-Object -First $Last)) {
                Write-Host ('    chat: {0}' -f (Format-AgentChatLine $post)) -ForegroundColor Yellow
            }
        }
        Write-Host "  An edit that landed mid-build can fail it on a half-written tree: rebuild before chasing the error." -ForegroundColor Yellow
    }
    catch {
        Write-Host "Build edit report unavailable - $($_.Exception.Message)" -ForegroundColor DarkGray
    }
}
