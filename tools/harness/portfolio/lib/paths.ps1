# The portfolio root and every name under it (TASK-FLOW rule 41; S0015 D8).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. Nothing here creates a
# file except Initialize-PqRoot, which creates the root and its log directory.
#
#   Get-PqRoot          the root: SZA_PORTFOLIO_ROOT when set, else <USERPROFILE>\.sza\portfolio. Absolute,
#                       separators normalised, no trailing separator. A relative value throws
#                       'PortfolioRootNotAbsolute: <value>'; a root with a .git entry (directory, or the file a
#                       worktree has) in it or any ancestor throws 'PortfolioRootInsideRepository: <path>', because
#                       the state never enters version control.
#   Initialize-PqRoot   creates the root and log\ (idempotent) and returns the root.
#   Get-PqPath -Kind    builds one path under the root (the table below); creates nothing; an unknown kind throws
#                       'PqPathUnknownKind: <kind>', a bad argument 'PqPathArgumentInvalid: <reason>'.
#
#   Kind           Path under the root
#   registry       repos.json
#   queue          PORTFOLIO_QUEUE.md, or -Override (registry paths.portfolioQueue; a relative override is taken
#                  from the root)
#   runs           runs.jsonl
#   nightly        nightly.json (one row per project's night run; lib\night.ps1)
#   stop           STOP
#   stopTarget     STOP-<StopKind>__<Target> (StopKind worker|repo|agent|ticket; for ticket, Target is <key>__<id>)
#   holds / hold   holds / holds\<Agent>.json
#   run            run
#   runState       run\current.json
#   quarantine     run\quarantine.json
#   beat           run\beat
#   log            log
#   logArchive     log\archive (the zipped day files older than 14 days)
#   events         log\events-<Date>.<Token>.jsonl (Date yyyy-MM-dd, UTC; Token is the writer's file token)
#   resources      resources (the token directory of rule 62)
#   resourceToken  resources\<Token>\<Repo>__<Id>.json (Token build|emulator)
#   monitor        monitor\index.html
#   reports        reports
#   cmdTimings     cmd-timings.jsonl (CANONR-0429: top-level ticket command self-timings)
#   ownPrograms    own-programs-adoption.json (CANONR-0485: dated snapshot written by count-own-programs.py)
#   crossAudit     run\cross-audit.json (TASK-FLOW 0.74 section 50 item A: cross-model audit state store)
#   rankCache      run\rank-cache.json (CANONR-1185: short-lived shared rank cache with slot reservations)
#   dirtyDir       run\dirty (TASK-FLOW 0.88 section 63 item D: per-repo dirty spool directory)
#   dirtyRepo      run\dirty\<Repo>.json (TASK-FLOW 0.88 section 63 item D: per-repo dirty spool entry)

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function ConvertTo-PqFullPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $rootPart = [IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $rootPart.Length) {
        $full = $full.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    }
    # The agent CLI keys its per-folder workspace trust on the working directory as spelled, drive letter included:
    # `p:/X` and `P:/X` are two entries, and a pass started from the unaccepted spelling runs untrusted.
    if ($full.Length -ge 2 -and $full[1] -ceq ':' -and [char]::IsLower($full[0])) { $full = $full.Substring(0, 1).ToUpperInvariant() + $full.Substring(1) }
    return $full
}

function Find-PqGitAncestor([string]$Path) {
    $dir = [IO.DirectoryInfo]::new($Path)
    while ($null -ne $dir) {
        $candidate = Join-Path $dir.FullName '.git'
        if ([IO.Directory]::Exists($candidate) -or [IO.File]::Exists($candidate)) { return $dir.FullName } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $dir = $dir.Parent
    }
    return $null
}

function Get-PqRoot {
    $value = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($value)) {
        $profileDir = $env:USERPROFILE
        if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = [Environment]::GetFolderPath('UserProfile') }
        $value = Join-Path (Join-Path $profileDir '.sza') 'portfolio'
    }
    if (-not [IO.Path]::IsPathFullyQualified($value)) { throw "PortfolioRootNotAbsolute: $value" }
    $root = ConvertTo-PqFullPath $value
    $repo = Find-PqGitAncestor $root
    if ($null -ne $repo) { throw "PortfolioRootInsideRepository: $root (working tree at $repo) - set SZA_PORTFOLIO_ROOT to a folder outside any Git working tree, or unset it to use %USERPROFILE%\.sza\portfolio" }
    return $root
}

function Initialize-PqRoot {
    $root = Get-PqRoot
    foreach ($dir in @($root, (Join-Path $root 'log'))) {
        if (-not [IO.Directory]::Exists($dir)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            if (Test-Path -LiteralPath 'Function:\New-SzaFileDoDirectory') { New-SzaFileDoDirectory -Path $dir -Permanent }
            else { $null = [IO.Directory]::CreateDirectory($dir) }
        }
    }
    return $root
}

# A name that becomes one path segment: not empty, no separator, no '..', no character a file name cannot hold.
function Assert-PqSegment([string]$Name, [string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { throw "PqPathArgumentInvalid: -$Name is required" }
    if ($Value.Contains('..') -or $Value.IndexOfAny([char[]]@('\', '/')) -ge 0 -or
        $Value.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) {
        throw "PqPathArgumentInvalid: -$Name '$Value' is not a plain name"
    }
}

function Get-PqPath {
    param(
        [Parameter(Mandatory)][string]$Kind,
        [string]$Agent,
        [string]$StopKind,
        [string]$Target,
        [string]$Date,
        [string]$Token,
        [string]$Repo,
        [string]$Id,
        [string]$Override
    )
    $root = Get-PqRoot
    $rel = switch ($Kind) {
        'registry' { 'repos.json' }
        'queue' {
            if ($Override) {
                if ([IO.Path]::IsPathFullyQualified($Override)) { return (ConvertTo-PqFullPath $Override) }
                return (ConvertTo-PqFullPath (Join-Path $root $Override))
            }
            'PORTFOLIO_QUEUE.md'
        }
        'runs' { 'runs.jsonl' }
        'nightly' { 'nightly.json' }
        'stop' { 'STOP' }
        'stopTarget' {
            if ($StopKind -cnotin @('worker', 'repo', 'agent', 'ticket')) {
                throw "PqPathArgumentInvalid: -StopKind '$StopKind' is not worker, repo, agent or ticket"
            }
            Assert-PqSegment 'Target' $Target
            "STOP-${StopKind}__$Target"
        }
        'holds' { 'holds' }
        'hold' { Assert-PqSegment 'Agent' $Agent; Join-Path 'holds' "$Agent.json" }
        'run' { 'run' }
        'runState' { Join-Path 'run' 'current.json' }
        'quarantine' { Join-Path 'run' 'quarantine.json' }
        'beat' { Join-Path 'run' 'beat' }
        'log' { 'log' }
        'logArchive' { Join-Path 'log' 'archive' }
        'events' {
            $parsed = [datetime]::MinValue
            if (-not $Date -or -not [datetime]::TryParseExact($Date, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                throw "PqPathArgumentInvalid: -Date '$Date' is not yyyy-MM-dd"
            }
            Assert-PqSegment 'Token' $Token
            Join-Path 'log' "events-$Date.$Token.jsonl"
        }
        'resources' { 'resources' }
        'resourceToken' {
            if ($Token -cnotin @('build', 'emulator', 'stage')) { throw "PqPathArgumentInvalid: -Token '$Token' is not build, emulator or stage" }
            Assert-PqSegment 'Repo' $Repo
            Assert-PqSegment 'Id' $Id
            Join-Path (Join-Path 'resources' $Token) "${Repo}__$Id.json"
        }
        'monitor' { Join-Path 'monitor' 'index.html' }
        'reports' { 'reports' }
        'cmdTimings' { 'cmd-timings.jsonl' }
        'ownPrograms' { 'own-programs-adoption.json' }
        'crossAudit' { Join-Path 'run' 'cross-audit.json' }
        'rankCache' { Join-Path 'run' 'rank-cache.json' }
        'dirtyDir' { Join-Path 'run' 'dirty' }
        'dirtyRepo' { Assert-PqSegment 'Repo' $Repo; Join-Path (Join-Path 'run' 'dirty') "$Repo.json" }
        default { throw "PqPathUnknownKind: $Kind" }
    }
    return (Join-Path $root $rel)
}

function Get-PqValue($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] }; return $Default }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function Find-PqRegisteredRepo {
    # Fast single-repo lookup for catalog projection: reads repos.json once without loading registry.ps1
    # or validating every registered repository's .sza-profile.json (CANONR-0429).
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) {
        return @{ ok = $true; found = $false; repo = $null; registry = $null; queuePath = $null }
    }
    try {
        $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $RegistryPath) -DateKind String
    } catch {
        return @{ ok = $false; found = $false; error = "portfolio registry is unreadable: $RegistryPath" }
    }
    if ($null -eq $doc -or ($doc -isnot [Management.Automation.PSCustomObject] -and $doc -isnot [Collections.IDictionary])) {
        return @{ ok = $false; found = $false; error = "portfolio registry is unreadable: $RegistryPath" }
    }
    $targetKey = [IO.Path]::GetFullPath($ProjectRoot).Replace('/', '\').TrimEnd('\')
    if ($targetKey.Length -eq 2 -and $targetKey[1] -eq ':') { $targetKey += '\' }
    $targetKey = $targetKey.ToLowerInvariant()
    $reposProp = if ($doc -is [Collections.IDictionary]) { if ($doc.Contains('repos')) { $doc['repos'] } else { $null } } else { $doc.PSObject.Properties['repos']?.Value }
    $repo = $null
    if ($null -ne $reposProp) {
        foreach ($candidate in @($reposProp)) {
            $p = if ($candidate -is [Collections.IDictionary]) { [string]$candidate['path'] } else { [string]$candidate.PSObject.Properties['path']?.Value }
            if (-not $p) { continue }
            $candKey = [IO.Path]::GetFullPath($p).Replace('/', '\').TrimEnd('\')
            if ($candKey.Length -eq 2 -and $candKey[1] -eq ':') { $candKey += '\' }
            if ($candKey.ToLowerInvariant() -ceq $targetKey) { $repo = $candidate; break }
        }
    }
    $queueOverride = $null
    $pathsProp = if ($doc -is [Collections.IDictionary]) { if ($doc.Contains('paths')) { $doc['paths'] } else { $null } } else { $doc.PSObject.Properties['paths']?.Value }
    if ($null -ne $pathsProp) {
        $queueOverride = if ($pathsProp -is [Collections.IDictionary]) { [string]$pathsProp['portfolioQueue'] } else { [string]$pathsProp.PSObject.Properties['portfolioQueue']?.Value }
    }
    $queuePath = if ($queueOverride) { Get-PqPath -Kind queue -Override $queueOverride } else { Get-PqPath -Kind queue }
    return @{
        ok        = $true
        found     = ($null -ne $repo)
        repo      = $repo
        registry  = $doc
        queuePath = $queuePath
    }
}
