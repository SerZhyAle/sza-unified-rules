# Low free disk space (CANONR-1330): the drives that hold the watched repositories and build caches.
# Dot-sourced by safety-net.ps1. Settings are the optional `diskGuard` object of <portfolio root>\safety-net.json:
#   { "warnFreeGb": 20, "stopBuildFreeGb": 10, "extraPaths": ["<absolute folder>"] }
# A free-space reader takes an array of drive roots and returns objects with root, freeBytes and totalBytes.
# $global:PqDiskReader, when set, replaces the reader (fixtures of the tests); so does SZA_PQ_DISK_FREE_GB, the free GB of
# every drive, for a test that runs a script in its own process. Below stopBuildFreeGb a pass that builds is held
# (CANONR-1331): by the worker loop and by with-build-permit.ps1.

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

$script:PqDiskCacheVariables = 'GOCACHE', 'GRADLE_USER_HOME', 'NUGET_PACKAGES', 'SZA_PASS_TEMP'

function Get-PqDiskGuardSettings($Config) {
    $raw = if ($Config -and $Config['diskGuard']) { $Config['diskGuard'] } else { @{} }
    $number = {
        param($Value, [double]$Default)
        $n = 0.0
        if ($null -ne $Value -and [double]::TryParse([string]$Value, 'Float', [cultureinfo]::InvariantCulture, [ref]$n)) { $n } else { $Default }
    }
    [pscustomobject]@{
        warnFreeGb      = & $number $raw['warnFreeGb'] 20
        stopBuildFreeGb = & $number $raw['stopBuildFreeGb'] 10
        extraPaths      = @($raw['extraPaths'] | Where-Object { $_ })
    }
}

# Unique drive roots of every existing watched folder. $Paths are the repositories, extra ones included.
function Get-PqDiskRoots([string[]]$Paths, $Settings) {
    $all = @($Paths) + @($Settings.extraPaths) + @($script:PqDiskCacheVariables | ForEach-Object { [Environment]::GetEnvironmentVariable($_) })
    $roots = [ordered]@{}
    foreach ($p in $all) {
        if (-not $p -or -not [IO.Path]::IsPathRooted([string]$p)) { continue }
        if (-not [IO.Directory]::Exists([string]$p)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath([string]$p))
        if ($root -and -not $roots.Contains($root)) { $roots[$root] = $true }
    }
    return @($roots.Keys)
}

# FileDO first, [IO.DriveInfo] for every root it does not answer. A root neither can read is left out.
function Read-PqDiskSpace([string[]]$Roots) {
    $known = @{}
    try {
        $answer = Invoke-SzaFileDoJson -Operation 'query drives' -Arguments @('query', 'drives') -NoStat
        if ($answer.Available -and $answer.Ok) {
            foreach ($d in @($answer.Json.data.drives)) {
                if ($d.status -eq 'ready' -and [long]$d.totalBytes -gt 0) { $known[[string]$d.root] = $d }
            }
        }
    }
    catch { $known = @{} }
    foreach ($root in $Roots) {
        if ($known.ContainsKey($root)) {
            [pscustomobject]@{ root = $root; freeBytes = [long]$known[$root].availableBytes; totalBytes = [long]$known[$root].totalBytes }
            continue
        }
        try {
            $info = [IO.DriveInfo]::new($root)
            if ($info.IsReady) { [pscustomobject]@{ root = $root; freeBytes = [long]$info.AvailableFreeSpace; totalBytes = [long]$info.TotalSize } }
        }
        catch { } # a network share has no DriveInfo
    }
}

# One object per watched drive: drive, freeGb, totalGb, warnGb, low, readable.
function Get-PqDiskStates([string[]]$Paths, $Config, [scriptblock]$Reader) {
    $settings = Get-PqDiskGuardSettings $Config
    $roots = @(Get-PqDiskRoots $Paths $settings)
    if (-not $roots.Count) { return }
    if (-not $Reader) { $Reader = Get-Variable -Name PqDiskReader -Scope Global -ValueOnly -ErrorAction Ignore }
    if (-not $Reader -and $env:SZA_PQ_DISK_FREE_GB) {
        $fake = [double]::Parse($env:SZA_PQ_DISK_FREE_GB, [cultureinfo]::InvariantCulture)
        $Reader = { param($r) foreach ($x in $r) { [pscustomobject]@{ root = $x; freeBytes = $fake * 1GB; totalBytes = 1000GB } } }
    }
    $space = @{}
    foreach ($s in @(if ($Reader) { & $Reader $roots } else { Read-PqDiskSpace $roots })) { if ($s) { $space[[string]$s.root] = $s } }
    foreach ($root in $roots) {
        $s = $space[$root]
        $free = if ($s) { $s.freeBytes / 1GB } else { $null }
        [pscustomobject]@{
            drive    = $(if ($root.Length -gt 1) { $root.TrimEnd('\', '/') } else { $root })
            freeGb   = $free
            totalGb  = $(if ($s) { $s.totalBytes / 1GB } else { $null })
            warnGb   = $settings.warnFreeGb
            low      = ($null -ne $s -and $free -lt $settings.warnFreeGb)
            readable = ($null -ne $s)
        }
    }
}

function Format-PqDiskWarning($State) {
    [string]::Format([cultureinfo]::InvariantCulture, 'WARN {0} disk - {1:0.0} GB free of {2:0.0} GB (below {3:0.##} GB)',
        $State.drive, $State.freeGb, $State.totalGb, $State.warnGb)
}

# A pass builds when its ticket verifies by build or emulator, or its repository has a compile gate. A read-only
# cross-model audit builds nothing.
function Test-PqBuildPass([string]$Verify, [string]$RepoPath, [switch]$CrossAudit) {
    if ($CrossAudit) { return $false }
    if ($Verify -cin @('build', 'emulator')) { return $true }
    try {
        $doc = [IO.File]::ReadAllText((Join-Path $RepoPath '.sza-profile.json')) | ConvertFrom-Json -AsHashtable -ErrorAction Stop # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        return (-not [string]::IsNullOrWhiteSpace([string]$doc['commands']['compileCheck']))
    }
    catch { return $false }
}

# $null, or the first drive (of the repository or of a build cache) below stopBuildFreeGb. extraPaths only warn. An
# unreadable drive holds nothing. $Cache, when given, keeps one answer per repository drive.
function Get-PqDiskBuildHold([string]$RepoPath, $Config, [hashtable]$Cache) {
    $key = [IO.Path]::GetPathRoot($RepoPath)
    if ($null -ne $Cache -and $Cache.ContainsKey($key)) { return $Cache[$key] }
    $stop = (Get-PqDiskGuardSettings $Config).stopBuildFreeGb
    $guard = @{ diskGuard = @{ stopBuildFreeGb = $stop } }
    $hold = $null
    foreach ($s in @(Get-PqDiskStates -Paths @($RepoPath) -Config $guard)) {
        if ($s.readable -and $s.freeGb -lt $stop) { $hold = [pscustomobject]@{ drive = $s.drive; freeGb = $s.freeGb; stopGb = $stop }; break }
    }
    if ($null -ne $Cache) { $Cache[$key] = $hold }
    return $hold
}

function Format-PqDiskHold($Hold) {
    [string]::Format([cultureinfo]::InvariantCulture, 'low disk space on {0} - {1:0.0} GB free, below stopBuildFreeGb {2:0.##} GB',
        $Hold.drive, $Hold.freeGb, $Hold.stopGb)
}

# Trim of regenerable caches and old build scratch folders (CANONR-1332). Settings are `diskGuard.trim`:
#   { "enabled": true, "intervalHours": 6, "trimGoCache": true, "goCacheDir": "<folder>", "goCacheMaxAgeHours": 48,
#     "buildScratchDirs": ["<scratch root>"], "buildScratchMaxAgeDays": 3, "keepPatterns": ["<wildcard>"] }
# The guards below have no switch: nothing inside or around a protected folder goes, no folder with a marker goes,
# and in a Go cache only the entry names Go itself writes go.

$script:PqTrimMarkers = '.git', 'PLAN', 'evidence', 'RELEASES.md', '.keep'

function Get-PqTrimSettings($Config) {
    $guard = if ($Config -and $Config['diskGuard']) { $Config['diskGuard'] } else { @{} }
    $raw = if ($guard['trim']) { $guard['trim'] } else { @{} }
    $positive = {
        param($Value, [double]$Default)
        $n = 0.0
        if ($null -ne $Value -and [double]::TryParse([string]$Value, 'Float', [cultureinfo]::InvariantCulture, [ref]$n) -and $n -gt 0) { $n } else { $Default }
    }
    $goDir = [string]$raw['goCacheDir']
    if (-not $goDir -and $raw['trimGoCache']) { $goDir = [string]$env:GOCACHE }
    if ($null -ne $raw['trimGoCache'] -and -not $raw['trimGoCache']) { $goDir = '' }
    [pscustomobject]@{
        enabled                = [bool]$raw['enabled']
        intervalHours          = & $positive $raw['intervalHours'] 6
        goCacheDir             = $goDir
        goCacheMaxAgeHours     = & $positive $raw['goCacheMaxAgeHours'] 48
        buildScratchDirs       = @($raw['buildScratchDirs'] | Where-Object { $_ })
        buildScratchMaxAgeDays = & $positive $raw['buildScratchMaxAgeDays'] 3
        keepPatterns           = @($raw['keepPatterns'] | Where-Object { $_ })
    }
}

# Settings of clean-repo-temps.ps1 (CANONR-1473), `diskGuard.trim.repoTemp`; they work only while the trim is enabled:
#   { "enabled": true, "minIdleHours": 48, "maxMinutes": 4, "skip": ["<repo key>"],
#     "archiveAfterDays": 7, "compressAfterDays": 30, "deleteAfterDays": 90 }
# A day count left out ($null) is the repository's own, from the `temp` block of its .sza-profile.json.
function Get-PqRepoTempSettings($Config) {
    $guard = if ($Config -and $Config['diskGuard']) { $Config['diskGuard'] } else { @{} }
    $trim = if ($guard['trim']) { $guard['trim'] } else { @{} }
    $raw = if ($trim['repoTemp']) { $trim['repoTemp'] } else { @{} }
    $whole = {
        param($Value, $Default)
        $n = 0
        if ($null -ne $Value -and [int]::TryParse([string]$Value, [ref]$n) -and $n -gt 0) { $n } else { $Default }
    }
    [pscustomobject]@{
        enabled           = [bool]$trim['enabled'] -and ($null -eq $raw['enabled'] -or [bool]$raw['enabled'])
        minIdleHours      = & $whole $raw['minIdleHours'] 48
        maxMinutes        = & $whole $raw['maxMinutes'] 4
        skip              = @($raw['skip'] | Where-Object { $_ })
        archiveAfterDays  = & $whole $raw['archiveAfterDays'] $null
        compressAfterDays = & $whole $raw['compressAfterDays'] $null
        deleteAfterDays   = & $whole $raw['deleteAfterDays'] $null
    }
}

# Full path with every junction and link on the way followed, so a guard cannot be walked around.
function Resolve-PqTrimPath([string]$Path) {
    $current = [IO.Path]::GetFullPath($Path)
    $tail = [Collections.Generic.List[string]]::new()
    while ($current) {
        $info = [IO.DirectoryInfo]::new($current)
        if ($info.LinkTarget) { $current = $info.ResolveLinkTarget($true).FullName; break }
        $parent = [IO.Path]::GetDirectoryName($current)
        if (-not $parent) { break }
        $tail.Insert(0, [IO.Path]::GetFileName($current))
        $current = $parent
    }
    foreach ($part in $tail) { $current = [IO.Path]::Combine($current, $part) }
    return $current.TrimEnd('\', '/')
}

function Get-PqTrimProtected($Registry, $Config) {
    $paths = @(@($Registry.repos) | ForEach-Object { [string]$_.path })
    if ($Config['extraRepos']) { $paths += @($Config['extraRepos'].Values) }
    $paths += [string]$Config['backupDir'], [Environment]::GetEnvironmentVariable('SZA_DELIVERY_ROOT')
    if (Test-Path -LiteralPath 'Function:\Get-PqDeliveryRoot') { $paths += Get-PqDeliveryRoot } # native-guard: function drive
    foreach ($p in $paths) { if ($p -and [IO.Path]::IsPathRooted([string]$p)) { Resolve-PqTrimPath ([string]$p) } }
}

function Test-PqTrimInside([string]$Path, [string]$Folder) {
    ($Path.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar).StartsWith($Folder.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Test-PqTrimKept([string]$Path, [string[]]$Patterns) {
    foreach ($p in $Patterns) { if ($Path -like $p -or [IO.Path]::GetFileName($Path) -like $p) { return $true } }
    return $false
}

function Test-PqTrimMarked([string]$Folder) {
    foreach ($m in $script:PqTrimMarkers) {
        $path = [IO.Path]::Combine($Folder, $m)
        if ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path)) { return $true } # native-guard: looped check
    }
    return $false
}

# Newest write time and size of a folder, and why it must stay ($null = it may go). Links are not followed.
function Read-PqTrimFolder([IO.DirectoryInfo]$Folder, [string[]]$Patterns) {
    $newest = $Folder.LastWriteTimeUtc
    [long]$bytes = 0
    $keep = if (Test-PqTrimKept $Folder.FullName $Patterns) { 'keep pattern' } else { $null }
    $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push($Folder)
    try {
        while (-not $keep -and $pending.Count) {
            foreach ($item in $pending.Pop().EnumerateFileSystemInfos()) { # native-guard: one walk reads names, times and sizes
                if ($script:PqTrimMarkers -contains $item.Name) { $keep = "holds $($item.Name)"; break }
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $keep = 'holds a link'; break }
                if (Test-PqTrimKept $item.FullName $Patterns) { $keep = 'keep pattern'; break }
                if ($item.LastWriteTimeUtc -gt $newest) { $newest = $item.LastWriteTimeUtc }
                if ($item -is [IO.DirectoryInfo]) { $pending.Push($item) } else { $bytes += $item.Length }
            }
        }
    }
    catch { $keep = 'cannot be read' }
    [pscustomobject]@{ newest = $newest; bytes = $bytes; keep = $keep }
}

# Candidates (kind, path, bytes, isFolder) and the refused roots and folders, with the reason. Deletes nothing.
function Get-PqTrimPlan($Registry, $Config, [datetime]$Now = (Get-Date)) {
    $settings = Get-PqTrimSettings $Config
    $protected = @(Get-PqTrimProtected $Registry $Config)
    $items = [Collections.Generic.List[object]]::new()
    $refused = [Collections.Generic.List[string]]::new()

    $openRoot = {
        param([string]$Configured)
        if (-not $Configured -or -not [IO.Path]::IsPathFullyQualified($Configured)) { return }
        if (-not [IO.Directory]::Exists($Configured)) { return } # native-guard: a missing root is a no-op
        $real = Resolve-PqTrimPath $Configured
        if (-not [IO.Path]::GetDirectoryName($real)) { $refused.Add("$Configured - a drive root"); return }
        foreach ($p in $protected) { if (Test-PqTrimInside $real $p) { $refused.Add("$Configured - inside protected $p"); return } }
        [IO.DirectoryInfo]::new($real)
    }

    $go = & $openRoot $settings.goCacheDir
    if ($go -and (Test-PqTrimMarked $go.FullName)) { $refused.Add("$($go.FullName) - holds a marker"); $go = $null }
    if ($go) {
        $limit = $Now.ToUniversalTime().AddHours(-$settings.goCacheMaxAgeHours)
        foreach ($sub in $go.EnumerateDirectories()) {
            if ($sub.Name -cnotmatch '^[0-9a-f]{2}$' -or ($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Test-PqTrimMarked $sub.FullName)) { continue }
            foreach ($entry in $sub.EnumerateFileSystemInfos()) { # native-guard: hundreds of thousands of entries
                if ($entry.Name -cnotmatch '^[0-9a-f]{64}-[ad]$' -or $entry.LastWriteTimeUtc -ge $limit) { continue }
                if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Test-PqTrimKept $entry.FullName $settings.keepPatterns)) { continue }
                $isFolder = $entry -is [IO.DirectoryInfo]
                if ($isFolder) {
                    $read = Read-PqTrimFolder $entry $settings.keepPatterns
                    if ($read.keep -or $read.newest -ge $limit) { continue }
                    $size = $read.bytes
                }
                else { $size = $entry.Length }
                $items.Add([pscustomobject]@{ kind = 'go-cache'; path = $entry.FullName; bytes = [long]$size; isFolder = $isFolder })
            }
        }
    }

    $limit = $Now.ToUniversalTime().AddDays(-$settings.buildScratchMaxAgeDays)
    foreach ($configured in $settings.buildScratchDirs) {
        $root = & $openRoot ([string]$configured)
        if (-not $root) { continue }
        foreach ($dir in $root.EnumerateDirectories()) {
            $why = $null
            if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { $why = 'a link' }
            foreach ($p in $protected) { if (-not $why -and ((Test-PqTrimInside $dir.FullName $p) -or (Test-PqTrimInside $p $dir.FullName))) { $why = "protected $p" } }
            if (-not $why) {
                $read = Read-PqTrimFolder $dir $settings.keepPatterns
                $why = $read.keep
            }
            if ($why) { $refused.Add("$($dir.FullName) - $why"); continue }
            if ($read.newest -lt $limit) { $items.Add([pscustomobject]@{ kind = 'scratch'; path = $dir.FullName; bytes = $read.bytes; isFolder = $true }) }
        }
    }
    [pscustomobject]@{ items = @($items); refused = @($refused) }
}

# Deletes the candidates of a plan. A locked or in-use entry stays and is counted as skipped.
function Remove-PqTrimItems([object[]]$Items) {
    $files = @($Items | Where-Object { $_ -and -not $_.isFolder })
    if ($files.Count -gt 1 -and (Test-SzaFileDoCliOption -Operation 'delete' -Option '--items-from')) {
        $list = [IO.Path]::Combine([IO.Path]::GetTempPath(), "sza-trim-$PID.txt")
        try {
            for ($i = 0; $i -lt $files.Count; $i += 2000) {
                $chunk = $files[$i..([Math]::Min($i + 1999, $files.Count - 1))]
                [IO.File]::WriteAllLines($list, [string[]]@($chunk.path)) # native-guard: a private list file for one FileDO call
                try { $null = Invoke-SzaFileDoJson -Operation 'delete' -Arguments @('delete', '--items-from', $list, '--permanent', '--yes') -AllowExitCodes @(0, 11) -NoStat }
                catch { } # what stayed is counted below
            }
        }
        finally { if ([IO.File]::Exists($list)) { [IO.File]::Delete($list) } } # native-guard: own temp file
    }
    else {
        foreach ($f in $files) { try { Remove-SzaFileDoItem -Path $f.path -Permanent -NoUndo } catch { } }
    }
    foreach ($d in @($Items | Where-Object { $_ -and $_.isFolder })) { try { Remove-SzaFileDoItem -Path $d.path -Permanent -NoUndo } catch { } }

    $removed = 0; [long]$freed = 0; $skipped = 0
    foreach ($item in @($Items | Where-Object { $_ })) {
        if ([IO.File]::Exists($item.path) -or [IO.Directory]::Exists($item.path)) { $skipped++ } # native-guard: looped check
        else { $removed++; $freed += $item.bytes }
    }
    [pscustomobject]@{ removed = $removed; freedBytes = $freed; skipped = $skipped }
}

# The timer's throttle: due after intervalHours, or at once while a watched drive is low.
function Test-PqTrimDue([string]$StampPath, $Settings, [object[]]$DiskStates, [datetime]$Now = (Get-Date)) {
    if (-not $Settings.enabled) { return $false }
    if (@($DiskStates | Where-Object low).Count) { return $true }
    if (-not [IO.File]::Exists($StampPath)) { return $true } # native-guard: polled path
    try { $last = [datetime]((Get-SzaFileDoText -Path $StampPath) | ConvertFrom-Json).at } catch { return $true }
    return ($Now - $last).TotalHours -ge $Settings.intervalHours
}
