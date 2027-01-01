# The safety net (CANONR-0682): whole-tree snapshots into private git refs, and the age of the newest snapshot
# and of the newest whole backup per registered repository. A snapshot never changes files, the index, HEAD or a
# branch: it stages into a private copy of the index and writes a commit under refs/backup/autosnap, which an
# ordinary push never carries. Machine values come from <portfolio root>\safety-net.json, never from this file:
#   { "backupDir": "<folder of the whole backups>", "maxAgeDays": 2, "keepDays": 7,
#     "noBackup": ["<repo key>"], "forceInclude": { "<repo key>": ["<ignored folder to keep>"] },
#     "afterPassOff": ["<repo folder name>"], "extraRepos": { "<key>": "<absolute path>" },
#     "diskGuard": { "warnFreeGb": 20, "stopBuildFreeGb": 10, "extraPaths": [] } }

$script:SzaSnapshotRefs = 'refs/backup/autosnap'
$script:SzaTicketSnapshotRefs = 'refs/backup/tickets'
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
. (Join-Path $PSScriptRoot 'disk-guard.ps1')

function Get-PqSafetyNetConfig([string]$Root) {
    if (-not $Root) { $Root = Get-PqRoot }
    $config = @{}
    $path = Join-Path $Root 'safety-net.json'
    if (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet) {
        try { $config = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
        catch { $config = @{ error = "$path is not JSON" } }
    }
    if ($null -eq $config) { $config = @{} }
    if (-not $config['maxAgeDays']) { $config['maxAgeDays'] = 2 }
    if (-not $config['keepDays']) { $config['keepDays'] = 7 }
    return $config
}

function Invoke-SzaSnapshotGit {
    param([string]$RepoRoot, [string[]]$Arguments, [string]$IndexFile, [string]$StdIn, [int]$TimeoutSeconds = 60)
    $psi = [Diagnostics.ProcessStartInfo]::new('git')
    foreach ($a in @('-C', $RepoRoot) + $Arguments) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    if ($IndexFile) { $psi.Environment['GIT_INDEX_FILE'] = $IndexFile }
    $proc = [Diagnostics.Process]::Start($psi)
    try {
        $out = $proc.StandardOutput.ReadToEndAsync()
        $err = $proc.StandardError.ReadToEndAsync()
        if ($StdIn) { $proc.StandardInput.Write($StdIn) }
        $proc.StandardInput.Close()
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            try { $proc.Kill($true) } catch { }
            return @{ code = -1; out = ''; err = "timed out after $TimeoutSeconds s" }
        }
        return @{ code = $proc.ExitCode; out = $out.GetAwaiter().GetResult().Trim(); err = $err.GetAwaiter().GetResult().Trim() }
    }
    finally { $proc.Dispose() }
}

# Returns @{ state = created|unchanged|skipped|failed; ref; seconds; message }. Never throws.
function New-SzaTreeSnapshot {
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [string]$Label,
        [string[]]$ForceInclude = @(),
        [int]$KeepDays = 7,
        # Name a snapshot even when the newest one already holds this tree (a timer run took it mid-pass).
        [switch]$Force,
        [int]$TimeoutSeconds = 120
    )
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $done = {
        param($State, $Ref, $Message)
        [pscustomobject]@{ state = $State; ref = $Ref; seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 2); message = $Message }
    }
    $index = $null
    try {
        if (-not (Test-SzaFileDoPath -Path $RepoRoot -PathType Container -DotNet)) { return & $done 'skipped' $null 'folder is missing' }
        $dir = Invoke-SzaSnapshotGit $RepoRoot @('rev-parse', '--absolute-git-dir')
        if ($dir.code -ne 0) { return & $done 'skipped' $null 'not a git repository' }
        $index = Join-Path ([IO.Path]::GetTempPath()) "sza-snapshot-$PID-$([guid]::NewGuid().ToString('N')).index"
        $real = Join-Path $dir.out 'index'
        if (Test-SzaFileDoPath -Path $real -PathType Leaf -DotNet) { Copy-SzaFileDoItem -Source $real -Destination $index -Replace -Permanent }

        # A file another process holds is left out of this snapshot; the others are still taken.
        $null = Invoke-SzaSnapshotGit $RepoRoot @('add', '-A', '--ignore-errors') -IndexFile $index -TimeoutSeconds $TimeoutSeconds
        $extraNames = @($ForceInclude | Where-Object { $_ })
        if ($extraNames.Count -gt 0) {
            $extraPaths = @($extraNames | ForEach-Object { Join-Path $RepoRoot $_ })
            $extraExists = @(Test-SzaFileDoPaths -Path $extraPaths)
            for ($i = 0; $i -lt $extraNames.Count; $i++) {
                if ($extraExists[$i]) {
                    $null = Invoke-SzaSnapshotGit $RepoRoot @('add', '-f', '-A', '--ignore-errors', '--', $extraNames[$i]) -IndexFile $index -TimeoutSeconds $TimeoutSeconds
                }
            }
        }
        $tree = Invoke-SzaSnapshotGit $RepoRoot @('write-tree') -IndexFile $index -TimeoutSeconds $TimeoutSeconds
        if ($tree.code -ne 0) { return & $done 'failed' $null "write-tree: $($tree.err)" }

        $head = Invoke-SzaSnapshotGit $RepoRoot @('rev-parse', '--verify', '-q', 'HEAD')
        $saved = Save-SzaSnapshotTree -RepoRoot $RepoRoot -Tree $tree.out -Refs $script:SzaSnapshotRefs -Label $Label -KeepDays $KeepDays -Force:$Force -Parent $(if ($head.code -eq 0) { $head.out })
        return & $done $saved.state $saved.ref $saved.message
    }
    catch { return & $done 'failed' $null $_.Exception.Message }
    finally {
        if ($index) { foreach ($f in $index, "$index.lock") { try { Remove-SzaFileDoItem -Path $f -Permanent -NoUndo -IgnoreErrors } catch { } } }
    }
}

# Writes a tree as <Refs>/<stamp>[-<label>], unless the newest ref holds it already, and drops the refs past KeepDays.
function Save-SzaSnapshotTree([string]$RepoRoot, [string]$Tree, [string]$Refs, [string]$Label, [string]$Parent, [int]$KeepDays, [switch]$Force) {
    $last = Invoke-SzaSnapshotGit $RepoRoot @('for-each-ref', '--sort=-refname', '--count=1', '--format=%(tree)', $Refs)
    if (-not $Force -and $last.out -ceq $Tree) { return @{ state = 'unchanged'; ref = $null; message = $null } }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $name = $stamp
    $clean = ([string]$Label -replace '[^A-Za-z0-9_-]+', '-').Trim('-')
    if ($clean) { $name = "$stamp-$clean" }
    $commitArgs = @('-c', 'user.name=autosnap', '-c', 'user.email=autosnap@localhost', 'commit-tree', $Tree)
    if ($Parent) { $commitArgs += @('-p', $Parent) }
    $commit = Invoke-SzaSnapshotGit $RepoRoot $commitArgs -StdIn "autosnap $name"
    if ($commit.code -ne 0) { return @{ state = 'failed'; ref = $null; message = "commit-tree: $($commit.err)" } }
    $ref = "$Refs/$name"
    $update = Invoke-SzaSnapshotGit $RepoRoot @('update-ref', $ref, $commit.out)
    if ($update.code -ne 0) { return @{ state = 'failed'; ref = $null; message = "update-ref: $($update.err)" } }

    # The stamp starts the name, so a name below the cutoff is older. The newest one is always kept.
    $cutoff = (Get-Date).AddDays(-$KeepDays).ToString('yyyyMMdd-HHmmss')
    $all = Invoke-SzaSnapshotGit $RepoRoot @('for-each-ref', '--sort=-refname', '--format=%(refname)', $Refs)
    foreach ($old in @($all.out -split "`n" | Where-Object { $_ } | Select-Object -Skip 1)) {
        if ([string]::CompareOrdinal(($old.Trim() -split '/')[-1], $cutoff) -lt 0) {
            $null = Invoke-SzaSnapshotGit $RepoRoot @('update-ref', '-d', $old.Trim())
        }
    }
    return @{ state = 'created'; ref = $ref; message = $null }
}

# The ticket folder of a repository, relative to its root (profile paths.specsDir, else PLAN).
function Get-SzaTicketFolder([string]$RepoRoot) {
    $folder = 'PLAN'
    $file = Join-Path $RepoRoot '.sza-profile.json'
    if ([IO.File]::Exists($file)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        try {
            $own = ([IO.File]::ReadAllText($file) | ConvertFrom-Json -AsHashtable)['paths'] # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            if ($own -and $own['specsDir']) { $folder = [string]$own['specsDir'] }
        } catch { }
    }
    return $folder.Replace('\', '/').Trim('/')
}

# The texts of the ticket folder (ledgers and Markdown) under refs/backup/tickets (CANONR-1525). Git ignores that folder in
# every repository, so New-SzaTreeSnapshot never holds a ticket. Its index stays in the git folder between runs: a file
# that did not change is not read again. Bytes are stored as they are: no line-ending conversion, no .gitattributes.
# Same answer as New-SzaTreeSnapshot. Never throws.
function New-SzaTicketSnapshot {
    param([Parameter(Mandatory)][string]$RepoRoot, [int]$KeepDays = 7, [int]$TimeoutSeconds = 120)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $done = {
        param($State, $Ref, $Message)
        [pscustomobject]@{ state = $State; ref = $Ref; seconds = [Math]::Round($watch.Elapsed.TotalSeconds, 2); message = $Message }
    }
    $index = $null
    $emptyTree = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
    try {
        $folder = Get-SzaTicketFolder $RepoRoot
        if (-not [IO.Directory]::Exists((Join-Path $RepoRoot $folder))) { return & $done 'skipped' $null 'no ticket folder' } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $dir = Invoke-SzaSnapshotGit $RepoRoot @('rev-parse', '--absolute-git-dir')
        if ($dir.code -ne 0) { return & $done 'skipped' $null 'not a git repository' }
        $kept = Join-Path $dir.out 'sza-tickets.index'
        $index = "$kept.$PID"
        if (Test-SzaFileDoPath -Path $kept -PathType Leaf -DotNet) { Copy-SzaFileDoItem -Source $kept -Destination $index -Replace -Permanent }

        $asIs = @("--attr-source=$emptyTree", '-c', 'core.autocrlf=false', '-c', 'core.safecrlf=false', '-c', 'core.longpaths=true')
        foreach ($kind in 'md', 'jsonl') {
            $add = Invoke-SzaSnapshotGit $RepoRoot ($asIs + @('add', '-f', '-A', '--ignore-errors', '--', ":(glob)$folder/**/*.$kind")) -IndexFile $index -TimeoutSeconds $TimeoutSeconds
            if ($add.code -eq -1) { return & $done 'failed' $null "add: $($add.err)" }
        }
        $tree = Invoke-SzaSnapshotGit $RepoRoot @('write-tree') -IndexFile $index -TimeoutSeconds $TimeoutSeconds
        if ($tree.code -ne 0) { return & $done 'failed' $null "write-tree: $($tree.err)" }
        if ($tree.out -ceq $emptyTree) { return & $done 'skipped' $null 'no ticket texts' }
        $saved = Save-SzaSnapshotTree -RepoRoot $RepoRoot -Tree $tree.out -Refs $script:SzaTicketSnapshotRefs -KeepDays $KeepDays
        if ($saved.state -cne 'failed') { Move-SzaFileDoItem -Source $index -Destination $kept -Replace -Permanent -NoUndo; $index = $null }
        return & $done $saved.state $saved.ref $saved.message
    }
    catch { return & $done 'failed' $null $_.Exception.Message }
    finally {
        if ($index) { foreach ($f in $index, "$index.lock") { try { Remove-SzaFileDoItem -Path $f -Permanent -NoUndo -IgnoreErrors } catch { } } }
    }
}

# The registered repositories plus the configured extra ones (a folder that is not a pq project).
function Get-PqSafetyNetRepos($Registry, $Config) {
    foreach ($r in @($Registry.repos)) { [pscustomobject]@{ key = [string]$r.key; path = [string]$r.path } }
    if ($Config['extraRepos']) {
        foreach ($k in @($Config['extraRepos'].Keys)) { [pscustomobject]@{ key = [string]$k; path = [string]$Config['extraRepos'][$k] } }
    }
}

# Time of the newest snapshot, or $null. A tree unchanged since then has no newer one: see Test-SzaTreeAtSnapshot.
function Get-SzaSnapshotNewest([string]$RepoRoot) {
    $r = Invoke-SzaSnapshotGit $RepoRoot @('for-each-ref', '--sort=-refname', '--count=1', '--format=%(committerdate:unix) %(tree) %(refname)', $script:SzaSnapshotRefs)
    if ($r.code -ne 0 -or -not $r.out) { return $null }
    $p = $r.out -split ' '
    return [pscustomobject]@{ time = [DateTimeOffset]::FromUnixTimeSeconds([long]$p[0]).LocalDateTime; tree = $p[1]; ref = $p[2] }
}

# An unchanged tree gets no new ref, so the timer writes down when it last saw each tree covered: key -> time.
function Get-PqSafetyNetSeen([string]$Root) {
    if (-not $Root) { $Root = Get-PqRoot }
    $path = Join-Path $Root 'safety-net-seen.json'
    $seen = @{}
    if (Test-SzaFileDoPath -Path $path -PathType Leaf -DotNet) {
        try { $seen = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $seen = @{} }
    }
    return $seen
}

function Save-PqSafetyNetSeen([hashtable]$Keys, [string]$Root) {
    if (-not $Root) { $Root = Get-PqRoot }
    $seen = Get-PqSafetyNetSeen $Root
    foreach ($k in $Keys.Keys) { $seen[$k] = $Keys[$k] }
    Set-SzaFileDoText -Path (Join-Path $Root 'safety-net-seen.json') -Content ($seen | ConvertTo-Json) -Replace
}

# A backup is <folder name, '_' written as '-'>[-<8 hex>]-<yyMMddHHmm>.zip; an unfinished one adds .filedo-partial.
# One that left files out is <..>_incomplete.zip, since 2026-12-31 <folder name>[-<8 hex>]-incomplete.zip: no time in the name.
function Get-PqBackupState([string]$BackupDir, [string]$RepoPath) {
    $leaf = (Split-Path -Leaf $RepoPath.TrimEnd('\', '/')) -replace '_', '-'
    $rx = '^' + [regex]::Escape($leaf) + '(-[0-9a-f]{8})?-(?:(\d{10})(_incomplete)?|(?<untimed>incomplete))\.zip(\.filedo-partial)?$'
    $whole = $null; $partial = $null
    foreach ($file in @(Get-SzaFileDoChildFiles -Path $BackupDir -IncludeHidden | ForEach-Object { $_.FullName })) {
        $m = [regex]::Match(([IO.Path]::GetFileName($file) -replace '_(?!incomplete)', '-'), $rx, 'IgnoreCase')
        if (-not $m.Success) { continue }
        $time = [datetime]::MinValue
        if ($m.Groups['untimed'].Success) {
            $time = [IO.File]::GetLastWriteTime($file) # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            if ($null -eq $partial -or $time -gt $partial) { $partial = $time }
            continue
        }
        if (-not [datetime]::TryParseExact($m.Groups[2].Value, 'yyMMddHHmm', [cultureinfo]::InvariantCulture, 'None', [ref]$time)) { continue }
        # An incomplete archive misses files: it is not a whole backup.
        if ($m.Groups[4].Success -or $m.Groups[3].Success) { if ($null -eq $partial -or $time -gt $partial) { $partial = $time } }
        elseif ($null -eq $whole -or $time -gt $whole) { $whole = $time }
    }
    return [pscustomobject]@{ whole = $whole; unfinished = $(if ($null -ne $partial -and ($null -eq $whole -or $partial -gt $whole)) { $partial } else { $null }) }
}

# One line per repository with something wrong, as 'WARN <key> <check> - <text>'; a NOTE when backups are not set up.
function Get-PqSafetyNetLines {
    param($Registry, [string]$Root, [datetime]$Now = (Get-Date),
        # Receives the state of every watched drive, for a caller that also reports the healthy case.
        [System.Collections.Generic.List[object]]$DiskStates)
    $config = Get-PqSafetyNetConfig $Root
    if ($config['error']) { "WARN safety-net config - $($config['error'])"; return }
    $max = [double]$config['maxAgeDays']
    $backupDir = [string]$config['backupDir']
    if (-not $backupDir) { 'NOTE safety-net - no backupDir in safety-net.json; whole backups are not checked' }
    elseif (-not (Test-SzaFileDoPath -Path $backupDir -PathType Container -DotNet)) { "WARN safety-net backup - $backupDir does not exist"; $backupDir = '' }
    $seen = Get-PqSafetyNetSeen $Root
    $age = { param([datetime]$t) '{0:0.0} days old ({1:yyyy-MM-dd HH:mm})' -f ($Now - $t).TotalDays, $t }

    $repos = @(Get-PqSafetyNetRepos $Registry $config)
    foreach ($disk in @(Get-PqDiskStates -Paths @($repos | ForEach-Object { $_.path }) -Config $config)) {
        if ($null -ne $DiskStates) { $DiskStates.Add($disk) }
        if ($disk.low) { Format-PqDiskWarning $disk }
    }

    foreach ($repo in $repos) {
        if (-not [IO.Directory]::Exists($repo.path)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        if ([IO.Directory]::Exists((Join-Path $repo.path '.git'))) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $snap = Get-SzaSnapshotNewest $repo.path
            if ($null -eq $snap) { "WARN $($repo.key) snapshot - none" }
            else {
                $time = $snap.time
                if ($seen[$repo.key] -and [datetime]$seen[$repo.key] -gt $time) { $time = [datetime]$seen[$repo.key] }
                if (($Now - $time).TotalDays -gt $max) { "WARN $($repo.key) snapshot - newest is $(& $age $time)" }
            }
            if ([IO.Directory]::Exists((Join-Path $repo.path (Get-SzaTicketFolder $repo.path)))) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
                $tickets = $seen["tickets:$($repo.key)"]
                if (-not $tickets) { "WARN $($repo.key) tickets - no snapshot of the ticket texts" }
                elseif (($Now - [datetime]$tickets).TotalDays -gt $max) { "WARN $($repo.key) tickets - newest snapshot is $(& $age ([datetime]$tickets))" }
            }
        }
        if (-not $backupDir -or @($config['noBackup']) -ccontains $repo.key) { continue }
        $b = Get-PqBackupState $backupDir $repo.path
        if ($null -eq $b.whole) { "WARN $($repo.key) backup - no whole backup" }
        elseif (($Now - $b.whole).TotalDays -gt $max) { "WARN $($repo.key) backup - newest whole one is $(& $age $b.whole)" }
        if ($null -ne $b.unfinished) { "WARN $($repo.key) backup - unfinished file of $('{0:yyyy-MM-dd HH:mm}' -f $b.unfinished), no whole backup since" }
    }
}

# The lines of pq doctor: the safety net, then a PASS line when every watched drive is readable and healthy.
function Get-PqDoctorSafetyLines {
    param($Registry, [string]$Root)
    $disks = [System.Collections.Generic.List[object]]::new()
    Get-PqSafetyNetLines $Registry -Root $Root -DiskStates $disks
    if (-not $disks.Count) { return }
    $unread = @($disks | Where-Object { -not $_.readable })
    foreach ($d in $unread) { "NOTE disk - free space of $($d.drive) cannot be read" }
    if (-not $unread.Count -and -not @($disks | Where-Object { $_.low }).Count) {
        [string]::Format([cultureinfo]::InvariantCulture, 'PASS disk - {0} drive(s) above {1:0.##} GB', $disks.Count, $disks[0].warnGb)
    }
}

# The Safety net section of pq brief: warnings only, low disk first and named in the heading.
function Get-PqBriefSafetyLines {
    param($Registry, [string]$Root)
    $warns = @(Get-PqSafetyNetLines $Registry -Root $Root | Where-Object { $_.StartsWith('WARN ') })
    if (-not $warns.Count) { return }
    $low = @($warns | Where-Object { $_ -cmatch '^WARN \S+ disk - ' })
    "Safety net: $($warns.Count) warning(s)$(if ($low.Count) { " - LOW DISK SPACE on $($low.Count) drive(s)" })"
    foreach ($line in @($low) + @($warns | Where-Object { $low -cnotcontains $_ })) { "  $($line.Substring(5))" }
}
