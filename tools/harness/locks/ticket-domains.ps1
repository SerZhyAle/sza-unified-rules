# Dot-source only (exit 2 on direct invocation). TASK-FLOW section 64.
if ($MyInvocation.InvocationName -ne '.') {
    Write-Error 'Dot-source ticket-domains.ps1 to resolve ticket claims.' -ErrorAction Continue
    exit 2
}

function Get-SzaSharedFileExclusionPatterns {
    '(^|/)((build|settings)\.gradle[^/]*|gradle\.properties|libs\.versions\.toml|pom\.xml)$'
    '(^|/)([^/]*\.(sln|csproj|resx)|Directory\.Build\.[^/]*|package(-lock)?\.json|go\.(mod|sum)|Cargo\.(toml|lock))$'
    '(^|/)(AndroidManifest\.xml|Package\.appxmanifest|strings\.xml)$'
    '(^|/)(i18n|locales)/'
    '^(docs/(DOCUMENT_REGISTRY\.jsonl|DOCS_MAP\.md)|\.sza-(profile|canon)\.json|CANON_VERSION|history\.json|hooks/(hooks\.json|agy-hook\.cjs)|tools/rules-size-budget\.json)$'
}

function Test-SzaSharedExcludedPath {
    param([string]$Path)
    $relative = $Path.Trim().Replace('\','/') -replace '^\./'
    foreach ($pattern in Get-SzaSharedFileExclusionPatterns) {
        if ($relative -match $pattern) { return $true }
    }
    return $false
}

function Get-SzaTicketDeclaredDomains {
    # No output means absent. Keep "none" distinct from an absent header.
    param([string]$RepoPath, [string]$SpecPath)
    $headers = @(foreach ($line in Get-Content -LiteralPath $SpecPath -TotalCount 40 -ErrorAction Stop) {
        if ($line -match '^##\s') { break }
        if ($line -match '^\s*\*\*Domains:\*\*') { $line }
    })
    if (!$headers.Count) { return }
    if ($headers.Count -ne 1) { return 'Code' }
    $value = ($headers[0] -replace '^\s*\*\*Domains:\*\*','').Trim()
    if ($value -in 'none','Code') { return $value }
    $profile = Get-Content -Raw -LiteralPath (Join-Path $RepoPath '.sza-profile.json') -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $names = @($profile.locks.domains | Where-Object type -eq Code | ForEach-Object name)
    $claims = $value -split '\s*,\s*'
    foreach ($claim in $claims) {
        if ($claim -notin $names -or $claim -notmatch '^Code\..+') { return 'Code' }
    }
    return $claims
}

function Get-SzaTacticalTargetPaths {
    param([string]$SpecPath, [Alias('PlanDir')][string]$TacticalDir)
    if (!$TacticalDir) { $TacticalDir = [IO.Path]::ChangeExtension($SpecPath, $null) }
    $files = @($SpecPath)
    if (Test-Path -LiteralPath $TacticalDir -PathType Container -ErrorAction Stop) {
        $files += Get-ChildItem -LiteralPath $TacticalDir -File -ErrorAction Stop |
            Where-Object { $_.Name -eq 'INDEX.md' -or $_.Name -like 'PHASE_*.md' } | ForEach-Object FullName
    }
    # Match bare, linked and quoted filenames, including root controls without an extension.
    $token = '(?<![\w./\\-])(?:[A-Za-z]:)?(?:[./\\\w-]*[/\\])?[\w.-]*\.[a-zA-Z][\w-]*\b|(?<![\w./\\-])(?:[\w.-]+[/\\])+[\w.-]+|(?<![\w.-])CANON_VERSION\b'
    foreach ($file in $files) {
        $folder = $file -ne $SpecPath
        $active = $folder
        $skip = $false
        foreach ($line in Get-Content -LiteralPath $file -ErrorAction Stop) {
            if ($line -match '^#{1,2}\s+(.+)$') {
                $heading = $Matches[1].Trim()
                $skip = $heading -match '^(0\b|(?:\d+\.?\s+)?Last Audit\b)'
                $active = $folder -or $heading -match '^(?:\d+\.?\s+)?(Tactical Plan|Plan|Files Touched)\b'
            }
            if ($skip) { continue }
            if ($line -match '^\s*(?:-\s*)?\*\*Files touched:\*\*') { $active = $true }
            if (!$active) { continue }
            foreach ($m in [regex]::Matches($line, $token)) { $m.Value }
        }
    }
}

$script:TicketLockHelpers = $null
function Get-SzaTicketLockHelpers {
    # Keep lock tables private to this runspace so the caller's profile and tables stay untouched.
    if (!$script:TicketLockHelpers) {
        $script:TicketLockHelpers = New-Module -ArgumentList $PSScriptRoot -ScriptBlock {
            param($dir)
            . (Join-Path $dir 'agent-lock.ps1')
            Export-ModuleMember -Function @()
        }
    }
    return $script:TicketLockHelpers
}

function Get-SzaPathScopeVerdict {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Path,
        [AllowEmptyCollection()][string[]]$AllowedDomains = @()
    )
    $ErrorActionPreference = 'Stop'
    $root = (Resolve-Path -LiteralPath $RepoPath -ErrorAction Stop).Path
    $rootFull = [IO.Path]::GetFullPath($root).TrimEnd('\', '/')
    $rootPrefix = $rootFull + [IO.Path]::DirectorySeparatorChar
    $profile = Get-Content -Raw -LiteralPath (Join-Path $root '.sza-profile.json') -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $allowedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($rawAllowed in @($AllowedDomains)) {
        foreach ($part in (([string]$rawAllowed) -split ',')) {
            $item = $part.Trim()
            if ($item) { [void]$allowedSet.Add($item) }
        }
    }
    $allowAll = $allowedSet.Contains('Code')
    $defaults = & (Get-SzaTicketLockHelpers) {
        param($repo, $config)
        $script:SzaProjectRootCache = $repo
        $script:SzaProfileCache = $config
        $script:AgentLockDomainTable = @(foreach ($entry in $config.locks.domains) {
            [pscustomobject]@{ Domain = $entry.name; Type = $entry.type; Rank = [int]$entry.rank }
        })
        $script:AgentLockPathRules = @(Get-AgentLockPathRules)
        $code = @(Get-AgentLockDomainTable | Where-Object Type -eq Code | ForEach-Object Domain)
        if (!$code.Count) { throw 'Profile declares no Code lock domains.' }
        [pscustomobject]@{
            specsDir = [string]$script:SzaProfileDefaults.paths.specsDir
            tempDir  = [string]$script:SzaProfileDefaults.paths.tempDir
        }
    } $root $profile

    $exemptSeen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $exemptPrefixes = [Collections.Generic.List[string]]::new()
    $exemptCandidates = [Collections.Generic.List[string]]::new()
    $exemptCandidates.Add($defaults.specsDir)
    $exemptCandidates.Add($defaults.tempDir)
    if ($profile.PSObject.Properties['paths'] -and $profile.paths) {
        foreach ($pathKey in 'specsDir', 'specArchiveDir', 'tempDir') {
            if ($profile.paths.PSObject.Properties[$pathKey] -and $profile.paths.$pathKey) {
                $exemptCandidates.Add([string]$profile.paths.$pathKey)
            }
        }
    }
    foreach ($cand in $exemptCandidates) {
        $norm = ($cand.Replace('\', '/').Trim() -replace '^\./').TrimEnd('/')
        if (!$norm -or [IO.Path]::IsPathRooted($norm)) { continue }
        $prefix = $norm + '/'
        if ($exemptSeen.Add($prefix)) { $exemptPrefixes.Add($prefix) }
    }

    foreach ($rawPath in @($Path)) {
        if ([string]::IsNullOrWhiteSpace($rawPath)) { continue }
        $trimmed = ([string]$rawPath).Trim()
        $candidate = if ([IO.Path]::IsPathRooted($trimmed)) {
            [IO.Path]::GetFullPath($trimmed)
        } else {
            [IO.Path]::GetFullPath([IO.Path]::Combine($rootFull, $trimmed))
        }
        if ($candidate.TrimEnd('\', '/') -ieq $rootFull) {
            $rel = ''
        } elseif (!$candidate.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            [pscustomobject]@{
                path    = $candidate.Replace('\', '/')
                allowed = $true
                domains = [string[]]@()
                why     = 'outsideRepo'
            }
            continue
        } else {
            $rel = $candidate.Substring($rootPrefix.Length).Replace('\', '/')
        }

        $isExempt = $false
        foreach ($prefix in $exemptPrefixes) {
            if ($rel.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                $isExempt = $true
                break
            }
        }
        if ($isExempt) {
            [pscustomobject]@{
                path    = $rel
                allowed = $true
                domains = [string[]]@()
                why     = 'exempt'
            }
            continue
        }

        # Run outside the private module so nested/function callers keep their own helper lookup.
        if (Test-SzaSharedExcludedPath $rel) {
            [pscustomobject]@{
                path    = $rel
                allowed = [bool]$allowAll
                domains = [string[]]@('Code')
                why     = 'sharedExcluded'
            }
            continue
        }

        $resolved = [string[]]@(& (Get-SzaTicketLockHelpers) {
            param($relPath)
            Resolve-CodeDomainsForPaths -Path @($relPath)
        } $rel)
        if (!$resolved.Count) {
            [pscustomobject]@{
                path    = $rel
                allowed = $true
                domains = [string[]]@()
                why     = 'exempt'
            }
            continue
        }
        $inScope = $allowAll -or (@($resolved | Where-Object { !$allowedSet.Contains($_) }).Count -eq 0)
        [pscustomobject]@{
            path    = $rel
            allowed = [bool]$inScope
            domains = $resolved
            why     = if ($inScope) { 'inScope' } else { 'outOfDomain' }
        }
    }
}

function Resolve-SzaTicketLockDomains {
    param([string]$RepoPath, [string]$SpecPath, [Alias('PlanDir')][string]$TacticalDir)
    $exclusive = [pscustomobject]@{ exclusive = $true; domains = @('Code'); buildDomains = @() }
    $ErrorActionPreference = 'Stop'
    try {
        $root = (Resolve-Path -LiteralPath $RepoPath).Path
        if (![IO.Path]::IsPathRooted($SpecPath)) { $SpecPath = Join-Path $root $SpecPath }
        $declared = @(Get-SzaTicketDeclaredDomains $root $SpecPath)
        if ('Code' -in $declared) { return $exclusive }
        $targets = @(Get-SzaTacticalTargetPaths $SpecPath $TacticalDir)
        if (!$targets.Count -and !$declared.Count) { return $exclusive }
        $profile = Get-Content -Raw -LiteralPath (Join-Path $root '.sza-profile.json') | ConvertFrom-Json
        & (Get-SzaTicketLockHelpers) {
            param($repo, $config, $paths, $header, $closed)
            $script:SzaProjectRootCache = $repo
            $script:SzaProfileCache = $config
            $script:AgentLockDomainTable = @(foreach ($entry in $config.locks.domains) {
                [pscustomobject]@{ Domain = $entry.name; Type = $entry.type; Rank = [int]$entry.rank }
            })
            $script:AgentLockPathRules = @(Get-AgentLockPathRules)
            $code = @(Get-AgentLockDomainTable | Where-Object Type -eq Code | ForEach-Object Domain)
            if (!$code.Count) { return $closed }
            $normalized = @(ConvertTo-AgentLockHandoffPaths -Path $paths)
            $specPrefix = $script:SzaProfileDefaults.paths.specsDir + '/'
            $work = @($normalized | Where-Object { !$_.StartsWith($specPrefix, [StringComparison]::OrdinalIgnoreCase) })
            foreach ($path in $normalized) {
                if ($path -match '(^|/)\.\.(/|$)|^/|^[A-Za-z]:' ) { return $closed }
            }
            foreach ($path in $work) {
                if (Test-SzaSharedExcludedPath $path) { return $closed }
                # The canonical resolver expands unknowns to all concrete domains.
                # Preserve the distinction from a legitimate all-domain plan.
                $rule = $script:AgentLockPathRules | Where-Object { $path -match $_.Pattern } | Select-Object -First 1
                if (!$rule -or ($null -ne $rule.Domain -and $rule.Domain -notin $code)) { return $closed }
            }
            $derived = @(if ($work.Count) { Resolve-CodeDomainsForPaths -Path $work })
            if ($header.Count) {
                foreach ($name in $header) {
                    if ($name -ne 'none' -and $name -notin $code) { return $closed }
                }
                foreach ($name in $derived) { if ($name -notin $header) { return $closed } }
                $derived = @($code | Where-Object { $_ -in $header })
            }
            $builds = @(foreach ($build in Get-AgentLockDomainTable | Where-Object Type -eq Build) {
                foreach ($compiled in Get-AgentLockCompiledCodeDomains $build.Domain) {
                    if ($compiled -in $derived -and $compiled -notin 'Code.Scripts','Code.Canon') { $build.Domain }
                }
            })
            [pscustomobject]@{ exclusive = $false; domains = $derived; buildDomains = $builds }
        } $root $profile $targets $declared $exclusive
    } catch {
        Write-Verbose "Exclusive ticket claim: $_"
        return $exclusive
    }
}
