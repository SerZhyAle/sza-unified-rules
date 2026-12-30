# Cross-process reuse of one repository's rank projection (CANONR-1299): a repository whose inputs did not change is
# not ranked again by the next `pq` process. Dot-sourced by picker.ps1; defines functions only, prints nothing.
#
#   Get-PqRankReuseSlot -RepoPath <dir> -HarnessRoot <dir> [-Exclude <ids>] [-Question <text>]
#       @{ file; key; newest; held } for this question, or $null when the answer has to be computed afresh. -Question
#       asks about another answer derived from the same files (the finishing map and row facts of queue-order.ps1): it must carry
#       every argument of that computation, and neither leases nor the skip cache are read.
#   Read-PqRankReuse -Slot <slot>             the stored projection, or $null.
#   Write-PqRankReuse -Slot <slot> -Projection <projection>
#   Read-PqRankReuseValue / Save-PqRankReuseValue -Slot <slot> [-Value <object>]    the same without the projection rules.
#
# The key covers what Invoke-SpecNextRankProjection reads under SZA_PQ_PICKER=1, which is this repository alone (a
# cross-repository blocker is the dispatcher's to judge): every file under specsDir and specArchiveDir, the ledger,
# archive and release files, the legacy-import stamp, the profile and canon stamp, the idle-run journals, the harness
# code, the exclusion, the prefixed environment, today's date (`Not before:`) and the leases other sessions hold, as ticket-lease.ps1 answers
# them now (a lease goes stale without a write; their last-seen minutes are refreshed on every reuse). Never reused: a
# repository with a non-empty skip cache (it expires with time), a ledger naming a spec outside those two folders, a
# SPEC_CATALOG_DIR override. Call it where the projection would run: the lease answer depends on the environment.
# Never stored: a result with a malformed row or a release-prep warning, and one whose inputs were written in the last
# two seconds (a second write of the same size could keep the same time). SZA_PQ_RANK_REUSE=0 switches it off.
#
# Needs Get-PqPath (paths.ps1), Get-PqRepoPaths (ledger-watch.ps1) and Get-SzaFileDoFast (filedo-cli.ps1); without any
# of them nothing is reused.

$script:PqRankReuseSchema = 1
$script:PqRankReuseQuietSeconds = 2
# harness root -> the stamp of its code as this process first saw it, which is the code it runs: a worker that loaded
# the libraries before an edit must not store its answers under the new code.
$script:PqRankReuseCode = @{}

function Get-PqRankReuseCode([string]$Harness, $Fast) {
    if (-not $script:PqRankReuseCode.ContainsKey($Harness)) {
        $trees = [string[]]@(foreach ($dir in 'spec_catalog', 'batch', 'locks', 'lib', 'portfolio/lib') { [IO.Path]::GetFullPath([IO.Path]::Combine($Harness, $dir)) })
        $script:PqRankReuseCode[$Harness] = ([string]$Fast::InputStamp($trees, [string[]]@([IO.Path]::Combine($Harness, '_profile.ps1')))).Split(':')[0]
    }
    return $script:PqRankReuseCode[$Harness]
}

function Get-PqRankReuseHash([string]$Text) {
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

# The stamp of one repository's files as @(<hash>, <newest ticks>), or $null when its ledger names a spec outside the
# stamped folders.
function Get-PqRankReuseFileStamp {
    param([string]$Root, $Paths, [string]$ProfileFile, $Fast)

    # A spec outside the stamped folders would be an input the key does not see.
    $specs = [string]$Paths.SpecsDir
    $archive = [string]$Paths.SpecArchiveDir
    $folders = [string[]]@(foreach ($dir in $specs, $archive) { [IO.Path]::GetRelativePath($Root, $dir).Replace('\', '/').TrimEnd('/') })
    $outside = '"file"\s*:\s*"(?!(?:' + (@($folders | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')/)[^"]'
    # The second pair: a profile that moves specsDir alone moves the journals with it.
    $journals = [string[]]@($Paths.Ledger, $Paths.Archive,
        [IO.Path]::Combine($specs, [IO.Path]::GetFileName([string]$Paths.Ledger)), [IO.Path]::Combine($specs, [IO.Path]::GetFileName([string]$Paths.Archive)))
    foreach ($journal in @($journals | Sort-Object -Unique)) {
        if ([IO.File]::Exists($journal) -and [regex]::IsMatch([IO.File]::ReadAllText($journal), $outside, 'IgnoreCase')) { return $null } # native-guard: once per repository per rank
    }

    $trees = [Collections.Generic.List[string]]::new()
    $trees.Add($specs)
    if (-not $folders[1].StartsWith($folders[0] + '/', [StringComparison]::OrdinalIgnoreCase)) { $trees.Add($archive) }

    $files = [Collections.Generic.List[string]]::new()
    $files.AddRange($journals)
    foreach ($f in $Paths.Queue, $Paths.Ready, $Paths.Done, $ProfileFile, ([IO.Path]::Combine($Root, '.sza-canon.json'))) { $files.Add([string]$f) }
    # Test-LegacyPlanImported decides from this stamp whether the ready view is read from the journal alone.
    $files.Add([IO.Path]::Combine([string]$Paths.TempDir, 'release-plan-imported.json'))
    $runs = [string]$Paths.RunsDir
    if ([IO.Directory]::Exists($runs)) { $files.AddRange([IO.Directory]::GetFiles($runs, 'runs-*.jsonl')) } # native-guard: once per repository per rank

    return , ([string]$Fast::InputStamp($trees.ToArray(), $files.ToArray())).Split(':')
}

function Get-PqRankReuseSlot {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$HarnessRoot, [string[]]$Exclude, [string]$Question = '')
    try {
        if ([Environment]::GetEnvironmentVariable('SZA_PQ_RANK_REUSE') -ceq '0') { return $null }
        foreach ($need in 'Get-PqPath', 'Get-PqRepoPaths', 'Get-SzaFileDoFast') {
            if (-not (Test-Path -LiteralPath "Function:\$need")) { return $null }
        }
        $fast = Get-SzaFileDoFast
        if ($null -eq $fast -or $null -eq $fast.GetMethod('InputStamp')) { return $null }

        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $root = [string]$paths.Root
        $harness = [IO.Path]::GetFullPath($HarnessRoot)
        $prefix = [string]$paths.EnvPrefix
        if ([Environment]::GetEnvironmentVariable("${prefix}_SPEC_CATALOG_DIR")) { return $null }

        $profileFile = [IO.Path]::Combine($root, '.sza-profile.json')
        $skip = [string]$paths.SkipCache
        if (-not $Question -and [IO.File]::Exists($skip) -and [IO.File]::ReadAllText($skip).Trim() -notin @('', '{}')) { return $null } # native-guard: once per repository per rank

        # The files are stamped once per repository in one rank (CANONR-1187 opens the memo and drops it at its end, and
        # the ledgers it holds are as old).
        $memo = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaRankMemo')
        $memoKey = "reuseStamp|$harness|$root"
        $stamp = if ($null -ne $memo -and $memo.ContainsKey($memoKey)) { $memo[$memoKey] } else { $null }
        if ($null -eq $stamp) {
            $stamp = Get-PqRankReuseFileStamp -Root $root -Paths $paths -ProfileFile $profileFile -Fast $fast
            if ($null -eq $stamp) { return $null }
            if ($null -ne $memo) { $memo[$memoKey] = $stamp }
        }

        $held = @{}
        $leases = [string]$paths.LeasesDir
        if (-not $Question -and [IO.Directory]::Exists($leases) -and [IO.Directory]::GetFiles($leases, '*.json').Length -gt 0) { # native-guard: once per repository per rank
            $leaseScript = [IO.Path]::Combine($harness, 'locks', 'ticket-lease.ps1')
            $leaseRaw = & { Set-StrictMode -Off; & $leaseScript -Verb Status -Json } 2>$null
            if (-not $leaseRaw) { return $null }
            foreach ($l in @($leaseRaw | ConvertFrom-Json -DateKind String)) { if (-not $l.mine) { $held[[string]$l.id] = $l } }
        }
        $heldParts = [string[]]@($held.Keys | Sort-Object | ForEach-Object { "$_|$($held[$_].sessionId)|$($held[$_].host)|$($held[$_].reason)" })

        $envParts = [Collections.Generic.List[string]]::new()
        $vars = [Environment]::GetEnvironmentVariables()
        foreach ($name in $vars.Keys) {
            $n = [string]$name
            # The three the in-process preflight sets or clears itself.
            if ($n -in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PQ_PICKER') { continue }
            if ($n -like 'SZA_*' -or ($prefix -and $n -like "${prefix}_*")) { $envParts.Add("$n=$($vars[$name])") }
        }
        $envParts.Sort([StringComparer]::Ordinal)
        $ids = [string[]]@(@($Exclude) | ForEach-Object { ([string]$_) -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)

        $extBlockersPart = ''
        if (-not $Question) {
            $rpFile = [IO.Path]::Combine([string]$paths.SpecsDir, 'release-prep.json')
            if ([IO.File]::Exists($rpFile)) { # native-guard: once per repository per rank
                $rpDoc = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($rpFile)) -ErrorAction Stop # native-guard: once per repository per rank
                $rpOpenProp = if ($null -ne $rpDoc) { $rpDoc.PSObject.Properties['open'] } else { $null }
                if ($null -ne $rpOpenProp -and $rpOpenProp.Value -is [bool] -and [bool]$rpOpenProp.Value) {
                    if (-not (Test-Path -LiteralPath 'Function:\Get-ReleasePrepExternalBlockerIds')) { return $null }
                    $pqRootForExt = if (Test-Path -LiteralPath 'Function:\Get-PqRoot') { Get-PqRoot } else { '' }
                    $extBlockersPart = 'ext=' + (@(Get-ReleasePrepExternalBlockerIds -ProjectRoot $root -PortfolioRoot $pqRootForExt | Sort-Object -Unique) -join ',')
                }
            }
        }

        $asked = "$($root.ToLowerInvariant())|$($harness.ToLowerInvariant())|$($ids -join ',')|$Question"
        $key = @($script:PqRankReuseSchema, $asked, (Get-PqRankReuseCode $harness $fast), $stamp[0], (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture), ($envParts -join "`n"), ($heldParts -join "`n"), $extBlockersPart) -join "`n"
        $dirName = Join-Path (Split-Path -Parent (Get-PqPath -Kind rankCache)) 'rank-projection'
        $name = '{0}-{1}.json' -f (Get-PqRankReuseHash $root.ToLowerInvariant()).Substring(0, 16), (Get-PqRankReuseHash $asked).Substring(0, 16)
        return @{ file = (Join-Path $dirName $name); key = (Get-PqRankReuseHash $key); newest = [long]$stamp[1]; held = $held }
    }
    catch { return $null }
}

function Read-PqRankReuseValue {
    param($Slot)
    if ($null -eq $Slot) { return $null }
    try {
        if (-not [IO.File]::Exists($Slot.file)) { return $null } # native-guard: once per repository per rank
        $text = [IO.File]::ReadAllText($Slot.file)
        $eol = $text.IndexOf("`n")
        if ($eol -lt 0 -or $text.Substring(0, $eol) -cne $Slot.key) { return $null }
        return (ConvertFrom-Json -InputObject $text.Substring($eol + 1) -DateKind String -Depth 32)
    }
    catch { return $null }
}

function Read-PqRankReuse {
    param($Slot)
    $projection = Read-PqRankReuseValue -Slot $Slot
    if ($null -eq $projection) { return $null }
    try {
        foreach ($row in @($projection.leased_ids)) {
            if ($Slot.held.ContainsKey([string]$row.id)) { $row.last_seen_minutes = $Slot.held[[string]$row.id].lastSeenMinutes }
        }
        return $projection
    }
    catch { return $null }
}

function Write-PqRankReuse {
    param($Slot, $Projection)
    if ($null -eq $Slot -or $null -eq $Projection) { return }
    try {
        if (@($Projection.malformed).Count -gt 0 -or $Projection.release_prep.warning) { return }
        # A lease or a skip entry that came between the key and the projection is not in the key, and it can go again
        # without a trace: an answer that saw one the key does not name is not stored.
        if (@($Projection.skip_cached_ids).Count -gt 0 -or @($Projection.skip_cache_overridden_ids).Count -gt 0) { return }
        foreach ($row in @($Projection.leased_ids)) { if (-not $Slot.held.ContainsKey([string]$row.id)) { return } }
        foreach ($row in @($Projection.ranked)) { if ($Slot.held.ContainsKey([string]$row.id)) { return } }
    }
    catch { return }
    Save-PqRankReuseValue -Slot $Slot -Value $Projection
}

function Save-PqRankReuseValue {
    param($Slot, $Value)
    if ($null -eq $Slot -or $null -eq $Value) { return }
    try {
        if (([DateTime]::UtcNow.Ticks - $Slot.newest) -lt [TimeSpan]::FromSeconds($script:PqRankReuseQuietSeconds).Ticks) { return }
        $dir = [IO.Path]::GetDirectoryName($Slot.file)
        $null = [IO.Directory]::CreateDirectory($dir)
        $tmp = "$($Slot.file).$PID.tmp"
        [IO.File]::WriteAllText($tmp, $Slot.key + "`n" + (ConvertTo-Json -InputObject $Value -Depth 16 -Compress))
        [IO.File]::Move($tmp, $Slot.file, $true)
        # Questions nobody asked for a day (an old exclusion, a removed repository) do not pile up.
        $old = [DateTime]::UtcNow.AddDays(-1)
        foreach ($f in [IO.Directory]::GetFiles($dir)) {
            if ([IO.File]::GetLastWriteTimeUtc($f) -lt $old) { [IO.File]::Delete($f) }
        }
    }
    catch { } # a cache that cannot be written costs time, never an answer
}
