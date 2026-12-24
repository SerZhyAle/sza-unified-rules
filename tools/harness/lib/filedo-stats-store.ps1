<#
.SYNOPSIS
    Bounded storage and aggregation of the FileDO step statistics log (CANONR-0834).

.DESCRIPTION
    Dot-sourced by filedo-cli.ps1 (only when the log reaches its cap) and by filedo-stats.ps1. Keep it safe for
    Windows PowerShell 5.1 and Set-StrictMode.

    The live log is capped (FILEDO_CLI_STATS_MAX_BYTES, default 4 MB). At the cap it becomes `<log>.1`; the previous
    `<log>.1` is folded into `<log>.history.json`, which holds per step and repo the counts, errors, fallback reasons
    and a timing histogram (3 significant digits), so the history survives while the raw rows do not. A segment
    above twice the cap is never parsed on a caller's time: it is set aside as `<log>.unfolded-<utc>` until
    `filedo-stats.ps1 compact` folds it.
#>

function Get-SzaStatsMaxBytes {
    $n = [long]0
    if ([long]::TryParse([string]$env:FILEDO_CLI_STATS_MAX_BYTES, [ref]$n) -and $n -gt 0) { return $n }
    return [long](4MB)
}

# Exit codes a step's caller allows; they are answers, not errors.
function Test-SzaStatsAllowedExit([string]$Step, [int]$Code) {
    if ($Code -eq 0) { return $true }
    if ($Step -eq 'read-text-set') { return (2, 10, 11, 12, 14, 15) -contains $Code }
    if ($Step -like 'read-text*') { return (10, 11) -contains $Code }
    if ($Step -like 'wait*') { return (2, 11) -contains $Code }
    if ($Step -eq 'list-set') { return (1, 11) -contains $Code }
    if ($Step -eq 'delete-empty-dir') { return $Code -eq 10 }
    if ($Step -like 'list*' -or $Step -in @('delete', 'info', 'real-path', 'archive-list')) { return $Code -eq 11 }
    return $false
}

function New-SzaStatsAggregate {
    return @{ Entries = @{}; Skipped = 0 }
}

function Get-SzaStatsEntry($Aggregate, [string]$Step, [string]$Repo) {
    $key = $Step + [char]31 + $Repo
    $e = $Aggregate.Entries[$key]
    if ($null -eq $e) {
        $e = @{
            step = $Step; repo = $Repo; rows = 0
            fd = (New-Object 'System.Collections.Generic.Dictionary[double,int]')
            fb = (New-Object 'System.Collections.Generic.Dictionary[double,int]')
            fbCount = 0; fbUntimed = 0; fdErr = 0; fbErr = 0; reasons = @{}
        }
        $Aggregate.Entries[$key] = $e
    }
    return $e
}

function Add-SzaStatsValue($Histogram, [double]$Value, [int]$Count) {
    $n = 0
    [void]$Histogram.TryGetValue($Value, [ref]$n)
    $Histogram[$Value] = $n + $Count
}

function Add-SzaStatsFile($Aggregate, [string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return }
    $rx = [regex]::new('^\{"timestampUtc":"[^"]*","step":"([^"\\]*)","operation":"[^"\\]*","way":"(filedo|fallback)","ms":([0-9.]+|null),"exitCode":(-?[0-9]+),"reason":"([^"\\]*)","repo":"([^"\\]*)","pid":[0-9]+\}$', [Text.RegularExpressions.RegexOptions]::Compiled)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    # Writers must be able to append (and a rotation to rename) while this reads.
    $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'ReadWrite, Delete'))
    $reader = New-Object IO.StreamReader($stream, (New-Object Text.UTF8Encoding($false)))
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            $m = $rx.Match($line)
            if ($m.Success) {
                $g = $m.Groups
                $step = $g[1].Value; $way = $g[2].Value
                $ms = $null
                if ($g[3].Value -ne 'null') { $ms = [double]::Parse($g[3].Value, $inv) }
                $code = [int]$g[4].Value; $why = $g[5].Value; $repo = $g[6].Value
            } else {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try {
                    $o = $line | ConvertFrom-Json
                    $p = $o.PSObject.Properties
                    if (-not $p['step'] -or -not $p['way']) { $Aggregate.Skipped++; continue }
                    $step = [string]$o.step; $way = [string]$o.way
                    $ms = $null
                    if ($p['ms'] -and $null -ne $o.ms) { $ms = [double]$o.ms }
                    $code = 0; if ($p['exitCode']) { $code = [int]$o.exitCode }
                    $why = ''; if ($p['reason']) { $why = [string]$o.reason }
                    $repo = ''; if ($p['repo']) { $repo = [string]$o.repo }
                } catch {
                    $Aggregate.Skipped++
                    continue
                }
            }
            $e = Get-SzaStatsEntry $Aggregate $step $repo
            $e.rows++
            if ($way -eq 'filedo') {
                if ($null -eq $ms) { $ms = 0.0 }
                Add-SzaStatsValue $e.fd $ms 1
                if ($code -ne 0 -and -not (Test-SzaStatsAllowedExit $step $code)) { $e.fdErr++ }
            } else {
                $e.fbCount++
                # exitCode -1 outside the probe is an availability check: no native work was timed.
                if ($null -ne $ms -and -not ($code -eq -1 -and $step -ne 'probe')) { Add-SzaStatsValue $e.fb $ms 1 } else { $e.fbUntimed++ }
                if ($code -ne 0 -and -not (Test-SzaStatsAllowedExit $step $code)) { $e.fbErr++ }
                if (-not $why) { $why = 'unknown' }
                $e.reasons[$why] = 1 + [int]$e.reasons[$why]
            }
        }
    } finally {
        $reader.Dispose()
    }
}

function Add-SzaStatsHistory($Aggregate, [string]$LogPath) {
    $file = "$LogPath.history.json"
    if (-not [IO.File]::Exists($file)) { return }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $data = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    $Aggregate.Skipped += [int]$data.skipped
    foreach ($h in @($data.entries)) {
        $e = Get-SzaStatsEntry $Aggregate ([string]$h.step) ([string]$h.repo)
        foreach ($n in 'rows', 'fbCount', 'fbUntimed', 'fdErr', 'fbErr') { $e[$n] += [int]$h.$n }
        foreach ($n in 'fd', 'fb') {
            foreach ($p in $h.$n.PSObject.Properties) { Add-SzaStatsValue $e[$n] ([double]::Parse($p.Name, $inv)) ([int]$p.Value) }
        }
        foreach ($p in $h.reasons.PSObject.Properties) { $e.reasons[$p.Name] = [int]$p.Value + [int]$e.reasons[$p.Name] }
    }
}

# Caller holds the rotation lock.
function Save-SzaStatsHistory([string]$LogPath, [string]$Segment) {
    $agg = New-SzaStatsAggregate
    Add-SzaStatsHistory $agg $LogPath
    $add = New-SzaStatsAggregate
    Add-SzaStatsFile $add $Segment
    $agg.Skipped += $add.Skipped
    foreach ($key in $add.Entries.Keys) {
        $a = $add.Entries[$key]
        $e = Get-SzaStatsEntry $agg $a.step $a.repo
        foreach ($n in 'rows', 'fbCount', 'fbUntimed', 'fdErr', 'fbErr') { $e[$n] += $a[$n] }
        foreach ($n in 'fd', 'fb') {
            foreach ($pair in $a[$n].GetEnumerator()) {
                $v = [double]$pair.Key
                if ($v -gt 0) {
                    $scale = [Math]::Pow(10, [Math]::Floor([Math]::Log10($v)) - 2)
                    $v = [Math]::Round([Math]::Round($v / $scale) * $scale, 4)
                }
                Add-SzaStatsValue $e[$n] $v $pair.Value
            }
        }
        foreach ($r in $a.reasons.Keys) { $e.reasons[$r] = $a.reasons[$r] + [int]$e.reasons[$r] }
    }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $entries = @(foreach ($e in $agg.Entries.Values) {
        $hist = @{}
        foreach ($n in 'fd', 'fb') {
            $map = @{}
            foreach ($pair in $e[$n].GetEnumerator()) { $map[([double]$pair.Key).ToString($inv)] = $pair.Value }
            $hist[$n] = $map
        }
        [ordered]@{ step = $e.step; repo = $e.repo; rows = $e.rows; fbCount = $e.fbCount; fbUntimed = $e.fbUntimed; fdErr = $e.fdErr; fbErr = $e.fbErr; reasons = $e.reasons; fd = $hist.fd; fb = $hist.fb }
    })
    $file = "$LogPath.history.json"
    [IO.File]::WriteAllText("$file.tmp", (([ordered]@{ version = 1; skipped = $agg.Skipped; entries = $entries }) | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))
    if ([IO.File]::Exists($file)) { [IO.File]::Replace("$file.tmp", $file, [NullString]::Value) } else { [IO.File]::Move("$file.tmp", $file) }
}

function Lock-SzaStatsLog([string]$LogPath) {
    try { return [IO.File]::Open("$LogPath.rotate.lock", [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) } catch { return $null }
}

function Get-SzaStatsAsidePath([string]$LogPath) {
    return "$LogPath.unfolded-" + [DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff')
}

# Rotate a log at or above the cap. Another process holding the lock, or a writer holding the file, means "later".
function Invoke-SzaStatsRotation([string]$LogPath) {
    $cap = Get-SzaStatsMaxBytes
    $live = New-Object IO.FileInfo($LogPath)
    if (-not $live.Exists -or $live.Length -lt $cap) { return }
    $lock = Lock-SzaStatsLog $LogPath
    if ($null -eq $lock) { return }
    try {
        $live.Refresh()
        if (-not $live.Exists -or $live.Length -lt $cap) { return }
        $old = New-Object IO.FileInfo("$LogPath.1")
        if ($old.Exists) {
            if ($old.Length -gt 2 * $cap) {
                [IO.File]::Move($old.FullName, (Get-SzaStatsAsidePath $LogPath))
            } else {
                Save-SzaStatsHistory $LogPath $old.FullName
                [IO.File]::Delete($old.FullName)
            }
        }
        if ($live.Length -gt 2 * $cap) {
            [IO.File]::Move($LogPath, (Get-SzaStatsAsidePath $LogPath))
        } else {
            [IO.File]::Move($LogPath, "$LogPath.1")
        }
    } finally {
        $lock.Dispose()
    }
}

function Get-SzaStatsUnfolded([string]$LogPath) {
    $dir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($LogPath))
    if (-not [IO.Directory]::Exists($dir)) { return }
    [IO.Directory]::GetFiles($dir, ([IO.Path]::GetFileName($LogPath) + '.unfolded-*'))
}
