<#
check-compliance.ps1 - canon compliance gate. Runs INSIDE a target project repo and returns non-zero
when that repo violates the canon.

This is the mechanism that stops the drift. check-rules.ps1 validates the canon's own text; this one
validates a project against it. A rule that this script cannot assert will drift - that is a law, not a
shortcoming, so keep the checks mechanical and the false-positive rate at zero.

Groups:
  CANON  adoption stamp, staleness, a stamp ahead of the canon, mirror banners
  RULES  the agent-rules file: canon pointer, no restatement, no self-declared fork
  MEM    an agent-memory index on disk stays within the 200 lines / 8,000 chars that are loaded (MEM01, advisory)
  CI     workflows holding a write token or a secret pin third-party actions by commit (CI01, advisory)
  REL    release scripts with console-input markers (REL01, advisory); release queue sequential release marker
         consistency (REL02, advisory, TASK-FLOW 0.55 rule 14)
  HOOK   the enforcement layer: every registered hook is in the inventory table
  LAY    layout, ledger, public-vs-local contents boundary (LAY07) and canonical skeleton (LAY08, REPO-LAYOUT 0.13)
  PROF   harness profile compile check (PROF01, advisory) and dot-sourced forwarder function collisions (PROF02, advisory)
  FLOW   the task flow stands: profile, ledger, launcher (FLOW01-FLOW03, advisory, opt-in via -CheckTaskFlow)
  CTR    shared contracts: pointers not copies, the catalog path, and agent discovery of product commands
  SEC    secrets and committed artifacts (SEC05, advisory: a source file hidden by a name glob)
  VER    version shape and channel manifests
  SURF   product surfaces: privacy page, SEO block, sitemap/robots, promotion traps (rating, keywords)
  STYLE  house text style in prose and user-visible UI text

Exit codes: 0 = clean; 1 = violations; 2 = internal error, or could not verify (run under Windows PowerShell
5.1, which misreads the BOM-less UTF-8 repo files - use pwsh 7+; an id in -Only/-Skip that names no check of
this script; -Only naming only FLOW checks without -CheckTaskFlow - each prints a line and verifies nothing).

Usage:
  pwsh -File tools/check-compliance.ps1                      # target = repo at cwd
  pwsh -File tools/check-compliance.ps1 -RepoRoot P:\X -Strict
  pwsh -File tools/check-compliance.ps1 -Json | ConvertFrom-Json
  pwsh -File tools/check-compliance.ps1 -Only SZA-CANON03,SZA-CTR04   # run just these checks (comma list)
  pwsh -File tools/check-compliance.ps1 -Skip SZA-STYLE01             # run all but these (comma list)
  pwsh -File tools/check-compliance.ps1 -ListChecks          # list all valid check ids (supports -Json)
  pwsh -File tools/check-compliance.ps1 -PrintDigest         # canon core digest, for a stamp
  pwsh -File tools/check-compliance.ps1 -IncludeUntracked    # also judge untracked, non-ignored files
  pwsh -File tools/check-compliance.ps1 -CheckTaskFlow       # also run group FLOW (off by default)

The git-scoped checks judge tracked files. A repo with no commit yet (adoption runs before the first one)
is judged on its tracked and untracked, non-ignored files instead - what the first commit would hold - and
the run says so; -IncludeUntracked asks for that set on any repo. A -RepoRoot that is not itself a git
repository root is judged with git-scoped checks skipped, and the run says that too (`fileSet` names the
non-git state). Local-file mode (REPO-LAYOUT 0.12 rule 8):
root agent-rules files (CLAUDE.md, AGENTS.md, GEMINI.md), .claude/rules/*.md, agent memory indexes
(memory/MEMORY.md, .claude/agent-memory/*/MEMORY.md) and docs/contracts/*.md are read from disk whether
tracked or gitignored, while SZA-LAY07 flags any tracked local-only file in public repositories.

-Json prints repo, canonVersion, canonDigest, fileSet, only, skip, errors, warnings and findings. `only` and
`skip` are the -Only and -Skip lists as split and trimmed (empty arrays on a full run), so a consumer can tell
a filtered run from a full one; the text run says the same in its verdict line.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot,
    [string]$CanonRoot,
    [switch]$Strict,
    [string[]]$Only,
    [string[]]$Skip,
    [switch]$Json,
    [switch]$ListChecks,
    [switch]$PrintDigest,
    [switch]$IncludeUntracked,
    [switch]$CheckTaskFlow,
    [switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot 'harness/_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

function Get-ComplianceLineCount {
    param([AllowEmptyString()][string]$Text)
    if ($Text.Length -eq 0) { return 0 }
    $trimmed = if ($Text.EndsWith("`r`n")) { $Text.Substring(0, $Text.Length - 2) }
               elseif ($Text.EndsWith("`n") -or $Text.EndsWith("`r")) { $Text.Substring(0, $Text.Length - 1) }
               else { $Text }
    return ([regex]::Split($trimmed, "`r`n|`n|`r")).Count
}

function Get-ComplianceTextOrEmpty {
    param([Parameter(Mandatory)][string]$Path)
    try { return (Get-SzaFileDoText -Path $Path -PreserveEol) } catch { return '' }
}

function Get-ComplianceLinkTarget {
    param([Parameter(Mandatory)][string]$Path)
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOperation 'info') {
        $res = Invoke-SzaFileDoJson -Operation 'info' -Arguments @($full, 'info') -AllowExitCodes @(0, 11)
        if ($res.Available -and $res.Ok -and $res.Json -and $res.Json.data) {
            $d = $res.Json.data
            if ($d.PSObject.Properties['isLink'] -and [bool]$d.isLink -and
                $d.PSObject.Properties['linkTarget'] -and $d.linkTarget) {
                return @([string]$d.linkTarget)
            }
            return @()
        }
        if ($res.Available -and $res.ExitCode -eq 11) { return @() }
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -and $item.Target) { return @($item.Target) }
    return @()
}

function Find-ComplianceTextMatches {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Pattern,
        [int]$MaxMatches = 0
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOperation 'find-text') {
        $argsList = New-Object System.Collections.Generic.List[string]
        [void]$argsList.Add('find-text')
        [void]$argsList.Add($full)
        [void]$argsList.Add('--pattern')
        [void]$argsList.Add($Pattern)
        [void]$argsList.Add('--regex')
        [void]$argsList.Add('--ignore-case')
        if ($MaxMatches -gt 0) {
            [void]$argsList.Add('--max-matches')
            [void]$argsList.Add([string]$MaxMatches)
        }
        $res = Invoke-SzaFileDoJson -Operation 'find-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0)
        if ($res.Available -and $res.Ok -and $res.Json -and $res.Json.data -and $res.Json.numbers) {
            $n = $res.Json.numbers
            if ([int]$n.skippedBinary -eq 0 -and [int]$n.skippedEncoding -eq 0 -and
                [int]$n.skippedTooLarge -eq 0 -and [int]$n.unreadableCount -eq 0) {
                return @($res.Json.data.matches | Where-Object { $_ } | ForEach-Object {
                    [pscustomobject]@{
                        LineNumber = [int]$_.line
                        Value      = [string]$_.match
                        Line       = [string]$_.snippet
                    }
                })
            }
        }
    }
    $rawHits = @(Select-String -LiteralPath $Path -Pattern $Pattern)
    if ($MaxMatches -gt 0) { $rawHits = @($rawHits | Select-Object -First $MaxMatches) }
    return @($rawHits | ForEach-Object {
        [pscustomobject]@{
            LineNumber = [int]$_.LineNumber
            Value      = [string]$_.Matches[0].Value
            Line       = [string]$_.Line
        }
    })
}

if ($ListChecks) {
    $knownCheckIds = @([regex]::Matches((Get-SzaFileDoText -Path $PSCommandPath -PreserveEol), "'(SZA-[A-Z]+\d+)'") |
                       ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    if ($Json) {
        [pscustomobject]@{ checks = @($knownCheckIds) } | ConvertTo-Json -Depth 3
        exit 0
    }
    $grouped = [ordered]@{}
    foreach ($id in $knownCheckIds) {
        $grp = if ($id -match '^SZA-([A-Z]+)\d+$') { $Matches[1] } else { 'OTHER' }
        if (-not $grouped.Contains($grp)) { $grouped[$grp] = New-Object System.Collections.Generic.List[string] }
        $grouped[$grp].Add($id)
    }
    foreach ($grp in $grouped.Keys) {
        $suffix = if ($grp -eq 'FLOW') { ' (opt-in via -CheckTaskFlow)' } else { '' }
        Write-Host ("{0,-6} {1}{2}" -f $grp, ($grouped[$grp] -join ', '), $suffix)
    }
    exit 0
}

# -Only / -Skip take a comma list. Through `pwsh -File`, the form the header documents, `-Only A,B` binds as ONE
# element 'A,B', which matches no check id: every finding was filtered out and the run printed a clean
# "0 error(s), 0 warning(s)" with exit 0 - a green that observed nothing. So the lists are split here, and an id
# that names no check of this script is "could not verify" (exit 2), never a filtered-to-empty verdict.
$Only = @($Only | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Skip = @($Skip | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $PrintDigest -and ($Only.Count -gt 0 -or $Skip.Count -gt 0)) {
    $knownCheckIds = @([regex]::Matches((Get-SzaFileDoText -Path $PSCommandPath -PreserveEol), "'(SZA-[A-Z]+\d+)'") |
                       ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $unknownCheckIds = @(@($Only) + @($Skip) | Where-Object { $knownCheckIds -notcontains $_ } | Sort-Object -Unique)
    if ($unknownCheckIds.Count -gt 0) {
        Write-Host "check-compliance: unknown check id in -Only/-Skip: $($unknownCheckIds -join ', ') - nothing was verified."
        Write-Host "Valid check ids: $($knownCheckIds -join ', ')"
        Write-Host "Tip: run with -ListChecks to list ids by group; separate several with commas."
        exit 2
    }
    # Group FLOW runs only behind -CheckTaskFlow: asking for nothing but FLOW ids without it would again be a
    # clean verdict over zero checks.
    if ($Only.Count -gt 0 -and -not $CheckTaskFlow -and @($Only | Where-Object { $_ -notlike 'SZA-FLOW*' }).Count -eq 0) {
        Write-Host "check-compliance: -Only names only FLOW checks, and group FLOW is off without -CheckTaskFlow - nothing was verified."
        exit 2
    }
}

# Host guard. Windows PowerShell 5.1 reads a BOM-less UTF-8 file as ANSI, and nearly every repo file this
# gate judges is exactly that - so under 5.1 the house-style checks report em-dashes that are not there
# and fail a clean repo. Refusing to run is the only honest answer: exit 2 is "could not verify", never
# a verdict. -PrintDigest is exempt - it reads the canon through ReadAllText, which detects UTF-8.
if ($PSVersionTable.PSVersion.Major -lt 7 -and -not $PrintDigest) {
    Write-Host "check-compliance: needs PowerShell 7+ (running $($PSVersionTable.PSVersion)) - Windows PowerShell 5.1 misreads UTF-8 repo files and would report false errors. Run it with: pwsh -File tools/check-compliance.ps1"
    exit 2
}

try {
    . (Join-Path $PSScriptRoot 'lib/schema-carrier.ps1')
    # ---------------------------------------------------------------- setup

    if (-not $CanonRoot) {
        $CanonRoot = Split-Path $PSScriptRoot -Parent
        if (-not (Test-SzaFileDoPath -Path (Join-Path $CanonRoot 'rules'))) {
            $toolsDirTargets = @(Get-ComplianceLinkTarget -Path $PSScriptRoot)
            if ($toolsDirTargets.Count -gt 0 -and $toolsDirTargets[0]) {
                $CanonRoot = Split-Path $toolsDirTargets[0] -Parent
            }
        }
    }
    $rulesDir = Join-Path $CanonRoot 'rules'
    if (-not (Test-SzaFileDoPath -Path $rulesDir)) { throw "canon rules/ not found under '$CanonRoot'" }

    # The core digest covers the RULE DOCS ONLY. README.md, the contrib records and templates are
    # excluded on purpose: a change to one project's own record must never mark every repo stale.
    # One implementation, shared with the portfolio doctor (harness/portfolio/lib/health.ps1).
    . (Join-Path $PSScriptRoot 'lib/canon-digest.ps1')

    $canonVersionFile = Join-Path $CanonRoot 'CANON_VERSION'
    $canonVersion = if (Test-SzaFileDoPath -Path $canonVersionFile) {
        (Get-SzaFileDoText -Path $canonVersionFile -PreserveEol).Trim()
    } else { 'unknown' }
    $canonDigest = Get-SzaCanonCoreDigest $rulesDir

    if ($PrintDigest) {
        if ($Json) {
            # For the adoption run: the two values it writes into a stamp, machine-readable (REPO-STAMP 0.14).
            [pscustomobject]@{ canonVersion = $canonVersion; coreDigest = $canonDigest; docDigests = (Get-SzaCanonDocDigests $rulesDir) } |
                ConvertTo-Json -Depth 4
            exit 0
        }
        Write-Host "canon version: $canonVersion"
        Write-Host "coreDigest:    $canonDigest"
        exit 0
    }

    if (-not $RepoRoot) {
        $top = & git rev-parse --show-toplevel 2>$null
        $RepoRoot = if ($LASTEXITCODE -eq 0 -and $top) { $top.Trim() } else { (Get-Location).Path }
    }
    $RepoRoot = Resolve-SzaFileDoRealPath -Path $RepoRoot
    if (-not (Test-SzaFileDoPath -Path $RepoRoot)) { throw "repo root '$RepoRoot' does not exist" }

    $findings = New-Object System.Collections.Generic.List[object]
    $script:Exemptions = @()

    function Add-Finding {
        param(
            [Parameter(Mandatory)][string]$Id,
            [Parameter(Mandatory)][string]$Severity,   # error | warn
            [string]$Path = '',
            [int]$Line = 0,
            [Parameter(Mandatory)][string]$Message,
            [string]$Fix = ''
        )
        if ($Only -and $Only -notcontains $Id) { return }
        if ($Skip -and $Skip -contains $Id) { return }
        # A declared exemption suppresses the finding for as long as it stands in the stamp. Nothing expires
        # (REPO-STAMP rule 6 as amended 2026-11-18): an `until` date in it is history and is not read.
        foreach ($ex in $script:Exemptions) {
            if ($ex.id -ne $Id) { continue }
            if ($ex.path -and $Path -notlike $ex.path) { continue }
            return
        }
        $sev = if ($Strict -and $Severity -eq 'warn') { 'error' } else { $Severity }
        $findings.Add([pscustomobject]@{
            id = $Id; severity = $sev; path = $Path; line = $Line; message = $Message; fix = $Fix
        })
    }

    function Test-Enabled {
        param([string]$Id)
        if ($Only -and $Only -notcontains $Id) { return $false }
        if ($Skip -and $Skip -contains $Id) { return $false }
        return $true
    }

    function Format-Lines {
        param($Lines)
        $sorted = @($Lines | Sort-Object)
        if ($sorted.Count -le 8) { return ($sorted -join ', ') }
        return (($sorted | Select-Object -First 8) -join ', ') + ", +$($sorted.Count - 8) more"
    }

    function Join-RepoPath { param([string]$Relative) Join-Path $RepoRoot $Relative }
    function Test-RepoPath { param([string]$Relative) (Test-SzaFileDoPath -Path (Join-RepoPath $Relative)) }

    # Tracked files, when -RepoRoot is itself a git repository root. A plain directory nested
    # inside another repository (a new folder before git init, or a gitignored temp folder) is NOT
    # judged through the enclosing index: rev-parse --show-toplevel names that enclosing root, which
    # never equals the resolved -RepoRoot. Everything git-scoped stays skipped off-git, and the run
    # says so in fileSet instead of reporting "tracked" over zero files.
    $isGit = (Test-SzaFileDoPath -Path (Join-Path $RepoRoot '.git'))
    if (-not $isGit) {
        $gitTop = & git -C $RepoRoot rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -eq 0 -and $gitTop) {
            $topPath = $gitTop.Trim().Replace('/', '\').TrimEnd('\')
            $isGit = ($topPath -ieq $RepoRoot.TrimEnd('\'))
        }
    }
    $tracked = @()
    $unborn = $false
    $fileSet = 'tracked'
    if ($isGit) {
        # A repo with no commit has an empty index until its first `git add`, so judging tracked files
        # alone would report "no agent-instructions file" beside a CLAUDE.md on disk.
        $null = & git -C $RepoRoot rev-parse --verify --quiet HEAD 2>$null
        $unborn = $LASTEXITCODE -ne 0
        if ($IncludeUntracked -or $unborn) {
            $tracked = @(& git -C $RepoRoot ls-files --cached --others --exclude-standard 2>$null | Sort-Object -Unique)
            $fileSet = if ($unborn) { 'tracked and untracked, non-ignored (no commit yet)' } else { 'tracked and untracked, non-ignored' }
        }
        else {
            $tracked = @(& git -C $RepoRoot ls-files 2>$null)
        }
        if ($LASTEXITCODE -ne 0) { $tracked = @() }
    }
    else {
        $fileSet = 'non-git directory (git-scoped checks skipped)'
    }

    # ------------------------------------------------------- group CANON

    $stampPath = Join-RepoPath '.sza-canon.json'
    $stamp = $null
    $stampParsed = $false
    if (-not (Test-SzaFileDoPath -Path $stampPath)) {
        Add-Finding -Id 'SZA-CANON01' -Severity 'error' -Path '.sza-canon.json' `
            -Message 'no canon adoption stamp' `
            -Fix 'Run the adopt-canon skill, or copy <canon>/templates/.sza-canon.json and fill it.'
    }
    else {
        try { $stamp = Get-SzaFileDoText -Path $stampPath -PreserveEol | ConvertFrom-Json; $stampParsed = $true }
        catch {
            Add-Finding -Id 'SZA-CANON02' -Severity 'error' -Path '.sza-canon.json' `
                -Message "stamp is not valid JSON: $_" -Fix 'See <canon>/templates/.sza-canon.json.'
        }
        if ($stampParsed) {
            try { Assert-SzaSchemaCarrier $stamp 'schemaVersion' 'REPO-STAMP' }
            catch {
                Add-Finding -Id 'SZA-CANON02' -Severity 'error' -Path '.sza-canon.json' -Message $_.Exception.Message
                if ($Json) {
                    [pscustomobject]@{
                        repo = $RepoRoot; canonVersion = $canonVersion; canonDigest = $canonDigest; fileSet = $fileSet
                        only = @($Only); skip = @($Skip)
                        errors = 1; warnings = 0; findings = $findings
                    } | ConvertTo-Json -Depth 6
                } else { $_.Exception.Message }
                exit 1
            }
        }
    }

    if ($stamp) {
        if ($null -ne $stamp.PSObject.Properties['role'] -and
                $stamp.role -notin @('product', 'canon-home', 'portfolio', 'internal')) {
            Add-Finding -Id 'SZA-CANON08' -Severity 'warn' -Path '.sza-canon.json' `
                -Message "unknown stamp role '$($stamp.role)'; treating it as product with strict product checks" `
                -Fix 'Use a documented REPO-STAMP role.'
            $stamp.role = 'product'
        }
        if ($stamp.exemptions) { $script:Exemptions = @($stamp.exemptions) }
        foreach ($key in @('canon', 'overlay', 'ledgerShape')) {
            if ($null -eq $stamp.$key) {
                Add-Finding -Id 'SZA-CANON02' -Severity 'error' -Path '.sza-canon.json' `
                    -Message "stamp missing key '$key'" -Fix 'See <canon>/templates/.sza-canon.json.'
            }
        }
        foreach ($key in @('version', 'coreDigest', 'model')) {
            if ($stamp.canon -and $null -eq $stamp.canon.$key) {
                Add-Finding -Id 'SZA-CANON02' -Severity 'error' -Path '.sza-canon.json' `
                    -Message "stamp missing key 'canon.$key'" -Fix 'See <canon>/templates/.sza-canon.json.'
            }
        }

        # SZA-CANON03 - staleness ladder. The digest, not a git SHA: a SHA fires on every repo
        # whenever any contrib record changes, which is a 100% false-positive rate.
        # The canon's own repository holds the rule set and is never stale against it (REPO-STAMP rule 5, 0.14).
        if ($stamp.canon.coreDigest -and $stamp.canon.coreDigest -ne $canonDigest -and $stamp.role -ne 'canon-home') {
            # $adopted must already hold a [datetime] for the [ref] overload to bind - a $null seed makes
            # TryParse throw "cannot find an overload", and on this path only, so it survives every run
            # where the digest still matches.
            $adopted = [datetime]::MinValue
            $parsed = $false
            # Age runs from the last reconciliation when the stamp records one, else from first adoption
            # (REPO-STAMP rule 4): a repo reconciled last month is not "old" because it was adopted in March.
            $ageSource = 'unknown'
            foreach ($dateKey in @('reconciledOn', 'adoptedOn')) {
                $dateText = [string]$stamp.canon.$dateKey
                if ([datetime]::TryParseExact($dateText, 'yyyy-MM-dd',
                        [Globalization.CultureInfo]::InvariantCulture,
                        [Globalization.DateTimeStyles]::None, [ref]$adopted)) {
                    $parsed = $true
                    $ageSource = "canon.$dateKey"
                    break
                }
            }
            # A differing digest is a warning at any age (RULE-DELIVERY rule 5, 0.13): the age is reported, never judged.
            $ageDetail = if ($parsed) { "$(((Get-Date) - $adopted).Days) days from $ageSource" } else { 'unknown age' }
            # canon.docDigests (REPO-STAMP 0.14) names what changed since the stamp was written. A stamp without
            # the map, or with one that is not an object, says "unknown" and the whole rule set is re-read.
            $changedDocs = 'unknown - the stamp has no canon.docDigests'
            $stampDocs = $stamp.canon.PSObject.Properties['docDigests']
            if ($null -ne $stampDocs -and $stampDocs.Value -is [System.Management.Automation.PSCustomObject]) {
                $stampMap = @{}
                foreach ($p in $stampDocs.Value.PSObject.Properties) { $stampMap[$p.Name] = [string]$p.Value }
                $liveMap = Get-SzaCanonDocDigests $rulesDir
                $names = @(@($liveMap.Keys) + @($stampMap.Keys) | Sort-Object -Unique)
                $differing = @($names | Where-Object { [string]$liveMap[$_] -cne [string]$stampMap[$_] })
                $changedDocs = if ($differing.Count -gt 0) { $differing -join ', ' } else { 'unknown - canon.docDigests names no difference' }
            }
            Add-Finding -Id 'SZA-CANON03' -Severity 'warn' -Path '.sza-canon.json' `
                -Message "adoption is stale: stamp digest $($stamp.canon.coreDigest) vs canon $canonDigest (canon $canonVersion; $ageDetail); changed rule docs: $changedDocs" `
                -Fix 'Re-read the changed rule docs named above (every rule doc when unknown), reconcile, then update canon.version, canon.coreDigest, canon.docDigests and canon.reconciledOn through adopt-canon.'
        }

        # SZA-CANON07 - the stamp names a canon version NEWER than the canon's own. That is not
        # staleness, it is corruption: staleness is normal and expected after every canon bump, being
        # ahead never is. It was a WARN under CANON03 for ten days in one repo and nobody saw it, because
        # a warn is what a stale stamp looks like too. Hence its own id, at error.
        if ($stamp.canon.version -and $canonVersion -ne 'unknown') {
            function Compare-DottedVersion {
                param([string]$A, [string]$B)   # -1 A<B, 0 equal, 1 A>B; $null if either is not dotted-numeric
                $pa = @($A.Trim() -split '\.')
                $pb = @($B.Trim() -split '\.')
                foreach ($p in ($pa + $pb)) { if ($p -notmatch '^\d+$') { return $null } }
                $n = [Math]::Max($pa.Count, $pb.Count)
                for ($k = 0; $k -lt $n; $k++) {
                    $va = if ($k -lt $pa.Count) { [int]$pa[$k] } else { 0 }
                    $vb = if ($k -lt $pb.Count) { [int]$pb[$k] } else { 0 }
                    if ($va -ne $vb) { return $(if ($va -gt $vb) { 1 } else { -1 }) }
                }
                return 0
            }
            $cmp = Compare-DottedVersion -A ([string]$stamp.canon.version) -B $canonVersion
            if ($cmp -eq 1) {
                Add-Finding -Id 'SZA-CANON07' -Severity 'error' -Path '.sza-canon.json' `
                    -Message "stamp claims canon $($stamp.canon.version), which is AHEAD of the canon's own CANON_VERSION $canonVersion - that version was never published, so the stamp matches no digest that exists" `
                    -Fix 'Do not hand-edit the number. Re-adopt against the current canon (adopt-canon), which rewrites both canon.version and canon.coreDigest from the live canon.'
            }
        }

        # SZA-CANON04 - the core plus exactly one overlay. A canon home or a portfolio page ships no
        # product, so it has no overlay to declare.
        $overlays = @($stamp.overlay)
        $needsOverlay = -not ($stamp.role -in @('canon-home', 'portfolio'))
        # The letters are read from the overlay headings, so a new overlay needs no change here.
        $overlayDoc = Join-Path $rulesDir 'PLATFORM_OVERLAYS.md'
        $knownOverlays = @(Find-ComplianceTextMatches -Path $overlayDoc -Pattern '^## Overlay ([A-Z]) - ' |
            ForEach-Object { [regex]::Match($_.Line, '^## Overlay ([A-Z]) - ', [Text.RegularExpressions.RegexOptions]::IgnoreCase).Groups[1].Value })
        $draftFix = 'If none fits, draft a new overlay in the contrib record as a candidate core edit and keep a stamp $comment saying so until the canon adopts it (NEW_PROJECT_CHECKLIST, first step).'
        if ($overlays.Count -eq 0 -and $needsOverlay) {
            Add-Finding -Id 'SZA-CANON04' -Severity 'error' -Path '.sza-canon.json' `
                -Message 'no overlay declared' -Fix "Declare one of $($knownOverlays -join ' ') - see PLATFORM_OVERLAYS.md. $draftFix"
        }
        elseif ($overlays.Count -gt 1 -and -not (@($stamp.editions).Count -or @($stamp.shapes).Count)) {
            Add-Finding -Id 'SZA-CANON04' -Severity 'error' -Path '.sza-canon.json' `
                -Message "more than one overlay ($($overlays -join ', ')) without an editions or shapes entry" `
                -Fix 'A project reads the core then exactly one overlay. Several overlays means editions - declare them.'
        }
        foreach ($o in $overlays) {
            if ($knownOverlays.Count -and [string]$o -cnotin $knownOverlays) {
                Add-Finding -Id 'SZA-CANON04' -Severity 'warn' -Path '.sza-canon.json' `
                    -Message "overlay '$o' is not in PLATFORM_OVERLAYS.md (the canon has $($knownOverlays -join ' '))" `
                    -Fix "A drafted overlay is expected to warn until the canon adopts it. $draftFix"
            }
        }

        # SZA-CANON06 - the contrib record resolves.
        if ($stamp.canon.contribRecord) {
            $rec = Join-Path $rulesDir $stamp.canon.contribRecord
            if (-not (Test-SzaFileDoPath -Path $rec)) {
                Add-Finding -Id 'SZA-CANON06' -Severity 'warn' -Path '.sza-canon.json' `
                    -Message "contribRecord '$($stamp.canon.contribRecord)' does not resolve under the canon" `
                    -Fix 'Create it from rules/contrib/TEMPLATE.md.'
            }
        }
    }

    # SZA-CANON05 - a mirrored canon doc must carry the sync banner. An unmarked copy is a silent fork.
    if (Test-Enabled 'SZA-CANON05') {
        $canonDocNames = @(Get-SzaFileDoChildFiles -Path $rulesDir -Filter '*.md' | ForEach-Object { $_.Name })
        $guidesDir = Join-RepoPath 'docs/guides'
        if (Test-SzaFileDoPath -Path $guidesDir) {
            foreach ($copy in (Get-SzaFileDoChildFiles -Path $guidesDir -Filter '*.md')) {
                if ($canonDocNames -notcontains $copy.Name) { continue }
                # A short pointer stub is neither a mirror nor a copy: a few lines that link to the canon
                # carry no rule text to drift. The cap is what keeps a real copy that merely mentions the
                # canon from slipping through - a copy is the whole document, never twelve lines.
                $stubLines = @(Get-SzaFileDoTextLines -Path $copy.FullName)
                if ($stubLines.Count -le 12 -and
                    (($stubLines -join "`n") -match '(?i)github\.com/SerZhyAle/sza-unified-rules|sza-unified-rules[/\\]')) { continue }
                $head = ($stubLines | Select-Object -First 3) -join "`n"
                if ($head -notmatch '(?i)mirror' -or $head -notmatch '(?i)unified[ _]rules') {
                    Add-Finding -Id 'SZA-CANON05' -Severity 'error' -Path "docs/guides/$($copy.Name)" -Line 1 `
                        -Message 'copy of a canon doc without a sync banner' `
                        -Fix 'Add the banner, or delete the copy and link the canon instead.'
                }
                elseif ($head -notmatch 'digest:') {
                    Add-Finding -Id 'SZA-CANON05' -Severity 'warn' -Path "docs/guides/$($copy.Name)" -Line 1 `
                        -Message 'mirror banner uses the old SHA form, not digest:' `
                        -Fix "Re-stamp: <!-- Mirrored from Unified_Rules @ $canonVersion digest:$($canonDigest.Substring(7,12)) on <date>. Edit the canonical copy, not this. -->"
                }
            }
        }
    }

    # ------------------------------------------------------- group RULES

    # REPO-LAYOUT 0.12 rule 8: root agent-rules files stay local and gitignored in public repositories,
    # so the gate reads them from disk whether tracked or gitignored (SZA-LAY07 flags tracked ones).
    $agentFiles = @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md') | Where-Object { Test-RepoPath $_ }

    if ($agentFiles.Count -eq 0) {
        Add-Finding -Id 'SZA-RULES01' -Severity 'error' -Path '.' `
            -Message 'no agent-instructions file at the repo root' `
            -Fix 'Add CLAUDE.md and/or AGENTS.md - see NEW_PROJECT_CHECKLIST.md.'
    }

    # Split a markdown file into bullet/heading/table blocks with their continuations.
    # Line granularity gives false positives from wrapped prose; whole paragraphs over-suppress list
    # items. Bullet granularity is the level that actually separates the two.
    function Get-MarkdownBlocks {
        param([string]$FullPath)
        $blocks = @()
        $cur = $null
        $curLine = 0
        $inFence = $false
        $n = 0
        foreach ($line in (Get-SzaFileDoTextLines -Path $FullPath)) {
            $n++
            if ($line -match '^\s*```') {
                if ($cur) { $blocks += [pscustomobject]@{ line = $curLine; text = $cur }; $cur = $null }
                $inFence = -not $inFence
                continue
            }
            if ($inFence) { continue }
            if ($line -match '^\s*$') {
                if ($cur) { $blocks += [pscustomobject]@{ line = $curLine; text = $cur }; $cur = $null }
                continue
            }
            $isNew = $line -match '^\s*([-*+]|\d+\.)\s' -or $line -match '^#{1,6}\s' -or $line -match '^\s*\|'
            if ($isNew) {
                if ($cur) { $blocks += [pscustomobject]@{ line = $curLine; text = $cur } }
                $cur = $line
                $curLine = $n
                # A heading with no body text must never score - it is a section label, not a rule.
                if ($line -match '^#{1,6}\s') {
                    $blocks += [pscustomobject]@{ line = $n; text = ''; }
                    $cur = $null
                }
            }
            elseif ($cur) { $cur = "$cur $line" }
            else { $cur = $line; $curLine = $n }
        }
        if ($cur) { $blocks += [pscustomobject]@{ line = $curLine; text = $cur } }
        return $blocks
    }

    # Each entry is a rule with exactly one home in the canon. Restating it locally is the drift.
    $canonPhrases = @(
        @{ id = 'GI1';   home = 'GITHUB_INTERACTION';   re = '(?i)working tree is (the )?(source of truth|the authority|truth|authoritative)' }
        @{ id = 'GI2a';  home = 'GITHUB_INTERACTION';   re = '(?i)(commit|push)[^.\n]{0,40}only when the user (asks|requests)' }
        @{ id = 'GI2c';  home = 'GITHUB_INTERACTION';   re = '(?i)(--no-verify|skip hooks|bypass signing)' }
        @{ id = 'GI3a';  home = 'GITHUB_INTERACTION';   re = '(?i)co-authored-by' }
        @{ id = 'GI3b';  home = 'GITHUB_INTERACTION';   re = '(?i)commit(s| messages)?[^.\n]{0,60}\bEnglish\b' }
        @{ id = 'GI5';   home = 'GITHUB_INTERACTION';   re = '(?i)stale .{0,20}GITHUB_TOKEN' }
        @{ id = 'GI6';   home = 'GITHUB_INTERACTION';   re = '(?i)never run .{0,10}find|disk-wide root' }
        @{ id = 'RL1';   home = 'REPOSITORY_LAYOUT';    re = '(?i)(no secret is ever committed|never commit(ed)? (a )?secret)' }
        @{ id = 'RL2';   home = 'REPOSITORY_LAYOUT';    re = '(?i)binaries are build output|never stores a compiled release' }
        @{ id = 'DC2a';  home = 'DOCUMENTATION_CONCEPT'; re = '(?i)keep[- ]a[- ]changelog|\[Unreleased\]'; negatable = $true }
        @{ id = 'DC2b';  home = 'DOCUMENTATION_CONCEPT'; re = '(?i)never hand-bump|derived mechanically' }
        @{ id = 'DC2c';  home = 'DOCUMENTATION_CONCEPT'; re = '(?i)(a )?local build is (never|not) a release|build is not a release' }
        @{ id = 'DC5';   home = 'DOCUMENTATION_CONCEPT'; re = '(?i)(no long dashes|em[- ]dash|ellipsis */ *dash)' }
        @{ id = 'AU1';   home = 'AUTHOR';               re = "(?i)chat( with me)?:? (in )?(the owner.{0,3}s language|russian|RU\b)" }
        @{ id = 'TQ1';   home = 'TESTING_AND_QA';       re = '(?i)no claim without evidence|evidence[- ]led|evidence ladder' }
        @{ id = 'AI1';   home = 'AI_USAGE';             re = "(?i)no trailing .{0,4}what I did" }
    )

    # Pointing AT a rule is correct; re-authoring it is the drift. This is what tells them apart.
    # "house <rule>" names the portfolio-wide rule rather than re-authoring it, the same as citing the
    # doc by name - so it belongs in the suppressor.
    $canonRefRe = '(?i)Unified[ _]Rules|\bcanon\b|\bhouse\b|GITHUB_INTERACTION|DOCUMENTATION_CONCEPT|REPOSITORY_LAYOUT|AI_USAGE|AUTHOR\.md|TESTING_AND_QA|SECURITY_AND_PRIVACY|PLATFORM_OVERLAYS|RELEASE_AND_DISTRIBUTION|CHANNEL_MATRIX|DEVELOPMENT\.md|INVARIANTS|§|canon-ok|docs/[A-Z_]+\.md'

    # Naming a shape the canon OFFERS, to say this repo picked a different one, is a DELTA - not a
    # restatement. "the changelog is the engineering ledger DEV/CHANGELOG.md, not a root Keep-a-Changelog"
    # declares ledger shape 2 of the four; scoring it pushed a correct repo into writing a canon-ok comment
    # on a line that never restated a rule.
    #
    # The guard is opt-in per phrase (`negatable`) and deliberately NOT blanket, because most canon-owned
    # rules are prohibitions and there the negation IS the restatement: "never `--no-verify`" restates GI2c
    # and must keep scoring. Mark a phrase negatable only when the canon offers the named thing as one of
    # several accepted shapes, so that "not X" can only mean "this repo picked another one".
    $phraseNegationRe = "(?i)\b(not|no|never|neither|nor|without|rather than|instead of|isn't|aren't|doesn't|don't)\b"
    function Test-PhraseNegated {
        param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][int]$Index)
        $before = $Text.Substring(0, $Index)
        # Same clause, and within 60 characters. A negation past a sentence break belongs to a different
        # statement ("Never commit a secret. Bullets accrete under [Unreleased]" restates two rules), and
        # one four clauses back is not modifying this phrase. A '.' inside `DEV/CHANGELOG.md` is not a
        # break - only one followed by whitespace is.
        $breaks = [regex]::Matches($before, '[.!?;:](?=\s)')
        if ($breaks.Count) { $before = $before.Substring($breaks[$breaks.Count - 1].Index + 1) }
        if ($before.Length -gt 60) { $before = $before.Substring($before.Length - 60) }
        return [bool]($before -match $phraseNegationRe)
    }

    $forkRes = @(
        '(?i)(deliberately|intentionally|on purpose|by design)[^.]{0,120}(restat|duplicat|mirror|repeat|cop(y|ies|ied))'
        '(?i)(restat|duplicat)[a-z]*[^.]{0,60}\b(in-repo|here|locally|in this file)\b'
        '(?i)(so|to keep)[^.]{0,40}(the )?(repo|repository|file)[^.]{0,40}(stays |remains |is )?self-contained'
    )
    # A block telling you NOT to restate is the opposite of a confession. Without this guard the
    # exemplary line "Reference it, do not restate it here" scores as a fork.
    $forkNegationRe = "(?i)(\bnot\b\s*(re-?)?(state|stat\w*|duplicat\w*|cop(y|ying|ied)|mirror\w*|author\w*)|(do not|don't|does not|never|rather than|instead of|without|no need to)\s+(re-?)?(state|stat\w*|duplicat\w*|cop(y|ying)|mirror\w*|author)|(nothing|none of it|no rule\w*)\s+(is|are|was|were)\s+(re-?)?(stated|duplicated|copied|mirrored))"

    $rulesContentEnabled = (Test-Enabled 'SZA-RULES02') -or (Test-Enabled 'SZA-RULES03') -or
                           (Test-Enabled 'SZA-RULES04') -or (Test-Enabled 'SZA-RULES05') -or
                           (Test-Enabled 'SZA-RULES06')
    foreach ($af in $(if ($rulesContentEnabled) { $agentFiles } else { @() })) {
        $full = Join-RepoPath $af
        $text = Get-SzaFileDoText -Path $full -PreserveEol
        $lineCount = Get-ComplianceLineCount $text

        # A rules file that delegates wholesale to a sibling ("read CLAUDE.md, it is the contract; do not
        # fork the rules here") is the good pattern, not a missing pointer - the sibling carries it.
        $delegates = $text -match '(?i)(CLAUDE|AGENTS)\.md[^\n]{0,120}(is the|as the)[^\n]{0,40}(authoritative|canonical|single source|agent contract|contract)' -or
                     $text -match '(?i)(read|see)\s+\[?`?(CLAUDE|AGENTS)\.md[^\n]{0,80}(in full|it is the)'
        if ($delegates) { continue }

        # SZA-RULES02 - the file must point at the canon and name its consumption model.
        if ($text -notmatch '(?i)Unified[ _]Rules|sza-unified-rules') {
            Add-Finding -Id 'SZA-RULES02' -Severity 'error' -Path $af `
                -Message 'no canon pointer' `
                -Fix 'Add the pointer block: canon plugin, overlay, consumption model, contrib record.'
        }
        elseif ($text -notmatch '(?i)\b(reference|mirror)\b') {
            Add-Finding -Id 'SZA-RULES02' -Severity 'warn' -Path $af `
                -Message 'canon pointer does not name the consumption model' `
                -Fix 'State "reference" or "mirror" explicitly.'
        }

        # SZA-RULES06 - a pointer at a local absolute path is a dead pointer. It cannot be followed from
        # CI, from another machine, or by an outside contributor - which is exactly the failure that made
        # the canon unreadable before it shipped as a plugin. RULES02 only proves a pointer exists.
        foreach ($m in [regex]::Matches($text, '(?im)^.*?(?:[A-Za-z]:\\[^\s`''")]*Unified_Rules|canon[^\n]{0,60}[A-Za-z]:\\[^\s`''")]+).*$')) {
            $lineNo = ($text.Substring(0, $m.Index) -split "`n").Count
            Add-Finding -Id 'SZA-RULES06' -Severity 'error' -Path $af -Line $lineNo `
                -Message "canon pointer names a local absolute path: $($m.Value.Trim())" `
                -Fix 'Point at the plugin or the repo (github.com/SerZhyAle/sza-unified-rules). A local path is unreachable from CI, another machine, or an outside contributor.'
        }

        $blocks = Get-MarkdownBlocks -FullPath $full
        $hitIds = @{}
        foreach ($b in $blocks) {
            if (-not $b.text) { continue }
            if ($b.text -match 'canon-ok') { continue }
            if ($b.text -match $canonRefRe) { continue }
            foreach ($p in $canonPhrases) {
                # Walk every mention, not just the first: one negated mention must not excuse a genuine
                # restatement later in the same block, and a negated one must not consume the id so that
                # the real restatement in the next block goes unreported.
                $hit = $false
                foreach ($m in [regex]::Matches($b.text, $p.re)) {
                    if ($p.negatable -and (Test-PhraseNegated -Text $b.text -Index $m.Index)) { continue }
                    $hit = $true
                    break
                }
                if ($hit -and -not $hitIds.ContainsKey($p.id)) {
                    $hitIds[$p.id] = @{ line = $b.line; home = $p.home }
                }
            }
        }
        if ($hitIds.Count -gt 0) {
            $sev = if ($hitIds.Count -ge 3) { 'error' } else { 'warn' }
            $detail = ($hitIds.Keys | Sort-Object | ForEach-Object { "$($af):$($hitIds[$_].line) restates $_ (home: $($hitIds[$_].home).md)" }) -join '; '
            Add-Finding -Id 'SZA-RULES03' -Severity $sev -Path $af `
                -Message "$($hitIds.Count) canon-owned rule(s) restated locally: $detail" `
                -Fix 'These have one home in the canon. Delete the local copy and keep the pointer, or mark a genuine repo delta with <!-- canon-ok: reason -->.'
        }

        # SZA-RULES04 - a repo that has decided to fork the canon says so out loud. No threshold.
        foreach ($b in $blocks) {
            if (-not $b.text) { continue }
            # Strip markdown emphasis first: "are **not** restated here" must read as a negation, and
            # bold inside a phrase must not hide a real confession either.
            $plain = $b.text -replace '[*_`]', ''
            if ($plain -match $forkNegationRe) { continue }
            foreach ($re in $forkRes) {
                if ($plain -match $re) {
                    Add-Finding -Id 'SZA-RULES04' -Severity 'error' -Path $af -Line $b.line `
                        -Message 'self-declared duplication of the canon' `
                        -Fix 'A self-contained restatement is a fork, not a mirror. Delete the restated rules and keep the pointer, or convert them to marked mirrors under docs/guides/ and re-sync. Record the choice as a DIVERGE delta.'
                    break
                }
            }
        }

        # SZA-RULES05 - informational only. Size is not the signal; RULES03 is the real gate.
        if ($lineCount -gt 400) {
            Add-Finding -Id 'SZA-RULES05' -Severity 'warn' -Path $af `
                -Message "$lineCount lines" `
                -Fix 'Size alone is not a violation. If the bulk is architecture, move it to a registered internal doc and leave one line per trap with a pointer to it; if it is process, it belongs in the canon.'
        }
    }

    # SZA-RULES07 - the always-loaded set has a budget, because every request pays for it (AI_USAGE.md
    # section 5). A set is a head file, what it imports with an @ line, a second root file it tells every
    # session to read, and, for Claude, each rule file that has no `paths:` list. Characters, not bytes.
    # REPO-LAYOUT 0.12 rule 8: read .claude/rules/**/*.md from disk whether tracked or gitignored so
    # local area rules in public repositories remain subject to budget and routing checks.
    $rulesBudgetEnabled = (Test-Enabled 'SZA-RULES07') -or (Test-Enabled 'SZA-RULES08') -or (Test-Enabled 'SZA-RULES09')
    $ruleFiles = @()
    if ($rulesBudgetEnabled -and (Test-RepoPath '.claude/rules')) {
        $rulesRoot = Join-RepoPath '.claude/rules'
        $ruleFiles = @(Get-SzaFileDoChildFiles -Path $rulesRoot -Recurse -Filter '*.md' | ForEach-Object {
            [IO.Path]::GetRelativePath($RepoRoot, $_.FullName).Replace('\', '/')
        } | Sort-Object -Unique)
    }
    $ruleTexts = @{}
    foreach ($rf in $ruleFiles) { $ruleTexts[$rf] = Get-SzaFileDoText -Path (Join-RepoPath $rf) -PreserveEol }
    $largest = $null
    if ($rulesBudgetEnabled) {
    foreach ($head in @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md')) {
        if ($agentFiles -notcontains $head) { continue }
        $parts = [ordered]@{ $head = Get-SzaFileDoText -Path (Join-RepoPath $head) -PreserveEol }
        foreach ($m in [regex]::Matches($parts[$head], '(?m)^@([^\s]+\.md)\s*$')) {
            $imp = $m.Groups[1].Value -replace '^\./', ''
            if (Test-RepoPath $imp) { $parts[$imp] = Get-SzaFileDoText -Path (Join-RepoPath $imp) -PreserveEol }
        }
        foreach ($other in @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md')) {
            if ($other -eq $head -or $agentFiles -notcontains $other -or $parts.Contains($other)) { continue }
            $otherName = [regex]::Escape($other)
            if ($parts[$head] -match "(?i)\b(read|see)\s+\[?``?$otherName[^\n]{0,80}(in full|first|it is the)" -or
                $parts[$head] -match "(?i)$otherName[^\n]{0,60}read it (first|in full)") {
                $parts[$other] = Get-SzaFileDoText -Path (Join-RepoPath $other) -PreserveEol
            }
        }
        if ($head -eq 'CLAUDE.md') {
            foreach ($rf in $ruleFiles) {
                # The key counts only inside the first frontmatter block: no line starting with --- before it.
                if ($ruleTexts[$rf] -notmatch '(?ms)\A\uFEFF?---\r?\n(?:(?!^---).)*?^paths\s*:.*?\r?\n---') { $parts[$rf] = $ruleTexts[$rf] }
            }
        }
        $size = 0
        foreach ($v in $parts.Values) { $size += $v.Length }
        if (-not $largest -or $size -gt $largest.size) {
            $largest = @{ head = $head; size = $size; detail = (($parts.Keys | ForEach-Object { "$_ $($parts[$_].Length)" }) -join ', ') }
        }
    }
    if ($largest -and $largest.size -gt 20000) {
        $sev = if ($largest.size -gt 40000) { 'error' } else { 'warn' }
        Add-Finding -Id 'SZA-RULES07' -Severity $sev -Path $largest.head `
            -Message "always-loaded rules are $($largest.size) characters ($($largest.detail)); budget 20000, hard limit 40000" `
            -Fix 'Move detail verbatim into .claude/rules/<area>.md with a paths: list, or into a tracked document, and keep one line or table row in the core (AI_USAGE.md section 5).'
    }

    # SZA-RULES08 - one huge area file only moves the cost to the first touch of the area.
    foreach ($rf in $ruleFiles) {
        if ($ruleTexts[$rf].Length -gt 40000) {
            Add-Finding -Id 'SZA-RULES08' -Severity 'warn' -Path $rf `
                -Message "area rule file is $($ruleTexts[$rf].Length) characters" `
                -Fix 'Split it by area with narrower paths: lists (AI_USAGE.md section 5).'
        }
    }

    # SZA-RULES09 - only Claude Code loads .claude/rules by itself.
    if ($ruleFiles.Count -gt 0 -and
        -not ($agentFiles -contains 'AGENTS.md' -and (Get-SzaFileDoText -Path (Join-RepoPath 'AGENTS.md') -PreserveEol) -match '\.claude[/\\]rules')) {
        Add-Finding -Id 'SZA-RULES09' -Severity 'warn' -Path 'AGENTS.md' `
            -Message "$($ruleFiles.Count) area rule file(s), but AGENTS.md does not send other agents to .claude/rules" `
            -Fix 'Add the area-rules paragraph from templates/agent-rules.md to AGENTS.md.'
    }
    }

    # --------------------------------------------------------- group MEM

    # SZA-MEM01 - an agent-memory index that outgrew what the agent reads. Claude Code loads the
    # first 200 lines of a MEMORY.md and silently drops the rest, so an index past that is a log, not an
    # index: the newest entries are the ones that never arrive. Advisory (AI_USAGE.md section 4).
    #
    # REPO-LAYOUT 0.12 rule 8: agent memory stays local and gitignored in public repositories, so the
    # two reference layouts are checked directly on disk whether tracked or gitignored.
    if (Test-Enabled 'SZA-MEM01') {
        $memCandidates = New-Object System.Collections.Generic.List[string]
        if (Test-RepoPath 'memory/MEMORY.md') { $memCandidates.Add('memory/MEMORY.md') }
        $agentMemDir = Join-RepoPath '.claude/agent-memory'
        if (Test-SzaFileDoPath -Path $agentMemDir -PathType Container) {
            foreach ($m in @(Get-SzaFileDoChildFiles -Path $agentMemDir -Recurse -Filter 'MEMORY.md')) {
                $memCandidates.Add([IO.Path]::GetRelativePath($RepoRoot, $m.FullName).Replace('\', '/'))
            }
        }
        $memList = @($memCandidates | Sort-Object -Unique)
        $memFull = @(foreach ($f in $memList) { Join-RepoPath $f })
        $memIsFile = @(Test-SzaFileDoPaths -Path $memFull -PathType Leaf)
        for ($mi = 0; $mi -lt $memList.Count; $mi++) {
            $f = $memList[$mi]; $p = $memFull[$mi]
            if (-not $memIsFile[$mi]) { continue }
            $memText = Get-SzaFileDoText -Path $p -PreserveEol
            $memLines = Get-ComplianceLineCount $memText
            $memChars = $memText.Length
            if ($memLines -gt 200 -or $memChars -gt 8000) {
                $reasons = @()
                if ($memLines -gt 200) { $reasons += "$memLines lines (limit 200 - the rest is silently dropped)" }
                if ($memChars -gt 8000) { $reasons += "$memChars characters (budget 8000)" }
                Add-Finding -Id 'SZA-MEM01' -Severity 'warn' -Path $f `
                    -Message ("agent memory index exceeds budget: " + ($reasons -join '; ')) `
                    -Fix 'Keep the index to one line per topic file under about 150 lines and 8,000 characters: move bodies into per-topic files or state/ and prune stale entries (AI_USAGE.md section 4).'
            }
        }
    }

    # --------------------------------------------------------- group CI

    # SZA-CI01 - a third-party action pinned by a moving tag, in a workflow that holds a write token or a
    # secret. `uses: owner/action@v3` runs whatever the owner's tag points at TODAY, with this workflow's
    # `contents: write` token and secrets in reach; a commit SHA cannot be moved under the repo
    # (RELEASE_AND_DISTRIBUTION.md section 1, "Least privilege"). Advisory.
    #
    # Decidable per file, with no YAML parse: the trigger is a literal `contents: write` line or a
    # `${{ secrets.X }}` other than GITHUB_TOKEN (comment lines ignored), and a pin is `@` + 40 hex.
    # Three deliberate narrowings keep the false-positive rate down:
    #  - FIRST-PARTY owners (actions/*, github/*) are out. The canon names third-party actions, and a repo
    #    that pins those and leaves actions/checkout on its major tag is following the rule as written.
    #  - a workflow with neither a write token nor a secret has nothing to steal, so it is not judged.
    #  - a deliberate exception carries `canon-ok` in a comment on the `uses:` line or the line above it.
    # Local (`./`) and `docker://` references are not action pins and are skipped.
    if ($isGit -and (Test-Enabled 'SZA-CI01')) {
        $firstPartyOwners = @('actions', 'github')
        $wfList = @($tracked | Where-Object { $_ -match '^\.github/workflows/[^/]+\.ya?ml$' })
        $wfFull = @(foreach ($f in $wfList) { Join-RepoPath $f })
        $wfExists = @(Test-SzaFileDoPaths -Path $wfFull)
        for ($wi = 0; $wi -lt $wfList.Count; $wi++) {
            $f = $wfList[$wi]; $p = $wfFull[$wi]
            if (-not $wfExists[$wi]) { continue }
            $wfLines = @(Get-SzaFileDoTextLines -Path $p)
            $holdsToken = @($wfLines | Where-Object {
                $_ -match '^\s*contents:\s*write\b' -or $_ -match '^[^#]*\$\{\{\s*secrets\.(?!GITHUB_TOKEN\b)'
            }).Count -gt 0
            if (-not $holdsToken) { continue }
            $loose = New-Object System.Collections.Generic.List[int]
            for ($i = 0; $i -lt $wfLines.Count; $i++) {
                if ($wfLines[$i] -notmatch '^\s*(?:-\s*)?uses:\s*["'']?([^\s#"'']+)') { continue }
                $ref = $Matches[1]
                if ($ref -match '^\./|^docker://') { continue }
                if ($ref -match '@[0-9a-fA-F]{40}$') { continue }
                if ($firstPartyOwners -contains ($ref -split '/')[0]) { continue }
                if ($wfLines[$i] -match 'canon-ok' -or ($i -gt 0 -and $wfLines[$i - 1] -match '^\s*#.*canon-ok')) { continue }
                $loose.Add($i + 1)
            }
            if ($loose.Count -gt 0) {
                Add-Finding -Id 'SZA-CI01' -Severity 'warn' -Path $f -Line $loose[0] `
                    -Message "$($loose.Count) third-party action(s) pinned by a moving tag in a workflow that holds contents: write or a secret, line(s) $(Format-Lines $loose)" `
                    -Fix 'Pin each to the full 40-hex commit with the version in a trailing comment (uses: owner/action@<sha> # v3.0.3). Where a tag is deliberate, add a canon-ok comment on that line or the line above.'
            }
        }
    }

    # --------------------------------------------------------- group REL

    if ($isGit -and (Test-Enabled 'SZA-REL01')) {
        $relScripts = @($tracked | Where-Object { $_ -match '^scripts/release/.*\.(ps1|psm1|cmd|bat|sh|py)$' })
        $relFull = @(foreach ($f in $relScripts) { Join-RepoPath $f })
        $relIsFile = @(Test-SzaFileDoPaths -Path $relFull -PathType Leaf)
        for ($ri = 0; $ri -lt $relScripts.Count; $ri++) {
            $f = $relScripts[$ri]; $path = $relFull[$ri]
            if (-not $relIsFile[$ri]) { continue }
            $hit = Find-ComplianceTextMatches -Path $path -Pattern '(?<![\w-])(?:CONIN\$|Read-Host)(?![\w-])' -MaxMatches 1 | Select-Object -First 1
            if ($hit) {
                Add-Finding -Id 'SZA-REL01' -Severity 'warn' -Path $f -Line $hit.LineNumber `
                    -Message "release script contains a console-input marker: $($hit.Value)" `
                    -Fix 'Provide a non-interactive path for an owner-approved release while preserving the release safety checks.'
            }
        }
    }

    # SZA-REL02 - release queue sequential release marker consistency (TASK-FLOW 0.55 rule 14).
    # Reads directly from disk (queue/done/ledger files may be gitignored in public repos or local in canon-home).
    # Accepts any positive integer marker >= highest_shipped + 1 (including owner-declared starting numbers like 50).
    if (Test-Enabled 'SZA-REL02') {
        $queueRel = 'PLAN/RELEASE_QUEUE.md'
        $doneRel = 'PLAN/RELEASE_QUEUE_DONE.md'
        $journalRelRel = 'PLAN/spec-catalog.jsonl'
        $archiveRelRel = 'PLAN/spec-catalog-archive.jsonl'
        if (Test-RepoPath '.sza-profile.json') {
            try {
                $relProf = Get-SzaFileDoText -Path (Join-RepoPath '.sza-profile.json') -PreserveEol | ConvertFrom-Json
                if ($relProf.PSObject.Properties['paths'] -and $null -ne $relProf.paths) {
                    $pObj = $relProf.paths
                    if ($pObj.PSObject.Properties['releaseQueue'] -and $pObj.releaseQueue -is [string] -and $pObj.releaseQueue.Trim()) { $queueRel = $pObj.releaseQueue.Trim() }
                    if ($pObj.PSObject.Properties['releaseQueueDone'] -and $pObj.releaseQueueDone -is [string] -and $pObj.releaseQueueDone.Trim()) { $doneRel = $pObj.releaseQueueDone.Trim() }
                    if ($pObj.PSObject.Properties['journal'] -and $pObj.journal -is [string] -and $pObj.journal.Trim()) { $journalRelRel = $pObj.journal.Trim() }
                    if ($pObj.PSObject.Properties['journalArchive'] -and $pObj.journalArchive -is [string] -and $pObj.journalArchive.Trim()) { $archiveRelRel = $pObj.journalArchive.Trim() }
                }
            }
            catch { }
        }
        $queueFull = Join-RepoPath $queueRel
        if (Test-SzaFileDoPath -Path $queueFull -PathType Leaf) {
            $highestShipped = 0
            $doneFull = Join-RepoPath $doneRel
            if (Test-SzaFileDoPath -Path $doneFull -PathType Leaf) {
                foreach ($dl in (Get-SzaFileDoTextLines -Path $doneFull)) {
                    if ($dl -match '^##\s+release\s+(\d+)\b') {
                        $n = [int]$Matches[1]
                        if ($n -gt $highestShipped) { $highestShipped = $n }
                    }
                }
            }
            $journals = @(foreach ($jRel in @($journalRelRel, $archiveRelRel)) { Join-RepoPath $jRel })
            $journalIsFile = @(Test-SzaFileDoPaths -Path $journals -PathType Leaf)
            for ($ji = 0; $ji -lt $journals.Count; $ji++) {
                $jFull = $journals[$ji]
                $jRel = @($journalRelRel, $archiveRelRel)[$ji]
                if (-not $journalIsFile[$ji]) { continue }
                foreach ($jl in (Get-SzaFileDoTextLines -Path $jFull)) {
                    if ($jl -notmatch '"shipments"\s*:') { continue }
                    try {
                        $jObj = $jl | ConvertFrom-Json
                        if ($jObj.PSObject.Properties['shipments'] -and $null -ne $jObj.shipments) {
                            foreach ($sh in @($jObj.shipments)) {
                                if ($null -ne $sh -and $sh.PSObject.Properties['release']) {
                                    $rText = [string]$sh.release
                                    if ($rText -match '^\d+$') {
                                        $rn = [int]$rText
                                        if ($rn -gt $highestShipped) { $highestShipped = $rn }
                                    }
                                }
                            }
                        }
                    }
                    catch { }
                }
            }
            $minValid = $highestShipped + 1
            $markerRaw = $null
            $markerLine = 0
            $qLines = @(Get-SzaFileDoTextLines -Path $queueFull)
            for ($qi = 0; $qi -lt $qLines.Count; $qi++) {
                if ($qLines[$qi] -match '^\s*current-(?:next-)?release:\s*(.*)$') {
                    $markerRaw = $Matches[1].Trim()
                    $markerLine = $qi + 1
                    break
                }
            }
            if ($null -eq $markerRaw -or $markerRaw -eq '') {
                Add-Finding -Id 'SZA-REL02' -Severity 'warn' -Path $queueRel `
                    -Message "release queue has no current-next-release marker (minimum valid release number is $minValid, highest shipped is $highestShipped)" `
                    -Fix "Add 'current-next-release: $minValid' to $queueRel (or an owner-declared starting number >= $minValid; TASK-FLOW 0.55 rule 14)."
            }
            elseif ($markerRaw -notmatch '^\d+$' -or [int]$markerRaw -lt 1) {
                Add-Finding -Id 'SZA-REL02' -Severity 'warn' -Path $queueRel -Line $markerLine `
                    -Message "current-next-release marker '$markerRaw' is not a positive integer (minimum valid release number is $minValid)" `
                    -Fix "Set 'current-next-release: $minValid' in $queueRel (TASK-FLOW 0.55 rule 14)."
            }
            elseif ([int]$markerRaw -lt $minValid) {
                Add-Finding -Id 'SZA-REL02' -Severity 'warn' -Path $queueRel -Line $markerLine `
                    -Message "current-next-release is $markerRaw, below highest shipped + 1 ($minValid; highest shipped is $highestShipped)" `
                    -Fix "Advance current-next-release to at least $minValid with release-queue.ps1 -SetCurrent $minValid (TASK-FLOW 0.55 rule 14)."
            }
        }
    }

    # --------------------------------------------------------- group HOOK

    # SZA-HOOK01 - a registered hook must appear in the repo's hook inventory.
    #
    # A hook is invisible by construction: it fires inside a tool call nobody is reading, so an
    # undocumented one is indistinguishable from a bug in the tool, and a removed one from a rule that was
    # never enforced. The check is mechanical and offline: parse the registrations out of the repo's own
    # JSON, parse the inventory out of the FIRST markdown table under an "Inventory" heading, compare the
    # script basenames.
    #
    # Four design constraints, each of which is what keeps the false-positive rate at zero:
    #  - parse the TABLE only, never the prose. Script names appear in prose too - the gate itself, the
    #    launcher - and a loose parse turns every mention into a phantom entry. It did, on the first run.
    #  - find the inventory by its HEADING, not by a filename. The repo this rule came from keeps its
    #    inventory in docs/AGENT_HOOKS.md, and hard-coding hooks/README.md reported a missing inventory
    #    against a repo that has a complete one. A check that cries wolf gets disabled, and then nothing
    #    is enforced.
    #  - ONE direction only. A registered hook must appear in the inventory. The reverse is NOT a
    #    failure and is not even reported: hooks registered in a machine-local settings file are real,
    #    live and correctly listed, and this gate deliberately never reads that file - so every such row
    #    would be a false phantom. Judge what is readable; degrade rather than guess.
    #  - a hook file on disk that is registered nowhere AND listed nowhere is an ADVISORY, not a failure:
    #    dead weight is not a documentation gap.
    if (Test-Enabled 'SZA-HOOK01') {
        $hookHomes = @('hooks', '.claude/hooks') | Where-Object { Test-RepoPath $_ }
        $regFiles = @('hooks/hooks.json', '.claude/settings.json', '.claude/settings.local.json') |
            Where-Object { Test-RepoPath $_ }

        if ($hookHomes.Count -gt 0 -or $regFiles.Count -gt 0) {
            # Registered script basenames, from every readable version-controlled registration.
            #
            # Read the COMMAND STRINGS out of the parsed JSON, never the raw file text. The same
            # parse-the-structure-not-the-prose rule the inventory side obeys: hooks.json carries a
            # `description` field that legitimately names other scripts, and a text scan turned every one
            # of them into a phantom registration on the first run of this check.
            #
            # Two sets. $registered (tracked files only) is what HOOK01 judges: a violation must be
            # visible in a clone. $registeredOnDisk (every readable file, local and untracked included)
            # is what the HOOK03 orphan advisory judges: a repo that gitignores its whole .claude/ keeps
            # the hook scripts AND their registration untracked side by side, and judging one against
            # the other's absence reported every live hook as dead weight (14 false warnings on
            # FastMediaSorter_mob_v2, S3485).
            $registered = @{}
            $registeredOnDisk = @{}
            foreach ($rf in $regFiles) {
                # settings.local.json is per-user scratch by convention; judging it would report a
                # violation nobody can see in a clone.
                $judged = -not ($rf -like '*settings.local.json') -and
                    -not ($isGit -and $tracked.Count -gt 0 -and $tracked -notcontains $rf)
                $doc = $null
                try { $doc = Get-SzaFileDoText -Path (Join-RepoPath $rf) -PreserveEol | ConvertFrom-Json } catch { continue }
                if ($null -eq $doc.hooks) { continue }
                foreach ($eventName in @($doc.hooks.PSObject.Properties.Name)) {
                    foreach ($group in @($doc.hooks.$eventName)) {
                        foreach ($h in @($group.hooks)) {
                            $cmdText = [string]$h.command
                            if ([string]::IsNullOrWhiteSpace($cmdText)) { continue }
                            foreach ($m in [regex]::Matches($cmdText, '(?i)[\w.\-]+\.(ps1|sh|py|js|cmd|bat)(?![\w])')) {
                                $name = [System.IO.Path]::GetFileName($m.Value)
                                $registeredOnDisk[$name] = $rf
                                if ($judged) { $registered[$name] = $rf }
                            }
                        }
                    }
                }
            }

            # Parse one candidate document: the FIRST markdown table under a heading reading "Inventory".
            # Returns $null when the document carries no such table at all.
            function Read-HookInventory {
                param([string]$FullPath)
                $names = @{}
                $inHeading = $false; $inTable = $false
                foreach ($line in (Get-SzaFileDoTextLines -Path $FullPath)) {
                    if ($line -match '^#{1,6}\s') {
                        if ($inTable) { break }
                        $inHeading = ($line -match '(?i)^#{1,6}\s+(the\s+)?(hook\s+|agent\s+hook\s+)?inventory\b')
                        continue
                    }
                    if (-not $inHeading) { continue }
                    if ($line -match '^\s*\|') {
                        $inTable = $true
                        $first = ($line -split '\|')[1]
                        foreach ($m in [regex]::Matches([string]$first, '(?i)[\w.\-]+\.(ps1|sh|py|js|cmd|bat)(?![\w])')) {
                            $names[[System.IO.Path]::GetFileName($m.Value)] = $true
                        }
                    }
                    elseif ($inTable -and $line.Trim() -ne '') { break }
                }
                if (-not $inTable) { return $null }
                return $names
            }

            # The inventory is read whenever there is anything to judge, not only when a tracked
            # registration exists: the HOOK03 advisory below needs it too, and gating it on $registered
            # left it $null in a repo whose registration is untracked (S3485).
            $invDoc = $null; $inventory = $null
            if ($registeredOnDisk.Count -gt 0 -or $hookHomes.Count -gt 0) {
                # Bounded search: markdown directly under the hook homes, docs/ and the repo root. The
                # heading is the anchor, not the filename - see the note above.
                $candidates = New-Object System.Collections.Generic.List[string]
                $homeDirs = @('hooks', '.claude/hooks', 'docs', '.')
                $homeFull = @(foreach ($dir in $homeDirs) { Join-RepoPath $dir })
                $homeIsDir = @(Test-SzaFileDoPaths -Path $homeFull -PathType Container)
                for ($hi = 0; $hi -lt $homeDirs.Count; $hi++) {
                    $dir = $homeDirs[$hi]; $full = $homeFull[$hi]
                    if (-not $homeIsDir[$hi]) { continue }
                    foreach ($f in (Get-SzaFileDoChildFiles -Path $full -Filter '*.md')) {
                        $rel = if ($dir -eq '.') { $f.Name } else { "$dir/$($f.Name)" }
                        $candidates.Add($rel)
                    }
                }

                $best = -1
                foreach ($rel in $candidates) {
                    $names = Read-HookInventory (Join-RepoPath $rel)
                    if ($null -eq $names) { continue }
                    # Several documents may carry an "Inventory" table; the hook one is whichever names
                    # the most registered scripts. A tie on zero keeps the first, which still reports.
                    $hits = @($registeredOnDisk.Keys | Where-Object { $names.ContainsKey($_) }).Count
                    if ($hits -gt $best) { $best = $hits; $invDoc = $rel; $inventory = $names }
                }
            }

            if ($registered.Count -gt 0) {
                if ($null -eq $inventory) {
                    Add-Finding -Id 'SZA-HOOK01' -Severity 'error' -Path 'hooks/README.md' `
                        -Message "$($registered.Count) hook(s) are registered but the repo carries no hook inventory table" `
                        -Fix 'Add an "## Inventory" heading followed by a table whose first column names each registered script - in hooks/README.md, docs/AGENT_HOOKS.md, or wherever the repo documents its hooks. A hook nobody can enumerate is indistinguishable from a bug in the tool.'
                }
                else {
                    $missing = @($registered.Keys | Where-Object { -not $inventory.ContainsKey($_) } | Sort-Object)
                    if ($missing.Count -gt 0) {
                        Add-Finding -Id 'SZA-HOOK01' -Severity 'error' -Path $invDoc `
                            -Message "registered but absent from the inventory table: $($missing -join ', ')" `
                            -Fix 'Add a row per hook in the same change that registers it - that is the rule the gate exists for.'
                    }
                }
            }

            # Orphan scripts: on disk, registered in no readable file AND named in no inventory row.
            # Both conditions, because a script registered in a machine-global settings file is
            # correctly listed in the inventory and this gate never reads that file - one condition
            # alone would report every global hook as dead weight. Advisory by design either way.
            foreach ($hookHome in $hookHomes) {
                $dir = Join-RepoPath $hookHome
                foreach ($f in (Get-SzaFileDoChildFiles -Path $dir |
                                Where-Object { $_.Extension -in @('.ps1', '.sh', '.py') })) {
                    if ($registeredOnDisk.ContainsKey($f.Name)) { continue }
                    if ($inventory -and $inventory.ContainsKey($f.Name)) { continue }
                    Add-Finding -Id 'SZA-HOOK03' -Severity 'warn' -Path "$hookHome/$($f.Name)" `
                        -Message 'hook script on disk, registered nowhere and in no inventory row' `
                        -Fix 'Register it or delete it. Dead weight, not a documentation gap - hence a warning.'
                }
            }
        }
    }

    # --------------------------------------------------------- group LAY

    if (-not (Test-RepoPath 'README.md')) {
        Add-Finding -Id 'SZA-LAY01' -Severity 'error' -Path 'README.md' -Message 'missing' -Fix 'Add it.'
    }
    if (-not (@('LICENSE', 'LICENSE.md', 'LICENSE.txt') | Where-Object { Test-RepoPath $_ })) {
        Add-Finding -Id 'SZA-LAY01' -Severity 'error' -Path 'LICENSE' -Message 'missing' -Fix 'Add it.'
    }

    if ($stamp -and $null -ne $stamp.ledgerShape) {
        $shape = $stamp.ledgerShape
        switch ("$shape") {
            '1' {
                $cl = Join-RepoPath 'CHANGELOG.md'
                if (-not (Test-SzaFileDoPath -Path $cl)) {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'error' -Path 'CHANGELOG.md' `
                        -Message 'ledgerShape 1 declared but no root CHANGELOG.md' -Fix 'Add it, or declare another shape.'
                }
                elseif ((Get-SzaFileDoText -Path $cl -PreserveEol) -notmatch '(?m)^##\s*\[Unreleased\]') {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'error' -Path 'CHANGELOG.md' `
                        -Message 'ledgerShape 1 declared but the file is not Keep-a-Changelog (no "## [Unreleased]")' `
                        -Fix 'Fix the format, or declare ledgerShape 2 and move it to DEV/CHANGELOG.md.'
                }
            }
            '2' {
                if (-not (Test-RepoPath 'DEV/CHANGELOG.md')) {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'error' -Path 'DEV/CHANGELOG.md' `
                        -Message 'ledgerShape 2 declared but the dev-log is missing' -Fix 'Add it, or declare another shape.'
                }
            }
            '3' {
                if (-not $stamp.ledgerFile -or -not (Test-RepoPath $stamp.ledgerFile)) {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'error' -Path '.sza-canon.json' `
                        -Message 'ledgerShape 3 declared but ledgerFile is missing or does not resolve' -Fix 'Name the inventory file.'
                }
            }
            '4' {
                if (Test-RepoPath 'CHANGELOG.md') {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'error' -Path 'CHANGELOG.md' `
                        -Message 'ledgerShape 4 declared (no standalone ledger) but a root CHANGELOG.md exists - two ledgers is drift' `
                        -Fix 'Delete one. Exactly one ledger is authoritative.'
                }
                $wf = Join-RepoPath '.github/workflows'
                $hasAuto = $false
                if (Test-SzaFileDoPath -Path $wf) {
                    $hasAuto = @(Get-SzaFileDoChildFiles -Path $wf -Filter '*.yml' |
                        Where-Object { (Get-SzaFileDoText -Path $_.FullName -PreserveEol) -match 'generate_release_notes' }).Count -gt 0
                }
                if (-not $hasAuto) {
                    Add-Finding -Id 'SZA-LAY02' -Severity 'warn' -Path '.github/workflows' `
                        -Message 'ledgerShape 4 declared but no workflow sets generate_release_notes' `
                        -Fix 'Shape 4 is git history plus auto-generated release notes. Prove it, or declare another shape.'
                }
            }
        }
    }

    $docsDir = Join-RepoPath 'docs'
    if ((Test-SzaFileDoPath -Path $docsDir) -and
        (@(Get-SzaFileDoChildFiles -Path $docsDir -Filter '*.md').Count -ge 3) -and
        -not (Test-RepoPath 'docs/README.md')) {
        Add-Finding -Id 'SZA-LAY03' -Severity 'warn' -Path 'docs/README.md' `
            -Message 'docs/ holds 3+ markdown files but has no index' -Fix 'Add docs/README.md - the index of this tree.'
    }

    # SZA-LAY07 - public repository contents boundary (REPO-LAYOUT 0.13 rule 8).
    # In public repositories (roles other than canon-home and internal), agent rules/configs/memory,
    # IDE config, development workflow trees, collected build results, stray scratch, store marketing
    # listings/screenshots and portfolio/harness glue stay local and gitignored rather than tracked in Git.
    # Grouped by root file or top-level bucket (like SZA-SEC03) so a large local directory emits one
    # actionable finding instead of hundreds.
    $lay07Role = if ($stamp -and $stamp.role) { [string]$stamp.role } else { 'product' }
    if ($isGit -and (Test-Enabled 'SZA-LAY07') -and $lay07Role -notin @('canon-home', 'internal')) {
        $customDirs = New-Object System.Collections.Generic.List[string]
        $customFiles = New-Object System.Collections.Generic.List[string]
        if (Test-RepoPath '.sza-profile.json') {
            try {
                $layProfile = Get-SzaFileDoText -Path (Join-RepoPath '.sza-profile.json') -PreserveEol | ConvertFrom-Json
                if ($layProfile.paths) {
                    foreach ($dirKey in @('specsDir', 'specArchiveDir', 'releasesDir', 'tempDir', 'contractsDir')) {
                        $prop = $layProfile.paths.PSObject.Properties[$dirKey]
                        if ($null -eq $prop -or [string]::IsNullOrWhiteSpace([string]$prop.Value)) { continue }
                        $norm = (([string]$prop.Value).Trim() -replace '\\', '/').Trim('/')
                        if ($norm -and $norm -ne '.') { $customDirs.Add($norm) }
                    }
                    foreach ($fileKey in @('documentRegistry', 'localDocumentRegistry')) {
                        $prop = $layProfile.paths.PSObject.Properties[$fileKey]
                        if ($null -eq $prop -or [string]::IsNullOrWhiteSpace([string]$prop.Value)) { continue }
                        $norm = (([string]$prop.Value).Trim() -replace '\\', '/').TrimStart('/')
                        if ($norm) { $customFiles.Add($norm) }
                    }
                }
            }
            catch { }
        }
        if ($stamp -and $stamp.PSObject.Properties['docRegistryFile'] -and -not [string]::IsNullOrWhiteSpace([string]$stamp.docRegistryFile)) {
            $norm = (([string]$stamp.docRegistryFile).Trim() -replace '\\', '/').TrimStart('/')
            if ($norm) { $customFiles.Add($norm) }
        }

        $lay07Buckets = [ordered]@{}
        foreach ($f in $tracked) {
            $bucket = $null; $category = $null
            # REPO-LAYOUT 0.14 rule 8: the committed UI kit feed is a build input, not a build result.
            if ($f -cmatch '^packages/uikit/[^/]+\.nupkg$') { continue }
            if ($f -cmatch '^(CLAUDE|AGENTS|GEMINI)\.md$') {
                $bucket = $f; $category = 'agent instructions'
            }
            elseif ($f -cmatch '^(\.(?:claude|agents|codex|gemini)|memory)/') {
                $bucket = "$($Matches[1])/"; $category = 'agent config/memory'
            }
            elseif ($f -cmatch '^\.vscode/') {
                $bucket = '.vscode/'; $category = 'local IDE config'
            }
            elseif ($f -cmatch '^(PLAN|tasks|docs/specifications|DEV/plan|dev/plan)/') {
                $bucket = "$($Matches[1])/"; $category = 'development workflow'
            }
            elseif ($f -cmatch '^(?:.+/)?(?:spec-catalog(?:-archive|-burned-ids)?\.jsonl|RELEASE_(?:QUEUE(?:_DONE)?|READY)\.md)$') {
                $bucket = $f; $category = 'development workflow'
            }
            elseif ($f -cmatch '^(dist|artifacts|packages|exe_to_download|stage|DOWNLOADS)/') {
                $bucket = "$($Matches[1])/"; $category = 'build results'
            }
            elseif ($f -cmatch '^(publishing/msix/(?:dist|stage))/') {
                $bucket = "$($Matches[1])/"; $category = 'build results'
            }
            elseif ($f -cmatch '^(dev|DEV|temp|tmp|\.scratchpad|logs|release-verdicts|\.secrets|test_media)/') {
                $bucket = "$($Matches[1])/"; $category = 'local engineering/scratch'
            }
            elseif ($f -cmatch '^(publishing/store|store|store_assets|publishing/play/listing|play/listing|fastlane/metadata|extension/store)/') {
                $bucket = "$($Matches[1])/"; $category = 'store marketing listings/screenshots'
            }
            elseif ($f -cmatch '^(\.sza-canon\.json|\.sza-profile\.json|(?:tools|scripts)/harness\.ps1|r(?:[0-3]|s|m|w)\.(?:ps1|cmd)|(?:docs/|dev/)?DOCUMENT_REGISTRY\.jsonl)$') {
                $bucket = $f; $category = 'portfolio/harness glue'
            }
            elseif ($f -cmatch '^(docs/contracts|dev/contracts|docs/releases|dev/releases)/') {
                $bucket = "$($Matches[1])/"; $category = 'portfolio/harness glue'
            }
            else {
                foreach ($cf in $customFiles) {
                    if ($f -ieq $cf) { $bucket = $f; $category = 'portfolio/harness glue'; break }
                }
                if (-not $bucket) {
                    foreach ($cd in $customDirs) {
                        if ($f -like "$cd/*") { $bucket = "$cd/"; $category = 'configured local directory'; break }
                    }
                }
            }
            if ($bucket) {
                if (-not $lay07Buckets.Contains($bucket)) {
                    $lay07Buckets[$bucket] = [pscustomobject]@{ category = $category; files = (New-Object System.Collections.Generic.List[string]) }
                }
                $lay07Buckets[$bucket].files.Add($f)
            }
        }

        $lay07Cached = $null
        if (($IncludeUntracked -or $unborn) -and $lay07Buckets.Count -gt 0) {
            $lay07Cached = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($cf in @(& git -C $RepoRoot ls-files --cached 2>$null)) {
                if ($cf) { [void]$lay07Cached.Add([string]$cf) }
            }
        }

        foreach ($bucket in $lay07Buckets.Keys) {
            $entry = $lay07Buckets[$bucket]
            $count = $entry.files.Count
            $hasCached = $true
            if ($null -ne $lay07Cached) {
                $hasCached = $false
                foreach ($bf in $entry.files) {
                    if ($lay07Cached.Contains($bf)) { $hasCached = $true; break }
                }
            }
            $stateWord = if ($hasCached) { 'tracked' } else { 'non-ignored' }
            if ($bucket.EndsWith('/')) {
                $sample = ($entry.files | Select-Object -First 3 | ForEach-Object { Split-Path $_ -Leaf }) -join ', '
                $more = if ($count -gt 3) { " (+$($count - 3) more)" } else { '' }
                $msg = "$count $stateWord $($entry.category) file(s) under '$bucket': $sample$more (REPO-LAYOUT 0.13 rule 8)"
            }
            else {
                $msg = "$stateWord $($entry.category) file '$bucket' must stay local/gitignored in public repositories (REPO-LAYOUT 0.13 rule 8)"
            }
            $fixHint = if ($hasCached) {
                'Untrack with `git rm --cached` and add to .gitignore without rewriting history (REPO-LAYOUT 0.13 rule 8), or record a dated SZA-LAY07 exemption in .sza-canon.json and _meta/REGISTRY.md.'
            }
            elseif ($unborn) {
                'Add to .gitignore before the first commit (REPO-LAYOUT 0.13 rule 8), or record a dated SZA-LAY07 exemption in .sza-canon.json and _meta/REGISTRY.md.'
            }
            else {
                'Add to .gitignore (REPO-LAYOUT 0.13 rule 8), or record a dated SZA-LAY07 exemption in .sza-canon.json and _meta/REGISTRY.md.'
            }
            Add-Finding -Id 'SZA-LAY07' -Severity 'error' -Path $bucket `
                -Message $msg `
                -Fix $fixHint
        }
    }

    # SZA-LAY08 - strict unified repository skeleton (REPO-LAYOUT 0.13 rules 9-12).
    # Offline disk inspection for legacy top-level directories, duplicate doc/spec trees, repo-local .secrets/,
    # non-canonical build output dirs, and un-grouped channel directories.
    if (Test-Enabled 'SZA-LAY08') {
        $rootDirsExact = @(Get-SzaFileDoChildDirectories -Path $RepoRoot -IncludeHidden | ForEach-Object { [IO.DirectoryInfo]::new($_) } | Where-Object { $_.Name -ne '.git' })
        $rootDirNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($rd in $rootDirsExact) { [void]$rootDirNames.Add($rd.Name) }

        foreach ($dupDoc in @('doc', 'documentation', 'help', 'portal')) {
            if ($rootDirNames.Contains($dupDoc)) {
                Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "$dupDoc/" `
                    -Message "non-canonical outer documentation folder '$dupDoc/' (REPO-LAYOUT 0.13 rule 9)" `
                    -Fix 'Consolidate outer documentation into docs/.'
            }
        }
        if ($rootDirNames.Contains('DEV')) {
            Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path 'DEV/' `
                -Message "uppercase 'DEV/' breaks canonical lowercase 'dev/' (REPO-LAYOUT 0.13 rule 9)" `
                -Fix 'Rename DEV/ to dev/ and update profile paths.'
        }
        foreach ($legacySpecs in @('tasks', 'docs/specifications', 'DEV/plan')) {
            if (Test-RepoPath $legacySpecs) {
                Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "$legacySpecs/" `
                    -Message "non-canonical specification tree '$legacySpecs/' (REPO-LAYOUT 0.13 rule 9)" `
                    -Fix 'Move specifications and catalog files into PLAN/ with PLAN/DONE/ archive.'
            }
        }
        $planPath = Join-RepoPath 'PLAN'
        if (Test-SzaFileDoPath -Path $planPath -PathType Container) {
            foreach ($pd in @(Get-SzaFileDoChildDirectories -Path $planPath -IncludeHidden | ForEach-Object { [IO.DirectoryInfo]::new($_) })) {
                if ($pd.Name -ceq 'archive' -or ($pd.Name -ieq 'done' -and $pd.Name -cne 'DONE')) {
                    Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "PLAN/$($pd.Name)/" `
                        -Message "non-canonical spec archive folder 'PLAN/$($pd.Name)/' (REPO-LAYOUT 0.13 rule 9)" `
                        -Fix 'Rename spec archive folder to PLAN/DONE/ and update paths.specArchiveDir.'
                }
            }
        }
        if ($lay07Role -ne 'canon-home' -and $rootDirNames.Contains('tools')) {
            Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path 'tools/' `
                -Message "legacy automation folder 'tools/' should merge into 'scripts/' (REPO-LAYOUT 0.13 rule 9)" `
                -Fix 'Merge tools/ into scripts/ (or declare a rare SZA-LAY08 exemption).'
        }
        if ($rootDirNames.Contains('.secrets')) {
            Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path '.secrets/' `
                -Message 'repo-local .secrets/ is forbidden in REPO-LAYOUT 0.13 rule 10' `
                -Fix 'Move secrets to $HOME/.sza/secrets/<project>/ (SZA_SECRETS_ROOT) and remove repo-local .secrets/.'
        }
        foreach ($legacyOut in @('DOWNLOADS', 'artifacts', 'exe_to_download', 'stage')) {
            if ($rootDirNames.Contains($legacyOut)) {
                Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "$legacyOut/" `
                    -Message "legacy collected build-output folder '$legacyOut/' (REPO-LAYOUT 0.13 rule 9)" `
                    -Fix 'Consolidate collected build results into gitignored dist/.'
            }
        }
        foreach ($strayTemp in @('tmp', '.scratchpad', 'logs', 'release-verdicts')) {
            if ($rootDirNames.Contains($strayTemp)) {
                Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "$strayTemp/" `
                    -Message "stray scratch/log directory '$strayTemp/' outside temp/ or dev/ (REPO-LAYOUT 0.13 rules 9, 11)" `
                    -Fix 'Move into temp/ (structured bucket) or dev/.'
            }
        }
        foreach ($legacyChan in @('winget', 'msix', 'installer', 'packaging', 'store', 'store_assets', 'play', 'fastlane', 'fdroid', 'meta', 'delivery')) {
            if ($rootDirNames.Contains($legacyChan)) {
                Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path "$legacyChan/" `
                    -Message "top-level channel directory '$legacyChan/' should live under publishing/ (REPO-LAYOUT 0.13 rule 9)" `
                    -Fix 'Move channel directories under publishing/ (keeping buildable manifests tracked and store copy/shots gitignored).'
            }
        }
        if ($lay07Role -ne 'canon-home') {
            $glueList = @('docs/contracts', 'docs/releases', 'releases', 'docs/DOCUMENT_REGISTRY.jsonl', 'DOCUMENT_REGISTRY.jsonl')
            $glueIsDir = @(Test-SzaFileDoPaths -Path @(foreach ($g in $glueList) { Join-RepoPath $g }) -PathType Container)
            for ($gl = 0; $gl -lt $glueList.Count; $gl++) {
                $legacyGlue = $glueList[$gl]
                if (Test-RepoPath $legacyGlue) {
                    $dispPath = if ($glueIsDir[$gl]) { "$legacyGlue/" } else { $legacyGlue }
                    Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path $dispPath `
                        -Message "legacy portfolio glue '$dispPath' outside dev/ (REPO-LAYOUT 0.13 rule 9)" `
                        -Fix 'Move local portfolio glue under dev/ (dev/contracts/, dev/releases/, dev/DOCUMENT_REGISTRY.jsonl) and update .sza-profile.json.'
                }
            }
            $hasSite = $stamp -and $stamp.PSObject.Properties['site'] -and $stamp.site -and ([string]$stamp.site.kind -ne 'none')
            if ($hasSite -and -not $rootDirNames.Contains('site')) {
                $siteRootDecl = if ($stamp.site.PSObject.Properties['root']) { [string]$stamp.site.root } else { '' }
                if ((Test-RepoPath 'index.html') -or (Test-RepoPath 'docs/index.html') -or ($siteRootDecl -in @('.', 'docs'))) {
                    Add-Finding -Id 'SZA-LAY08' -Severity 'warn' -Path 'site/' `
                        -Message 'product site lives outside site/ (REPO-LAYOUT 0.13 rule 9)' `
                        -Fix 'Move product website into site/ with GitHub Pages workflow (or record a rare SZA-LAY08 exemption).'
                }
            }
        }
    }

    # -------------------------------------------------------- group PROF
    # HARNESS-PROFILE rule 22 (CANONR-0688). Silent without a profile (SZA-FLOW01 owns that) or one that
    # does not parse.

    if ((Test-Enabled 'SZA-PROF01') -and (Test-RepoPath '.sza-profile.json')) {
        . (Join-Path $PSScriptRoot 'lib/compiled-sources.ps1')
        $compiled = Get-SzaCompiledSource -Files $tracked
        $profData = $null
        try { $profData = Get-SzaFileDoText -Path (Join-RepoPath '.sza-profile.json') -PreserveEol | ConvertFrom-Json } catch { }
        if ($compiled -and $profData -and -not (Test-SzaCompileCheckDeclared $profData)) {
            Add-Finding -Id 'SZA-PROF01' -Severity 'warn' -Path '.sza-profile.json' `
                -Message "compiled sources (e.g. $compiled) but no commands.compileCheck and no written reason (HARNESS-PROFILE rule 22)" `
                -Fix 'Declare commands.compileCheck, or say why not in commands.compileCheckSkipReason.'
        }
    }

    # SZA-PROF02 (CANONR-0802): dot-sourced harness forwarder targets (and their transitive dot-sourced
    # harness libraries) must not define top-level function names that the adopting repository's own
    # PowerShell scripts also define. Advisory; skips silently for canon-home, when no forwarders exist,
    # or when <CanonRoot>/tools/harness is absent.
    $prof02HarnessRoot = Join-Path $CanonRoot 'tools/harness'
    if ($isGit -and $lay07Role -ne 'canon-home' -and (Test-Enabled 'SZA-PROF02') -and (Test-SzaFileDoPath -Path $prof02HarnessRoot -PathType Container)) {
        . (Join-Path $PSScriptRoot 'lib/forwarder-collisions.ps1')
        $fwdCollisions = @(Get-SzaForwarderFunctionCollisions -RepoRoot $RepoRoot -TrackedFiles $tracked -HarnessRoot $prof02HarnessRoot)
        foreach ($col in $fwdCollisions) {
            $moreFwd = if ($col.extraForwarders -gt 0) { " (+$($col.extraForwarders) more forwarder(s))" } else { '' }
            $viaText = if ($col.harnessFile -ieq $col.targetFile) {
                "target '$($col.targetFile)' via forwarder '$($col.forwarder)'$moreFwd"
            } else {
                "library '$($col.harnessFile)' (transitively dot-sourced by '$($col.targetFile)') via forwarder '$($col.forwarder)'$moreFwd"
            }
            Add-Finding -Id 'SZA-PROF02' -Severity 'warn' -Path $col.projectFile -Line $col.projectLine `
                -Message "function '$($col.functionName)' collides with dot-sourced harness $viaText" `
                -Fix "Rename or prefix '$($col.functionName)' in $($col.projectFile), or namespace the canon helper in tools/harness/$($col.harnessFile) so dot-sourcing cannot overwrite the caller's function."
        }
    }

    # -------------------------------------------------------- group FLOW
    # Day 0 of TASK-FLOW is a step of adoption (TASK-FLOW rule 50), so a stamped repository of any role
    # carries a harness profile, a ledger and a launcher. Advisory, and off unless -CheckTaskFlow until
    # Phase 09 of S0015 has shown it clean on every real repository. Presence only, read offline: nothing
    # is executed and the profile is not validated here (a profile that does not parse falls back to the
    # default ledger path).

    if ($CheckTaskFlow -and $stamp) {
        $flowFix = 'Run the task-flow-init skill (scaffold/init-task-flow.ps1): it writes only what is missing.'
        if (-not (Test-RepoPath '.sza-profile.json')) {
            Add-Finding -Id 'SZA-FLOW01' -Severity 'warn' -Path '.sza-profile.json' `
                -Message 'no harness profile' -Fix $flowFix
        }
        $journalRel = 'PLAN/spec-catalog.jsonl'
        if (Test-RepoPath '.sza-profile.json') {
            try {
                $harnessProfile = Get-SzaFileDoText -Path (Join-RepoPath '.sza-profile.json') -PreserveEol | ConvertFrom-Json
                $declared = $harnessProfile.paths.journal
                if ($declared -is [string] -and $declared.Trim()) { $journalRel = $declared.Trim() }
            }
            catch { }
        }
        if (-not (Test-RepoPath $journalRel)) {
            Add-Finding -Id 'SZA-FLOW02' -Severity 'warn' -Path $journalRel `
                -Message 'no ticket ledger at the path the profile names (default PLAN/spec-catalog.jsonl)' -Fix $flowFix
        }
        # A launcher: the rendered r0.ps1 (or an r0.cmd), or a root a.ps1 that declares an r0 target, the
        # origin's shape. The text is matched, never run.
        $hasLauncher = (Test-RepoPath 'r0.ps1') -or (Test-RepoPath 'r0.cmd')
        if (-not $hasLauncher -and (Test-RepoPath 'a.ps1')) {
            $hasLauncher = (Get-SzaFileDoText -Path (Join-RepoPath 'a.ps1') -PreserveEol) -match "'r0'\s*=\s*@\{"
        }
        if (-not $hasLauncher) {
            Add-Finding -Id 'SZA-FLOW03' -Severity 'warn' -Path 'r0.ps1' `
                -Message 'no launcher: no r0.ps1 or r0.cmd, and no a.ps1 with an r0 target' -Fix $flowFix
        }
    }

    # --------------------------------------------------------- group CTR
    # Shared contracts live in one catalog outside every repo (CONTRACTS.md). A repo holds pointers and
    # implementations, never copies, and names the catalog in exactly one file. Both are mechanical.
    # REPO-LAYOUT 0.13 rules 2, 8: contract pointers stay local and gitignored in public repositories
    # (canonically dev/contracts/, with legacy docs/contracts/ still accepted during migration), so pointer
    # checks read directly from disk across configured paths.contractsDir, dev/contracts, and docs/contracts.

    $contractRoots = [System.Collections.Generic.List[string]]::new()
    if (Test-RepoPath '.sza-profile.json') {
        try {
            $ctrProf = Get-SzaFileDoText -Path (Join-RepoPath '.sza-profile.json') -PreserveEol | ConvertFrom-Json
            if ($ctrProf.paths -and $ctrProf.paths.PSObject.Properties['contractsDir'] -and -not [string]::IsNullOrWhiteSpace([string]$ctrProf.paths.contractsDir)) {
                $normCtr = (([string]$ctrProf.paths.contractsDir).Trim() -replace '\\', '/').Trim('/')
                if ($normCtr) { $contractRoots.Add($normCtr) }
            }
        } catch { }
    }
    foreach ($candCtr in @('dev/contracts', 'docs/contracts')) {
        if (-not ($contractRoots -contains $candCtr)) { $contractRoots.Add($candCtr) }
    }

    $contractDocItems = @()
    if ((Test-Enabled 'SZA-CTR01') -or (Test-Enabled 'SZA-CTR03')) {
        $seenCtrRel = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $crList = @($contractRoots)
        $crPaths = @(foreach ($cr in $crList) { Join-RepoPath $cr })
        $crIsDir = @(Test-SzaFileDoPaths -Path $crPaths -PathType Container)
        for ($ci = 0; $ci -lt $crList.Count; $ci++) {
            $cr = $crList[$ci]; $crFull = $crPaths[$ci]
            if (-not $crIsDir[$ci]) { continue }
            foreach ($doc in @(Get-SzaFileDoChildFiles -Path $crFull -Filter '*.md')) {
                $relPath = "$cr/$($doc.Name)"
                if ($seenCtrRel.Add($relPath)) {
                    $contractDocItems += [pscustomobject]@{ file = $doc; relDir = $cr; relPath = $relPath }
                }
            }
        }
    }

    if (Test-Enabled 'SZA-CTR01') {
        foreach ($item in $contractDocItems) {
            if ($item.file.Name -eq 'README.md') { continue }
            $lines = @(Get-SzaFileDoTextLines -Path $item.file.FullName)
            # A pointer names the contract it points at. Length alone is not the test - a short note with no
            # id is still a note - but a long file with no id is a copy of something that belongs elsewhere.
            # The id line comes as `id: X`, `- **Id:** `X``, or a table row `| **Id** | `X` |` - all pointers.
            $hasId = ($lines -join "`n") -match '(?im)^\s*(?:[-*]\s+)?(?:\|\s*)?(?:\*\*)?(contract|ids?)(?:\*\*)?\s*[:|]\s*(?:\*\*)?\s*`?[A-Z][A-Z0-9-]{2,}'
            if (-not $hasId -and $lines.Count -gt 40) {
                Add-Finding -Id 'SZA-CTR01' -Severity 'warn' -Path $item.relPath `
                    -Message "$($lines.Count) lines and no contract id - reads like a copy, not a pointer into the shared catalog" `
                    -Fix 'If this file restates a contract, move that text into the catalog under its function. If it already points at the catalog, trim it to the contract id, version, home, role and what this repo owes (its obligations), and drop the rest. Run the contract-sync skill.'
            }
        }
    }

    if ((Test-Enabled 'SZA-CTR03') -and $contractDocItems.Count -gt 0 -and $agentFiles.Count -gt 0) {
        $namesCatalog = @($agentFiles | Where-Object {
            (Get-SzaFileDoText -Path (Join-RepoPath $_) -PreserveEol) -match '(?i)P:[\\/]Contracts|contracts catalog'
        })
        if ($namesCatalog.Count -eq 0) {
            $firstCtrDir = ($contractDocItems | Select-Object -First 1).relDir
            Add-Finding -Id 'SZA-CTR03' -Severity 'warn' -Path ($agentFiles | Select-Object -First 1) `
                -Message "$firstCtrDir/ exists but no agent-rules file says where the shared contracts catalog is" `
                -Fix 'Name the catalog once, in the agent-rules file, and nowhere else (CONTRACTS.md section 3).'
        }
    }

    # The command manifest is a repository fact; require the pointer only when that fact is in the
    # selected file set. A second program can have a manifest even when the main one is absent.
    # A product with no command line keeps the same file for its remote verbs alone (REMOTE-CONTROL
    # rule 6): it names no executable and marks every verb remote, so there is nothing local to point
    # at. Anything unreadable or doubtful stays a command-line manifest - the check errs towards warning.
    function Test-RemoteOnlyManifest {
        param([string]$Path)
        try { $manifest = Get-SzaFileDoText -Path $Path -PreserveEol | ConvertFrom-Json }
        catch { return $false }
        if ($manifest.exe -or $null -eq $manifest.commands) { return $false }
        $verbs = @($manifest.commands)
        if ($verbs.Count -eq 0) { return $false }
        foreach ($verb in $verbs) {
            if ($verb.exe -or $verb.remote -isnot [System.Management.Automation.PSCustomObject]) { return $false }
        }
        return $true
    }
    $commandDocs = Join-RepoPath 'docs'
    $commandManifests = @()
    if (Test-SzaFileDoPath -Path $commandDocs -PathType Container) {
        $commandManifests = @(Get-SzaFileDoChildFiles -Path $commandDocs | Where-Object {
            $_.Name -cmatch '^cli-commands(\.[a-z][a-z0-9-]*)?\.json$' -and
                (-not $isGit -or $tracked -contains "docs/$($_.Name)") -and
                -not (Test-RemoteOnlyManifest $_.FullName)
        })
    }
    if ($commandManifests.Count -gt 0 -and $agentFiles.Count -gt 0) {
        $namesCommands = @($agentFiles | Where-Object {
            $text = Get-SzaFileDoText -Path (Join-RepoPath $_) -PreserveEol
            $text -match '(?i)docs[/\\]CLI\.md' -and $text -match '(?i)commands\s+--json'
        })
        if ($namesCommands.Count -eq 0) {
            Add-Finding -Id 'SZA-CTR04' -Severity 'warn' -Path ($agentFiles | Select-Object -First 1) `
                -Message 'a command-line manifest exists but no agent-rules file names both docs/CLI.md and commands --json' `
                -Fix 'Add the product commands snippet from templates/agent-rules.md to the authoritative agent-rules file.'
        }
    }

    # The canon home is the one repo that must name the catalog: its rule docs, its skill and its own
    # gate are where that path is documented. Everywhere else the path is drift waiting to happen.
    if ($isGit -and $stamp.role -ne 'canon-home' -and (Test-Enabled 'SZA-CTR02')) {
        $allowed = @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md', '.sza-canon.json')
        $hits = @(& git -C $RepoRoot grep -l -I -F -e 'P:\Contracts' -e 'P:/Contracts' -- . 2>$null)
        if ($LASTEXITCODE -gt 1) { $hits = @() }
        foreach ($hit in $hits) {
            if ($allowed -contains $hit) { continue }
            Add-Finding -Id 'SZA-CTR02' -Severity 'warn' -Path $hit `
                -Message 'names the contracts catalog by path - whoever clones this repo has no P: drive' `
                -Fix 'Cite the contract by id and section instead. Exactly one file - the agent-rules file - says where the catalog is.'
        }
    }

    # --------------------------------------------------------- group SEC

    if ($isGit -and ((Test-Enabled 'SZA-SEC01') -or (Test-Enabled 'SZA-SEC02') -or (Test-Enabled 'SZA-SEC03') -or (Test-Enabled 'SZA-SEC04') -or (Test-Enabled 'SZA-SEC05'))) {
        if (Test-Enabled 'SZA-SEC01') {
        $secretRes = @(
            '\.(pfx|snk|jks|keystore|p12|pem|cer)$'
            '(^|/)\.env$'
            'local\.properties$'
            'cws-key.*\.json$'
            'secrets?\.(json|ya?ml|txt)$'
        )
        foreach ($f in $tracked) {
            foreach ($re in $secretRes) {
                if ($f -match $re) {
                    Add-Finding -Id 'SZA-SEC01' -Severity 'error' -Path $f `
                        -Message 'secret or signing material is tracked' `
                        -Fix 'git rm --cached it, add the glob to .gitignore, and rotate the credential.'
                    break
                }
            }
        }
        }

        $gi = Join-RepoPath '.gitignore'
        if (Test-Enabled 'SZA-SEC02') {
        if (Test-SzaFileDoPath -Path $gi) {
            $giText = Get-SzaFileDoText -Path $gi -PreserveEol
            $missing = @('*.pfx', '*.snk', '*.jks', '*.keystore', '.env', 'token', 'secret') |
                Where-Object { $giText -notmatch [regex]::Escape($_) }
            if ($missing.Count -gt 0) {
                Add-Finding -Id 'SZA-SEC02' -Severity 'warn' -Path '.gitignore' `
                    -Message "missing leak globs: $($missing -join ', ')" `
                    -Fix 'Add them. The globs pre-empt the leak instead of catching it afterwards.'
            }
        }
        else {
            Add-Finding -Id 'SZA-SEC02' -Severity 'warn' -Path '.gitignore' -Message 'no .gitignore' -Fix 'Add one with the leak globs.'
        }
        }

        # SZA-SEC05 (S0060) - a source file that a name glob hides. The canon's leak globs (*token*, *secret*)
        # also swallow product source whose name holds the word (RoomSecretStore.kt, UiSizeTokens.kt): neither
        # `git add -A` nor a clean tree says a word, and a fresh clone lacks the file. Judged on the working
        # tree, offline: an ignored file of a code kind, ignored by a .gitignore rule that holds one of the two
        # words. Fully ignored directories (build/, bin/) are collapsed by --directory and never listed, so a
        # build-output rule cannot fire it; a hit is cleared by a narrow negation, or - for a real secret store
        # kept ignored on purpose - by a dated SZA-SEC05 exemption naming the path.
        if (Test-Enabled 'SZA-SEC05') {
        $codeRe = '\.(kt|kts|java|cs|vb|go|ts|tsx|js|jsx|py|ps1|psm1|swift|rs|c|cc|cpp|h|hpp)$'
        $ignoredOnDisk = @(& git -c core.quotepath=false -C $RepoRoot ls-files --others --ignored --exclude-standard --directory 2>$null)
        if ($LASTEXITCODE -ne 0) { $ignoredOnDisk = @() }
        $ignoredCode = @($ignoredOnDisk | Where-Object { $_ -notmatch '/$' -and $_ -match $codeRe })
        if ($ignoredCode.Count -gt 0) {
            # Paths go as arguments in batches, never through --stdin: a PowerShell pipe ends each line with CR LF
            # and git then reads the CR as part of the name.
            $whyIgnored = New-Object System.Collections.Generic.List[string]
            for ($i = 0; $i -lt $ignoredCode.Count; $i += 40) {
                $batch = @($ignoredCode[$i..([Math]::Min($i + 39, $ignoredCode.Count - 1))])
                foreach ($out in @(& git -c core.quotepath=false -C $RepoRoot check-ignore -v -- @batch 2>$null)) { $whyIgnored.Add([string]$out) }
            }
            foreach ($line in $whyIgnored) {
                if ($line -notmatch '^(?<src>[^:]*):(?<n>\d+):(?<pat>[^\t]*)\t(?<path>.*)$') { continue }
                $ruleSrc = $Matches.src; $ruleLine = $Matches.n; $rulePat = $Matches.pat; $hidden = $Matches.path
                if ($ruleSrc -notmatch '(^|[\\/])\.gitignore$' -or $rulePat -notmatch '(?i)token|secret') { continue }
                Add-Finding -Id 'SZA-SEC05' -Severity 'warn' -Path $hidden `
                    -Message "source file hidden by the name glob '$rulePat' ($($ruleSrc):$ruleLine) - a fresh clone lacks it" `
                    -Fix 'Product source: add a narrow negation ("!path/File.kt") with a why-comment under the glob; keep the glob. A real secret store kept ignored on purpose: a dated SZA-SEC05 exemption naming the path.'
            }
        }
        }

        # SZA-SEC03 - a committed binary needs a narrow negation AND a why-comment.
        # Restored dependency trees are vendored tooling, not a decision to commit a build artifact.
        # Without this default a single NuGet packages/ tree buries every other finding under hundreds
        # of lines, and a gate nobody can read is a gate nobody runs.
        if (Test-Enabled 'SZA-SEC03') {
        $vendorDefault = @('packages/*', 'node_modules/*', 'vendor/*', 'third_party/*', '.nuget/*', 'Pods/*')
        $vendorAllow = $vendorDefault + $(if ($stamp -and $stamp.vendorAllow) { @($stamp.vendorAllow) } else { @() })
        $binRe = '\.(exe|dll|msi|msix|appx|aab|apk|zip|7z)$'
        $sec03Hits = New-Object System.Collections.Generic.List[string]
        $giExists = Test-SzaFileDoPath -Path $gi
        foreach ($f in ($tracked | Where-Object { $_ -match $binRe })) {
            $exempt = $false
            foreach ($allow in $vendorAllow) { if ($f -like $allow -or $f -like "*/$allow") { $exempt = $true; break } }
            if ($exempt) { continue }
            $hasWhy = $false
            if ($giExists) {
                $giLines = @(Get-SzaFileDoTextLines -Path $gi)
                for ($i = 0; $i -lt $giLines.Count; $i++) {
                    if ($giLines[$i] -match '^!' ) {
                        $neg = $giLines[$i].TrimStart('!').Trim()
                        $negPattern = $neg -replace '\*\*', '*'
                        if ($f -like $negPattern -or $f -like "$negPattern*") {
                            # The why-comment heads the whole ignore/negate group, not necessarily the
                            # line touching the negation. Scan up to the group's blank-line boundary.
                            for ($j = $i - 1; $j -ge 0 -and $j -ge $i - 8; $j--) {
                                if ($giLines[$j] -match '^\s*$') { break }
                                if ($giLines[$j] -match '^\s*#') { $hasWhy = $true; break }
                            }
                            if (-not $hasWhy -and $i -lt $giLines.Count - 1 -and $giLines[$i + 1] -match '^\s*#') {
                                $hasWhy = $true
                            }
                        }
                    }
                }
            }
            if (-not $hasWhy) { $sec03Hits.Add($f) }
        }
        # Report per directory, not per file: one restored dependency tree is one decision, not 400.
        foreach ($grp in ($sec03Hits | Group-Object { (Split-Path $_ -Parent) -replace '\\', '/' })) {
            $where = if ($grp.Name) { $grp.Name } else { '.' }
            $sample = ($grp.Group | Select-Object -First 3 | ForEach-Object { Split-Path $_ -Leaf }) -join ', '
            $more = if ($grp.Count -gt 3) { " (+$($grp.Count - 3) more)" } else { '' }
            Add-Finding -Id 'SZA-SEC03' -Severity 'error' -Path $where `
                -Message "$($grp.Count) committed binary file(s) without a narrow negation carrying a why-comment: $sample$more" `
                -Fix 'Add "!path/to/file" to .gitignore with a # comment saying who produces it and why a clone needs it - or, if this is a restored dependency tree, add its glob to vendorAllow in the stamp.'
        }
        }

        # SZA-SEC04 - live credential literals. Fixed prefixes only, so the FP rate stays zero.
        if (Test-Enabled 'SZA-SEC04') {
        $credRes = @(
            'ghp_[A-Za-z0-9]{36}'
            'github_pat_[A-Za-z0-9_]{40,}'
            'AKIA[0-9A-Z]{16}'
            'xox[baprs]-[A-Za-z0-9-]{10,}'
            '-----BEGIN [A-Z ]*PRIVATE KEY-----'
            'AIza[0-9A-Za-z_-]{35}'
        )
        # Vendored trees are excluded: a JWK library legitimately contains the PEM header as a string
        # constant, and flagging it teaches the owner to ignore this check.
        $vendorPathRe = '(^|/)(node_modules|packages|vendor|third_party|Pods|\.nuget)/'
        $textExt = '\.(md|ps1|yml|yaml|json|cs|vb|go|kt|bat|js|ts|html)$'
        $scanList = @($tracked | Where-Object { $_ -match $textExt -and $_ -notmatch $vendorPathRe })
        $scanFull = @(foreach ($f in $scanList) { Join-RepoPath $f })
        $scanExists = @(Test-SzaFileDoPaths -Path $scanFull)
        for ($si = 0; $si -lt $scanList.Count; $si++) {
            $f = $scanList[$si]; $p = $scanFull[$si]
            if (-not $scanExists[$si]) { continue }
            $content = Get-ComplianceTextOrEmpty -Path $p
            if (-not $content) { continue }
            foreach ($re in $credRes) {
                if ($content -match $re) {
                    Add-Finding -Id 'SZA-SEC04' -Severity 'error' -Path $f `
                        -Message 'live credential literal' -Fix 'Rotate the credential, then untrack it.'
                    break
                }
            }
        }
        }
    }

    # --------------------------------------------------------- group VER

    if ($isGit -and $stamp -and ((Test-Enabled 'SZA-VER01') -or (Test-Enabled 'SZA-VER03'))) {
        $tags = @(& git -C $RepoRoot tag --sort=-creatordate 2>$null)
        if ($LASTEXITCODE -ne 0) { $tags = @() }
        $tagRegex = $stamp.versionShape.tagRegex
        $prefixes = if ($stamp.versionShape.editionTagPrefixes) { @($stamp.versionShape.editionTagPrefixes) } else { @() }

        if ($tags.Count -gt 0) {
            if (-not $tagRegex) {
                Add-Finding -Id 'SZA-VER01' -Severity 'error' -Path '.sza-canon.json' `
                    -Message "repo has tags (latest '$($tags[0])') but versionShape.tagRegex is not declared" `
                    -Fix 'Take the regex from the release script or CI - never from prose.'
            }
            else {
                # A tag carrying an edition prefix belongs to another clock with its own shape - skip it
                # rather than stripping the prefix and judging the remainder by the main shape.
                $mainTags = @($tags | Where-Object { $t = $_; -not (@($prefixes | Where-Object { $t.StartsWith($_) }).Count) })
                $latest = if ($mainTags.Count -gt 0) { $mainTags[0] } else { $null }
                if ($latest -and $latest -notmatch $tagRegex) {
                    Add-Finding -Id 'SZA-VER01' -Severity 'error' -Path '.' `
                        -Message "latest tag '$latest' does not match the declared shape '$tagRegex'" `
                        -Fix 'The shape orders every future update against the installed one. Fix the tag, or - if the shape truly changed - that is a frozen-anchor break needing an owner decision. An edition on its own clock belongs in editionTagPrefixes.'
                }
            }
        }

        foreach ($ch in @($stamp.channels | Where-Object { $_ })) {
            $ok = switch ($ch) {
                'winget'  { @($tracked | Where-Object { $_ -match '(^|/)(publishing/)?winget/.*\.yaml$' }).Count -gt 0 }
                'msstore' { @($tracked | Where-Object { $_ -match '(^|/)(publishing/)?msix/.*AppxManifest\.xml$' }).Count -gt 0 }
                'installer' { @($tracked | Where-Object { $_ -match '\.(iss|wxs)$' }).Count -gt 0 }
                'play'    { @($tracked | Where-Object { $_ -match 'build\.gradle(\.kts)?$' }).Count -gt 0 }
                'chrome'  { @($tracked | Where-Object { $_ -match 'manifest\.json$' }).Count -gt 0 }
                'edge'    { @($tracked | Where-Object { $_ -match 'manifest\.json$' }).Count -gt 0 }
                'vscode'  { @($tracked | Where-Object { $_ -match 'vscode-extension/package\.json$' }).Count -gt 0 }
                'github'  { $true }
                default   { $true }
            }
            if (-not $ok) {
                Add-Finding -Id 'SZA-VER03' -Severity 'error' -Path '.sza-canon.json' `
                    -Message "declared channel '$ch' has no committed manifest folder" `
                    -Fix 'Manifests are committed source; submissions are generated from them.'
            }
        }
    }

    # -------------------------------------------------------- group SURF

    if ($stamp) {
        $storeChannels = @('msstore', 'play', 'chrome', 'edge')
        $hasStore = @($stamp.channels | Where-Object { $storeChannels -contains $_ }).Count -gt 0
        $isProductSite = $stamp.site -and $stamp.site.kind -eq 'product'

        if ($hasStore -or $isProductSite) {
            $carve = $stamp.privacy -and $stamp.privacy.carveOut -eq 'zero-data' -and
                     (-not $isProductSite) -and -not $stamp.privacy.sensitiveAccess
            if (-not $carve) {
                if (-not ($stamp.privacy -and $stamp.privacy.page -and (Test-RepoPath $stamp.privacy.page))) {
                    Add-Finding -Id 'SZA-SURF01' -Severity 'error' -Path ($(if ($stamp.privacy) { $stamp.privacy.page } else { '' })) `
                        -Message 'store-listed or site-bearing product with no hosted privacy page' `
                        -Fix 'Host one. The zero-data carve-out needs no site; a local-but-sensitive tool (keyboard hook, clipboard, capture) hosts it anyway.'
                }
            }
        }

        # The versions the release flow recorded as published (PAGE-STYLE 3.10): what SZA-VER04 compares a link with.
        $releaseVersions = @(
            foreach ($m in @($tracked | Where-Object { $_ -match '(^|/)release-manifest\.json$' })) {
                if (-not (Test-RepoPath $m)) { continue }
                try { $manifest = Get-SzaFileDoText -Path (Join-RepoPath $m) -PreserveEol | ConvertFrom-Json } catch { continue }
                foreach ($v in @($manifest.version, $manifest.tag)) { if ($v) { "$v" -replace '^v', '' } }
            }
        )

        foreach ($page in @($stamp.site.pages | Where-Object { $_ })) {
            $rel = if ($stamp.site.root -and $stamp.site.root -ne '.') { "$($stamp.site.root)/$page" } else { $page }
            if (-not (Test-RepoPath $rel)) {
                Add-Finding -Id 'SZA-SURF02' -Severity 'error' -Path $rel -Message 'declared site page does not exist' -Fix 'Fix the stamp or add the page.'
                continue
            }
            $html = Get-SzaFileDoText -Path (Join-RepoPath $rel) -PreserveEol
            # Match "<title" not "<title>": a localized page carries attributes on the tag.
            $required = @{
                '<title'            = '<title[\s>]'
                'meta description'  = '<meta[^>]*name=["'']description'
                'canonical'         = '<link[^>]*rel=["'']canonical'
            }
            foreach ($k in $required.Keys) {
                if ($html -notmatch $required[$k]) {
                    Add-Finding -Id 'SZA-SURF02' -Severity 'error' -Path $rel -Message "SEO block missing: $k" `
                        -Fix 'A page without these is invisible to crawlers even when live.'
                }
            }
            $h1 = ([regex]::Matches($html, '<h1[\s>]')).Count
            if ($h1 -ne 1) {
                Add-Finding -Id 'SZA-SURF02' -Severity 'error' -Path $rel -Message "expected exactly one <h1>, found $h1" -Fix 'One h1 per page.'
            }
            $optional = @{ 'og:title' = 'og:title'; 'og:description' = 'og:description'; 'og:image' = 'og:image'
                           'og:url' = 'og:url'; 'twitter:card' = 'twitter:card'; 'JSON-LD' = 'application/ld\+json' }
            $missingOpt = $optional.Keys | Where-Object { $html -notmatch $optional[$_] }
            if ($missingOpt) {
                Add-Finding -Id 'SZA-SURF02' -Severity 'warn' -Path $rel `
                    -Message "SEO block missing: $(($missingOpt | Sort-Object) -join ', ')" `
                    -Fix 'og:image and twitter:card are what break link previews.'
            }
            # SZA-SURF04 - promotion traps (canon PROMOTION.md section 3): a rating in structured data is legal
            # only from real, visible user ratings, and meta keywords is ignored by Google.
            if ($html -match '"(aggregateRating|ratingValue)"') {
                Add-Finding -Id 'SZA-SURF04' -Severity 'warn' -Path $rel `
                    -Message 'structured data carries a rating' `
                    -Fix 'Keep it only if it is real user ratings shown on the page; otherwise remove it - ineligible is the honest outcome.'
            }
            if ($html -match '<meta[^>]*name=["'']keywords') {
                Add-Finding -Id 'SZA-SURF04' -Severity 'warn' -Path $rel `
                    -Message 'meta keywords present' `
                    -Fix 'Google ignores it; spend the words on the title, description and h1.'
            }
            # SZA-VER04 - a hard-coded version in a CTA goes stale on the next release. A versioned link passes
            # only as a rendered release fact (DOCUMENTATION_CONCEPT section 4): its version is the release
            # manifest's, and the durable address of the same releases page stands on the page.
            $problems = @(
                foreach ($link in [regex]::Matches($html, '(?<base>[^\s"''<>=(]*)/download/(?<tag>v?\d+[\d.]*\d)/')) {
                    $base = $link.Groups['base'].Value
                    $tag = $link.Groups['tag'].Value
                    if (($tag -replace '^v', '') -notin $releaseVersions) {
                        if ($releaseVersions.Count) { "version $tag is not the release manifest's" }
                        else { "version $tag with no tracked release-manifest.json to render it from" }
                    }
                    elseif ($base -notmatch '/releases$' -or
                            $html -notmatch ('(?<=["''=])' + [regex]::Escape($base) + '(/latest)?/?(?=["''<>\s?#])')) {
                        "no durable fallback beside the $tag link"
                    }
                }
            )
            if ($problems.Count) {
                Add-Finding -Id 'SZA-VER04' -Severity 'warn' -Path $rel `
                    -Message "hard-coded version in a link: $(($problems | Select-Object -Unique) -join '; ')" `
                    -Fix 'Render the link from release-manifest.json at every release with /releases/latest beside it, or point at /releases/latest, the package id, or the store page.'
            }
        }

        if ($stamp.site -and $stamp.site.root) {
            $siteRoot = if ($stamp.site.root -eq '.') { '' } else { "$($stamp.site.root)/" }
            foreach ($f in @('sitemap.xml', 'robots.txt')) {
                if (-not (Test-RepoPath "$siteRoot$f")) {
                    Add-Finding -Id 'SZA-SURF03' -Severity 'warn' -Path "$siteRoot$f" -Message 'missing' `
                        -Fix 'Add it, listing every public page.'
                }
            }
        }

        # Pairs a repo maintains byte-identical by hand, declared in the stamp so the gate can enforce it.
        $pairs = @($stamp.byteIdenticalPairs | Where-Object { $_ -and @($_).Count -eq 2 })
        $pairExists = @(Test-SzaFileDoPaths -Path @(foreach ($pair in $pairs) { Join-RepoPath $pair[0]; Join-RepoPath $pair[1] }))
        for ($pi2 = 0; $pi2 -lt $pairs.Count; $pi2++) {
            $pair = $pairs[$pi2]
            $a = Join-RepoPath $pair[0]; $b = Join-RepoPath $pair[1]
            if (-not $pairExists[2 * $pi2] -or -not $pairExists[2 * $pi2 + 1]) {
                Add-Finding -Id 'SZA-LAY06' -Severity 'error' -Path $pair[0] -Message "declared byte-identical pair is missing a file" -Fix 'Fix the stamp or restore the file.'
                continue
            }
            $ha = Get-SzaFileDoSha256 -Path $a -Upper
            $hb = Get-SzaFileDoSha256 -Path $b -Upper
            if ($ha -ne $hb) {
                Add-Finding -Id 'SZA-LAY06' -Severity 'error' -Path $pair[1] `
                    -Message "must be byte-identical to $($pair[0]) but differs ($($ha.Substring(0,8)) vs $($hb.Substring(0,8)))" `
                    -Fix 'Re-apply the edit to both files before deploying.'
            }
        }
    }

    # ------------------------------------------------------- group STYLE

    # Prose scoping is what makes this usable: a raw grep reports an order of magnitude more hits,
    # nearly all of them inside code spans, fences and link targets.
    if ($isGit -and (Test-Enabled 'SZA-STYLE01')) {
        # The canon scopes house style to prose and user-visible UI - never code, SPECS, commands, logs
        # or vendored files. Planning trees, dev logs and agent/skill definitions are specs, so they are
        # out of scope here; including them buries the real hits under internal churn.
        $skipRe = '(^|/)(PLAN/|tasks/|docs/specifications/|specs?/|DEV/|dev-notes/|\.claude/|\.agents/|\.github/prompts/|temp/|tmp/|node_modules|packages/|vendor/|third_party/)|THIRD.?PARTY'
        $mdList = @($tracked | Where-Object { $_ -match '\.md$' -and $_ -notmatch $skipRe })
        $mdFull = @(foreach ($f in $mdList) { Join-RepoPath $f })
        $mdExists = @(Test-SzaFileDoPaths -Path $mdFull)
        for ($di = 0; $di -lt $mdList.Count; $di++) {
            $f = $mdList[$di]; $p = $mdFull[$di]
            if (-not $mdExists[$di]) { continue }
            # A mirror renders from the canon and a render target renders from its own source; in both
            # cases the defect belongs to the source, and reporting the copy sends the fix to the file
            # that gets overwritten.
            $mdLines = try { @(Get-SzaFileDoTextLines -Path $p) } catch { @() }
            $head = ($mdLines | Select-Object -First 4) -join "`n"
            if ($head -match '(?i)mirror.*unified[ _]rules' -or $head -match '(?i)render target') { continue }
            $inFence = $false
            $n = 0
            $dashLines = New-Object System.Collections.Generic.List[int]
            $dotsLines = New-Object System.Collections.Generic.List[int]
            foreach ($line in $mdLines) {
                $n++
                if ($line -match '^\s*```') { $inFence = -not $inFence; continue }
                if ($inFence) { continue }
                $prose = [regex]::Replace($line, '`[^`]*`', '')
                $prose = [regex]::Replace($prose, '\]\([^)]*\)', ']()')
                if ($prose -match '[\u2013\u2014\u2015]') { $dashLines.Add($n) }
                # An ellipsis that closes a quote or an emphasis mark ("Import...", **"Open ..."**,
                # <<...>>) is a real UI string quoted verbatim - the product's own Win32 "..." menu
                # convention, not prose. Only a bare one is the defect.
                $bare = [regex]::Replace($prose, '(\.{3,}|\u2026)(?=["\u00bb\u201d*])', '')
                if ($bare -match '\.{3,}' -or $bare -match '\u2026') { $dotsLines.Add($n) }
            }
            # One finding per file, not per line. A style backlog is one job; listing it line by line
            # buries every other check under it and the gate stops being read.
            if ($dashLines.Count -gt 0) {
                Add-Finding -Id 'SZA-STYLE01' -Severity 'error' -Path $f -Line $dashLines[0] `
                    -Message "$($dashLines.Count) em/en-dash(es) in prose, line(s) $(Format-Lines $dashLines)" `
                    -Fix "House style: plain hyphen '-'."
            }
            if ($dotsLines.Count -gt 0) {
                Add-Finding -Id 'SZA-STYLE02' -Severity 'warn' -Path $f -Line $dotsLines[0] `
                    -Message "$($dotsLines.Count) '...' in prose, line(s) $(Format-Lines $dotsLines)" `
                    -Fix "House style: '..'. Warn-only - a CLI placeholder is legitimate. A quoted real UI string (an ellipsis right before the closing quote or emphasis mark) is already skipped."
            }
        }
    }

    # Same rule on the user-visible metadata of a site page - the surface that actually reaches readers.
    if ($stamp -and $stamp.site) {
        foreach ($page in @($stamp.site.pages | Where-Object { $_ })) {
            $rel = if ($stamp.site.root -and $stamp.site.root -ne '.') { "$($stamp.site.root)/$page" } else { $page }
            if (-not (Test-RepoPath $rel)) { continue }
            $html = Get-SzaFileDoText -Path (Join-RepoPath $rel) -PreserveEol
            foreach ($m in [regex]::Matches($html, '(?is)<title[^>]*>(.*?)</title>|content=["'']([^"'']*)["'']')) {
                $val = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
                if ($val -match '[\u2013\u2014\u2015]') {
                    Add-Finding -Id 'SZA-STYLE01' -Severity 'error' -Path $rel `
                        -Message "em/en-dash in user-visible page metadata: '$($val.Trim())'" -Fix "House style: plain hyphen '-'."
                    break
                }
            }
        }
    }

    # ------------------------------------------------------------ report

    $errors = @($findings | Where-Object severity -eq 'error')
    $warns  = @($findings | Where-Object severity -eq 'warn')

    if ($Json) {
        [pscustomobject]@{
            repo = $RepoRoot; canonVersion = $canonVersion; canonDigest = $canonDigest; fileSet = $fileSet
            only = @($Only); skip = @($Skip)
            errors = $errors.Count; warnings = $warns.Count; findings = $findings
        } | ConvertTo-Json -Depth 6
        exit ($(if ($errors.Count -gt 0) { 1 } else { 0 }))
    }

    foreach ($f in ($findings | Sort-Object @{e={$_.severity}}, id, path)) {
        $loc = if ($f.line -gt 0) { "$($f.path):$($f.line)" } elseif ($f.path) { $f.path } else { '.' }
        $tag = if ($f.severity -eq 'error') { 'FAIL' } else { 'WARN' }
        Write-Host "$tag $($f.id) ${loc}: $($f.message)"
        if ($f.fix) { Write-Host "     fix: $($f.fix)" }
    }

    # A canon home or a portfolio page declares no overlay by design (SZA-CANON04); say "none", not "?".
    $overlayText = if ($stamp -and $stamp.overlay) { ($stamp.overlay -join ',') }
                   elseif ($stamp -and $stamp.role -and $stamp.role -ne 'product') { 'none' }
                   else { '?' }
    if ($fileSet -ne 'tracked') { Write-Host "note: files judged - $fileSet" }
    # A filtered run says so in its verdict line, so it cannot be read as a full one.
    $filterText = ''
    if ($Only.Count -gt 0) { $filterText += ", only $($Only -join ',')" }
    if ($Skip.Count -gt 0) { $filterText += ", skipping $($Skip -join ',')" }
    Write-Host "check-compliance: $(Split-Path $RepoRoot -Leaf) - $($errors.Count) error(s), $($warns.Count) warning(s) (overlay $overlayText, canon $canonVersion$filterText)"

    if ($errors.Count -gt 0) {
        exit 1
    }
    exit 0
}
catch {
    Write-Error "check-compliance: internal error: $_" -ErrorAction Continue
    exit 2
}
