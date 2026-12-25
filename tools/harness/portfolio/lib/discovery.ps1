# Joining (TASK-FLOW rule 49; S0016 R35-R38): a stamped directory one level under a discovery root that is not registered
# joins the portfolio by itself.
#
# Dot-source this file after registry.ps1, picker.ps1 and ledger-watch.ps1; it defines functions only and sets no
# preference. Only Invoke-PqDiscovery prints, one line per repository, once per worker process.
#
#   Get-PqDiscoveryRoots -Registry <registry>
#       discoveryRoots when the registry has it, else the distinct parent directories of the registered paths.
#   Get-PqGitCommonDir -Path <dir>
#       the full path of the git common directory (a worktree's main .git included), or $null.
#   Find-PqDaughters -Registry <registry>
#       the stamped directories under the roots that are not registered, minus the worktrees and clones of registered
#       ones (-Skipped collects those, written once each as repo.skipped by Invoke-PqDiscovery).
#   Get-PqCloneMarks -Path <dir>
#       what a plain copy shares with its original: the git origin and the profile's ticket id pattern.
#   Test-PqRepoReady -Path <dir> [-HarnessRoot <dir>]
#       @{ ready; checks = [ordered]@{ stamp; profile; ledger; launcher }; why }: the stamp reads, the profile exists,
#       spec_catalog/validate.ps1 exits 0 and the pass runner's -DryRun exits 0 against the repository.
#   Invoke-PqDiscovery -Registry <registry> -Seen <hashtable> [-HarnessRoot] [-Log] [-Run] [-Worker]
#       registers every ready daughter, enabled when autoEnable is on and the registry names a permissionMode, and
#       announces it once. A daughter that is not ready is announced once and checked again on later scans; nothing is
#       written into it - day 0 is the owner's `task-flow-init`, which ends in `pq register`.
#
# Deliberately not here (the contract's rule 49 allows more): scaffolding day 0 into a repository that is not ready.
# Writing files into a repository nobody asked about is the one step of joining that cannot be undone by editing the
# registry, so the lean version reports and waits.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Get-PqDiscoveryRoots($Registry) {
    if (Test-PqHasKey $Registry 'discoveryRoots') { return [string[]]@(@($Registry.discoveryRoots) | ForEach-Object { [string]$_ }) }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $roots = [Collections.Generic.List[string]]::new()
    foreach ($r in @($Registry.repos)) {
        $p = [string](Get-PqValue $r 'path' '')
        if (-not $p) { continue }
        $parent = Split-Path -Parent (ConvertTo-PqFullPath $p)
        if ($parent -and $seen.Add($parent)) { $roots.Add($parent) }
    }
    return [string[]]@($roots)
}

function Get-PqGitCommonDir([string]$Path) {
    $dotGit = Join-Path $Path '.git'
    try {
        if ([IO.Directory]::Exists($dotGit)) { return [IO.Path]::GetFullPath($dotGit).TrimEnd('\') } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        if (-not [IO.File]::Exists($dotGit)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $line = (Get-SzaFileDoText -Path $dotGit).Trim()
        if ($line -notmatch '^gitdir:\s*(.+)$') { return $null }
        $gitDir = $Matches[1].Trim()
        if (-not [IO.Path]::IsPathRooted($gitDir)) { $gitDir = Join-Path $Path $gitDir }
        $commonFile = Join-Path $gitDir 'commondir'
        if ([IO.File]::Exists($commonFile)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $common = (Get-SzaFileDoText -Path $commonFile).Trim()
            if (-not [IO.Path]::IsPathRooted($common)) { $common = Join-Path $gitDir $common }
            return [IO.Path]::GetFullPath($common).TrimEnd('\')
        }
        return [IO.Path]::GetFullPath($gitDir).TrimEnd('\')
    }
    catch { return $null }
}

# The marks a plain folder copy keeps although its .git directory is its own: 'origin:<url>' of its git config and
# 'prefix:<grammar.ticketIdPattern>' of its profile. The canon default pattern is shared by unrelated repositories
# and is no mark. A file that does not read gives no mark.
function Get-PqCloneMarks([string]$Path) {
    $marks = [Collections.Generic.List[string]]::new()
    try {
        $common = Get-PqGitCommonDir $Path
        if ($common -and [IO.File]::Exists((Join-Path $common 'config'))) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $inOrigin = $false
            foreach ($line in (Get-SzaFileDoText -Path (Join-Path $common 'config')) -split "`r?`n") {
                if ($line -match '^\s*\[') { $inOrigin = $line -match '^\s*\[remote\s+"origin"\]'; continue }
                if ($inOrigin -and $line -match '^\s*url\s*=\s*(\S.*?)\s*$') {
                    $url = $Matches[1] -replace '[\\/]+$', '' -replace '\.git$', ''
                    $marks.Add('origin:' + $url.ToLowerInvariant())
                    break
                }
            }
        }
    }
    catch { }
    try {
        $harnessProfile = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path (Join-Path $Path '.sza-profile.json'))
        $pattern = [string](Get-PqValue (Get-PqValue $harnessProfile 'grammar') 'ticketIdPattern' '')
        if ($pattern -and $pattern -cne '^S\d{4}$') { $marks.Add('prefix:' + $pattern) }
    }
    catch { }
    return [string[]]@($marks)
}

# -Skipped, when given a list, receives @{ path; why; of = <registered key> } for each stamped directory left out
# (rule 49 repo.skipped, S0082): why = 'worktree' when it shares a registered repository's git common directory,
# 'clone' when it shares a clone mark with one (CANONR-0809). `pq register -Path` does not pass through here.
function Find-PqDaughters($Registry, [Collections.Generic.List[object]]$Skipped = $null) {
    $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $commons = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $clones = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($r in @($Registry.repos)) {
        $p = [string](Get-PqValue $r 'path' '')
        if (-not $p) { continue }
        $null = $known.Add((ConvertTo-PqPathKey (ConvertTo-PqFullPath $p)))
        $c = Get-PqGitCommonDir $p
        if ($c -and -not $commons.ContainsKey($c)) { $commons[$c] = [string](Get-PqValue $r 'key' '') }
        foreach ($mark in (Get-PqCloneMarks $p)) {
            if (-not $clones.ContainsKey($mark)) { $clones[$mark] = [string](Get-PqValue $r 'key' '') }
        }
    }
    $found = [Collections.Generic.List[string]]::new()
    foreach ($root in @(Get-PqDiscoveryRoots $Registry)) {
        if (-not [IO.Directory]::Exists($root)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        try { $dirs = @(Get-SzaFileDoChildDirectories -Path $root -IncludeHidden) } catch { continue }
        foreach ($d in $dirs) {
            if (-not [IO.File]::Exists((Join-Path $d '.sza-canon.json'))) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $full = ConvertTo-PqFullPath $d
            if ($known.Contains((ConvertTo-PqPathKey $full))) { continue }
            $c = Get-PqGitCommonDir $full
            if ($c -and $commons.ContainsKey($c)) {
                if ($null -ne $Skipped) { $Skipped.Add(@{ path = $full; why = 'worktree'; of = $commons[$c] }) }
                continue
            }
            $original = @(Get-PqCloneMarks $full | Where-Object { $clones.ContainsKey($_) })
            if ($original.Count) {
                if ($null -ne $Skipped) { $Skipped.Add(@{ path = $full; why = 'clone'; of = $clones[$original[0]] }) }
                continue
            }
            $found.Add($full)
        }
    }
    return [string[]]@($found)
}

function Test-PqRepoReady {
    param([Parameter(Mandatory)][string]$Path, [string]$HarnessRoot)
    $HarnessRoot = Get-PqHarnessRoot $HarnessRoot
    $checks = [ordered]@{ stamp = $false; profile = $false; ledger = $false; launcher = $false }
    $no = { param($why) @{ ready = $false; checks = $checks; why = $why } }
    try { $stamp = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path (Join-Path $Path '.sza-canon.json')) } catch { $stamp = $null }
    if (-not (Test-PqObjectValue $stamp)) { return (& $no 'the canon stamp does not read') }
    $checks.stamp = $true
    if (-not [IO.File]::Exists((Join-Path $Path '.sza-profile.json'))) { return (& $no 'no .sza-profile.json (day 0 of task-flow-init not done)') } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    $checks.profile = $true
    $v = Invoke-PqRepoChild -RepoPath $Path -Script (Join-Path $HarnessRoot 'spec_catalog\validate.ps1') -Arguments @() -TimeoutSeconds 120
    if ($v.timedOut -or $v.code -ne 0) { return (& $no 'the ticket ledger does not validate (spec_catalog/validate.ps1)') }
    $checks.ledger = $true
    $d = Invoke-PqRepoChild -RepoPath $Path -Script (Join-Path $HarnessRoot 'batch\run-spec-queue.ps1') -Arguments @('-RepoRoot', $Path, '-DryRun') -TimeoutSeconds 180
    if ($d.timedOut -or $d.code -ne 0) { return (& $no "the runner's dry run fails (exit $($d.code))") }
    $checks.launcher = $true
    return @{ ready = $true; checks = $checks; why = $null }
}

function Invoke-PqDiscovery {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][hashtable]$Seen, [string]$HarnessRoot, $Log, [string]$Run, $Worker)
    $joined = 0
    $skipped = [Collections.Generic.List[object]]::new()
    $daughters = @(Find-PqDaughters $Registry $skipped)
    foreach ($sk in $skipped) {
        $sKey = 'skipped|' + (ConvertTo-PqPathKey $sk.path)
        if ($Seen.ContainsKey($sKey)) { continue }
        $Seen[$sKey] = $sk.why
        $skD = [ordered]@{ why = $sk.why }
        if ($sk.of) { $skD.of = $sk.of }
        if ($sk.why -ceq 'clone') { Write-Host "found $($sk.path) (canon stamp) - not joined: a copy of $($sk.of); pq register -Path joins it on purpose" }
        $null = Write-PqEvent -Log $Log -Ev 'repo.skipped' -Run $Run -Worker $Worker -D $skD
    }
    foreach ($path in $daughters) {
        $pk = ConvertTo-PqPathKey $path
        $first = -not $Seen.ContainsKey($pk)
        if ($first) {
            $role = 'product'
            $stampVersion = $null
            try {
                $stamp = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path (Join-Path $path '.sza-canon.json'))
                $role = [string](Get-PqValue $stamp 'role' 'product')
                $stampVersion = Get-PqValue $stamp 'schemaVersion'
            }
            catch { }
            $null = Write-PqEvent -Log $Log -Ev 'repo.discovered' -Run $Run -Worker $Worker -D ([ordered]@{ root = (Split-Path -Parent $path); role = $role; stampVersion = $stampVersion; path = $path })
        }
        $ready = Test-PqRepoReady -Path $path -HarnessRoot $HarnessRoot
        if (-not $ready.ready) {
            if ($first -or $Seen[$pk] -cne $ready.why) {
                $null = Write-PqEvent -Log $Log -Ev 'repo.notready' -Run $Run -Worker $Worker -D ([ordered]@{ checks = $ready.checks; why = $ready.why; path = $path })
                Write-Host "found $path (canon stamp) - not joined: $($ready.why); run task-flow-init there, or pq register -Path"
            }
            $Seen[$pk] = $ready.why
            continue
        }
        $Seen[$pk] = 'ready'
        $permission = Get-PqValue $Registry 'permissionMode'
        $enable = ((Get-PqValue $Registry 'autoEnable' $true) -eq $true) -and [bool]$permission
        $add = Add-PqRepo -Path $path -Enable:$enable -By discovery -Log
        if (-not $add.ok) {
            Write-Host "found $path (canon stamp, ready) - not registered: $($add.message)"
            continue
        }
        if ($add.status -cne 'registered') { continue }
        $joined++
        $null = Write-PqEvent -Log $Log -Ev 'repo.ready' -Run $Run -Repo $add.key -Worker $Worker -D ([ordered]@{ checks = $ready.checks })
        $open = 0
        try {
            $snap = Get-PqLedgerSnapshot -RepoPath $path
            foreach ($t in $snap.tickets.Values) { if ($t.status -cnotin @('Verified', 'Archived')) { $open++ } }
        }
        catch { }
        if ($enable) {
            $null = Write-PqEvent -Log $Log -Ev 'repo.enabled' -Run $Run -Repo $add.key -Worker $Worker -D ([ordered]@{ by = 'autoEnable'; open = $open })
            Write-Host "new repository $($add.key) ($path) joined the portfolio and is enabled: $open open tickets, permission $permission"
        }
        else {
            $why = if (-not $permission) { 'the registry names no top-level permissionMode' } else { 'autoEnable is off' }
            Write-Host "new repository $($add.key) ($path) registered, not enabled ($why): $open open tickets"
        }
    }
    return $joined
}
