# Read-only health facts the operator views print (S0044): which projects a queue line holds, which hold lines
# state a reason that no longer holds, whether an adoption stamp is behind the canon, and whether Claude Code
# trusts a repository's workspace.
#
# Dot-source this file after queue-file.ps1; it defines functions only, sets no preference and prints nothing.
# Nothing here writes: not the queue file, not a stamp, not ~/.claude.json.
#
#   Get-PqQueueHeldRepos -Queue <Read-PqQueueFile result>
#       [string[]] the keys held as a whole project - a '<key>' or '<key>:*' row under the hold heading. A
#       '<key>:<id>' row holds one ticket and is not listed.
#   Format-PqHoldFlag -RegistryHold <bool> -QueueHold <bool>
#       'false', 'true' (the registry's hold flag), 'queue' (a hold line of the queue file) or 'true+queue'.
#   Get-PqStaleHoldLines -Queue <Read-PqQueueFile result> -Registry <registry>
#       @(@{ repo; line; reason; queuePath }) - a whole-project hold row whose comment says the project has no
#       ticket queue while Get-PqTicketQueuePath now finds one. A ticket row, a row without that reason and a key
#       the registry does not name are not reported.
#   Get-PqCanonDigestInfo -CanonRoot <dir>
#       @{ ok; digest; version; error } - the core digest check-compliance.ps1 computes (rules/*.md without
#       README.md and SPREAD_BACK_PROMPT.md, LF-normalised, name + LF + text, SHA-256) and CANON_VERSION.
#   Get-PqStampFreshness -Stamp <parsed .sza-canon.json> -Canon <Get-PqCanonDigestInfo result>
#       @{ state = current|stale|unknown; version; detail }. unknown when either digest is missing - never current.
#       A stamp with role canon-home is current whatever its digest says.
#   Read-PqClaudeTrust [-Path <file>]
#       @{ ok; projects (key -> bool); error; path } from ~/.claude.json, or the given file (pq doctor passes
#       SZA_CLAUDE_CONFIG, so a fixture never reads the real one).
#   ConvertTo-PqTrustKey -Path <dir>
#       the key Claude Code writes: full path, forward slashes, upper-case drive letter, no trailing slash.
#   Test-PqTrustNeeded -Path <dir>
#       $true when the repository carries .claude/settings.json or a .claude/hooks folder.
#   Get-PqSessionHarnessRoot [-EnvRoot <dir>] [-CacheDir <dir>]
#       the harness folder a repository's forwarder resolves: SZA_HARNESS_ROOT when set, else tools/harness of the
#       newest installed plugin version (compared as versions), else $null.
#   Get-PqHarnessDiffCount -Own <dir> -Other <dir>
#       @{ differ; total } over the *.ps1 files of Own, compared as text with CR removed; a script missing or
#       unreadable in Other counts as differing.
#   Format-PqHarnessLine -Own <dir> -Session <dir or ''>
#       the one `harness` line of pq doctor: PASS for one copy or equal scripts, NOTE otherwise.
#   Read-PqOwnProgramsAdoption [-Path <file>] [-Registry <registry>]
#       @{ present = $true|$false; ... } from own-programs-adoption.json (never scans transcripts).
#   Format-PqOwnProgramsLines <adoption>
#       text summary lines for pq status and pq brief (empty when snapshot is absent).

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
$script:PqStaleHoldPattern = '(?i)\bno\s+ticket\s+queue\b'

function Get-PqQueueHeldRepos($Queue) {
    $keys = [Collections.Generic.List[string]]::new()
    foreach ($h in @($Queue.held)) {
        if ($null -eq $h -or [string]$h.kind -cne 'head') { continue }
        $k = [string]$h.repo
        if (-not $keys.Contains($k)) { $keys.Add($k) }
    }
    return [string[]]$keys.ToArray()
}

function Format-PqHoldFlag([bool]$RegistryHold, [bool]$QueueHold) {
    if ($RegistryHold -and $QueueHold) { return 'true+queue' }
    if ($QueueHold) { return 'queue' }
    if ($RegistryHold) { return 'true' }
    return 'false'
}

function Get-PqHoldComment([string]$Text) {
    $i = $Text.IndexOf('#')
    if ($i -lt 0) { return '' }
    return $Text.Substring($i + 1).Trim()
}

function Get-PqStaleHoldLines($Queue, $Registry) {
    $out = [Collections.Generic.List[object]]::new()
    $byKey = @{}
    foreach ($r in @($Registry.repos)) { if ($null -ne $r) { $byKey[[string]$r.key] = $r } }
    foreach ($h in @($Queue.held)) {
        if ($null -eq $h -or [string]$h.kind -cne 'head') { continue }
        $reason = Get-PqHoldComment ([string]$h.text)
        if ($reason -notmatch $script:PqStaleHoldPattern) { continue }
        $rec = $byKey[[string]$h.repo]
        if ($null -eq $rec -or -not [IO.Directory]::Exists([string]$rec.path)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $qp = $null
        try { $qp = Get-PqTicketQueuePath $rec } catch { $qp = $null }
        if ($qp -and [IO.File]::Exists($qp)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $out.Add([ordered]@{ repo = [string]$h.repo; line = [int]$h.line; reason = $reason; queuePath = [string]$qp })
        }
    }
    return @($out.ToArray())
}

. (Join-Path $PSScriptRoot '..\..\..\lib\canon-digest.ps1')   # the digest itself: one implementation, shared with check-compliance.ps1

function Get-PqCanonDigestInfo([string]$CanonRoot) {
    $res = @{ ok = $false; digest = $null; version = 'unknown'; error = $null }
    $rulesDir = Join-Path $CanonRoot 'rules'
    if (-not (Test-SzaFileDoPath -Path $rulesDir -PathType Container -DotNet)) { $res.error = "no rules/ under $CanonRoot"; return $res }
    $vf = Join-Path $CanonRoot 'CANON_VERSION'
    if (Test-SzaFileDoPath -Path $vf -PathType Leaf -DotNet) { $res.version = (Get-SzaFileDoText -Path $vf).Trim() }
    # The algorithm lives in tools/lib/canon-digest.ps1, the one copy check-compliance.ps1 uses too.
    if (@(Get-SzaCanonRuleDocs $rulesDir).Count -eq 0) { $res.error = "no rule documents in $rulesDir"; return $res }
    try { $res.digest = Get-SzaCanonCoreDigest $rulesDir; $res.ok = $true }
    catch { $res.error = $_.Exception.Message }
    return $res
}

function Get-PqStampFreshness($Stamp, $Canon) {
    $version = ''
    $digest = ''
    $c = $null
    if ($null -ne $Stamp -and $null -ne $Stamp.PSObject.Properties['canon']) { $c = $Stamp.canon }
    if ($null -ne $c) {
        if ($null -ne $c.PSObject.Properties['version']) { $version = [string]$c.version }
        if ($null -ne $c.PSObject.Properties['coreDigest']) { $digest = [string]$c.coreDigest }
    }
    # The canon's own repository holds the rule set and owes no staleness finding (REPO-STAMP rule 5), as in check-compliance.ps1.
    if ($null -ne $Stamp -and $null -ne $Stamp.PSObject.Properties['role'] -and [string]$Stamp.role -ceq 'canon-home') {
        return @{ state = 'current'; version = $version; detail = 'canon-home - never stale against its own rule set' }
    }
    if ($null -eq $Canon -or -not $Canon.ok) {
        $why = if ($null -ne $Canon -and $Canon.error) { [string]$Canon.error } else { 'canon digest unavailable' }
        return @{ state = 'unknown'; version = $version; detail = "digest not compared - $why" }
    }
    if ([string]::IsNullOrWhiteSpace($digest)) { return @{ state = 'unknown'; version = $version; detail = 'digest not compared - the stamp has no canon.coreDigest' } }
    if ($digest -ceq [string]$Canon.digest) { return @{ state = 'current'; version = $version; detail = "canon $version, digest current" } }
    return @{ state = 'stale'; version = $version; detail = "stale since $version - stamp digest differs from canon $($Canon.version)" }
}

function Read-PqClaudeTrust([string]$Path) {
    if (-not $Path) { $Path = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude.json' }
    $res = @{ ok = $false; projects = @{}; error = $null; path = $Path }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { $res.error = "no $Path"; return $res }
    try {
        $j = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $Path) -AsHashtable
        $map = [Collections.Generic.Dictionary[string, bool]]::new([StringComparer]::Ordinal)
        $projects = if ($j -is [Collections.IDictionary] -and $j.ContainsKey('projects')) { $j['projects'] } else { $null }
        if ($projects -is [Collections.IDictionary]) {
            foreach ($k in $projects.Keys) {
                $v = $projects[$k]
                $map[[string]$k] = ($v -is [Collections.IDictionary] -and $v.ContainsKey('hasTrustDialogAccepted') -and $v['hasTrustDialogAccepted'] -eq $true)
            }
        }
        $res.projects = $map
        $res.ok = $true
    }
    catch { $res.error = "$Path does not parse - $($_.Exception.Message)" }
    return $res
}

function Get-PqSessionHarnessRoot([string]$EnvRoot = $env:SZA_HARNESS_ROOT, [string]$CacheDir = '') {
    if ($EnvRoot) { return [IO.Path]::GetFullPath($EnvRoot) }
    if (-not $CacheDir) {
        $userHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $env:HOME }
        if (-not $userHome) { return $null }
        $CacheDir = Join-Path $userHome '.claude/plugins/cache/sza-unified-rules/sza'
    }
    if (-not (Test-SzaFileDoPath -Path $CacheDir -PathType Container -DotNet)) { return $null }
    $best = $null
    $bestVersion = $null
    foreach ($d in @(Get-SzaFileDoChildDirectories -Path $CacheDir -IncludeHidden)) {
        $v = $null
        if (-not [version]::TryParse([IO.Path]::GetFileName($d), [ref]$v)) { continue }
        if (-not [IO.Directory]::Exists((Join-Path $d 'tools/harness'))) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        if ($null -eq $bestVersion -or $v -gt $bestVersion) { $bestVersion = $v; $best = $d }
    }
    if ($null -eq $best) { return $null }
    return [IO.Path]::GetFullPath((Join-Path $best 'tools/harness'))
}

function Get-PqHarnessDiffCount([string]$Own, [string]$Other) {
    $res = @{ differ = 0; total = 0 }
    $ownFull = [IO.Path]::GetFullPath($Own).TrimEnd('\', '/')
    $scripts = @(Get-SzaFileDoChildFiles -Path $ownFull -Filter '*.ps1' -Recurse -IncludeHidden)
    if (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache') {
        Add-SzaFileDoTextCache -Path @(foreach ($f in $scripts) { $f.FullName; Join-Path $Other $f.FullName.Substring($ownFull.Length + 1) })
    }
    foreach ($f in $scripts) {
        $res.total++
        $twin = Join-Path $Other $f.FullName.Substring($ownFull.Length + 1)
        try {
            if (-not [IO.File]::Exists($twin)) { $res.differ++; continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            $a = (Get-SzaFileDoText -Path $f.FullName -PreserveEol).Replace("`r", '')
            $b = (Get-SzaFileDoText -Path $twin -PreserveEol).Replace("`r", '')
            if ($a -cne $b) { $res.differ++ }
        }
        catch { $res.differ++ }
    }
    return $res
}

function Format-PqHarnessLine([string]$Own, [string]$Session) {
    $ownFull = [IO.Path]::GetFullPath($Own).TrimEnd('\', '/')
    if (-not $Session) { return "NOTE harness - robots run $ownFull; no installed plugin copy was found for attended sessions" }
    $sessionFull = [IO.Path]::GetFullPath($Session).TrimEnd('\', '/')
    if ([string]::Equals($ownFull, $sessionFull, [StringComparison]::OrdinalIgnoreCase)) { return "PASS harness - one copy: $ownFull" }
    $diff = Get-PqHarnessDiffCount -Own $ownFull -Other $sessionFull
    if ($diff.differ -eq 0) { return "PASS harness - robots run $ownFull; attended sessions run $sessionFull; all $($diff.total) scripts are the same" }
    return "NOTE harness - robots run $ownFull; attended sessions run $sessionFull; $($diff.differ) of $($diff.total) scripts differ (a robot pass is given the first copy)"
}

function Get-PqShellNewestSource {
    param(
        [Parameter(Mandatory)][string]$SourceDir,
        [Parameter(Mandatory)][string[]]$Extensions
    )
    if (-not [IO.Directory]::Exists($SourceDir)) { return $null } # native-guard: directory scan over source tree
    $rootFull = [IO.Path]::GetFullPath($SourceDir).TrimEnd('\', '/')
    $skipDirs = [Collections.Generic.HashSet[string]]::new([string[]]@('bin', 'obj', 'tmp', 'packages'), [StringComparer]::OrdinalIgnoreCase)
    $extSet = [Collections.Generic.HashSet[string]]::new($Extensions, [StringComparer]::OrdinalIgnoreCase)
    $newestUtc = [datetime]::MinValue
    $newestRel = ''
    $stack = [Collections.Generic.Stack[string]]::new()
    $stack.Push($rootFull)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            foreach ($sub in [IO.Directory]::EnumerateDirectories($dir)) { # native-guard: directory scan over source tree
                $leaf = [IO.Path]::GetFileName($sub)
                if (-not $skipDirs.Contains($leaf)) { $stack.Push($sub) }
            }
            foreach ($file in [IO.Directory]::EnumerateFiles($dir)) { # native-guard: directory scan over source tree
                $ext = [IO.Path]::GetExtension($file)
                if (-not $extSet.Contains($ext)) { continue }
                $utc = [IO.File]::GetLastWriteTimeUtc($file)
                if ($utc -gt $newestUtc) {
                    $newestUtc = $utc
                    $newestRel = $file.Substring($rootFull.Length + 1).Replace('\', '/')
                }
            }
        }
        catch { }
    }
    if ($newestUtc -eq [datetime]::MinValue) { return $null }
    return [pscustomobject]@{
        utc  = $newestUtc
        text = $newestUtc.ToLocalTime().ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
        rel  = $newestRel
    }
}

function Get-PqShellFreshness {
    param(
        [Parameter(Mandatory)][string]$HarnessRoot,
        [Parameter(Mandatory)][string]$DeliveryRoot
    )
    $guiRoot = Join-Path ([IO.Path]::GetFullPath($HarnessRoot)) 'portfolio\gui'
    $specs = @(
        [ordered]@{
            name        = 'PQShellModern.exe'
            sourceDir   = (Join-Path $guiRoot 'modern')
            extensions  = [string[]]@('.cs', '.csproj', '.manifest')
            publishHint = 'modern/build.ps1 publish -Configuration Release'
        },
        [ordered]@{
            name        = 'PQShell.exe'
            sourceDir   = (Join-Path $guiRoot 'src')
            extensions  = [string[]]@('.vb', '.vbproj')
            publishHint = 'build.ps1 publish -Configuration Release'
        }
    )
    $results = [Collections.Generic.List[object]]::new()
    foreach ($spec in $specs) {
        $exePath = Join-Path $DeliveryRoot $spec.name
        $installed = [IO.File]::Exists($exePath) # native-guard: single-file probe in doctor
        $exeUtc = $null
        $exeText = ''
        $src = $null
        $stale = $false
        if ($installed) {
            $exeUtc = [IO.File]::GetLastWriteTimeUtc($exePath)
            $exeText = $exeUtc.ToLocalTime().ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
            $src = Get-PqShellNewestSource -SourceDir $spec.sourceDir -Extensions $spec.extensions
            if ($null -ne $src -and $src.utc -gt $exeUtc) { $stale = $true }
        }
        $results.Add([pscustomobject]@{
            name            = $spec.name
            exePath         = $exePath
            installed       = $installed
            exeTimeUtc      = $exeUtc
            exeTimeText     = $exeText
            sourceTimeUtc   = if ($null -ne $src) { $src.utc } else { $null }
            sourceTimeText  = if ($null -ne $src) { $src.text } else { '' }
            newestSourceRel = if ($null -ne $src) { $src.rel } else { '' }
            stale           = $stale
            publishHint     = $spec.publishHint
        })
    }
    return @($results)
}

function Format-PqShellFreshnessLine {
    param(
        [Parameter(Mandatory)][string]$HarnessRoot,
        [Parameter(Mandatory)][string]$DeliveryRoot
    )
    $items = @(Get-PqShellFreshness -HarnessRoot $HarnessRoot -DeliveryRoot $DeliveryRoot)
    $installed = @($items | Where-Object { $_.installed })
    if ($installed.Count -eq 0) {
        return "NOTE pqshell - no installed PQShellModern.exe or PQShell.exe in $DeliveryRoot"
    }
    $stale = @($installed | Where-Object { $_.stale })
    if ($stale.Count -gt 0) {
        $parts = @(foreach ($s in $stale) {
            "$($s.name) ($($s.exeTimeText)) is older than source ($($s.sourceTimeText), $($s.newestSourceRel)) - run $($s.publishHint)"
        })
        return "WARN pqshell - $($parts -join '; ')"
    }
    $freshParts = @(foreach ($i in $installed) { "$($i.name) ($($i.exeTimeText))" })
    return "PASS pqshell - $($freshParts -join ', ') up to date with source"
}

function ConvertTo-PqTrustKey([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path).Replace('\', '/').TrimEnd('/')
    if ($full.Length -ge 2 -and $full[1] -eq ':') { $full = $full.Substring(0, 1).ToUpperInvariant() + $full.Substring(1) }
    return $full
}

function Test-PqTrustNeeded([string]$Path) {
    return ([IO.File]::Exists((Join-Path $Path '.claude/settings.json')) -or [IO.Directory]::Exists((Join-Path $Path '.claude/hooks'))) # native-guard: loop or polled path, the wrapper costs about 21 ms per call
}

function Read-PqOwnProgramsAdoption {
    param(
        [string]$Path,
        $Registry
    )
    if (-not $Path) {
        if (Test-SzaFunction Get-PqPath) { $Path = Get-PqPath -Kind ownPrograms }
        else { return [ordered]@{ present = $false } }
    }
    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return [ordered]@{ present = $false } }
    try {
        $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $Path) -Depth 16 -DateKind String
    }
    catch {
        return [ordered]@{ present = $false }
    }
    if ($null -eq $doc -or $null -eq $doc.PSObject.Properties['totals']) {
        return [ordered]@{ present = $false }
    }
    $totals = $doc.totals
    if ($null -eq $totals -or $null -eq $totals.PSObject.Properties['own'] -or $null -eq $totals.PSObject.Properties['bypass']) {
        return [ordered]@{ present = $false }
    }

    $repoByFolder = @{}
    if ($null -ne $Registry -and $null -ne $Registry.PSObject.Properties['repos']) {
        foreach ($r in @($Registry.repos)) {
            if ($null -eq $r) { continue }
            $rk = [string]$r.key
            if ($rk) { $repoByFolder[$rk.ToLowerInvariant()] = $rk }
            $rp = [string]$r.path
            if ($rp) {
                $leaf = [IO.Path]::GetFileName($rp.TrimEnd('\', '/'))
                if ($leaf) { $repoByFolder[$leaf.ToLowerInvariant()] = $rk }
            }
        }
    }

    $merged = @{}
    $byProjProp = $doc.PSObject.Properties['byProject']
    if ($null -ne $byProjProp -and $null -ne $byProjProp.Value) {
        foreach ($p in $byProjProp.Value.PSObject.Properties) {
            $rawName = [string]$p.Name
            $val = $p.Value
            if ($null -eq $val) { continue }
            $o = if ($null -ne $val.PSObject.Properties['own']) { [int]$val.own } else { 0 }
            $b = if ($null -ne $val.PSObject.Properties['bypass']) { [int]$val.bypass } else { 0 }
            $m = if ($null -ne $val.PSObject.Properties['fallbackReasonMissing']) { [int]$val.fallbackReasonMissing } else { 0 }
            if (($o + $b) -le 0) { continue }
            $key = $rawName
            $lk = $rawName.ToLowerInvariant()
            if ($repoByFolder.ContainsKey($lk)) { $key = $repoByFolder[$lk] }
            if (-not $merged.ContainsKey($key)) {
                $merged[$key] = @{ own = 0; bypass = 0; missingReason = 0 }
            }
            $merged[$key].own += $o
            $merged[$key].bypass += $b
            $merged[$key].missingReason += $m
        }
    }

    $projects = [Collections.Generic.List[object]]::new()
    foreach ($k in $merged.Keys) {
        $entry = $merged[$k]
        $tot = $entry.own + $entry.bypass
        $share = if ($tot -gt 0) { [Math]::Round(($entry.own * 100.0) / $tot, 1) } else { 0.0 }
        $projects.Add([ordered]@{
            project = $k
            own = $entry.own
            bypass = $entry.bypass
            total = $tot
            sharePct = $share
            missingReason = $entry.missingReason
        })
    }
    $sortedProjects = @($projects | Sort-Object -Property sharePct, @{ Expression = { -$_.bypass } }, project)

    $genAt = if ($null -ne $doc.PSObject.Properties['generatedAt']) { [string]$doc.generatedAt } else { '' }
    $date = if ($genAt.Length -ge 10) { $genAt.Substring(0, 10) } else { 'unknown' }
    $periodObj = if ($null -ne $doc.PSObject.Properties['period']) { $doc.period } else { $null }
    $since = if ($null -ne $periodObj -and $null -ne $periodObj.PSObject.Properties['since']) { [string]$periodObj.since } else { '' }
    $until = if ($null -ne $periodObj -and $null -ne $periodObj.PSObject.Properties['until']) { [string]$periodObj.until } else { '' }
    $missObj = if ($null -ne $totals.PSObject.Properties['fallbackReason']) { $totals.fallbackReason } else { $null }
    $missTotal = if ($null -ne $missObj -and $null -ne $missObj.PSObject.Properties['missing']) { [int]$missObj.missing } else { 0 }
    $shareTotal = if ($null -ne $totals.PSObject.Properties['sharePct']) { [double]$totals.sharePct } else { 0.0 }

    return [ordered]@{
        present = $true
        path = $Path
        generatedAt = $genAt
        date = $date
        period = [ordered]@{ since = $since; until = $until }
        totals = [ordered]@{
            own = [int]$totals.own
            bypass = [int]$totals.bypass
            sharePct = $shareTotal
            missingReason = $missTotal
        }
        projects = $sortedProjects
    }
}

function Format-PqOwnProgramsLines($Adoption) {
    if ($null -eq $Adoption -or -not $Adoption.present) { return @() }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $tot = $Adoption.totals.own + $Adoption.totals.bypass
    $range = if ($Adoption.period.since -and $Adoption.period.until) { ", $($Adoption.period.since)..$($Adoption.period.until)" } else { '' }
    $shareStr = [string]::Format($inv, '{0:F1}', [double]$Adoption.totals.sharePct)
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add("Own-programs adoption ($($Adoption.date)$range): $shareStr% ($($Adoption.totals.own)/$tot, missing reason $($Adoption.totals.missingReason))")
    $projs = @($Adoption.projects)
    if ($projs.Count -gt 0) {
        $parts = @($projs | ForEach-Object {
            $ps = [string]::Format($inv, '{0:F1}', [double]$_.sharePct)
            "$($_.project) $ps% ($($_.own)/$($_.total))"
        })
        $lines.Add("  by project: $($parts -join ', ')")
    }
    return $lines.ToArray()
}
