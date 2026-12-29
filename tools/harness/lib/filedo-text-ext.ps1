<#
.SYNOPSIS
    Extended text, lines, cache, encoding, tail, replace-text, stdin, bytes, and atomic write helpers (lazy-loaded by filedo-cli.ps1).
#>

function Get-SzaFileDoTextInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$OnlyMixed,
        [switch]$OnlyIssues
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $argsList = [System.Collections.Generic.List[string]]::new()
        [void]$argsList.Add('text-info')
        [void]$argsList.Add($full)
        if ($OnlyMixed) { [void]$argsList.Add('--only-mixed') }
        if ($OnlyIssues) { [void]$argsList.Add('--only-issues') }
        $res = Invoke-SzaFileDoJson -Operation 'text-info' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
        if ($res.Available) {
            $way = 'filedo'
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo text-info failed for '$Path' (exit $($res.ExitCode)): $($res.Friction)"
            }
            return $res.Json.data
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $items = [System.Collections.Generic.List[object]]::new()
        $targets = if (Test-Path -LiteralPath $full -PathType Container) {
            @(Get-ChildItem -LiteralPath $full -Recurse -File)
        } elseif (Test-Path -LiteralPath $full -PathType Leaf) {
            @(Get-Item -LiteralPath $full)
        } else {
            @()
        }
        foreach ($f in $targets) {
            $raw = [IO.File]::ReadAllText($f.FullName)
            $hasCrLf = $raw.Contains("`r`n")
            $hasBareLf = ($raw -replace "`r`n", '').Contains("`n")
            $mixed = ($hasCrLf -and $hasBareLf)
            $eol = if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } else { 'none' }
            if ($OnlyMixed -and -not $mixed) { continue }
            [void]$items.Add([pscustomobject]@{
                path     = $f.FullName
                lineEnd  = $eol
                mixedEol = $mixed
            })
        }
        return [pscustomobject]@{ files = $items.ToArray() }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'text-info' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'text-info'
    }
}

function Invoke-SzaFileDoReplaceText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Path,
        [Parameter(Mandatory)][string]$OldFile,
        [Parameter(Mandatory)][string]$NewFile,
        [string]$Expect = '',
        [switch]$DryRun
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $oldFull = ConvertTo-SzaFileDoFullPath $OldFile
        $newFull = ConvertTo-SzaFileDoFullPath $NewFile

        if (Test-SzaFileDoCliOperation 'replace-text') {
            $way = 'filedo'
            $argsList = [System.Collections.Generic.List[string]]::new()
            [void]$argsList.Add('replace-text')
            foreach ($p in $Path) {
                [void]$argsList.Add((ConvertTo-SzaFileDoFullPath $p))
            }
            [void]$argsList.Add('--old-file')
            [void]$argsList.Add($oldFull)
            [void]$argsList.Add('--new-file')
            [void]$argsList.Add($newFull)
            if (-not [string]::IsNullOrWhiteSpace($Expect)) {
                [void]$argsList.Add('--expect')
                [void]$argsList.Add($Expect)
            }
            if ($DryRun) { [void]$argsList.Add('--dry-run') }
            $res = Invoke-SzaFileDoJson -Operation 'replace-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0) -NoStat
            $exitCode = $res.ExitCode
            if (-not $res.Ok) {
                throw "filedo replace-text failed (exit $($res.ExitCode)): $($res.Friction)"
            }
            return $res.Json.data
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $oldText = [IO.File]::ReadAllText($oldFull)
        $newText = [IO.File]::ReadAllText($newFull)
        $total = 0
        foreach ($p in $Path) {
            $full = ConvertTo-SzaFileDoFullPath $p
            $raw = [IO.File]::ReadAllText($full)
            $idx = 0
            $count = 0
            while (($idx = $raw.IndexOf($oldText, $idx, [System.StringComparison]::Ordinal)) -ge 0) {
                $count++
                $idx += $oldText.Length
            }
            if ($Expect -and $Expect -ne 'all') {
                $want = [int]$Expect
                if ($count -ne $want) {
                    throw "replace-text expected $want match(es) in '$p', found $count"
                }
            } elseif ($count -eq 0) {
                throw "replace-text found 0 matches in '$p'"
            }
            $total += $count
            if (-not $DryRun) {
                $updated = $raw.Replace($oldText, $newText)
                [IO.File]::WriteAllText($full, $updated, [Text.UTF8Encoding]::new($false))
            }
        }
        return [pscustomobject]@{ replacements = $total; dryRun = [bool]$DryRun }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'replace-text' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'replace-text'
    }
}

function Clear-SzaFileDoTextCache {
    # Clears the in-process FileDO text store so long-running workers release retained file texts.
    [CmdletBinding()]
    param()
    $global:SzaFileDoTextStore = $null
}

function Get-SzaFileDoStoredText {
    param([Parameter(Mandatory)][string]$FullPath)
    $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
    if ($null -eq $store -or -not (Test-SzaFileDoCliOperation 'read-text')) { return $null }
    $entry = $null
    if (-not $store.Map.TryGetValue($FullPath, [ref]$entry)) { return $null }
    $fi = [IO.FileInfo]::new($FullPath)
    if ($fi.Exists -and $fi.Length -eq $entry.Length -and $fi.LastWriteTimeUtc.Ticks -eq $entry.Ticks) { return $entry }
    $prevLen = if ($null -ne $entry -and $entry.PSObject.Properties['Text'] -and $entry.Text -is [string]) { [long]$entry.Text.Length } else { [long]0 }
    [void]$store.Map.Remove($FullPath)
    $store.Chars = [Math]::Max([long]0, [long]$store.Chars - $prevLen)
    return $null
}

function Set-SzaFileDoStoredText {
    # Seeds the in-process FileDO text store from a text already read through FileDO (auto-invalidated on Length/Ticks change).
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [bool]$HasBom = $false
    )
    try {
        if (-not (Test-SzaFileDoCliOperation 'read-text')) { return }
        $maxChars = [long]16MB
        $full = ConvertTo-SzaFileDoFullPath $Path
        $fi = [IO.FileInfo]::new($full)
        if (-not $fi.Exists -or $fi.Length -gt 16MB -or [long]$Text.Length -gt $maxChars) { return }
        $comparer = if ($env:OS -eq 'Windows_NT') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
        $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
        if ($null -eq $store -or [long]$store.Chars -gt $maxChars) {
            $store = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($comparer); Chars = [long]0 }
            $global:SzaFileDoTextStore = $store
        }
        $prev = $null
        $prevLen = if ($store.Map.TryGetValue($full, [ref]$prev) -and $null -ne $prev -and $prev.PSObject.Properties['Text'] -and $prev.Text -is [string]) { [long]$prev.Text.Length } else { [long]0 }
        if (([long]$store.Chars - $prevLen + [long]$Text.Length) -gt $maxChars) {
            $store = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($comparer); Chars = [long]0 }
            $global:SzaFileDoTextStore = $store
            $prevLen = [long]0
        }
        $store.Map[$full] = [pscustomobject]@{
            Text   = $Text
            HasBom = $HasBom
            Length = $fi.Length
            Ticks  = $fi.LastWriteTimeUtc.Ticks
        }
        $store.Chars = [Math]::Max([long]0, [long]$store.Chars - $prevLen) + [long]$Text.Length
    } catch { }
}

function ConvertTo-SzaFileDoLines {
    # The lines `read-text` numbers: CRLF, LF and CR end a line, a final one adds none, an empty file has none.
    param([AllowEmptyString()][string]$Text)
    if ($Text.Length -eq 0) { return @() }
    $t = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    if ($t.Length -gt 0 -and $t[$t.Length - 1] -eq [char]10) { $t = $t.Substring(0, $t.Length - 1) }
    return $t.Split([char]10)
}

function Add-SzaFileDoTextCache {
    <#
    .SYNOPSIS
        Reads many text files with one `filedo read-text` call and holds their exact texts for the three readers.
    .DESCRIPTION
        Call it once before a loop that reads the files. A path that is absent, already held, over 16 MiB, not clean
        UTF-8 or not read by the call is left to the single read. Does nothing where FileDO cannot do this (disabled,
        absent, no --only or --keep-eol). Never throws. A build that declares --items-from takes a list file; an
        older one takes the files as arguments, in groups that fit the command line.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][AllowEmptyString()][string[]]$Path)
    try {
        if ($null -eq $Path -or $Path.Count -lt 2) { return }
        if (-not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol') -or
            -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) { return }
        $maxChars = [long]16MB
        $comparer = if ($env:OS -eq 'Windows_NT') { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
        $store = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoTextStore')
        if ($null -eq $store -or [long]$store.Chars -gt $maxChars) {
            # A long-lived worker: start over rather than grow without a bound.
            $store = @{ Map = [Collections.Generic.Dictionary[string, object]]::new($comparer); Chars = [long]0 }
            $global:SzaFileDoTextStore = $store
        }

        $wanted = [Collections.Generic.Dictionary[string, object]]::new($comparer)
        foreach ($p in $Path) {
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            try { $full = ConvertTo-SzaFileDoFullPath $p; $fi = [IO.FileInfo]::new($full) } catch { continue }
            if (-not $fi.Exists -or $fi.Length -gt 16MB -or $wanted.ContainsKey($full)) { continue }
            $held = $null
            if ($store.Map.TryGetValue($full, [ref]$held) -and $held.Length -eq $fi.Length -and $held.Ticks -eq $fi.LastWriteTimeUtc.Ticks) { continue }
            # Size and time are taken before the read: a write during it makes the entry stale, never wrong.
            $wanted[$full] = @{ Length = $fi.Length; Ticks = $fi.LastWriteTimeUtc.Ticks }
        }
        if ($wanted.Count -lt 2) { return }

        # --max-bytes counts the output of all files of one call, so a group is bounded by their bytes too.
        $asList = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--items-from'
        $groups = [Collections.Generic.List[object]]::new()
        $group = [Collections.Generic.List[string]]::new()
        $bytes = [long]0
        $chars = 0
        foreach ($full in $wanted.Keys) {
            $length = [long]$wanted[$full].Length
            if ($group.Count -gt 0 -and (($bytes + $length) -gt 16MB -or
                    (-not $asList -and ($group.Count -ge 300 -or ($chars + $full.Length + 3) -gt 30000)))) {
                $groups.Add($group.ToArray()); $group.Clear(); $bytes = 0; $chars = 0
            }
            $group.Add($full); $bytes += $length; $chars += $full.Length + 3
        }
        if ($group.Count -gt 0) { $groups.Add($group.ToArray()) }

        foreach ($names in $groups) {
            $listFile = ''
            try {
                $argsList = [Collections.Generic.List[string]]::new()
                $argsList.Add('read-text')
                if ($asList) {
                    $listFile = [IO.Path]::GetTempFileName()
                    [IO.File]::WriteAllLines($listFile, [string[]]$names, [Text.UTF8Encoding]::new($false))
                    $argsList.Add('--items-from'); $argsList.Add($listFile)
                } else {
                    $argsList.AddRange([string[]]$names)
                }
                $argsList.AddRange([string[]]@('--only', 'text', '--keep-eol', '--max-bytes', '64MB'))
                # A file that cannot be read makes the call exit non-zero; the others are in the answer all the same.
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 2, 10, 11, 12, 14, 15) -Step 'read-text-set'
            } finally {
                if ($listFile -and [IO.File]::Exists($listFile)) { [IO.File]::Delete($listFile) }
            }
            if (-not $res.Json -or -not $res.Json.PSObject.Properties['data'] -or $null -eq $res.Json.data) { continue }
            $data = $res.Json.data
            # One file is answered as `data` itself.
            $parts = @(if ($data.PSObject.Properties['parts']) { $data.parts } else { $data })
            foreach ($part in $parts) {
                $props = $part.PSObject.Properties
                # A text that reads as a date comes back as [datetime] from ConvertFrom-Json and is not held.
                if ($props['error'] -or -not $props['path'] -or -not $props['text'] -or $part.text -isnot [string]) { continue }
                $hasBroken = [bool]($props['hasBroken'] -and $part.hasBroken)
                if (($hasBroken -and -not (Test-SzaFileDoControlCharsOnly $part)) -or ($props['truncated'] -and $part.truncated)) { continue }
                if (-not $props['encoding'] -or [string]$part.encoding.name -notin @('utf-8', 'ascii')) { continue }
                $full = [string]$part.path
                if (-not $wanted.ContainsKey($full)) { continue }
                $partText = [string]$part.text
                $prev = $null
                $prevLen = if ($store.Map.TryGetValue($full, [ref]$prev) -and $null -ne $prev -and $prev.PSObject.Properties['Text'] -and $prev.Text -is [string]) { [long]$prev.Text.Length } else { [long]0 }
                if (([long]$store.Chars - $prevLen + [long]$partText.Length) -gt $maxChars) { continue }
                $store.Map[$full] = [pscustomobject]@{
                    Text   = $partText
                    HasBom = [bool]$part.encoding.bom
                    Length = $wanted[$full].Length
                    Ticks  = $wanted[$full].Ticks
                }
                $store.Chars = [Math]::Max([long]0, [long]$store.Chars - $prevLen) + [long]$partText.Length
            }
        }
    } catch {
        Write-Warning "[filedo-cli] reading a set of files fell back to single reads: $($_.Exception.Message)"
    }
}

function Get-SzaFileDoTextLines {
    <#
    .SYNOPSIS
        Reads a UTF-8 text file (or its first -Head / last -Tail lines) as [string[]] via
        `filedo read-text`, falling back to Get-Content / [IO.File]::ReadAllLines.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$Head = 0,
        [int]$Tail = 0
    )
    $stored = Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path)
    if ($null -ne $stored) {
        $lines = [string[]]@(ConvertTo-SzaFileDoLines $stored.Text)
        if ($Head -gt 0) { return [string[]]@($lines | Select-Object -First $Head) }
        if ($Tail -gt 0) { return [string[]]@($lines | Select-Object -Last $Tail) }
        return $lines
    }
    $statStep = if ($Head -gt 0) { 'read-text-head' } elseif ($Tail -gt 0) { 'read-text-tail' } else { 'read-text' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $binaryFallback = $false
        if (Test-SzaFileDoCliOperation 'read-text') {
            $way = 'filedo'
            $limit = [long]0
            if ($Head -le 0 -and $Tail -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            # A default answer carries the text twice (`lines` and `text`); one copy is asked for (CANONR-1466).
            $only = if (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only') { 'text' } else { '' }
            $res = $null
            if (Test-SzaFileDoMcpReady) {
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -Head $Head -Tail $Tail -MaxBytes $limit -Only $only -AllowExitCodes @(0, 10)
            }
            $usedMcp = ($null -ne $res)
            $resVia = if ($usedMcp) { [string]$res.Via } else { '' }
            if (-not $usedMcp) {
                $argsList = [System.Collections.Generic.List[string]]::new()
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
                if ($Head -gt 0) {
                    [void]$argsList.Add('--head')
                    [void]$argsList.Add([string]$Head)
                } elseif ($Tail -gt 0) {
                    [void]$argsList.Add('--tail')
                    [void]$argsList.Add([string]$Tail)
                } elseif ($limit -gt 0) {
                    [void]$argsList.Add('--max-bytes')
                    [void]$argsList.Add([string]$limit)
                }
                if ($only) {
                    [void]$argsList.Add('--only')
                    [void]$argsList.Add($only)
                }
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 10) -NoStat
            }
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason'] -and [string]$res.Json.reason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or (-not $res.Json.data.PSObject.Properties['lines'] -and -not $res.Json.data.PSObject.Properties['text'])) {
                if ($usedMcp) { $reason = $resVia }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } else {
                if ($usedMcp) { $reason = $resVia }
                if ($res.Json.data.PSObject.Properties['lines']) {
                    return [string[]]@($res.Json.data.lines)
                }
                if ($res.Json.data.PSObject.Properties['selectedLines'] -and [int]$res.Json.data.selectedLines -eq 0) {
                    return [string[]]@()
                }
                return [string[]]([string]$res.Json.data.text).Split([char]10)
            }
        }
        if (-not $binaryFallback) { $reason = Get-SzaFileDoFallbackReason 'op-missing' }
        $exitCode = 0
        if ($Head -gt 0) {
            return [string[]]@(Get-Content -LiteralPath $full -TotalCount $Head -Encoding UTF8)
        }
        if ($Tail -gt 0) {
            return [string[]]@(Get-Content -LiteralPath $full -Tail $Tail -Encoding UTF8)
        }
        # Shared with a writer: the callers read logs a robot is still appending.
        $reader = [IO.StreamReader]::new([IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite), [Text.Encoding]::UTF8)
        try {
            $all = [Collections.Generic.List[string]]::new()
            while ($null -ne ($line = $reader.ReadLine())) { $all.Add($line) }
            return [string[]]$all.ToArray()
        } finally { $reader.Dispose() }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step $statStep -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function ConvertFrom-SzaFileDoReadTextData {
    # Reconstructs exact text when FileDO reports uniform UTF-8 LF/CRLF/none endings with no broken bytes.
    # Returns @{ Exact = $true; Text = ...; HasBom = ...; LineEndings = ...; Mixed = ... } or @{ Exact = $false; Reason = ... }.
    param([Parameter(Mandatory)]$Data)
    $props = $Data.PSObject.Properties
    $hasBom = $false
    $encName = ''
    if ($props['encoding'] -and $null -ne $Data.encoding) {
        $ep = $Data.encoding.PSObject.Properties
        if ($ep['bom']) { $hasBom = [bool]$Data.encoding.bom }
        if ($ep['name']) { $encName = ([string]$Data.encoding.name).ToLowerInvariant() }
    }
    $mixed = [bool]($props['mixed'] -and $Data.mixed)
    $hasBroken = [bool]($props['hasBroken'] -and $Data.hasBroken)
    $le = if ($props['lineEndings']) { ([string]$Data.lineEndings).ToLowerInvariant() } else { 'none' }
    $trail = if ($props['trailingNewline']) { ([string]$Data.trailingNewline).ToLowerInvariant() } else { 'none' }
    if ($encName -and $encName -ne 'utf-8' -and $encName -ne 'ascii') {
        return [pscustomobject]@{ Exact = $false; Reason = 'encoding-fallback' }
    }
    if ($hasBroken -and -not (Test-SzaFileDoControlCharsOnly $Data)) {
        return [pscustomobject]@{ Exact = $false; Reason = 'utf8-broken' }
    }
    if ($mixed) {
        return [pscustomobject]@{ Exact = $false; Reason = 'eol-mixed' }
    }
    if (($le -notin @('lf', 'crlf', 'none')) -or ($trail -notin @('lf', 'crlf', 'none'))) {
        return [pscustomobject]@{ Exact = $false; Reason = 'eol-cr' }
    }
    $text = [string]$Data.text
    if ($le -eq 'crlf') {
        $text = $text.Replace("`n", "`r`n")
    }
    if ($trail -eq 'crlf') {
        $text += "`r`n"
    } elseif ($trail -eq 'lf') {
        $text += "`n"
    }
    return [pscustomobject]@{
        Exact       = $true
        Text        = $text
        HasBom      = $hasBom
        LineEndings = $le
        Mixed       = $false
        Reason      = ''
    }
}

function Get-SzaFileDoTextExact {
    <#
    .SYNOPSIS
        Reads UTF-8 text and BOM flag in one `filedo read-text` call with exact EOL preservation.
        Uses `--keep-eol --only text` when advertised (including through an open resident MCP session whose
        `tools/list` schema lists those options) so mixed/CR EOLs stay on FileDO; keeps legacy reconstruction
        for older builds. -StrictUtf8 throws on invalid UTF-8.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$StrictUtf8,
        [int]$MaxBytes = 0
    )
    $stored = if ($MaxBytes -le 0) { Get-SzaFileDoStoredText (ConvertTo-SzaFileDoFullPath $Path) }
    if ($null -ne $stored) {
        $noCrLf = $stored.Text.Replace("`r`n", '')
        $hasCrLf = $stored.Text.Contains("`r`n")
        $hasBareLf = $noCrLf.Contains("`n")
        $hasBareCr = $noCrLf.Contains("`r")
        $mixed = (([int]$hasCrLf + [int]$hasBareLf + [int]$hasBareCr) -gt 1)
        return [pscustomobject]@{
            Text        = $stored.Text
            HasBom      = $stored.HasBom
            LineEndings = $(if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } elseif ($hasBareCr) { 'cr' } else { 'none' })
            Mixed       = $mixed
        }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $binaryFallback = $false
        if (Test-SzaFileDoCliOperation 'read-text') {
            $way = 'filedo'
            $hasKeepEol = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol'
            $hasOnly = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only'
            $hasEncoding = Test-SzaFileDoCliOption -Operation 'read-text' -Option '--encoding'
            $useKeepEol = ($hasKeepEol -and $hasOnly)
            $useEncoding = ($StrictUtf8 -and $hasEncoding)
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $res = $null
            if (Test-SzaFileDoMcpReady) {
                $mcpOnly = if ($useKeepEol -or ($useEncoding -and $hasOnly)) { 'text' } else { '' }
                $mcpEnc = if ($useEncoding) { 'utf-8' } else { '' }
                $res = Invoke-SzaFileDoMcpReadText -FullPath $full -MaxBytes $limit -KeepEol:$useKeepEol -Only $mcpOnly -Encoding $mcpEnc -AllowExitCodes @(0, 10, 11)
            }
            $usedMcp = ($null -ne $res)
            $resVia = if ($usedMcp) { [string]$res.Via } else { '' }
            if (-not $usedMcp) {
                $argsList = [System.Collections.Generic.List[string]]::new()
                [void]$argsList.Add('read-text')
                [void]$argsList.Add($full)
                if ($hasOnly) {
                    [void]$argsList.Add('--only')
                    [void]$argsList.Add('text')
                }
                if ($useKeepEol) { [void]$argsList.Add('--keep-eol') }
                if ($useEncoding) {
                    [void]$argsList.Add('--encoding')
                    [void]$argsList.Add('utf-8')
                }
                if ($limit -gt 0) {
                    [void]$argsList.Add('--max-bytes')
                    [void]$argsList.Add([string]$limit)
                }
                $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 10, 11) -NoStat
            }
            $exitCode = $res.ExitCode
            if ($res.ExitCode -eq 11) {
                if ($usedMcp) { $reason = $resVia }
                throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
            }
            $jsonReason = if ($res.ExitCode -eq 10 -and $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'encoding-refused') {
                if ($usedMcp) { $reason = $resVia }
                $msg = if ($res.Json.PSObject.Properties['message'] -and $res.Json.message) { [string]$res.Json.message } else { 'encoding-refused' }
                throw [Text.DecoderFallbackException]::new("filedo read-text encoding-refused for '$Path': $msg")
            }
            if ($res.ExitCode -eq 10 -and $jsonReason -eq 'binary-file') {
                $binaryFallback = $true
                $way = 'fallback'
                $reason = 'binary-file'
                $exitCode = 0
            } elseif (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['text']) {
                if ($usedMcp) { $reason = $resVia }
                $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                throw "filedo read-text failed for '$Path' (exit $($res.ExitCode)): $msg"
            } else {
                $data = $res.Json.data
                if ($useKeepEol) {
                    $dp = $data.PSObject.Properties
                    $hasBom = $false
                    $encName = ''
                    if ($dp['encoding'] -and $null -ne $data.encoding) {
                        $ep = $data.encoding.PSObject.Properties
                        if ($ep['bom']) { $hasBom = [bool]$data.encoding.bom }
                        if ($ep['name']) { $encName = ([string]$data.encoding.name).ToLowerInvariant() }
                    }
                    $hasBroken = [bool]($dp['hasBroken'] -and $data.hasBroken)
                    $brokenOk = (-not $hasBroken) -or (Test-SzaFileDoControlCharsOnly $data)
                    if ($brokenOk -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                        if ($usedMcp) { $reason = $resVia }
                        $le = if ($dp['lineEndings']) { ([string]$data.lineEndings).ToLowerInvariant() } else { 'none' }
                        $mixed = [bool]($dp['mixed'] -and $data.mixed)
                        return [pscustomobject]@{
                            Text        = [string]$data.text
                            HasBom      = $hasBom
                            LineEndings = $le
                            Mixed       = $mixed
                        }
                    }
                    $way = 'fallback'
                    $reason = if (-not $brokenOk) { 'utf8-broken' } else { 'encoding-fallback' }
                } else {
                    $rebuilt = ConvertFrom-SzaFileDoReadTextData -Data $data
                    if ($rebuilt.Exact) {
                        if ($usedMcp) { $reason = $resVia }
                        return [pscustomobject]@{
                            Text        = $rebuilt.Text
                            HasBom      = $rebuilt.HasBom
                            LineEndings = $rebuilt.LineEndings
                            Mixed       = $false
                        }
                    }
                    $way = 'fallback'
                    $reason = $rebuilt.Reason
                }
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'op-missing'
        }

        $bytes = [IO.File]::ReadAllBytes($full)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $off = if ($hasBom) { 3 } else { 0 }
        $text = [Text.UTF8Encoding]::new($false, [bool]$StrictUtf8).GetString($bytes, $off, $bytes.Length - $off)
        $noCrLf = $text.Replace("`r`n", '')
        $hasCrLf = $text.Contains("`r`n")
        $hasBareLf = $noCrLf.Contains("`n")
        $hasBareCr = $noCrLf.Contains("`r")
        $mixed = (([int]$hasCrLf + [int]$hasBareLf + [int]$hasBareCr) -gt 1)
        $le = if ($mixed) { 'mixed' } elseif ($hasCrLf) { 'crlf' } elseif ($hasBareLf) { 'lf' } elseif ($hasBareCr) { 'cr' } else { 'none' }
        $exitCode = 0
        return [pscustomobject]@{
            Text        = $text
            HasBom      = $hasBom
            LineEndings = $le
            Mixed       = $mixed
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-text-exact-meta' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Resolve-SzaFileDoEncoding {
    param(
        [string]$Name = 'utf-8',
        [switch]$Bom
    )
    $norm = if ([string]::IsNullOrWhiteSpace($Name)) { 'utf-8' } else { $Name.Trim().ToLowerInvariant() }
    switch ($norm) {
        'utf-8'    { return [Text.UTF8Encoding]::new([bool]$Bom) }
        'utf8'     { return [Text.UTF8Encoding]::new([bool]$Bom) }
        'utf-16'   { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf-16le' { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf16le'  { return [Text.UnicodeEncoding]::new($false, [bool]$Bom) }
        'utf-16be' { return [Text.UnicodeEncoding]::new($true, [bool]$Bom) }
        'utf16be'  { return [Text.UnicodeEncoding]::new($true, [bool]$Bom) }
        'ascii'    { return [Text.ASCIIEncoding]::new() }
        'us-ascii' { return [Text.ASCIIEncoding]::new() }
        default {
            try { [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance) } catch { }
            return [Text.Encoding]::GetEncoding($norm)
        }
    }
}

function Invoke-SzaFileDoStdin {
    # One FileDO call with -Content as UTF-8 on standard input.
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content
    )
    $fast = Get-SzaFileDoFast
    if ($null -ne $fast -and $Exe.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { return $fast::Run($Exe, $Arguments, $Content) }
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe)
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = (($Arguments | ForEach-Object { Format-SzaFileDoWindowsArg $_ }) -join ' ')
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom

    $proc = [Diagnostics.Process]::Start($psi)
    try {
        $bytes = $utf8NoBom.GetBytes($Content)
        if ($bytes.Length -gt 0) {
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
        }
        $proc.StandardInput.Close()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        return [pscustomobject]@{ ExitCode = $proc.ExitCode; Raw = ([string]$outTask.Result + [string]$errTask.Result) }
    } finally {
        $proc.Dispose()
    }
}

function Set-SzaFileDoBytes {
    <#
    .SYNOPSIS
        Writes exact bytes over -Path via `filedo write-text --stdin --base64 --replace`, falling back to
        [IO.File]::WriteAllBytes. For a file with one writer; failures throw as the native call does.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyCollection()][Parameter(Mandatory)][byte[]]$Bytes
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        $cli = Resolve-SzaFileDoCli
        if ($Bytes.Length -gt 0 -and $null -ne $cli -and $cli.Ops.Contains('write-text') -and
            (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--base64')) {
            $way = 'filedo'
            $argv = @('write-text', $full, '--stdin', '--base64', '--replace')
            if ($cli.NoHistOps.Contains('write-text')) { $argv += 'nohist' }
            $argv += '--json'
            $run = Invoke-SzaFileDoStdin -Exe $cli.Exe -Arguments $argv -Content ([Convert]::ToBase64String($Bytes))
            $exitCode = $run.ExitCode
            if ($exitCode -ne 0) {
                throw (New-SzaFileDoIoError -Message "filedo write-text failed for '$full' (exit $exitCode): $($run.Raw)" -ExitCode $exitCode -Reason $run.Raw)
            }
            return
        }
        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        [IO.File]::WriteAllBytes($full, $Bytes) # native-guard: the fallback of this wrapper
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'write-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'write-text'
    }
}

function New-SzaFileDoTextFile {
    <#
    .SYNOPSIS
        Creates -Path with -Content only when it does not exist: $true when this call created it, $false when the
        file was already there. `filedo write-text` without --replace, falling back to a CreateNew stream.
        Other failures throw as the native call does.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][string]$Content = '',
        [string]$Encoding = 'utf-8',
        [switch]$Bom
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        # FileDO answers 'conflict' for a folder too, so that case never reaches it.
        if ([IO.Directory]::Exists($full)) { throw [UnauthorizedAccessException]::new("Access to the path '$full' is denied.") }
        $parent = [IO.Path]::GetDirectoryName($full)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$full'.")
        }
        $encNorm = if ([string]::IsNullOrWhiteSpace($Encoding)) { 'utf-8' } else { $Encoding.Trim().ToLowerInvariant() }
        $isUtf8 = ($encNorm -eq 'utf-8' -or $encNorm -eq 'utf8')
        $cli = Resolve-SzaFileDoCli
        if ($null -ne $cli -and $cli.Ops.Contains('write-text') -and
            ($isUtf8 -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--encoding')) -and
            (-not $Bom -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--bom'))) {
            $way = 'filedo'
            $argv = @('write-text', $full, '--stdin')
            if (-not $isUtf8) { $argv += @('--encoding', $encNorm) }
            if ($Bom) { $argv += '--bom' }
            if ($cli.NoHistOps.Contains('write-text')) { $argv += 'nohist' }
            $argv += '--json'
            $run = Invoke-SzaFileDoStdin -Exe $cli.Exe -Arguments $argv -Content $Content
            $exitCode = $run.ExitCode
            $lastLine = Get-SzaFileDoLastLine $run.Raw
            $parsed = $null
            if ($lastLine -and $lastLine.StartsWith('{')) {
                try { $parsed = $lastLine | ConvertFrom-Json } catch { $parsed = $null }
            }
            $answer = if ($null -ne $parsed -and $parsed.PSObject.Properties['reason']) { [string]$parsed.reason } else { '' }
            if ($exitCode -eq 0 -and $null -ne $parsed) { return $true }
            if ($exitCode -eq 10 -and $answer -eq 'conflict') { $reason = 'conflict'; return $false }
            $friction = "Command 'write-text' exited $($exitCode): $lastLine"
            $hint = Get-SzaFileDoFrictionFixHint -Operation 'write-text' -ExitCode $exitCode -FrictionText $friction -RawText $run.Raw
            Write-Warning "[filedo-cli] $friction | fix: $hint"
            Write-SzaFileDoFrictionRecord -Operation 'write-text' -Arguments $argv -ExitCode $exitCode -Friction $friction -FixHint $hint -RawTail $run.Raw
            throw (New-SzaFileDoIoError -Message "filedo write-text failed for '$full' (exit $exitCode): $lastLine" -ExitCode $exitCode -Reason $answer)
        }

        $reason = Get-SzaFileDoFallbackReason 'op-missing'
        $dotEnc = Resolve-SzaFileDoEncoding -Name $encNorm -Bom:$Bom
        $bytes = [byte[]]($dotEnc.GetPreamble() + $dotEnc.GetBytes($Content))
        try {
            $stream = [IO.FileStream]::new($full, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        } catch [IO.IOException] {
            if ([IO.File]::Exists($full)) { $reason = 'conflict'; return $false }
            throw
        }
        try {
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
        return $true
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'create-new' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'write-text'
    }
}

function Move-SzaFileDoExact {
    <#
    .SYNOPSIS
        Renames one file or folder -Source to exactly -Destination without nesting or overwriting.
        Uses `filedo move --exact` when advertised, falling back to [IO.Directory]::Move / [IO.File]::Move.
        Requires the destination parent folder to exist (matching .NET Move semantics).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $src = ConvertTo-SzaFileDoFullPath $Source
        $dst = ConvertTo-SzaFileDoFullPath $Destination
        $parent = [IO.Path]::GetDirectoryName($dst)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$dst'.")
        }

        if ((Test-SzaFileDoCliOperation 'move') -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact')) {
            $way = 'filedo'
            $argv = @('move', $src, $dst, '--exact', '--yes')
            if (Test-SzaFileDoCliOption -Operation 'move' -Option '--permanent') { $argv += '--permanent' }
            if (Test-SzaFileDoCliOption -Operation 'move' -Option '--no-undo') { $argv += '--no-undo' }
            $res = Invoke-SzaFileDoJson -Operation 'move' -Arguments $argv -AllowExitCodes @(0, 10, 11) -NoStat
            $exitCode = $res.ExitCode
            if ($res.Available -and $res.Ok -and $exitCode -eq 0) {
                return
            }
            $answer = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
            throw (New-SzaFileDoIoError -Message "filedo move --exact failed '$src' -> '$dst' (exit $exitCode): $($res.Raw)" -ExitCode $exitCode -Reason $answer)
        }

        $reason = if (Test-SzaFileDoCliOperation 'move') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        if ([IO.Directory]::Exists($src)) {
            [IO.Directory]::Move($src, $dst)
        } else {
            [IO.File]::Move($src, $dst)
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'move-exact' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'move'
    }
}

function Set-SzaFileDoTextAtomic {
    <#
    .SYNOPSIS
        Replaces -Path with -Content atomically, safe for several writers. On FileDO builds with
        concurrent write-text --replace (probed via `move --exact`, landed in 2612260100), uses one
        `write-text --stdin --replace` call; older builds and no-FileDO use a unique staging file + rename.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][Parameter(Mandatory)][string]$Content,
        [string]$Encoding = 'utf-8',
        [switch]$Bom
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    $encNorm = if ([string]::IsNullOrWhiteSpace($Encoding)) { 'utf-8' } else { $Encoding.Trim().ToLowerInvariant() }
    $isUtf8 = ($encNorm -eq 'utf-8' -or $encNorm -eq 'utf8')
    $cli = Resolve-SzaFileDoCli
    $canDirectReplace = ($null -ne $cli -and $cli.Ops.Contains('write-text') -and
        (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact') -and
        ($isUtf8 -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--encoding')) -and
        (-not $Bom -or (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--bom')))
    if ($canDirectReplace) {
        if ([IO.Directory]::Exists($full)) { throw [UnauthorizedAccessException]::new("Access to the path '$full' is denied.") }
        $parent = [IO.Path]::GetDirectoryName($full)
        if ($parent -and -not [IO.Directory]::Exists($parent)) {
            throw [IO.DirectoryNotFoundException]::new("Could not find a part of the path '$full'.")
        }
        $writeArgs = @{ Path = $full; Content = $Content; Replace = $true; TypedError = $true }
        if ($PSBoundParameters.ContainsKey('Encoding')) { $writeArgs['Encoding'] = $Encoding }
        if ($Bom) { $writeArgs['Bom'] = $true }
        Set-SzaFileDoText @writeArgs
        return
    }
    $staging = "$full.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
    try {
        $null = New-SzaFileDoTextFile -Path $staging -Content $Content -Encoding $Encoding -Bom:$Bom
        Move-SzaFileDoReplace -Source $staging -Destination $full
    } finally {
        if ([IO.File]::Exists($staging)) {
            try { [IO.File]::Delete($staging) } catch { }
        }
    }
}

function Get-SzaFileDoPatternFiles {
    <#
    .SYNOPSIS
        Files matching a literal or wildcard path pattern (e.g. `docs/*.md` or `site/*/*.html`),
        backed by `Get-SzaFileDoChildFiles` / `Get-SzaFileDoFileInfo` with native fallback when disabled.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pattern,
        [switch]$Recurse,
        [switch]$IncludeHidden
    )
    if ([string]::IsNullOrWhiteSpace($Pattern)) { return @() }
    $norm = $Pattern.Replace('/', '\')
    if (-not [IO.Path]::IsPathRooted($norm)) {
        $base = (Get-Location).Path.TrimEnd('\', '/')
        $norm = $base + '\' + $norm.TrimStart('\')
    }

    $parts = $norm.Split('\')
    $firstWild = -1
    for ($i = 0; $i -lt $parts.Length; $i++) {
        if ($parts[$i] -match '[\*\?\[\]]') {
            $firstWild = $i
            break
        }
    }

    if ($firstWild -lt 0) {
        try { $full = [IO.Path]::GetFullPath($norm) } catch { return @() }
        if ([IO.Directory]::Exists($full)) {
            return @(Get-SzaFileDoChildFiles -Path $full -Recurse:$Recurse -IncludeHidden:$IncludeHidden)
        }
        $info = Get-SzaFileDoFileInfo -Path $full
        if ($null -ne $info -and [IO.File]::Exists($info.Path)) {
            return @([IO.FileInfo]::new($info.Path))
        }
        return @()
    }

    if ($firstWild -eq 0) { return @() }
    $prefix = ($parts[0..($firstWild - 1)] -join '\')
    if ($prefix -match '^[A-Za-z]:$') { $prefix += '\' }
    if ($prefix -eq '') { $prefix = '\' }
    try { $baseDir = [IO.Path]::GetFullPath($prefix) } catch { return @() }
    if (-not [IO.Directory]::Exists($baseDir)) { return @() }

    if ($firstWild -eq ($parts.Length - 1)) {
        $leafPattern = $parts[$firstWild]
        if ($leafPattern -notmatch '[\[\]]') {
            return @(Get-SzaFileDoChildFiles -Path $baseDir -Filter $leafPattern -Recurse:$Recurse -IncludeHidden:$IncludeHidden)
        }
        $leafWild = [Management.Automation.WildcardPattern]::new($leafPattern, [Management.Automation.WildcardOptions]::IgnoreCase)
        return @(Get-SzaFileDoChildFiles -Path $baseDir -Filter '*' -Recurse:$Recurse -IncludeHidden:$IncludeHidden | Where-Object { $leafWild.IsMatch($_.Name) })
    }

    $leaf = $parts[$parts.Length - 1]
    $filter = if ($leaf -and $leaf -notmatch '[\[\]]') { $leaf } else { '*' }
    $rest = ($parts[$firstWild..($parts.Length - 1)] -join '\')
    $fullWild = $baseDir.TrimEnd('\', '/') + '\' + $rest
    $candidates = @(Get-SzaFileDoChildFiles -Path $baseDir -Filter $filter -Recurse -IncludeHidden:$IncludeHidden)
    if ($Recurse) {
        $dirWild = [Management.Automation.WildcardPattern]::new($fullWild, [Management.Automation.WildcardOptions]::IgnoreCase)
        return @($candidates | Where-Object { $dirWild.IsMatch($_.FullName) })
    }
    $esc = [regex]::Escape($fullWild) -replace '\\\*', '[^\\]*' -replace '\\\?', '[^\\]'
    $segRx = [regex]::new('^' + $esc + '$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    return @($candidates | Where-Object { $segRx.IsMatch($_.FullName) })
}

function Add-SzaFileDoText {
    # Appends exact UTF-8 text, with a BOM on a new or empty file as [IO.File]::AppendAllText(.., [Text.Encoding]::UTF8)
    # writes it. A FileDO without --append, or a refused append (nothing written), takes that native call.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        # For files that were always written without a BOM (the JSONL journals).
        [switch]$NoBom
    )
    $full = ConvertTo-SzaFileDoFullPath $Path
    if (Test-SzaFileDoCliOption -Operation 'write-text' -Option '--append') {
        $info = [IO.FileInfo]::new($full)
        try {
            Set-SzaFileDoText -Path $full -Content $Content -Append -Bom:(-not $NoBom -and (-not $info.Exists -or $info.Length -eq 0))
            return
        } catch {
            Write-Warning "[filedo-cli] append fell back to .NET: $($_.Exception.Message)"
        }
    }
    $encoding = if ($NoBom) { [Text.UTF8Encoding]::new($false) } else { [Text.Encoding]::UTF8 }
    [IO.File]::AppendAllText($full, $Content, $encoding)
}

function Read-SzaFileDoTailText {
    # The text from -Start bytes to the end of a file another process may be writing (`read-text --offset`, FileDO
    # moves a mid-character offset to the next one). $null = FileDO cannot answer the same (no option, binary,
    # broken UTF-8, another encoding): the caller then reads the file itself.
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][long]$Start,
        [Parameter(Mandatory)][long]$Length
    )
    if (-not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset')) { return $null }
    # The default cap is 1 MiB; the slack covers what the writer adds meanwhile.
    $cap = [Math]::Max([long]0, $Length - $Start) + 4MB
    $full = ConvertTo-SzaFileDoFullPath $Path
    $res = $null
    if (Test-SzaFileDoMcpReady) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $res = Invoke-SzaFileDoMcpReadText -FullPath $full -Offset $Start -MaxBytes $cap -AllowExitCodes @(0, 10, 11)
        $sw.Stop()
        if ($null -ne $res) {
            Write-SzaFileDoStatRecord -Step 'read-text-offset' -Way 'filedo' -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $res.ExitCode -Reason ([string]$res.Via) -Operation 'read-text'
        }
    }
    if ($null -eq $res) {
        $res = Invoke-SzaFileDoJson -Operation 'read-text' -Step 'read-text-offset' -AllowExitCodes @(0, 10, 11) `
            -Arguments @('read-text', $full, '--offset', "$Start", '--max-bytes', "$cap")
    }
    if (-not $res.Ok -or $res.ExitCode -ne 0) { return $null }
    $data = $res.Json.data
    if ($null -eq $data -or $data.truncated) { return $null }
    $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
    if ($hasBroken -and -not (Test-SzaFileDoControlCharsOnly $data)) { return $null }
    if ($data.encoding.name -and $data.encoding.name -notin @('utf-8', 'ascii')) { return $null }
    return [string]$data.text
}

function Read-SzaFileDoLastBytesText {
    <#
    .SYNOPSIS
        Reads UTF-8 text of at most the last -MaxBytes bytes of -Path via `filedo read-text --offset -N --only text`,
        falling back to a delete-shared [IO.FileStream] seek/read when FileDO is absent, older, or cannot decode cleanly.
        Returns [pscustomobject]@{ Text = [string]; StartOffset = [long] }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int]$MaxBytes
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if ((Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset') -and
            (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) {
            $cap = [long]$MaxBytes + 4096
            $res = Invoke-SzaFileDoJson -Operation 'read-text' -Step 'read-text-tail-bytes' -AllowExitCodes @(0, 2, 10, 11) -NoStat `
                -Arguments @('read-text', $full, '--offset', "-$MaxBytes", '--only', 'text', '--max-bytes', "$cap")
            $exitCode = $res.ExitCode
            if ($res.Available -and $res.ExitCode -eq 11) {
                $way = 'filedo'
                throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
            }
            if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0 -and $res.Json -and $res.Json.data) {
                $data = $res.Json.data
                $encName = if ($data.PSObject.Properties['encoding'] -and $null -ne $data.encoding -and $data.encoding.PSObject.Properties['name']) { ([string]$data.encoding.name).ToLowerInvariant() } else { '' }
                $hasBroken = [bool]($data.PSObject.Properties['hasBroken'] -and $data.hasBroken)
                $brokenOk = (-not $hasBroken) -or (Test-SzaFileDoControlCharsOnly $data)
                $truncated = [bool]($data.PSObject.Properties['truncated'] -and $data.truncated)
                if ($brokenOk -and -not $truncated -and (-not $encName -or $encName -in @('utf-8', 'ascii'))) {
                    $way = 'filedo'
                    $startOffset = if ($data.PSObject.Properties['offset']) { [long]$data.offset } else { [long]0 }
                    return [pscustomobject]@{ Text = [string]$data.text; StartOffset = $startOffset }
                }
                $reason = if (-not $brokenOk) { 'utf8-broken' } elseif ($truncated) { 'truncated' } else { 'encoding-fallback' }
            } elseif ($res.Available) {
                $reason = if ($res.Json -and $res.Json.PSObject.Properties['reason'] -and $res.Json.reason) { [string]$res.Json.reason } else { "exit-$($res.ExitCode)" }
            } else {
                $reason = Get-SzaFileDoFallbackReason 'op-missing'
            }
        } else {
            $reason = Get-SzaFileDoFallbackReason 'option-missing'
        }
        $fs = [IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $start = [Math]::Max([long]0, $fs.Length - $MaxBytes)
            $take = [int]($fs.Length - $start)
            $null = $fs.Seek($start, [IO.SeekOrigin]::Begin)
            $buf = [byte[]]::new($take)
            $n = 0
            while ($n -lt $take) {
                $r = $fs.Read($buf, $n, $take - $n)
                if ($r -le 0) { break }
                $n += $r
            }
            $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
            if ($start -eq 0 -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            $exitCode = 0
            return [pscustomobject]@{ Text = $text; StartOffset = $start }
        } finally {
            $fs.Dispose()
        }
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-text-tail-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

function Read-SzaFileDoBytes {
    <#
    .SYNOPSIS
        Reads exact raw bytes from -Path via `filedo read-text --base64` (without `--only text`),
        falling back to [IO.File]::ReadAllBytes when FileDO is unavailable or lacks `--base64`.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxBytes = 0,
        # Bytes from this position on, for a reader that follows a growing file.
        [long]$Offset = 0
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $way = 'fallback'
    $exitCode = 0
    $reason = ''
    try {
        $full = ConvertTo-SzaFileDoFullPath $Path
        if ((Test-SzaFileDoCliOption -Operation 'read-text' -Option '--base64') -and
            ($Offset -le 0 -or (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--offset')) -and
            ($MaxBytes -le 0 -or (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--length'))) {
            $way = 'filedo'
            $limit = [long]$MaxBytes
            if ($limit -le 0) {
                try {
                    $fileLen = [IO.FileInfo]::new($full).Length
                    if ($fileLen -gt 1048576) { $limit = [long]($fileLen + 4096) }
                } catch { }
            }
            $ms = [IO.MemoryStream]::new()
            $from = [Math]::Max([long]0, $Offset)
            $needFallback = $false
            try {
                while ($true) {
                    $argsList = [System.Collections.Generic.List[string]]::new()
                    [void]$argsList.Add('read-text')
                    [void]$argsList.Add($full)
                    [void]$argsList.Add('--base64')
                    if ($from -gt 0) {
                        [void]$argsList.Add('--offset')
                        [void]$argsList.Add([string]$from)
                    }
                    # --max-bytes refuses a longer file; --length takes its first bytes.
                    if ($MaxBytes -gt 0) {
                        [void]$argsList.Add('--length')
                        [void]$argsList.Add([string]$MaxBytes)
                    }
                    if ($limit -gt 0) {
                        [void]$argsList.Add('--max-bytes')
                        [void]$argsList.Add([string]$limit)
                    }
                    $res = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments $argsList.ToArray() -AllowExitCodes @(0, 11) -NoStat
                    $exitCode = $res.ExitCode
                    if ($res.ExitCode -eq 11) {
                        throw [IO.FileNotFoundException]::new("File not found: '$Path'", $full)
                    }
                    if (-not $res.Ok -or $res.ExitCode -ne 0 -or -not $res.Json -or -not $res.Json.data -or -not $res.Json.data.PSObject.Properties['base64']) {
                        $msg = if ($res.Friction) { $res.Friction } elseif ($res.Json -and $res.Json.PSObject.Properties['message']) { [string]$res.Json.message } else { '' }
                        throw "filedo read-text --base64 failed for '$Path' (exit $($res.ExitCode)): $msg"
                    }
                    $d = $res.Json.data
                    $b64 = [string]$d.base64
                    if ($b64.Length -gt 0) {
                        $chunk = [Convert]::FromBase64String($b64)
                        if ($chunk.Length -gt 0) { $ms.Write($chunk, 0, $chunk.Length) }
                    }
                    if ($MaxBytes -gt 0) { break }
                    $eof = if ($d.PSObject.Properties['endOfFile']) { [bool]$d.endOfFile } else { $true }
                    if ($eof) { break }
                    $nextOff = if ($d.PSObject.Properties['nextOffset']) { [long]$d.nextOffset } else { $from }
                    if ($nextOff -le $from) {
                        $needFallback = $true
                        break
                    }
                    $from = $nextOff
                }
                if (-not $needFallback) {
                    return , $ms.ToArray()
                }
                $way = 'fallback'
                $reason = 'partial-result'
            } finally {
                $ms.Dispose()
            }
        } else {
            $reason = if (Test-SzaFileDoCliOperation 'read-text') { 'option-missing' } else { Get-SzaFileDoFallbackReason 'op-missing' }
        }
        $stream = [IO.FileStream]::new($full, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $start = [Math]::Min($stream.Length, [Math]::Max([long]0, $Offset))
            $take = $stream.Length - $start
            if ($MaxBytes -gt 0) { $take = [Math]::Min($take, [long]$MaxBytes) }
            $null = $stream.Seek($start, [IO.SeekOrigin]::Begin)
            $bytes = [byte[]]::new($take)
            $got = 0
            while ($got -lt $take) {
                $n = $stream.Read($bytes, $got, $take - $got)
                if ($n -le 0) { break }
                $got += $n
            }
            if ($got -lt $take) { [Array]::Resize([ref]$bytes, $got) }
        } finally {
            $stream.Dispose()
        }
        $exitCode = 0
        return , $bytes
    } catch {
        if ($exitCode -eq 0) { $exitCode = 1 }
        if ($way -eq 'fallback' -and -not $reason) { $reason = 'error' }
        throw
    } finally {
        $sw.Stop()
        Write-SzaFileDoStatRecord -Step 'read-bytes' -Way $way -Ms $sw.Elapsed.TotalMilliseconds -ExitCode $exitCode -Reason $reason -Operation 'read-text'
    }
}

$szaFileDoExports = @(
    'Get-SzaFileDoTextInfo',
    'Invoke-SzaFileDoReplaceText',
    'Clear-SzaFileDoTextCache',
    'Get-SzaFileDoStoredText',
    'Set-SzaFileDoStoredText',
    'ConvertTo-SzaFileDoLines',
    'Add-SzaFileDoTextCache',
    'Get-SzaFileDoTextLines',
    'ConvertFrom-SzaFileDoReadTextData',
    'Get-SzaFileDoTextExact',
    'Resolve-SzaFileDoEncoding',
    'Invoke-SzaFileDoStdin',
    'Set-SzaFileDoBytes',
    'New-SzaFileDoTextFile',
    'Move-SzaFileDoExact',
    'Set-SzaFileDoTextAtomic',
    'Get-SzaFileDoPatternFiles',
    'Add-SzaFileDoText',
    'Read-SzaFileDoTailText',
    'Read-SzaFileDoLastBytesText',
    'Read-SzaFileDoBytes'
)
