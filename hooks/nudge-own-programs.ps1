<#
nudge-own-programs.ps1 - Claude Code (Bash, PowerShell), Muse Code (powershell via muse-tool-call.ps1) and
Antigravity PreToolUse hook, shipped by the sza plugin.

Advisory mode (default): emits a non-blocking one-line reminder when a command uses a system tool for copying,
file listing or folder sizes, checksums, deleting or moving, archives, scripted text replacement, sleep-and-poll
loops, or system/process/drive/device queries (FileDO), native screen/window/UI-Automation, input or
Windows-settings patterns (CyrFlip), invokes `adb pull` (FileDO Android ops / android-device.ps1), or reaches
another machine by ssh, scp or a PowerShell remote session (FileDO remote hosts / windows-host.ps1 / exchange
server; bypassExcludeRegex keeps stage, lab and git hosts quiet).

Guard mode (opt-in per project via .sza-profile.json "ownProgramsGuard": true, or globally via
SZA_OWN_PROGRAMS_GUARD=1|on|true): refuses only proven-equal guarded families/rules declared in
tools/own-programs-families.json, naming the exact FileDO replacement command. A family or guardRule with
"guardStage": "pilot" refuses only when the guard is active and the nearest .sza-profile.json also sets
"ownProgramsGuardPilot": true; elsewhere it stays an advisory reminder (an unknown guardStage fails closed to
advisory). Never refuses:
  - proven-unequal or non-FileDO steps (guardExcludeRegex / rule excludeRegex);
  - when filedo is absent from PATH (fast PATH scan, not Get-Command);
  - after a FileDO refusal / explicit fallback signal (filedo in same command, an inline
    SZA_OWN_PROGRAMS_FALLBACK=no-command|refused|not-running, or a '# ...' comment matching
    fallbackReasonPattern; a bare marker such as an inline '=1' does not pass);
  - advisory-only families (they keep emitting non-blocking reminders).

Canon home: OWN_PROGRAMS_FIRST.md section 6. Shared family table: tools/own-programs-families.json.

Contract:
  exit 0, no output              = allow silently (or {"decision":"allow"} in Antigravity)
  exit 0, JSON additionalContext = allow with a one-line reminder (advisory)
  exit 2, stderr reason          = refuse in guard mode ({"decision":"deny","reason":...} exit 0 in Antigravity)
Fail-open on any parse error. Switches:
  SZA_HOOKS_OFF=1                             = disables hook completely (guard and reminder)
  SZA_OWN_PROGRAMS_GUARD=0|off|false          = disables guard everywhere (wins over .sza-profile.json)
  SZA_NO_OWN_PROGRAMS_GUARD=1                 = disables guard everywhere (wins over .sza-profile.json)
  SZA_OWN_PROGRAMS_GUARD=1|on|true            = enables guard globally
  SZA_NO_OWN_PROGRAMS_NUDGE=1                 = silences advisory reminders (does not disable an active guard)
  SZA_OWN_PROGRAMS_FALLBACK=<reason>          = per-command fallback pass-through; inline in the command the value
                                                is no-command, refused or not-running (the process environment also
                                                accepts 1|true|on)
  SZA_MCP_CONFIG_FILE                         = test stand-in overriding user MCP config (~/.claude.json / mcp_config.json)
The two guard switches (SZA_OWN_PROGRAMS_GUARD, SZA_NO_OWN_PROGRAMS_GUARD) are also read from User scope when
the process has no value, so they reach agents whose launcher started before the switch was set; a non-empty
process value wins. Every other switch comes from the process environment only.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  allow (or Antigravity JSON decision allow/deny)
  2  refuse (guard mode active, proven-equal guarded command, filedo on PATH, no fallback signal)
#>

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}

function Deny([string]$msg) {
    if ($script:isAgy) {
        [Console]::Out.WriteLine((@{ decision = 'deny'; reason = $msg } | ConvertTo-Json -Compress))
        exit 0
    }
    [Console]::Error.WriteLine($msg)
    exit 2
}

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE', 'on', 'ON')) { Allow }

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }

function Read-HookUtf8([string]$Path) {
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false))
}

function Remove-HeredocBodies([string]$text) {
    $lines = $text -split "`r?`n"
    $out = New-Object System.Collections.Generic.List[string]
    $tag = $null
    foreach ($line in $lines) {
        if ($null -ne $tag) {
            if ($line.Trim() -eq $tag) { $tag = $null }
            continue
        }
        $out.Add($line)
        $m = [regex]::Match($line, '(?<!<)<<-?\s*(?:''([^'']+)''|"([^"]+)"|([A-Za-z_][A-Za-z0-9_]*))(?!<)')
        if ($m.Success) {
            $tag = @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value | Where-Object { $_ })[0]
        }
    }
    return ($out -join "`n")
}

function Split-UnquotedSegments([string]$text) {
    $segs = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    foreach ($c in $text.ToCharArray()) {
        $ch = [string]$c
        if ($inS) { if ($ch -eq "'") { $inS = $false }; [void]$sb.Append($ch); continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; [void]$sb.Append($ch); continue }
        switch ($ch) {
            "'"  { $inS = $true; [void]$sb.Append($ch) }
            '"'  { $inD = $true; [void]$sb.Append($ch) }
            '|'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            ';'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '&'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '('  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            ')'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            '`'  { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            "`n" { [void]$segs.Add($sb.ToString()); [void]$sb.Clear() }
            default { [void]$sb.Append($ch) }
        }
    }
    [void]$segs.Add($sb.ToString())
    return $segs
}

function Remove-QuotedStrings([string]$text) {
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false; $esc = $false
    foreach ($c in $text.ToCharArray()) {
        $ch = [string]$c
        if ($inS) {
            if ($ch -eq "'") { $inS = $false }
            continue
        }
        if ($inD) {
            if ($esc) { $esc = $false; continue }
            if ($ch -eq '\') { $esc = $true; continue }
            if ($ch -eq '"') { $inD = $false }
            continue
        }
        if ($ch -eq "'") { $inS = $true; [void]$sb.Append(' '); continue }
        if ($ch -eq '"') { $inD = $true; [void]$sb.Append(' '); continue }
        [void]$sb.Append($ch)
    }
    return $sb.ToString()
}

function Get-IfCondKind([string]$cond) {
    if ([string]::IsNullOrWhiteSpace($cond)) { return 'other' }
    $c = $cond.Trim()
    while ($c.StartsWith('(') -and $c.EndsWith(')')) {
        $depth = 0; $wrapsAll = $true
        for ($i = 0; $i -lt $c.Length; $i++) {
            if ($c[$i] -eq '(') { $depth++ }
            elseif ($c[$i] -eq ')') { $depth-- }
            if ($depth -eq 0 -and $i -lt ($c.Length - 1)) { $wrapsAll = $false; break }
        }
        if (-not $wrapsAll) { break }
        $c = $c.Substring(1, $c.Length - 2).Trim()
    }
    $parts = $c -split '(?i)\s+-or\s+'
    if ($parts.Count -gt 1) {
        $allFail = $true; $allOk = $true
        foreach ($p in $parts) {
            $k = Get-IfCondKind $p
            if ($k -ne 'fail') { $allFail = $false }
            if ($k -ne 'ok') { $allOk = $false }
        }
        if ($allFail) { return 'fail' }
        if ($allOk) { return 'ok' }
        return 'other'
    }
    $andParts = $c -split '(?i)\s+-and\s+'
    if ($andParts.Count -gt 1) {
        foreach ($p in $andParts) {
            $k = Get-IfCondKind $p
            if ($k -eq 'fail') { return 'fail' }
            if ($k -eq 'ok') { return 'ok' }
        }
        return 'other'
    }
    $failAtom = '(?:\$LASTEXITCODE\s*(?:-ne\s*0|-gt\s*0|-ge\s*1)\b|0\s*(?:-ne|-lt)\s*\$LASTEXITCODE\b|1\s*-le\s*\$LASTEXITCODE\b|\$LASTEXITCODE\b(?!\s*(?:-eq|-le|-lt)\b)|(?:-not\s+|!\s*)\$\?(?!\w)|\$\?\s*-eq\s*\$false\b|\$false\s*-eq\s*\$\?(?!\w)|\$\?\s*-ne\s*\$true\b|\$true\s*-ne\s*\$\?(?!\w))'
    $okAtom = '(?:\$LASTEXITCODE\s*-eq\s*0\b|0\s*-eq\s*\$LASTEXITCODE\b|(?:-not\s+|!\s*)\$LASTEXITCODE\b|\$\?(?!\w)(?!\s*-(?:eq|ne)\s*\$(?:false|true)\b)|\$\?\s*-eq\s*\$true\b|\$true\s*-eq\s*\$\?(?!\w)|\$\?\s*-ne\s*\$false\b|\$false\s*-ne\s*\$\?(?!\w))'
    if ($c -match "(?i)^$failAtom$") { return 'fail' }
    if ($c -match "(?i)^$okAtom$") { return 'ok' }
    return 'other'
}

function Split-UnitControlFlow([string]$text) {
    if ($text.IndexOfAny([char[]]@(';', "`n", '&', '|', '{', '}')) -lt 0) {
        return ,([object[]]@([pscustomobject]@{ kind = 'clause'; sep = ''; text = $text }))
    }
    $events = New-Object System.Collections.Generic.List[object]
    $sb = New-Object System.Text.StringBuilder
    $braceKinds = New-Object System.Collections.Generic.Stack[string]
    $inS = $false; $inD = $false
    $pendingSep = ''
    $len = $text.Length
    for ($idx = 0; $idx -lt $len; $idx++) {
        $ch = $text[$idx]
        if ($inS) { if ($ch -eq "'") { $inS = $false }; [void]$sb.Append($ch); continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; [void]$sb.Append($ch); continue }
        if ($ch -eq "'") { $inS = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq '"') { $inD = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq '#' -and ($idx -eq 0 -or [char]::IsWhiteSpace($text[$idx - 1]))) {
            while ($idx -lt $len -and $text[$idx] -ne "`n") {
                [void]$sb.Append($text[$idx])
                $idx++
            }
            if ($idx -lt $len) { $idx-- }
            continue
        }

        $inOpaqueBrace = ($braceKinds.Count -gt 0 -and $braceKinds.Peek() -in @('hash', 'script'))

        if ($ch -eq '@' -and ($idx + 1) -lt $len -and $text[$idx + 1] -eq '{') {
            $braceKinds.Push('hash')
            [void]$sb.Append('@{')
            $idx++
            continue
        }
        if ($ch -eq '{') {
            if ($inOpaqueBrace) {
                $braceKinds.Push('script')
                [void]$sb.Append($ch)
                continue
            }
            $hdr = $sb.ToString().Trim()
            if ($hdr -match '(?is)^if\s*\((.+)\)$') {
                $cond = $Matches[1]
                [void]$sb.Clear()
                $braceKinds.Push('control')
                [void]$events.Add([pscustomobject]@{ kind = 'open'; block = 'if'; cond = $cond; sep = $pendingSep })
                $pendingSep = '{'
                continue
            }
            if ($hdr -match '(?is)^elseif\s*\((.+)\)$') {
                $cond = $Matches[1]
                [void]$sb.Clear()
                $braceKinds.Push('control')
                [void]$events.Add([pscustomobject]@{ kind = 'open'; block = 'elseif'; cond = $cond; sep = $pendingSep })
                $pendingSep = '{'
                continue
            }
            if ($hdr -match '(?i)^else$') {
                [void]$sb.Clear()
                $braceKinds.Push('control')
                [void]$events.Add([pscustomobject]@{ kind = 'open'; block = 'else'; cond = ''; sep = $pendingSep })
                $pendingSep = '{'
                continue
            }
            if ($hdr -eq '' -and $pendingSep -eq '||') {
                [void]$sb.Clear()
                $braceKinds.Push('control')
                [void]$events.Add([pscustomobject]@{ kind = 'open'; block = 'or'; cond = ''; sep = $pendingSep })
                $pendingSep = '{'
                continue
            }
            $braceKinds.Push('script')
            [void]$sb.Append($ch)
            continue
        }
        if ($ch -eq '}') {
            if ($braceKinds.Count -gt 0) {
                $top = $braceKinds.Pop()
                if ($top -eq 'control') {
                    $t = $sb.ToString()
                    [void]$sb.Clear()
                    if (-not [string]::IsNullOrWhiteSpace($t)) {
                        [void]$events.Add([pscustomobject]@{ kind = 'clause'; sep = $pendingSep; text = $t })
                    }
                    [void]$events.Add([pscustomobject]@{ kind = 'close' })
                    $pendingSep = '}'
                    continue
                }
            }
            [void]$sb.Append($ch)
            continue
        }
        if ($inOpaqueBrace) {
            [void]$sb.Append($ch)
            continue
        }
        if ($ch -eq ';' -or $ch -eq "`n") {
            $t = $sb.ToString()
            [void]$sb.Clear()
            if (-not [string]::IsNullOrWhiteSpace($t)) {
                [void]$events.Add([pscustomobject]@{ kind = 'clause'; sep = $pendingSep; text = $t })
            }
            $pendingSep = [string]$ch
            continue
        }
        if ($ch -eq '&' -and ($idx + 1) -lt $len -and $text[$idx + 1] -eq '&') {
            $t = $sb.ToString()
            [void]$sb.Clear()
            if (-not [string]::IsNullOrWhiteSpace($t)) {
                [void]$events.Add([pscustomobject]@{ kind = 'clause'; sep = $pendingSep; text = $t })
            }
            $pendingSep = '&&'
            $idx++
            continue
        }
        if ($ch -eq '|' -and ($idx + 1) -lt $len -and $text[$idx + 1] -eq '|') {
            $t = $sb.ToString()
            [void]$sb.Clear()
            if (-not [string]::IsNullOrWhiteSpace($t)) {
                [void]$events.Add([pscustomobject]@{ kind = 'clause'; sep = $pendingSep; text = $t })
            }
            $pendingSep = '||'
            $idx++
            continue
        }
        [void]$sb.Append($ch)
    }
    $tail = $sb.ToString()
    if (-not [string]::IsNullOrWhiteSpace($tail)) {
        [void]$events.Add([pscustomobject]@{ kind = 'clause'; sep = $pendingSep; text = $tail })
    }
    return $events
}

function New-ProgramSet($source = $null) {
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $source) {
        foreach ($p in $source) {
            if ($null -ne $p) { [void]$set.Add([string]$p) }
        }
    }
    return ,$set
}

function Get-ClauseUsedPrograms([string]$clauseText) {
    $used = New-ProgramSet
    foreach ($seg in (Split-UnquotedSegments $clauseText)) {
        if ([string]::IsNullOrWhiteSpace($seg)) { continue }
        $s = $seg.Trim().TrimStart('(', '{', ' ')
        if ($s -eq '') { continue }
        $tokens = @($s -split '\s+' | Where-Object { $_ -ne '' })
        if ($tokens.Count -eq 0) { continue }
        $i = 0
        while ($i -lt $tokens.Count -and ($tokens[$i] -match '^[A-Za-z_]\w*=' -or $prefixTokens -contains $tokens[$i])) { $i++ }
        if ($i -ge $tokens.Count) { continue }
        # Recognize PowerShell variable capture of an own-program call: $out = filedo ...
        if ($tokens[$i] -match '^\$[A-Za-z_]\w*$' -and ($i + 1) -lt $tokens.Count -and $tokens[$i + 1] -eq '=') {
            $rhsIdx = $i + 2
            while ($rhsIdx -lt $tokens.Count -and $prefixTokens -contains $tokens[$rhsIdx]) { $rhsIdx++ }
            if ($rhsIdx -lt $tokens.Count -and -not ($tokens[$rhsIdx].StartsWith("'") -or $tokens[$rhsIdx].StartsWith('"'))) {
                $rhsLeaf = ([IO.Path]::GetFileName($tokens[$rhsIdx].Trim('"', "'"))).ToLowerInvariant() -replace '\.exe$', ''
                if ($leafToProgram.ContainsKey($rhsLeaf)) { [void]$used.Add($leafToProgram[$rhsLeaf]) }
            }
            continue
        }
        $rawHead = $tokens[$i]
        if ($rawHead.StartsWith("'") -or $rawHead.StartsWith('"')) { continue }
        $head = $rawHead.Trim('"', "'")
        if ($head -eq '') { continue }
        $leaf = ([IO.Path]::GetFileName($head)).ToLowerInvariant() -replace '\.exe$', ''
        if ($leafToProgram.ContainsKey($leaf)) {
            [void]$used.Add($leafToProgram[$leaf])
        }
    }
    return ,$used
}

function Get-UnquotedComments([string]$text) {
    $comments = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($text -split "`r?`n")) {
        $inS = $false; $inD = $false; $esc = $false
        for ($idx = 0; $idx -lt $line.Length; $idx++) {
            $ch = $line[$idx]
            if ($inS) { if ($ch -eq "'") { $inS = $false }; continue }
            if ($inD) {
                if ($esc) { $esc = $false; continue }
                if ($ch -eq '\') { $esc = $true; continue }
                if ($ch -eq '"') { $inD = $false }
                continue
            }
            if ($ch -eq "'") { $inS = $true; continue }
            if ($ch -eq '"') { $inD = $true; continue }
            if ($ch -eq '#' -and ($idx -eq 0 -or [char]::IsWhiteSpace($line[$idx - 1]))) {
                $comments.Add($line.Substring($idx))
                break
            }
        }
    }
    return ($comments -join "`n")
}

function Find-ProfileRoot([string]$Start) {
    if ([string]::IsNullOrWhiteSpace($Start)) { return $null }
    try {
        $d = [IO.Path]::GetFullPath($Start)
        if ([IO.File]::Exists($d)) { $d = [IO.Path]::GetDirectoryName($d) } # native-guard: hook hot path, the wrapper costs about 21 ms per call
        while ($d) {
            if ([IO.File]::Exists((Join-Path $d '.sza-profile.json'))) { return $d } # native-guard: hook hot path, the wrapper costs about 21 ms per call
            $parent = [IO.Path]::GetDirectoryName($d)
            if (-not $parent -or $parent -eq $d) { break }
            $d = $parent
        }
    } catch { }
    return $null
}

# A program that was running before a switch was set keeps its old environment, and so does
# everything it starts: an empty process value falls back to the User-scope one.
# SZA_USER_ENV_FILE names a JSON object that stands in for User scope (tests never write it).
function Get-SwitchValue([string]$Name) {
    $value = [Environment]::GetEnvironmentVariable($Name)
    if (-not [string]::IsNullOrWhiteSpace($value)) { return $value.Trim() }
    try {
        $standIn = [Environment]::GetEnvironmentVariable('SZA_USER_ENV_FILE')
        if (-not $standIn) {
            $value = [Environment]::GetEnvironmentVariable($Name, 'User')
        } elseif ([IO.File]::Exists($standIn)) { # native-guard: hook hot path, the wrapper costs about 21 ms per call
            $prop = ((Read-HookUtf8 $standIn) | ConvertFrom-Json).PSObject.Properties[$Name]
            if ($prop) { $value = $prop.Value }
        }
    } catch { }
    return ([string]$value).Trim()
}

function Get-GuardState([string]$Cwd) {
    $state = @{ enabled = $false; pilot = $false }
    $noGuard = Get-SwitchValue 'SZA_NO_OWN_PROGRAMS_GUARD'
    if ($noGuard -in @('1', 'true', 'TRUE', 'on', 'ON', 'yes', 'YES')) { return $state }
    $guardEnv = (Get-SwitchValue 'SZA_OWN_PROGRAMS_GUARD').ToLowerInvariant()
    if ($guardEnv -in @('0', 'off', 'false', 'no')) { return $state }
    $envEnabled = ($guardEnv -in @('1', 'on', 'true', 'yes'))
    $state.enabled = $envEnabled
    $root = Find-ProfileRoot $Cwd
    if (-not $root) { return $state }
    try {
        $profilePath = Join-Path $root '.sza-profile.json'
        $prof = (Read-HookUtf8 $profilePath) | ConvertFrom-Json
        if ($null -ne $prof) {
            if (-not $envEnabled -and $null -ne $prof.PSObject.Properties['ownProgramsGuard']) {
                $state.enabled = ($prof.ownProgramsGuard -is [bool] -and $prof.ownProgramsGuard)
            }
            if ($state.enabled -and $null -ne $prof.PSObject.Properties['ownProgramsGuardPilot']) {
                $state.pilot = ($prof.ownProgramsGuardPilot -is [bool] -and $prof.ownProgramsGuardPilot)
            }
        }
    } catch { }
    return $state
}

function Test-GuardStageActive([string]$Stage, [bool]$PilotActive) {
    if ([string]::IsNullOrWhiteSpace($Stage) -or $Stage -eq 'enforced') { return $true }
    if ($Stage -eq 'pilot') { return $PilotActive }
    return $false
}

function Test-ExeOnPath([string]$Name) {
    $pathVar = [Environment]::GetEnvironmentVariable('PATH')
    if ([string]::IsNullOrWhiteSpace($pathVar)) { return $false }
    $exts = if ($env:OS -eq 'Windows_NT') { @('.exe', '.cmd', '.bat') } else { @('') }
    foreach ($dir in $pathVar.Split([IO.Path]::PathSeparator)) {
        $d = $dir.Trim().Trim('"')
        if (-not $d) { continue }
        foreach ($ext in $exts) {
            try {
                if ([IO.File]::Exists((Join-Path $d ($Name + $ext)))) { return $true } # native-guard: hook hot path, the wrapper costs about 21 ms per call
            } catch { }
        }
    }
    return $false
}

function Find-NearestFileUp([string]$Start, [string]$FileName) {
    if ([string]::IsNullOrWhiteSpace($Start) -or [string]::IsNullOrWhiteSpace($FileName)) { return $null }
    try {
        $d = [IO.Path]::GetFullPath($Start)
        if ([IO.File]::Exists($d)) { $d = [IO.Path]::GetDirectoryName($d) } # native-guard: hook hot path, the wrapper costs about 21 ms per call
        while ($d) {
            $candidate = Join-Path $d $FileName
            if ([IO.File]::Exists($candidate)) { return $candidate } # native-guard: hook hot path, the wrapper costs about 21 ms per call
            $parent = [IO.Path]::GetDirectoryName($d)
            if (-not $parent -or $parent -eq $d) { break }
            $d = $parent
        }
    } catch { }
    return $null
}

function Normalize-ConfigPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    try { return ([IO.Path]::GetFullPath($Path)).Replace('\', '/').TrimEnd('/') } catch { return $Path.Replace('\', '/').TrimEnd('/') }
}

function Test-McpConfigHasServer([string]$Path, [string]$ServerName, [string]$Cwd = '') {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return $false } # native-guard: hook hot path, the wrapper costs about 21 ms per call
    try {
        # Direct read only: never spawn filedo.exe from a PreToolUse refusal check.
        # native-guard: a PreToolUse refusal check never spawns filedo.exe (cost: filedo:FILEDO-1460)
        $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false))
        if ([string]::IsNullOrWhiteSpace($text) -or $text.IndexOf($ServerName, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
        # -AsHashtable handles case-variant keys in ~/.claude.json project maps.
        $doc = $text | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        if ($doc -isnot [Collections.IDictionary]) { return $false }
        if ($doc.ContainsKey('mcpServers') -and $doc['mcpServers'] -is [Collections.IDictionary]) {
            foreach ($k in $doc['mcpServers'].Keys) {
                if ([string]$k -ieq $ServerName -and $doc['mcpServers'][$k] -is [Collections.IDictionary]) { return $true }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($Cwd) -and $doc.ContainsKey('projects') -and $doc['projects'] -is [Collections.IDictionary]) {
            $normCwd = Normalize-ConfigPath $Cwd
            if ($normCwd) {
                foreach ($projKey in $doc['projects'].Keys) {
                    $normKey = ([string]$projKey).Replace('\', '/').TrimEnd('/')
                    if (-not $normKey) { continue }
                    if (-not ($normCwd.Equals($normKey, [StringComparison]::OrdinalIgnoreCase) -or $normCwd.StartsWith($normKey + '/', [StringComparison]::OrdinalIgnoreCase))) { continue }
                    $projVal = $doc['projects'][$projKey]
                    if ($projVal -is [Collections.IDictionary] -and $projVal.ContainsKey('mcpServers') -and $projVal['mcpServers'] -is [Collections.IDictionary]) {
                        foreach ($k in $projVal['mcpServers'].Keys) {
                            if ([string]$k -ieq $ServerName -and $projVal['mcpServers'][$k] -is [Collections.IDictionary]) { return $true }
                        }
                    }
                }
            }
        }
    } catch { }
    return $false
}

function Test-ProgramMcpAvailable([string]$Program, [string]$Cwd, [bool]$OnPath) {
    if ([string]::IsNullOrWhiteSpace($Program)) { return $false }
    $repoMcp = Find-NearestFileUp $Cwd '.mcp.json'
    if ($repoMcp -and (Test-McpConfigHasServer -Path $repoMcp -ServerName $Program)) {
        return $true
    }
    $override = [Environment]::GetEnvironmentVariable('SZA_MCP_CONFIG_FILE')
    if ($script:isAgy) {
        $agyCfg = if (-not [string]::IsNullOrWhiteSpace($override)) {
            $override
        } else {
            Join-Path ([Environment]::GetFolderPath('UserProfile')) '.gemini/antigravity/mcp_config.json'
        }
        return (Test-McpConfigHasServer -Path $agyCfg -ServerName $Program)
    }
    if ([Environment]::GetEnvironmentVariable('SZA_PQ_TRIAL_CONTEXT') -ceq '1') {
        return ($Program -ieq 'filedo' -and $OnPath)
    }
    $claudeCfg = if (-not [string]::IsNullOrWhiteSpace($override)) {
        $override
    } else {
        Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude.json'
    }
    return (Test-McpConfigHasServer -Path $claudeCfg -ServerName $Program -Cwd $Cwd)
}

function Extract-PwshCommandBody([string]$seg) {
    $m = [regex]::Match($seg, '(?i)(?:^|\s)-(?:command|c)\s+(?:"((?:[^"\\]|\\.)*)"|''([^'']*)''|(.+))$')
    if (-not $m.Success) { return $null }
    # After -File or a script path, -Command belongs to that script: its text may run on another
    # machine (windows-stage.ps1 run), so it is not read here.
    if ($seg.Substring(0, $m.Index) -match '(?i)(?:^|\s)-f(?:i|il|ile)?\s|\.ps1["'']?(?:\s|$)') { return $null }
    if ($m.Groups[1].Success) {
        return ($m.Groups[1].Value -replace '\\"', '"' -replace '\\\\', '\')
    }
    if ($m.Groups[2].Success) { return $m.Groups[2].Value }
    if ($m.Groups[3].Success) { return $m.Groups[3].Value }
    return $null
}

function Normalize-RrwTarget([string]$raw) {
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $t = $raw.Trim()
    if ($t -match '^Path\((.+)\)$' -or $t -match '^pathlib\.Path\((.+)\)$') {
        $t = $Matches[1].Trim()
    }
    if ($t -match '^[rRuU]?''([^'']+)''$') {
        $t = $Matches[1]
    } elseif ($t -match '^[rRuU]?"([^"]+)"$') {
        if ($Matches[1] -match '[\$`]') { return $null }
        $t = $Matches[1]
    } elseif ($t -match '^\$[A-Za-z_]\w*$') {
        return ('var:' + $t.ToLowerInvariant())
    } elseif ($t -match '^[A-Za-z_]\w*$') {
        return ('var:' + $t.ToLowerInvariant())
    } elseif ($t -match '[\*\?\[\]\(\)\$`]') {
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($t)) { return $null }
    if ($t -match '(?<![\w$])[A-Za-z]{2,}:(?!:)') { return $null }
    $t = $t.Replace('/', '\') -replace '^\.\\', ''
    return $t.ToLowerInvariant()
}

function Read-QuotedLiteral([string]$text, [int]$start, [bool]$isPython) {
    $len = $text.Length
    $pos = $start
    while ($pos -lt $len -and [char]::IsWhiteSpace($text[$pos])) { $pos++ }
    if ($pos -ge $len) { return $null }
    $rawPrefix = $false
    if ($isPython -and ($text[$pos] -in @('r', 'R', 'u', 'U')) -and ($pos + 1) -lt $len -and ($text[$pos + 1] -in @("'", '"'))) {
        $rawPrefix = ($text[$pos] -in @('r', 'R'))
        $pos++
    }
    if ($pos -ge $len) { return $null }
    $q = $text[$pos]
    if ($q -ne "'" -and $q -ne '"') { return $null }
    if ($isPython -and ($pos + 2) -lt $len -and $text[$pos + 1] -eq $q -and $text[$pos + 2] -eq $q) { return $null }
    $pos++
    $sb = New-Object System.Text.StringBuilder
    $hasDollar = $false
    $hasBacktick = $false
    $hasBackslash = $false
    while ($pos -lt $len) {
        $ch = $text[$pos]
        if ($isPython) {
            if ($ch -eq '\') {
                if ($pos + 1 -ge $len) { return $null }
                $nxt = $text[$pos + 1]
                if ($nxt -eq $q -and -not $rawPrefix) {
                    [void]$sb.Append($nxt)
                } else {
                    $hasBackslash = $true
                    [void]$sb.Append($ch)
                    [void]$sb.Append($nxt)
                }
                $pos += 2
                continue
            }
            if ($ch -eq $q) {
                return [pscustomobject]@{ value = $sb.ToString(); endPos = ($pos + 1); quote = $q; raw = $rawPrefix; hasDollar = $false; hasBacktick = $false; hasBackslash = $hasBackslash }
            }
            [void]$sb.Append($ch)
            $pos++
            continue
        }
        if ($q -eq "'") {
            if ($ch -eq "'" -and ($pos + 1) -lt $len -and $text[$pos + 1] -eq "'") {
                [void]$sb.Append("'")
                $pos += 2
                continue
            }
            if ($ch -eq "'") {
                return [pscustomobject]@{ value = $sb.ToString(); endPos = ($pos + 1); quote = $q; raw = $false; hasDollar = $false; hasBacktick = $false; hasBackslash = $false }
            }
            [void]$sb.Append($ch)
            $pos++
            continue
        }
        if ($ch -eq '`') {
            $hasBacktick = $true
            if ($pos + 1 -ge $len) { return $null }
            [void]$sb.Append($ch)
            [void]$sb.Append($text[$pos + 1])
            $pos += 2
            continue
        }
        if ($ch -eq '$') { $hasDollar = $true }
        if ($ch -eq '"') {
            return [pscustomobject]@{ value = $sb.ToString(); endPos = ($pos + 1); quote = $q; raw = $false; hasDollar = $hasDollar; hasBacktick = $hasBacktick; hasBackslash = $false }
        }
        [void]$sb.Append($ch)
        $pos++
    }
    return $null
}

function Split-CallArgs([string]$text, [int]$openParenIdx, [bool]$isPython) {
    $len = $text.Length
    if ($openParenIdx -lt 0 -or $openParenIdx -ge $len -or $text[$openParenIdx] -ne '(') { return $null }
    $args = New-Object System.Collections.Generic.List[string]
    $depth = 1
    $inS = $false; $inD = $false
    $start = $openParenIdx + 1
    for ($i = $start; $i -lt $len; $i++) {
        $ch = $text[$i]
        if ($inS) {
            if ($isPython -and $ch -eq '\') { $i++; continue }
            if (-not $isPython -and $ch -eq "'" -and ($i + 1) -lt $len -and $text[$i + 1] -eq "'") { $i++; continue }
            if ($ch -eq "'") { $inS = $false }
            continue
        }
        if ($inD) {
            if ($isPython -and $ch -eq '\') { $i++; continue }
            if (-not $isPython -and $ch -eq '`') { $i++; continue }
            if ($ch -eq '"') { $inD = $false }
            continue
        }
        if ($ch -eq "'") { $inS = $true; continue }
        if ($ch -eq '"') { $inD = $true; continue }
        if ($ch -in @('(', '[', '{')) { $depth++; continue }
        if ($ch -in @(')', ']', '}')) {
            $depth--
            if ($depth -eq 0) {
                if ($ch -ne ')') { return $null }
                $tail = $text.Substring($start, $i - $start).Trim()
                if ($tail -ne '' -or $args.Count -gt 0) { $args.Add($tail) }
                return [pscustomobject]@{ args = $args.ToArray(); endPos = ($i + 1) }
            }
            continue
        }
        if ($ch -eq ',' -and $depth -eq 1) {
            $args.Add($text.Substring($start, $i - $start).Trim())
            $start = $i + 1
        }
    }
    return $null
}

function Test-PlainLiteralPattern([string]$val) {
    if ([string]::IsNullOrEmpty($val)) { return $false }
    return ($val -notmatch '[.*+?^${}()|[\]\\]')
}

function Extract-PythonInlineCode([string]$seg) {
    $m = [regex]::Match($seg, '(?i)^\s*(?:[A-Za-z_]\w*=\S+\s+)*(?:(?:sudo|time|nice|command|env|builtin|exec|\\)\s+)*(?:\S*[\\/])?(?:python3?|py)(?:\.exe)?(?:\s+(?:-[BuEsSIOvqbd]|-3(?:\.\d+)?|-W\s*\S+|-X\s*\S+))*\s+-c\s+')
    if (-not $m.Success) { return $null }
    $pos = $m.Index + $m.Length
    if ($pos -ge $seg.Length) { return $null }
    $q = $seg[$pos]
    if ($q -eq "'") {
        $end = $seg.IndexOf("'", $pos + 1)
        if ($end -lt 0) { return $null }
        return $seg.Substring($pos + 1, $end - $pos - 1)
    }
    if ($q -eq '"') {
        $sb = New-Object System.Text.StringBuilder
        for ($i = $pos + 1; $i -lt $seg.Length; $i++) {
            $ch = $seg[$i]
            if ($ch -eq '\' -and ($i + 1) -lt $seg.Length -and ($seg[$i + 1] -in @('"', '\'))) {
                [void]$sb.Append($seg[$i + 1])
                $i++
                continue
            }
            if ($ch -eq '"') { return $sb.ToString() }
            [void]$sb.Append($ch)
        }
        return $null
    }
    return $null
}

function Split-UnquotedStatements([string]$text, [bool]$isPython) {
    $breaks = if ($isPython) { @(';', "`n") } else { @(';', "`n", '{', '}') }
    $sb = New-Object System.Text.StringBuilder
    $quote = $null
    for ($i = 0; $i -lt $text.Length; $i++) {
        $ch = [string]$text[$i]
        if ($quote) {
            [void]$sb.Append($ch)
            $escape = if ($isPython) { '\' } elseif ($quote -eq '"') { '`' } else { $null }
            if ($ch -eq $escape -and ($i + 1) -lt $text.Length) { $i++; [void]$sb.Append($text[$i]) }
            elseif ($ch -eq $quote) { $quote = $null }
            continue
        }
        if ($ch -eq "'" -or $ch -eq '"') { $quote = $ch }
        if ($breaks -contains $ch) { $sb.ToString().Trim(); [void]$sb.Clear(); continue }
        [void]$sb.Append($ch)
    }
    $sb.ToString().Trim()
}

# CANONR-0865: replace-text changes nothing but its pairs, so a script is refused only when what it writes back into a
# file it read is exactly that file's text with literal replacements. A splice, a concatenation, a trim or a slice
# passes. Statements run in order; a variable holds a file's text until any other assignment.
function Test-RrwPureWriteBack([string]$Code, [bool]$IsPython) {
    $reads = New-Object System.Collections.Generic.List[string]
    $c = $Code
    # Drop the replacements themselves (their literals are already proven by the caller).
    for ($n = 0; $n -lt 200; $n++) {
        $m = [regex]::Match($c, $(if ($IsPython) { '\.replace\s*\(' } else { '(?i)\.Replace\s*\(' }))
        if (-not $m.Success) { break }
        $parsed = Split-CallArgs $c ($m.Index + $m.Length - 1) $IsPython
        if ($null -eq $parsed) { return $false }
        $c = $c.Remove($m.Index, $parsed.endPos - $m.Index)
    }
    for ($n = 0; $n -lt 200; $n++) {
        if ($IsPython) {
            $m = [regex]::Match($c, '\bre\.sub\s*\(')
            if (-not $m.Success) { break }
            $parsed = Split-CallArgs $c ($m.Index + $m.Length - 1) $true
            if ($null -eq $parsed -or $parsed.args.Count -ne 3) { return $false }
            $c = $c.Remove($m.Index, $parsed.endPos - $m.Index).Insert($m.Index, $parsed.args[2])
        } else {
            $m = [regex]::Match($c, '(?i)-(?:i|c)?replace\s+')
            if (-not $m.Success) { break }
            $a1 = Read-QuotedLiteral $c ($m.Index + $m.Length) $false
            if ($null -eq $a1) { return $false }
            $comma = $c.IndexOf(',', $a1.endPos)
            if ($comma -lt 0) { return $false }
            $a2 = Read-QuotedLiteral $c ($comma + 1) $false
            if ($null -eq $a2) { return $false }
            $c = $c.Remove($m.Index, $a2.endPos - $m.Index)
        }
    }
    # Every read becomes a token that remembers which file it came from.
    $callRead = if ($IsPython) { '\b(?:(?:io|codecs)\.)?open\s*\(' } else { '(?i)(?:\[System\.IO\.File\]|\[IO\.File\]|\bFile)::ReadAllText\s*\(' }
    $from = 0
    for ($n = 0; $n -lt 200; $n++) {
        $m = ([regex]$callRead).Match($c, $from)
        if (-not $m.Success) { break }
        $parsed = Split-CallArgs $c ($m.Index + $m.Length - 1) $IsPython
        if ($null -eq $parsed -or $parsed.args.Count -lt 1) { return $false }
        $end = $parsed.endPos
        if ($IsPython) {
            $tail = [regex]::Match($c.Substring($end), '^\s*\.read\s*\(\s*\)')
            if (-not $tail.Success) { $from = $end; continue }
            $end += $tail.Length
        }
        $token = "__SZAR$($reads.Count)__"
        $reads.Add([string](Normalize-RrwTarget $parsed.args[0]))
        $c = $c.Remove($m.Index, $end - $m.Index).Insert($m.Index, $token)
    }
    $pathRead = if ($IsPython) {
        '((?:pathlib\.)?Path\s*\([^)]*\)|\b[A-Za-z_]\w*)\.read_text\s*\([^)]*\)'
    } else {
        '(?i)(?<![\w-])(?:get-content|gc)(?:\s+-(?:Raw|NoNewline))*(?:\s+-(?:Literal)?Path)?\s+("[^"]*"|''[^'']*''|(?!-)[^\s|;)\]}]+)(?:\s+-(?:Raw|NoNewline))*'
    }
    for ($n = 0; $n -lt 200; $n++) {
        $m = [regex]::Match($c, $pathRead)
        if (-not $m.Success) { break }
        $token = "__SZAR$($reads.Count)__"
        $reads.Add([string](Normalize-RrwTarget $m.Groups[1].Value))
        $c = $c.Remove($m.Index, $m.Length).Insert($m.Index, $token)
    }

    $vars = @{}
    $handles = @{}
    $writes = 0
    $name = if ($IsPython) { '[A-Za-z_]\w*' } else { '\$\w+' }
    $textOf = {
        param([string]$expr)
        $e = $expr.Trim()
        while ($e -match '^\((.*)\)$') { $e = $Matches[1].Trim() }
        if ($e -match '^__SZAR(\d+)__$') { return $reads[[int]$Matches[1]] }
        if ($e -match "^$name$") { return $vars[$e] }
        if ($IsPython -and $e -match '^([A-Za-z_]\w*)\.read\s*\(\s*\)$' -and $handles.ContainsKey($Matches[1])) {
            $reads.Add($handles[$Matches[1]])
            return $handles[$Matches[1]]
        }
        return $null
    }
    foreach ($raw in (Split-UnquotedStatements $c $IsPython)) {
        $s = $raw
        if ($s -eq '') { continue }
        # Grouping parentheses only: a call's own are preceded by its name.
        do { $before = $s; $s = $s -replace "(?<![\w\]])\(\s*(__SZAR\d+__|$name)\s*\)", '$1' } while ($s -ne $before)
        if ($IsPython -and $s -match '^with\s+(?:(?:io|codecs)\.)?open\s*\(') {
            $parsed = Split-CallArgs $s $s.IndexOf('(') $true
            if ($null -eq $parsed -or $parsed.args.Count -lt 1) { return $false }
            $as = [regex]::Match($s.Substring($parsed.endPos), '^\s*as\s+([A-Za-z_]\w*)\s*:\s*')
            if (-not $as.Success) { return $false }
            $handles[$as.Groups[1].Value] = [string](Normalize-RrwTarget $parsed.args[0])
            $s = $s.Substring($parsed.endPos + $as.Length)
        }
        $target = $null
        $value = $null
        if ($IsPython) {
            $w = [regex]::Match($s, '\bopen\s*\(')
            $parsed = if ($w.Success) { Split-CallArgs $s ($w.Index + $w.Length - 1) $true } else { $null }
            if ($null -ne $parsed -and $s.Substring($parsed.endPos) -match '^\s*\.write\s*\(') {
                $target = [string](Normalize-RrwTarget $parsed.args[0])
                $call = Split-CallArgs $s $s.IndexOf('(', $parsed.endPos) $true
                if ($null -eq $call -or $call.args.Count -lt 1) { return $false }
                $value = $call.args[0]
            } else {
                $w = [regex]::Match($s, '((?:pathlib\.)?Path\s*\([^)]*\)|\b[A-Za-z_]\w*)\.(write_text|write)\s*\(')
                if ($w.Success) {
                    $receiver = $w.Groups[1].Value
                    $target = if ($handles.ContainsKey($receiver)) { $handles[$receiver] } else { [string](Normalize-RrwTarget $receiver) }
                    $call = Split-CallArgs $s ($w.Index + $w.Length - 1) $true
                    if ($null -eq $call -or $call.args.Count -lt 1) { return $false }
                    $value = $call.args[0]
                }
            }
        } else {
            $w = [regex]::Match($s, '(?i)::WriteAllText\s*\(')
            if ($w.Success) {
                $call = Split-CallArgs $s ($w.Index + $w.Length - 1) $false
                if ($null -eq $call -or $call.args.Count -ne 2) { return $false }
                $target = [string](Normalize-RrwTarget $call.args[0])
                $value = $call.args[1]
            } elseif ($s -match '(?i)^(?:(?<piped>.*)\|\s*)?set-content(?![\w-])(?<rest>[^|]*)') {
                $piped = [string]$Matches['piped']
                $words = @([regex]::Matches([string]$Matches['rest'], '"[^"]*"|''[^'']*''|\([^)]*\)|[^\s]+') | ForEach-Object Value)
                $positional = New-Object System.Collections.Generic.List[string]
                for ($i = 0; $i -lt $words.Count; $i++) {
                    if ($words[$i] -match '(?i)^-value$' -and ($i + 1) -lt $words.Count) { $value = $words[++$i] }
                    elseif ($words[$i] -notmatch '^-') { $positional.Add($words[$i]) }
                }
                if ($positional.Count -eq 0) { continue }
                $target = [string](Normalize-RrwTarget $positional[0])
                if ($piped) { $value = $piped } elseif ($null -eq $value -and $positional.Count -gt 1) { $value = $positional[1] }
            }
        }
        if ($target -and $reads.Contains($target)) {
            if ((& $textOf ([string]$value)) -ne $target) { return $false }
            $writes++
            continue
        }
        $assign = if ($IsPython) { '^([A-Za-z_]\w*)\s*([-+*]?=)(?!=)\s*(.*)$' } else { '^(?:\[[\w.\[\]]+\]\s*)?(\$\w+)\s*([-+*]?=)\s*(.*)$' }
        if ($s -match $assign) {
            $var = $Matches[1]; $op = $Matches[2]; $expr = $Matches[3]
            $vars[$var] = if ($op -eq '=') { & $textOf $expr } else { $null }
        }
    }
    return ($writes -gt 0)
}

function Get-ReadReplaceWritePsMatch([string[]]$Clauses, [string]$GlobalExcludeRx) {
    if ($null -eq $Clauses -or $Clauses.Count -eq 0) { return $null }
    $joined = ($Clauses -join "`n")
    if ($joined -notmatch '(?i)(?:\bget-content\b|\bgc\b|readalltext)') { return $null }
    if ($joined -notmatch '(?i)(?:\bset-content\b|writealltext)') { return $null }
    if ($joined -notmatch '(?i)(?:-(?:i|c)?replace\b|\.replace\s*\()') { return $null }
    if ($GlobalExcludeRx -and ($joined -match $GlobalExcludeRx)) { return $null }
    $unquotedJoined = Remove-QuotedStrings $joined
    # Allow pipelines/loops/transforms that filedo replace-text does not reproduce identically.
    if ($unquotedJoined -match '(?i)\b(?:foreach-object|foreach|where-object|where|select-object|select|sort-object|sort|group-object|measure-object|add-content|out-file)\b') { return $null }
    if ($unquotedJoined -match '(?i)-(?:TotalCount|First|Tail|ReadCount|Stream|Wait|Filter|Include|Exclude|Encoding|AsByteStream|Append|WhatIf|Confirm|PassThru)\b') { return $null }

    $readTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $writeTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $writeHead = 'set-content'

    # Collect ReadAllText targets (single-arg only; 2-arg explicit encoding passes).
    foreach ($rm in [regex]::Matches($joined, '(?i)(?:\[System\.IO\.File\]|\[IO\.File\]|\bFile)::ReadAllText\s*\(')) {
        $parsed = Split-CallArgs $joined ($rm.Index + $rm.Length - 1) $false
        if ($null -eq $parsed -or $parsed.args.Count -ne 1) { return $null }
        $t = Normalize-RrwTarget $parsed.args[0]
        if (-not $t) { return $null }
        [void]$readTargets.Add($t)
    }

    # Collect WriteAllText targets (2-arg only; 3-arg explicit encoding passes).
    foreach ($wm in [regex]::Matches($joined, '(?i)(?:\[System\.IO\.File\]|\[IO\.File\]|\bFile)::WriteAllText\s*\(')) {
        $parsed = Split-CallArgs $joined ($wm.Index + $wm.Length - 1) $false
        if ($null -eq $parsed -or $parsed.args.Count -ne 2) { return $null }
        $t = Normalize-RrwTarget $parsed.args[0]
        if (-not $t) { return $null }
        [void]$writeTargets.Add($t)
        $writeHead = 'writealltext'
    }

    # Collect Get-Content / gc targets.
    foreach ($gm in [regex]::Matches($joined, '(?i)(?:^|[;\n(]\s*|\|\s*)(?:get-content|gc)\s+(?:-(?:Raw|NoNewline)\s+)*(?:-(?:Literal)?Path\s+)?(?:"[^"]+"|''[^'']+''|[^-\s|;)\]]+)')) {
        $argM = [regex]::Match($gm.Value, '(?i)(?:get-content|gc)\s+(?:-(?:Raw|NoNewline)\s+)*(?:-(?:Literal)?Path\s+)?(.+)$')
        if (-not $argM.Success) { continue }
        $t = Normalize-RrwTarget $argM.Groups[1].Value
        if (-not $t) { return $null }
        [void]$readTargets.Add($t)
    }

    # Collect Set-Content targets.
    foreach ($sm in [regex]::Matches($joined, '(?i)(?:^|[;\n(]\s*|\|\s*)set-content\s+(?:-(?:NoNewline|Force)\s+)*(?:-(?:Literal)?Path\s+)?(?:"[^"]+"|''[^'']+''|[^-\s|;)\]]+)')) {
        $argM = [regex]::Match($sm.Value, '(?i)set-content\s+(?:-(?:NoNewline|Force)\s+)*(?:-(?:Literal)?Path\s+)?(.+)$')
        if (-not $argM.Success) { continue }
        $t = Normalize-RrwTarget $argM.Groups[1].Value
        if (-not $t) { return $null }
        [void]$writeTargets.Add($t)
        $writeHead = 'set-content'
    }

    if ($readTargets.Count -eq 0 -or $writeTargets.Count -eq 0) { return $null }
    $sameTarget = $false
    foreach ($rt in $readTargets) {
        if ($writeTargets.Contains($rt)) { $sameTarget = $true; break }
    }
    if (-not $sameTarget) { return $null }

    # Every replacement in the script must be proven-equal literal replacement.
    $replaceCount = 0
    $hasCaseInsensitive = $false

    foreach ($dm in [regex]::Matches($joined, '(?i)\.Replace\s*\(')) {
        $parsed = Split-CallArgs $joined ($dm.Index + $dm.Length - 1) $false
        if ($null -eq $parsed -or $parsed.args.Count -ne 2) { return $null }
        $a1 = Read-QuotedLiteral $parsed.args[0] 0 $false
        $a2 = Read-QuotedLiteral $parsed.args[1] 0 $false
        if ($null -eq $a1 -or $null -eq $a2) { return $null }
        if ($a1.hasDollar -or $a1.hasBacktick -or $a2.hasDollar -or $a2.hasBacktick) { return $null }
        if ($a1.endPos -ne $parsed.args[0].Length -or $a2.endPos -ne $parsed.args[1].Length) { return $null }
        if ([string]::IsNullOrEmpty($a1.value)) { return $null }
        $replaceCount++
    }

    foreach ($opm in [regex]::Matches($joined, '(?i)-(?:(i)|(c))?replace\s+')) {
        $isCaseSensitive = $opm.Groups[2].Success
        $pos = $opm.Index + $opm.Length
        $a1 = Read-QuotedLiteral $joined $pos $false
        if ($null -eq $a1 -or $a1.hasDollar -or $a1.hasBacktick) { return $null }
        $cpos = $a1.endPos
        while ($cpos -lt $joined.Length -and [char]::IsWhiteSpace($joined[$cpos])) { $cpos++ }
        if ($cpos -ge $joined.Length -or $joined[$cpos] -ne ',') { return $null }
        $a2 = Read-QuotedLiteral $joined ($cpos + 1) $false
        if ($null -eq $a2 -or $a2.hasDollar -or $a2.hasBacktick) { return $null }
        if (-not (Test-PlainLiteralPattern $a1.value)) { return $null }
        if (-not $isCaseSensitive -and ($a1.value -match '\p{L}')) { $hasCaseInsensitive = $true }
        $replaceCount++
    }

    if ($replaceCount -eq 0) { return $null }
    if (-not (Test-RrwPureWriteBack $joined $false)) { return $null }
    return [pscustomobject]@{
        head    = $writeHead
        variant = $(if ($hasCaseInsensitive) { 'caseInsensitive' } else { 'literal' })
    }
}

function Get-ReadReplaceWritePyMatch([string]$Code, [string]$Head, [string]$GlobalExcludeRx) {
    if ([string]::IsNullOrWhiteSpace($Code)) { return $null }
    if ($Code -notmatch '(?i)(?:\.replace\s*\(|\bre\.sub\s*\()') { return $null }
    if ($Code -notmatch '(?i)(?:write_text\s*\(|\.write\s*\()') { return $null }
    if ($Code -notmatch '(?i)(?:read_text\s*\(|\.read\s*\()') { return $null }
    if ($GlobalExcludeRx -and ($Code -match $GlobalExcludeRx)) { return $null }
    $unquotedCode = Remove-QuotedStrings $Code
    # Allow loops, multi-file walks, stdin/stdout, callbacks, compiled regexes, and subn.
    if ($unquotedCode -match '(?i)\b(?:for|while|lambda|sys\.stdin|sys\.stdout|glob|rglob|os\.walk|re\.compile|re\.subn)\b') { return $null }
    if ($unquotedCode -match '(?i)\bnewline\s*=') { return $null }

    $readTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $writeTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    # Check each `with open(...) as fh:` block slice so reused handle names (e.g. `as f:` twice) do not collide.
    $withMatches = [regex]::Matches($Code, '\bwith\s+open\s*\(')
    for ($wi = 0; $wi -lt $withMatches.Count; $wi++) {
        $wm = $withMatches[$wi]
        $parsed = Split-CallArgs $Code ($wm.Index + $wm.Length - 1) $true
        if ($null -eq $parsed -or $parsed.args.Count -lt 1) { return $null }
        $blockEnd = if (($wi + 1) -lt $withMatches.Count) { $withMatches[$wi + 1].Index } else { $Code.Length }
        $tail = $Code.Substring($parsed.endPos, $blockEnd - $parsed.endPos)
        if ($tail -notmatch '^\s*as\s+([A-Za-z_]\w*)\b') { return $null }
        $handle = $Matches[1]
        $mode = 'r'
        if ($parsed.args.Count -gt 1) {
            foreach ($arg in $parsed.args[1..($parsed.args.Count - 1)]) {
                if ($arg -match '^\s*encoding\s*=\s*(.+)$') {
                    $encLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                    if ($null -eq $encLit -or $encLit.value.ToLowerInvariant() -notin @('utf-8', 'utf8', 'utf-8-sig')) { return $null }
                } elseif ($arg -match '^\s*mode\s*=\s*(.+)$') {
                    $mLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                    if ($null -eq $mLit) { return $null }
                    $mode = $mLit.value
                } elseif ($arg -match '^\s*[''"]' -and $arg -notmatch '=') {
                    $mLit = Read-QuotedLiteral $arg 0 $true
                    if ($null -eq $mLit) { return $null }
                    $mode = $mLit.value
                }
            }
        }
        if ($mode -match '[bax+]') { return $null }
        $t = Normalize-RrwTarget $parsed.args[0]
        if (-not $t) { return $null }
        if ($tail -match ("\b" + [regex]::Escape($handle) + "\.read\s*\(\s*\)")) {
            if ($mode -eq 'r') { [void]$readTargets.Add($t) } else { return $null }
        }
        if ($tail -match ("\b" + [regex]::Escape($handle) + "\.write\s*\(")) {
            if ($mode -eq 'w') { [void]$writeTargets.Add($t) } else { return $null }
        }
    }

    # Check direct Path/var .read_text(...) and .write_text(...)
    foreach ($rm in [regex]::Matches($Code, '(?:pathlib\.)?Path\s*\([^)]+\)\.read_text\s*\(|\b([A-Za-z_]\w*)\.read_text\s*\(')) {
        $parenIdx = $Code.IndexOf('(', $rm.Index + $rm.Value.LastIndexOf('read_text'))
        $parsed = Split-CallArgs $Code $parenIdx $true
        if ($null -eq $parsed) { return $null }
        foreach ($arg in $parsed.args) {
            if ($arg -match '^\s*encoding\s*=\s*(.+)$') {
                $encLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                if ($null -eq $encLit -or $encLit.value.ToLowerInvariant() -notin @('utf-8', 'utf8', 'utf-8-sig')) { return $null }
            } else {
                return $null
            }
        }
        $prefix = $rm.Value -replace '\.read_text\s*\($', ''
        $t = Normalize-RrwTarget $prefix
        if (-not $t) { return $null }
        [void]$readTargets.Add($t)
    }

    foreach ($wm in [regex]::Matches($Code, '(?:pathlib\.)?Path\s*\([^)]+\)\.write_text\s*\(|\b([A-Za-z_]\w*)\.write_text\s*\(')) {
        $parenIdx = $Code.IndexOf('(', $wm.Index + $wm.Value.LastIndexOf('write_text'))
        $parsed = Split-CallArgs $Code $parenIdx $true
        if ($null -eq $parsed -or $parsed.args.Count -lt 1) { return $null }
        if ($parsed.args.Count -gt 1) {
            foreach ($arg in $parsed.args[1..($parsed.args.Count - 1)]) {
                if ($arg -match '^\s*encoding\s*=\s*(.+)$') {
                    $encLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                    if ($null -eq $encLit -or $encLit.value.ToLowerInvariant() -notin @('utf-8', 'utf8', 'utf-8-sig')) { return $null }
                } else {
                    return $null
                }
            }
        }
        $prefix = $wm.Value -replace '\.write_text\s*\($', ''
        $t = Normalize-RrwTarget $prefix
        if (-not $t) { return $null }
        [void]$writeTargets.Add($t)
    }

    # Check open(...).read(...) and open(...).write(...)
    foreach ($om in [regex]::Matches($Code, '\bopen\s*\(')) {
        $parsed = Split-CallArgs $Code ($om.Index + $om.Length - 1) $true
        if ($null -eq $parsed -or $parsed.args.Count -lt 1) { return $null }
        $tail = $Code.Substring($parsed.endPos)
        if ($tail -notmatch '^\s*\.(read|write)\s*\(') { continue }
        $op = $Matches[1]
        $opParenIdx = $parsed.endPos + $tail.IndexOf('(')
        $opArgs = Split-CallArgs $Code $opParenIdx $true
        if ($null -eq $opArgs) { return $null }
        if ($op -eq 'read' -and $opArgs.args.Count -ne 0) { return $null }
        if ($op -eq 'write' -and $opArgs.args.Count -ne 1) { return $null }
        $mode = 'r'
        if ($parsed.args.Count -gt 1) {
            foreach ($arg in $parsed.args[1..($parsed.args.Count - 1)]) {
                if ($arg -match '^\s*encoding\s*=\s*(.+)$') {
                    $encLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                    if ($null -eq $encLit -or $encLit.value.ToLowerInvariant() -notin @('utf-8', 'utf8', 'utf-8-sig')) { return $null }
                } elseif ($arg -match '^\s*mode\s*=\s*(.+)$') {
                    $mLit = Read-QuotedLiteral $Matches[1].Trim() 0 $true
                    if ($null -eq $mLit) { return $null }
                    $mode = $mLit.value
                } elseif ($arg -match '^\s*[''"]' -and $arg -notmatch '=') {
                    $mLit = Read-QuotedLiteral $arg 0 $true
                    if ($null -eq $mLit) { return $null }
                    $mode = $mLit.value
                }
            }
        }
        if ($mode -match '[bax+]') { return $null }
        $t = Normalize-RrwTarget $parsed.args[0]
        if (-not $t) { return $null }
        if ($op -eq 'read' -and $mode -eq 'r') { [void]$readTargets.Add($t) }
        elseif ($op -eq 'write' -and $mode -eq 'w') { [void]$writeTargets.Add($t) }
        else { return $null }
    }

    if ($readTargets.Count -eq 0 -or $writeTargets.Count -eq 0) { return $null }
    $sameTarget = $false
    foreach ($rt in $readTargets) {
        if ($writeTargets.Contains($rt)) { $sameTarget = $true; break }
    }
    if (-not $sameTarget) { return $null }

    # Every .replace / re.sub call must be a proven-equal global literal replacement.
    $replaceCount = 0
    foreach ($dm in [regex]::Matches($Code, '\.replace\s*\(')) {
        $parsed = Split-CallArgs $Code ($dm.Index + $dm.Length - 1) $true
        if ($null -eq $parsed -or $parsed.args.Count -ne 2) { return $null }
        $a1 = Read-QuotedLiteral $parsed.args[0] 0 $true
        $a2 = Read-QuotedLiteral $parsed.args[1] 0 $true
        if ($null -eq $a1 -or $null -eq $a2) { return $null }
        if ($a1.endPos -ne $parsed.args[0].Length -or $a2.endPos -ne $parsed.args[1].Length) { return $null }
        if ([string]::IsNullOrEmpty($a1.value)) { return $null }
        $replaceCount++
    }

    foreach ($rm in [regex]::Matches($Code, '\bre\.sub\s*\(')) {
        $parsed = Split-CallArgs $Code ($rm.Index + $rm.Length - 1) $true
        if ($null -eq $parsed -or $parsed.args.Count -ne 3) { return $null }
        $a1 = Read-QuotedLiteral $parsed.args[0] 0 $true
        $a2 = Read-QuotedLiteral $parsed.args[1] 0 $true
        if ($null -eq $a1 -or $null -eq $a2) { return $null }
        if ($a1.endPos -ne $parsed.args[0].Length -or $a2.endPos -ne $parsed.args[1].Length) { return $null }
        if ($a1.hasBackslash -or $a2.hasBackslash) { return $null }
        if (-not (Test-PlainLiteralPattern $a1.value)) { return $null }
        if ([string]::IsNullOrWhiteSpace($parsed.args[2])) { return $null }
        $replaceCount++
    }

    if ($replaceCount -eq 0) { return $null }
    if (-not (Test-RrwPureWriteBack $Code $true)) { return $null }
    return [pscustomobject]@{ head = $Head; variant = 'literal' }
}

function Split-UnquotedPipes([string]$text) {
    $parts = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    $len = $text.Length
    for ($i = 0; $i -lt $len; $i++) {
        $ch = $text[$i]
        if ($inS) {
            if ($ch -eq "'") { $inS = $false }
            [void]$sb.Append($ch)
            continue
        }
        if ($inD) {
            if ($ch -eq '`' -and ($i + 1) -lt $len) {
                [void]$sb.Append($ch)
                [void]$sb.Append($text[$i + 1])
                $i++
                continue
            }
            if ($ch -eq '"') { $inD = $false }
            [void]$sb.Append($ch)
            continue
        }
        if ($ch -eq "'") { $inS = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq '"') { $inD = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq '|') {
            if (($i + 1) -lt $len -and $text[$i + 1] -eq '|') {
                [void]$sb.Append('||')
                $i++
                continue
            }
            [void]$parts.Add($sb.ToString())
            [void]$sb.Clear()
            continue
        }
        [void]$sb.Append($ch)
    }
    [void]$parts.Add($sb.ToString())
    return $parts.ToArray()
}

# A shell command that only reads or searches files (CANONR-1422). Judged on the first pipeline stage: a
# downstream filter (git log | grep x) is not a read. Anything doubtful returns $false (false-deny averse).
function Test-ShellRead([string]$Clause, [string]$Leaf) {
    $stages = @(Split-UnquotedPipes $Clause.Trim())
    $first = $stages[0].Trim().TrimStart('(', '{', ' ') -replace '^(?:(?:sudo|command|time)\s+|[A-Za-z_]\w*=[^\s$()]*\s+)*', ''
    $tokens = @([regex]::Matches($first, '(?:"[^"]*"|''[^'']*''|[^\s"''])+') | ForEach-Object { $_.Value })
    if ($tokens.Count -eq 0) { return $false }
    if ((($tokens[0] -split '[\\/]')[-1].ToLowerInvariant() -replace '\.exe$', '') -ne $Leaf) { return $false }

    # A later stage that feeds a program or a file keeps the pipeline; a viewer or line filter does not.
    for ($n = 1; $n -lt $stages.Count; $n++) {
        $st = Remove-QuotedStrings ($stages[$n] -replace '2>(?:&1|\s*\S+)?', ' ')
        if ($st -notmatch '^\s*(?:grep|egrep|fgrep|rg|head|tail|select-string|sls|select-object|select|sed\s+-n)(?:\s|$)') { return $false }
        if ($st -match '[<>]') { return $false }
        if ($st -cmatch '(?:^|\s)(?:-[A-Za-z]*q[A-Za-z]*|--quiet|--silent|-Quiet)(?:\s|$)') { return $false }
    }
    if ($Leaf -in @('get-content', 'gc') -and ($stages.Count -lt 2 -or ($stages[1..($stages.Count - 1)] -join '|') -notmatch '(?i)(?:^|\|)\s*(?:grep|rg|select-string|sls)\b')) { return $false }

    $words = New-Object System.Collections.Generic.List[string]
    for ($n = 1; $n -lt $tokens.Count; $n++) {
        $t = $tokens[$n]
        if ($t -match '^2>') { if ($t -eq '2>') { $n++ }; continue }
        if ((Remove-QuotedStrings $t) -match '[<>]') { return $false }
        $words.Add($t)
    }

    $valueLetters = ''
    $valueLong = @()
    switch -regex ($Leaf) {
        '^(?:grep|egrep|fgrep)$' { $valueLetters = 'efABCmdD'; $valueLong = @('--regexp', '--file', '--max-count', '--context', '--after-context', '--before-context') }
        '^rg$' { $valueLetters = 'efABCmgtTMjdEr'; $valueLong = @('--regexp', '--file', '--glob', '--iglob', '--type', '--type-not', '--max-count', '--max-depth', '--context', '--after-context', '--before-context', '--sort', '--sortr', '--encoding', '--max-columns', '--threads') }
        '^(?:head|tail)$' { $valueLetters = 'nc'; $valueLong = @('--lines', '--bytes') }
        '^sed$' { $valueLetters = 'ef'; $valueLong = @('--expression', '--file') }
    }

    $positional = New-Object System.Collections.Generic.List[string]
    $scripts = New-Object System.Collections.Generic.List[string]
    $flags = New-Object System.Collections.Generic.List[string]
    $named = @{}
    $patternGiven = $false
    $literalRest = $false
    $psStyle = ($Leaf -in @('get-content', 'gc', 'select-string', 'sls', 'cat'))
    for ($n = 0; $n -lt $words.Count; $n++) {
        $w = $words[$n]
        if ($literalRest) { $positional.Add($w); continue }
        if ($w -eq '--') { $literalRest = $true; continue }
        if ($Leaf -eq 'findstr') {
            if ($w -match '^/') { $flags.Add($w.ToLowerInvariant()); if ($w -match '^(?i)/[cg]:') { $patternGiven = $true } } else { $positional.Add($w) }
            continue
        }
        if ($w.Length -lt 2 -or $w[0] -ne '-') { $positional.Add($w); continue }
        if ($psStyle -and $w -match '^(?i)-(Path|LiteralPath|Pattern|TotalCount|Head|First|Tail|Last|Encoding|ErrorAction|EA|Context)$') {
            $name = $Matches[1].ToLowerInvariant()
            if (($n + 1) -lt $words.Count) { $named[$name] = $words[++$n] }
            continue
        }
        $flags.Add($w)
        $takes = $false
        if ($valueLetters -and $w -cmatch '^-([A-Za-z]+)$') {
            $cluster = $Matches[1]
            $at = $cluster.IndexOfAny($valueLetters.ToCharArray())
            if ($at -ge 0) {
                $letter = [string]$cluster[$at]
                if ($letter -cin @('e', 'f')) { $patternGiven = $true }
                $takes = ($at -eq $cluster.Length - 1)
                if ($takes -and $letter -ceq 'e' -and ($n + 1) -lt $words.Count) { $scripts.Add($words[$n + 1]) }
            }
        }
        elseif ($w -match '^--(?:regexp|file|expression)(?:=|$)') { $patternGiven = $true; $takes = ($w -notmatch '=') }
        elseif ($valueLong -ccontains $w) { $takes = $true }
        if ($takes) { $n++ }
    }

    $recursive = $false
    $files = @($positional)
    switch -regex ($Leaf) {
        '^(?:grep|egrep|fgrep|rg)$' {
            foreach ($f in $flags) {
                if ($f -cmatch '^(?:--quiet|--silent|--help|--version|--files|--type-list|--replace.*|-V)$') { return $false }
                if ($f -cmatch '^-[A-Za-z]*q[A-Za-z]*$') { return $false }
                if ($Leaf -eq 'rg' -and $f -cmatch '^-(?:h|r.*)$') { return $false }
                if ($f -cmatch '^(?:-[A-Za-z]*[rR][A-Za-z]*|--recursive|--dereference-recursive)$') { $recursive = $true }
            }
            if ($Leaf -eq 'rg') { $recursive = $true }
            if (-not $patternGiven) {
                if ($files.Count -eq 0) { return $false }
                $files = @($files | Select-Object -Skip 1)
            }
        }
        '^findstr$' {
            $recursive = ($flags -contains '/s')
            if (-not $patternGiven) {
                if ($files.Count -eq 0) { return $false }
                $files = @($files | Select-Object -Skip 1)
            }
        }
        '^(?:select-string|sls)$' {
            if (@($flags | Where-Object { $_ -match '^(?i)-(?:Quiet|InputObject)$' }).Count) { return $false }
            if (-not $named.ContainsKey('pattern')) { $files = @($files | Select-Object -Skip 1) }
        }
        '^sed$' {
            if (-not @($flags | Where-Object { $_ -cmatch '^(?:-[nEr]*n[nEr]*|--quiet|--silent)$' }).Count) { return $false }
            if (@($flags | Where-Object { $_ -cmatch '^(?:-[A-Za-z]*i.*|--in-place.*)$' }).Count) { return $false }
            if (-not $patternGiven) {
                if ($files.Count -eq 0) { return $false }
                $scripts.Add($files[0])
                $files = @($files | Select-Object -Skip 1)
            }
            $addr = '(?:\d+|\$|/(?:\\.|[^/])*/)'
            $print = "$addr(?:\s*,\s*$addr)?\s*p"
            if ($scripts.Count -eq 0) { return $false }
            foreach ($sc in $scripts) { if ($sc.Trim('"', "'") -notmatch "^\s*$print(?:\s*;\s*$print)*\s*;?\s*$") { return $false } }
        }
        '^tail$' { if (@($flags | Where-Object { $_ -cmatch '^(?:-[A-Za-z0-9]*[fF]|--follow.*|--pid.*|--retry)$' }).Count) { return $false } }
        '^(?:cat|get-content|gc)$' {
            if (@($flags | Where-Object { $_ -cmatch '^(?:-[AvetET]+|--show.*)$' }).Count) { return $false }
            if (@($flags | Where-Object { $_ -match '^(?i)-(?:Wait|AsByteStream|Stream|Delimiter|ReadCount)' }).Count) { return $false }
        }
    }
    foreach ($k in @('path', 'literalpath')) { if ($named.ContainsKey($k)) { $files += $named[$k] } }

    # Computed names and MSYS virtual paths have no literal FileDO equivalent.
    foreach ($f in $files) {
        if ($f -eq '-') { return $false }
        if ($f -notmatch "^'" -and $f -match '[$`]') { return $false }
        if ($f.Trim('"', "'") -match '^/(?:tmp|proc|dev)(?:/|$)') { return $false }
    }
    return ($files.Count -gt 0 -or $recursive)
}

function Test-SingleDirLeafGlob([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return $false }
    if ($RawPath -match '[\[\]{}]' -or $RawPath -match '\*\*') { return $false }
    if ($RawPath -match '::' -or $RawPath -match '(?<![\w$])[A-Za-z]{2,}:') { return $false }
    if ($RawPath -match '(?i)^/(?:proc|dev|sys)(?![\w-])') { return $false }
    if ($RawPath -match '\s$' -or $RawPath -match '(?<=[A-Za-z0-9_])\.+$') { return $false }
    $lastSep = $RawPath.LastIndexOfAny([char[]]@('/', '\'))
    if ($lastSep -ge 0) {
        $dirPart = $RawPath.Substring(0, $lastSep)
        $leafPart = $RawPath.Substring($lastSep + 1)
    } else {
        $dirPart = ''
        $leafPart = $RawPath
    }
    if ([string]::IsNullOrEmpty($leafPart)) { return $false }
    if ($leafPart -notmatch '[*?]') { return $false }
    if ($dirPart -match '[*?]') { return $false }
    if ($leafPart -match ':') { return $false }
    if ($dirPart -match ':' -and $dirPart -notmatch '^[A-Za-z]:(?:$|[/\\][^:]*$)') { return $false }
    return $true
}

function Get-PipedGciMatch([string]$Clause) {
    if ([string]::IsNullOrWhiteSpace($Clause)) { return $null }
    $trimmed = $Clause.Trim()
    if ($trimmed -notmatch '(?i)^(?:Get-ChildItem|gci)(?:\s|$)') { return $null }
    $stages = @(Split-UnquotedPipes $trimmed)
    if ($stages.Count -lt 2) { return $null }
    if ($stages[1].Trim() -match '(?i)^(?:Measure-Object|measure)(?:\s|$)') { return $null }

    $excl = [pscustomobject]@{ action = 'exclude' }
    $allowedProps = @('name', 'fullname', 'length', 'lastwritetime', 'lastwritetimeutc')
    $sortMap = @{
        'lastwritetime'    = 'mtime'
        'lastwritetimeutc' = 'mtime'
        'name'             = 'name'
        'length'           = 'size'
    }

    # Helper to unwrap matching outer single or double quotes.
    $unquote = {
        param([string]$tok)
        if ($tok.Length -ge 2 -and (($tok[0] -eq '"' -and $tok[-1] -eq '"') -or ($tok[0] -eq "'" -and $tok[-1] -eq "'"))) {
            return $tok.Substring(1, $tok.Length - 2)
        }
        return $tok
    }

    # Parse stage 0 (Get-ChildItem / gci).
    $s0 = $stages[0].Trim()
    if ($s0 -match '\$\(') { return $excl }
    $rest0 = ($s0 -replace '(?i)^(?:Get-ChildItem|gci)', '').Trim()
    $t0 = @([regex]::Matches($rest0, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })
    $recurse = $false
    $isFile = $false
    $isDir = $false
    $depth = $null
    $hasFilter = $false
    $hasLeafGlob = $false
    $pathCount = 0
    $i = 0
    while ($i -lt $t0.Count) {
        $tok = $t0[$i]
        $low = $tok.ToLowerInvariant()
        if ($low -eq '-recurse') { $recurse = $true; $i++; continue }
        if ($low -eq '-file') { $isFile = $true; $i++; continue }
        if ($low -in @('-directory', '-dir')) { $isDir = $true; $i++; continue }
        if ($low -eq '-depth') {
            if (($i + 1) -ge $t0.Count) { return $excl }
            $dv = & $unquote $t0[$i + 1]
            if ($dv -notmatch '^\d+$') { return $excl }
            $depth = [int]$dv
            $i += 2
            continue
        }
        if ($low -in @('-path', '-literalpath')) {
            if (($i + 1) -ge $t0.Count) { return $excl }
            $pval = $t0[$i + 1]
            $i += 2
            $isQuoted = ($pval.Length -ge 2 -and ($pval[0] -in @('"', "'")))
            $rawP = & $unquote $pval
            if (-not $isQuoted -and $rawP -match '[,$~<>]') { return $excl }
            if ($isQuoted -and $pval[0] -eq '"' -and $rawP -match '\$') { return $excl }
            if ($rawP -match '[\[\]{}]') { return $excl }
            if ($rawP -match '[*?]') {
                if ($low -eq '-literalpath') { return $excl }
                if (-not (Test-SingleDirLeafGlob $rawP)) { return $excl }
                $hasLeafGlob = $true
            } else {
                if ($rawP -match '::' -or $rawP -match '(?<![\w$])[A-Za-z]{2,}:') { return $excl }
                if ($rawP -match '(?i)^/(?:proc|dev|sys)(?![\w-])') { return $excl }
                if ($rawP -match '[^./\\\s"'']\.(?:[A-Za-z0-9]{1,8})?$') { return $excl }
                if ($rawP -match '\s$') { return $excl }
            }
            $pathCount++
            if ($pathCount -gt 1) { return $excl }
            continue
        }
        if ($low -eq '-filter') {
            if (($i + 1) -ge $t0.Count) { return $excl }
            $hasFilter = $true
            $i += 2
            continue
        }
        if ($low -match '^2>(?:\$null|/dev/null)$') { $i++; continue }
        if ($low -eq '2>' -and ($i + 1) -lt $t0.Count -and $t0[$i + 1].ToLowerInvariant() -in @('$null', '/dev/null')) {
            $i += 2
            continue
        }
        if ($tok -match '[<>]') { return $excl }
        if ($tok.StartsWith('-')) { return $excl }
        # Positional path operand.
        $isQuoted = ($tok.Length -ge 2 -and ($tok[0] -in @('"', "'")))
        $rawP = & $unquote $tok
        if (-not $isQuoted -and $rawP -match '[,$~]') { return $excl }
        if ($isQuoted -and $tok[0] -eq '"' -and $rawP -match '\$') { return $excl }
        if ($rawP -match '[\[\]{}]') { return $excl }
        if ($rawP -match '[*?]') {
            if (-not (Test-SingleDirLeafGlob $rawP)) { return $excl }
            $hasLeafGlob = $true
        } else {
            if ($rawP -match '::' -or $rawP -match '(?<![\w$])[A-Za-z]{2,}:') { return $excl }
            if ($rawP -match '(?i)^/(?:proc|dev|sys)(?![\w-])') { return $excl }
            if ($rawP -match '[^./\\\s"'']\.(?:[A-Za-z0-9]{1,8})?$') { return $excl }
            if ($rawP -match '\s$') { return $excl }
        }
        $pathCount++
        if ($pathCount -gt 1) { return $excl }
        $i++
    }
    if ($isFile -and $isDir) { return $excl }
    if ($hasLeafGlob -and ($recurse -or ($null -ne $depth) -or $hasFilter)) { return $excl }
    $type = if ($isFile) { 'file' } elseif ($isDir) { 'dir' } else { 'all' }

    # Parse stages 1..N-1 in strict monotonic order:
    # 0 = Sort-Object, 1 = Select-Object, 2 = Format-Table, 3 = Out-String
    $order = -1
    $sortField = $null
    $sortDesc = $false
    $hasSelect = $false
    $hasLimit = $false
    $limitVal = $null

    for ($si = 1; $si -lt $stages.Count; $si++) {
        $st = $stages[$si].Trim()
        if ($st -eq '') { return $excl }
        if ($st -match '[<>]') { return $excl }
        if ($st -match '\$\(') { return $excl }
        $mHead = [regex]::Match($st, '^(?<cmd>\S+)(?<rest>.*)$')
        if (-not $mHead.Success) { return $excl }
        $cmd = $mHead.Groups['cmd'].Value.ToLowerInvariant()
        $rest = $mHead.Groups['rest'].Value.Trim()
        $toks = @([regex]::Matches($rest, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })

        if ($cmd -in @('sort-object', 'sort')) {
            if ($order -ge 0) { return $excl }
            if ($rest -match '[{}]') { return $excl }
            $order = 0
            $sortPropCount = 0
            $ti = 0
            while ($ti -lt $toks.Count) {
                $tk = $toks[$ti]
                $tl = $tk.ToLowerInvariant()
                if ($tl -in @('-descending', '-desc')) { $sortDesc = $true; $ti++; continue }
                if ($tl -in @('-ascending', '-asc')) { $sortDesc = $false; $ti++; continue }
                if ($tl -eq '-property') { $ti++; continue }
                if ($tk.StartsWith('-')) { return $excl }
                $parts = @($tk.Split(',') | ForEach-Object { (& $unquote $_.Trim()).ToLowerInvariant() })
                foreach ($pp in $parts) {
                    if ($pp -eq '' -or -not $sortMap.ContainsKey($pp)) { return $excl }
                    $sortPropCount++
                    if ($sortPropCount -gt 1) { return $excl }
                    $sortField = $sortMap[$pp]
                }
                $ti++
            }
            if ($sortPropCount -ne 1) { return $excl }
            continue
        }
        if ($cmd -in @('select-object', 'select')) {
            if ($order -ge 1) { return $excl }
            if ($rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
            $order = 1
            $hasSelect = $true
            $propCount = 0
            $ti = 0
            while ($ti -lt $toks.Count) {
                $tk = $toks[$ti]
                $tl = $tk.ToLowerInvariant()
                if ($tl -eq '-first') {
                    if (($ti + 1) -ge $toks.Count) { return $excl }
                    $lv = & $unquote $toks[$ti + 1]
                    if ($lv -notmatch '^[1-9]\d*$') { return $excl }
                    $hasLimit = $true
                    $limitVal = [int]$lv
                    $ti += 2
                    continue
                }
                if ($tl -in @('-expandproperty', '-expand')) {
                    if (($ti + 1) -ge $toks.Count) { return $excl }
                    $ep = (& $unquote $toks[$ti + 1]).ToLowerInvariant()
                    if ($allowedProps -notcontains $ep) { return $excl }
                    $propCount++
                    $ti += 2
                    continue
                }
                if ($tl -eq '-property') { $ti++; continue }
                if ($tk.StartsWith('-')) { return $excl }
                $parts = @($tk.Split(','))
                foreach ($rawPart in $parts) {
                    $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                    if ($pp -eq '') {
                        if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }
                        return $excl
                    }
                    if ($allowedProps -notcontains $pp) { return $excl }
                    $propCount++
                }
                $ti++
            }
            if (-not $hasLimit -and $propCount -eq 0) { return $excl }
            continue
        }
        if ($cmd -in @('format-table', 'ft')) {
            if ($order -lt 0 -or $order -ge 2) { return $excl }
            if ($rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
            $order = 2
            $ti = 0
            while ($ti -lt $toks.Count) {
                $tk = $toks[$ti]
                $tl = $tk.ToLowerInvariant()
                if ($tl -in @('-autosize', '-auto', '-wrap', '-hidetableheaders', '-force', '-property')) { $ti++; continue }
                if ($tk.StartsWith('-')) { return $excl }
                $parts = @($tk.Split(','))
                foreach ($rawPart in $parts) {
                    $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                    if ($pp -eq '') {
                        if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }
                        return $excl
                    }
                    if ($allowedProps -notcontains $pp) { return $excl }
                }
                $ti++
            }
            continue
        }
        if ($cmd -eq 'out-string') {
            if ($order -lt 0 -or $order -ge 3) { return $excl }
            $order = 3
            $ti = 0
            while ($ti -lt $toks.Count) {
                $tk = $toks[$ti]
                $tl = $tk.ToLowerInvariant()
                if ($tl -in @('-stream', '-nonewline')) { $ti++; continue }
                if ($tl -eq '-width') {
                    if (($ti + 1) -ge $toks.Count) { return $excl }
                    $wv = & $unquote $toks[$ti + 1]
                    if ($wv -notmatch '^[1-9]\d*$') { return $excl }
                    $ti += 2
                    continue
                }
                return $excl
            }
            continue
        }
        return $excl
    }

    if (-not ($hasSelect -or ($sortField -eq 'mtime'))) { return $excl }

    $cliParts = [System.Collections.Generic.List[string]]::new()
    $mcpParts = [System.Collections.Generic.List[string]]::new()
    $cliParts.Add('filedo list <dir>')
    $mcpParts.Add('path=<dir>')

    if ($hasLeafGlob) {
        $cliParts.Add('--depth 1')
        $cliParts.Add('--name "<leaf-glob>"')
        $mcpParts.Add('depth=1')
        $mcpParts.Add('name=["<leaf-glob>"]')
    } else {
        if ($hasFilter) {
            $cliParts.Add('--name <glob>')
            $mcpParts.Add('name=[<glob>]')
        }
        if ($null -ne $depth) {
            $fdDepth = $depth + 1
            $cliParts.Add("--depth $fdDepth")
            $mcpParts.Add("depth=$fdDepth")
        } elseif (-not $recurse) {
            $cliParts.Add('--depth 1')
            $mcpParts.Add('depth=1')
        }
    }
    $cliParts.Add("--type $type")
    $mcpParts.Add("type=`"$type`"")
    if ($sortField) {
        $dirFlag = if ($sortDesc) { '--desc' } else { '--asc' }
        $dirMcp = if ($sortDesc) { 'desc=true' } else { 'asc=true' }
        $cliParts.Add("--sort $sortField $dirFlag")
        $mcpParts.Add("sort=`"$sortField`", $dirMcp")
    }
    if ($hasLimit) {
        $cliParts.Add("--limit $limitVal")
        $mcpParts.Add("limit=$limitVal")
    }
    $cliParts.Add('--json')

    return [pscustomobject]@{
        action    = 'match'
        guardHint = ($cliParts -join ' ')
        mcpHint   = "filedo MCP list($($mcpParts -join ', '))"
    }
}

function Get-ItemMetaMatch([string]$Clause) {
    if ([string]::IsNullOrWhiteSpace($Clause)) { return $null }
    $trimmed = $Clause.Trim()
    $excl = [pscustomobject]@{ action = 'exclude' }
    $unquoted = Remove-QuotedStrings $trimmed
    if ($unquoted -match '(?i)\b(?:for|foreach|while|do|until|switch|foreach-object|where-object|where|select-string|sls|set-itemproperty|sp|set-item|remove-item|copy-item|move-item|rename-item)\b') { return $excl }
    if ($unquoted -match '[{}]') { return $excl }
    if ($unquoted -match '(?<![=!<>])=(?!=)') { return $excl }
    if ($trimmed -match '\$\(') { return $excl }

    $unquote = {
        param([string]$tok)
        if ($tok.Length -ge 2 -and (($tok[0] -eq '"' -and $tok[-1] -eq '"') -or ($tok[0] -eq "'" -and $tok[-1] -eq "'"))) {
            return $tok.Substring(1, $tok.Length - 2)
        }
        return $tok
    }

    $parseSingleGetItem = {
        param([string]$callText)
        if ($callText -notmatch '(?i)^Get-Item\s+(.+)$') { return $null }
        $rest = $Matches[1].Trim()
        $toks = @([regex]::Matches($rest, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })
        $pathCount = 0
        $isDriveRoot = $false
        $idx = 0
        while ($idx -lt $toks.Count) {
            $tok = $toks[$idx]
            $low = $tok.ToLowerInvariant()
            if ($low -in @('-path', '-literalpath')) {
                if (($idx + 1) -ge $toks.Count) { return $null }
                $pval = $toks[$idx + 1]
                $idx += 2
            } elseif ($low -in @('-erroraction', '-ea')) {
                if (($idx + 1) -ge $toks.Count) { return $null }
                $ev = (& $unquote $toks[$idx + 1]).ToLowerInvariant()
                if ($ev -notin @('silentlycontinue', 'ignore', 'stop', 'continue')) { return $null }
                $idx += 2
                continue
            } elseif ($low -match '^2>(?:\$null|/dev/null)$') {
                $idx++
                continue
            } elseif ($low -eq '2>' -and ($idx + 1) -lt $toks.Count -and $toks[$idx + 1].ToLowerInvariant() -in @('$null', '/dev/null')) {
                $idx += 2
                continue
            } elseif ($tok -match '[<>]' -or $tok.StartsWith('-')) {
                return $null
            } else {
                $pval = $tok
                $idx++
            }
            $isQuoted = ($pval.Length -ge 2 -and ($pval[0] -in @('"', "'")))
            $rawP = & $unquote $pval
            if ([string]::IsNullOrEmpty($rawP)) { return $null }
            if (-not $isQuoted -and ($rawP -match '[,$~<>|;&()]' -or $rawP.StartsWith('~'))) { return $null }
            if ($isQuoted -and $pval[0] -eq '"' -and $rawP -match '[$`]') { return $null }
            if ($rawP -match '[*?\[\]{}]') { return $null }
            if ($rawP -match '::' -or $rawP -match '(?<![\w$])[A-Za-z]{2,}:') { return $null }
            if ($rawP -match '(?i)^/(?:proc|dev|sys)(?![\w-])') { return $null }
            if ($rawP -match '\s$' -or $rawP -match '(?<=[A-Za-z0-9_])\.+$') { return $null }
            $isDriveRoot = ($rawP -match '^[A-Za-z]:[\\/]?$')
            $pathCount++
            if ($pathCount -gt 1) { return $null }
        }
        if ($pathCount -ne 1) { return $null }
        return [pscustomobject]@{ isDriveRoot = $isDriveRoot }
    }

    $testOutStringStage = {
        param([string[]]$toks)
        $ti = 0
        while ($ti -lt $toks.Count) {
            $tk = $toks[$ti]
            $tl = $tk.ToLowerInvariant()
            if ($tl -in @('-stream', '-nonewline')) { $ti++; continue }
            if ($tl -eq '-width') {
                if (($ti + 1) -ge $toks.Count) { return $false }
                $wv = & $unquote $toks[$ti + 1]
                if ($wv -notmatch '^[1-9]\d*$') { return $false }
                $ti += 2
                continue
            }
            return $false
        }
        return $true
    }

    $stages = @(Split-UnquotedPipes $trimmed)
    $s0 = $stages[0].Trim()

    if ($s0.StartsWith('(')) {
        if ($s0 -notmatch '^\((?<inner>[^()]+)\)\.(?<prop>[A-Za-z][A-Za-z0-9_.]*)$') { return $excl }
        $parsed = & $parseSingleGetItem $Matches['inner'].Trim()
        if ($null -eq $parsed) { return $excl }
        $prop = $Matches['prop'].ToLowerInvariant()
        $allowedScalarProps = @('length', 'lastwritetime', 'lastwritetimeutc', 'creationtime', 'creationtimeutc', 'versioninfo', 'versioninfo.fileversion', 'versioninfo.productversion', 'psdrive.free')
        if ($allowedScalarProps -notcontains $prop) { return $excl }
        if ($stages.Count -gt 1) {
            if ($prop -eq 'versioninfo') {
                $verProps = @('fileversion', 'productversion')
                $order = -1
                for ($si = 1; $si -lt $stages.Count; $si++) {
                    $st = $stages[$si].Trim()
                    if ($st -eq '' -or $st -match '[<>]' -or $st -match '\$\(') { return $excl }
                    $mHead = [regex]::Match($st, '^(?<cmd>\S+)(?<rest>.*)$')
                    if (-not $mHead.Success) { return $excl }
                    $cmd = $mHead.Groups['cmd'].Value.ToLowerInvariant()
                    $rest = $mHead.Groups['rest'].Value.Trim()
                    $toks = @([regex]::Matches($rest, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })
                    if ($cmd -in @('select-object', 'select')) {
                        if ($order -ge 0 -or $rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
                        $order = 0
                        $propCount = 0
                        $ti = 0
                        while ($ti -lt $toks.Count) {
                            $tk = $toks[$ti]; $tl = $tk.ToLowerInvariant()
                            if ($tl -in @('-expandproperty', '-expand')) {
                                if (($ti + 1) -ge $toks.Count) { return $excl }
                                $ep = (& $unquote $toks[$ti + 1]).ToLowerInvariant()
                                if ($verProps -notcontains $ep) { return $excl }
                                $propCount++; $ti += 2; continue
                            }
                            if ($tl -eq '-property') { $ti++; continue }
                            if ($tk.StartsWith('-')) { return $excl }
                            $parts = @($tk.Split(','))
                            foreach ($rawPart in $parts) {
                                $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                                if ($pp -eq '') { if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }; return $excl }
                                if ($verProps -notcontains $pp) { return $excl }
                                $propCount++
                            }
                            $ti++
                        }
                        if ($propCount -eq 0) { return $excl }
                        continue
                    }
                    if ($cmd -in @('format-list', 'fl', 'format-table', 'ft')) {
                        if ($order -ge 1 -or $rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
                        $order = 1
                        $ti = 0
                        while ($ti -lt $toks.Count) {
                            $tk = $toks[$ti]; $tl = $tk.ToLowerInvariant()
                            if ($tl -in @('-autosize', '-auto', '-wrap', '-hidetableheaders', '-force', '-property')) { $ti++; continue }
                            if ($tk.StartsWith('-')) { return $excl }
                            $parts = @($tk.Split(','))
                            foreach ($rawPart in $parts) {
                                $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                                if ($pp -eq '') { if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }; return $excl }
                                if ($verProps -notcontains $pp) { return $excl }
                            }
                            $ti++
                        }
                        continue
                    }
                    if ($cmd -eq 'out-string') {
                        if ($order -ge 2) { return $excl }
                        $order = 2
                        if (-not (& $testOutStringStage $toks)) { return $excl }
                        continue
                    }
                    return $excl
                }
            } else {
                $order = -1
                for ($si = 1; $si -lt $stages.Count; $si++) {
                    $st = $stages[$si].Trim()
                    if ($st -eq '' -or $st -match '[<>]' -or $st -match '\$\(') { return $excl }
                    $mHead = [regex]::Match($st, '^(?<cmd>\S+)(?<rest>.*)$')
                    if (-not $mHead.Success) { return $excl }
                    $cmd = $mHead.Groups['cmd'].Value.ToLowerInvariant()
                    $rest = $mHead.Groups['rest'].Value.Trim()
                    $toks = @([regex]::Matches($rest, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })
                    if ($cmd -eq 'out-string' -and $order -lt 0) {
                        $order = 0
                        if (-not (& $testOutStringStage $toks)) { return $excl }
                        continue
                    }
                    return $excl
                }
            }
        }
        $mHint = if ($parsed.isDriveRoot -or $prop -eq 'psdrive.free') { '' } else { 'filedo MCP file_info(path=<path>)' }
        return [pscustomobject]@{
            action    = 'match'
            guardHint = 'filedo <path> info --json'
            mcpHint   = $mHint
        }
    }

    if ($s0 -match '(?i)^Get-Item(?:\s|$)') {
        $parsed = & $parseSingleGetItem $s0
        if ($null -eq $parsed) { return $excl }
        $allowedItemProps = @('name', 'fullname', 'length', 'lastwritetime', 'lastwritetimeutc', 'creationtime', 'creationtimeutc', 'versioninfo')
        $order = -1
        for ($si = 1; $si -lt $stages.Count; $si++) {
            $st = $stages[$si].Trim()
            if ($st -eq '' -or $st -match '[<>]' -or $st -match '\$\(') { return $excl }
            $mHead = [regex]::Match($st, '^(?<cmd>\S+)(?<rest>.*)$')
            if (-not $mHead.Success) { return $excl }
            $cmd = $mHead.Groups['cmd'].Value.ToLowerInvariant()
            $rest = $mHead.Groups['rest'].Value.Trim()
            $toks = @([regex]::Matches($rest, '"[^"]*"|''[^'']*''|\S+') | ForEach-Object { $_.Value })
            if ($cmd -in @('select-object', 'select')) {
                if ($order -ge 0 -or $rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
                $order = 0
                $propCount = 0
                $ti = 0
                while ($ti -lt $toks.Count) {
                    $tk = $toks[$ti]; $tl = $tk.ToLowerInvariant()
                    if ($tl -in @('-expandproperty', '-expand')) {
                        if (($ti + 1) -ge $toks.Count) { return $excl }
                        $ep = (& $unquote $toks[$ti + 1]).ToLowerInvariant()
                        if ($allowedItemProps -notcontains $ep) { return $excl }
                        $propCount++; $ti += 2; continue
                    }
                    if ($tl -eq '-property') { $ti++; continue }
                    if ($tk.StartsWith('-')) { return $excl }
                    $parts = @($tk.Split(','))
                    foreach ($rawPart in $parts) {
                        $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                        if ($pp -eq '') { if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }; return $excl }
                        if ($allowedItemProps -notcontains $pp) { return $excl }
                        $propCount++
                    }
                    $ti++
                }
                if ($propCount -eq 0) { return $excl }
                continue
            }
            if ($cmd -in @('format-list', 'fl', 'format-table', 'ft')) {
                if ($order -ge 1 -or $rest -match '[{}*]' -or $rest -match '@\{') { return $excl }
                $order = 1
                $ti = 0
                while ($ti -lt $toks.Count) {
                    $tk = $toks[$ti]; $tl = $tk.ToLowerInvariant()
                    if ($tl -in @('-autosize', '-auto', '-wrap', '-hidetableheaders', '-force', '-property')) { $ti++; continue }
                    if ($tk.StartsWith('-')) { return $excl }
                    $parts = @($tk.Split(','))
                    foreach ($rawPart in $parts) {
                        $pp = (& $unquote $rawPart.Trim()).ToLowerInvariant()
                        if ($pp -eq '') { if ($parts.Count -gt 1 -and $rawPart -eq '') { continue }; return $excl }
                        if ($allowedItemProps -notcontains $pp) { return $excl }
                    }
                    $ti++
                }
                continue
            }
            if ($cmd -eq 'out-string') {
                if ($order -ge 2) { return $excl }
                $order = 2
                if (-not (& $testOutStringStage $toks)) { return $excl }
                continue
            }
            return $excl
        }
        $mHint = if ($parsed.isDriveRoot) { '' } else { 'filedo MCP file_info(path=<path>)' }
        return [pscustomobject]@{
            action    = 'match'
            guardHint = 'filedo <path> info --json'
            mcpHint   = $mHint
        }
    }

    return $excl
}

try {
    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { Allow }
    $payload = $raw | ConvertFrom-Json
    $script:isAgy = ($null -ne $payload) -and ($null -ne $payload.PSObject.Properties['toolCall'])
    if ($script:isAgy) {
        $in = $payload.toolCall.args
        $cmd = if ($null -ne $in -and $null -ne $in.PSObject.Properties['CommandLine']) { [string]$in.CommandLine } else { '' }
        $cwd = if ($null -ne $in -and $null -ne $in.PSObject.Properties['Cwd'] -and $in.Cwd) { [string]$in.Cwd }
               elseif ($null -ne $payload.PSObject.Properties['cwd'] -and $payload.cwd) { [string]$payload.cwd }
               elseif ($null -ne $payload.PSObject.Properties['workspacePaths'] -and @($payload.workspacePaths).Count -gt 0) { [string]@($payload.workspacePaths)[0] }
               elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR }
               elseif ($env:SZA_PROJECT_ROOT) { $env:SZA_PROJECT_ROOT }
               else { (Get-Location).Path }
    } else {
        $cmd = if ($null -ne $payload -and $null -ne $payload.PSObject.Properties['tool_input'] -and $null -ne $payload.tool_input -and $null -ne $payload.tool_input.PSObject.Properties['command']) { [string]$payload.tool_input.command } else { '' }
        $cwd = if ($null -ne $payload -and $null -ne $payload.PSObject.Properties['cwd'] -and $payload.cwd) { [string]$payload.cwd }
               elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR }
               elseif ($env:SZA_PROJECT_ROOT) { $env:SZA_PROJECT_ROOT }
               else { (Get-Location).Path }
    }
} catch {
    Allow
}

if ([string]::IsNullOrWhiteSpace($cmd)) { Allow }

$guardState = Get-GuardState $cwd
$guardActive = [bool]$guardState.enabled
$pilotActive = [bool]$guardState.pilot
$nudgeOff = ($env:SZA_NO_OWN_PROGRAMS_NUDGE -in @('1', 'true', 'TRUE', 'on', 'ON'))
if (-not $guardActive -and $nudgeOff) { Allow }

$familiesPath = if (-not [string]::IsNullOrWhiteSpace($env:SZA_OWN_PROGRAMS_FAMILIES)) {
    $env:SZA_OWN_PROGRAMS_FAMILIES
} else {
    Join-Path (Split-Path -Parent $PSScriptRoot) 'tools/own-programs-families.json'
}
if (-not [IO.File]::Exists($familiesPath)) { Allow } # native-guard: hook hot path, the wrapper costs about 21 ms per call
try {
    $familySpec = (Read-HookUtf8 $familiesPath) | ConvertFrom-Json -Depth 12
} catch {
    Allow
}
if ($null -eq $familySpec -or $null -eq $familySpec.families) { Allow }

$leafToProgram = @{}
if ($null -ne $familySpec.programs) {
    foreach ($p in $familySpec.programs.PSObject.Properties) {
        $progId = [string]$p.Name
        foreach ($lv in @($p.Value.leaves)) {
            $k = ([string]$lv).ToLowerInvariant()
            if ($k) { $leafToProgram[$k] = $progId }
        }
    }
}

$uiSkipHeads = @($familySpec.uiSkipHeads | ForEach-Object { ([string]$_).ToLowerInvariant() })
$families = @($familySpec.families)
$globalGuardExcludeRx = if ($null -ne $familySpec.PSObject.Properties['guardExcludeRegex'] -and $familySpec.guardExcludeRegex) { [string]$familySpec.guardExcludeRegex } else { '' }
$fallbackRx = if ($null -ne $familySpec.PSObject.Properties['fallbackReasonPattern'] -and $familySpec.fallbackReasonPattern) { [string]$familySpec.fallbackReasonPattern } else { '' }

$scanned = Remove-HeredocBodies $cmd
$prefixTokens = @('sudo', 'time', 'nice', 'command', 'env', 'builtin', 'exec', '\')

$hasFallbackSignal = (
    (([string]$env:SZA_OWN_PROGRAMS_FALLBACK).Trim() -in @('1', 'true', 'on', 'no-command', 'refused', 'not-running')) -or
    ($scanned -match '(?im)(?:^|[;\s&|])(?:\$env:)?SZA_OWN_PROGRAMS_FALLBACK\s*=\s*[''"]?(?:no-command|refused|not-running)[''"]?(?:\s|;|$)') -or
    ($fallbackRx -and ((Get-UnquotedComments $scanned) -match $fallbackRx))
)

$hitsByProgram = [ordered]@{}
$guardHits = [System.Collections.Generic.List[object]]::new()
$seenGuardKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Add-FamilyHit($fam, $covered = $null) {
    $hint = if ($null -ne $fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
    if ([string]::IsNullOrWhiteSpace($hint)) { return }
    $prog = if ($null -ne $fam.PSObject.Properties['program'] -and $fam.program) { [string]$fam.program } else { 'filedo' }
    if ($null -ne $covered -and $covered.Contains($prog)) { return }
    if (-not $hitsByProgram.Contains($prog)) {
        $hitsByProgram[$prog] = [System.Collections.Generic.List[string]]::new()
    }
    if (-not $hitsByProgram[$prog].Contains($hint)) {
        $hitsByProgram[$prog].Add($hint)
    }
}

function Add-GuardHit([string]$prog, [string]$head, [string]$gHint, [string]$mHint = '', $covered = $null) {
    if ([string]::IsNullOrWhiteSpace($gHint)) { return }
    if ($null -ne $covered -and $covered.Contains($prog)) { return }
    $key = "$prog|$head|$gHint|$mHint"
    if ($seenGuardKeys.Add($key)) {
        $guardHits.Add([pscustomobject]@{ program = $prog; head = $head; hint = $gHint; mcpHint = $mHint })
    }
}

$units = New-Object System.Collections.Generic.Queue[object]
$units.Enqueue([pscustomobject]@{ text = $scanned; inherited = (New-ProgramSet) })
$seenUnits = 0

$rrwSkipHeads = @('ssh', 'scp', 'sftp', 'adb', 'wsb', 'fms-agent', 'enter-pssession', 'new-pssession', 'invoke-command', 'icm', 'python', 'python3', 'py', 'node', 'perl', 'sed', 'rg', 'grep', 'egrep', 'fgrep', 'git', 'echo', 'printf', 'write-host', 'write-output', 'select-string', 'sls')

while ($units.Count -gt 0 -and $seenUnits -lt 8) {
    $unitItem = $units.Dequeue()
    # `& 'C:\dir\tool.exe'` runs a program by a quoted path: spell it by name, so the families see it (CANONR-1507).
    $unit = [regex]::Replace([string]$unitItem.text, '(?im)(?<=(?:^|[;|{(])[ \t]*)&[ \t]*(["''])(?:[^"''\r\n]*[\\/])?(?<name>[\w.-]+?)\.exe\1(?=\s|$)', '${name}')
    $unitInherited = $unitItem.inherited
    $seenUnits++
    $unitWriteHead = $false
    $unitWriteCovered = $null
    $unitReplaceExpr = (Remove-QuotedStrings $unit) -match '(?i)(?:-replace|\.Replace\s*\()'
    $execPsClauses = [System.Collections.Generic.List[object]]::new()
    $pyInlineMatches = [System.Collections.Generic.List[object]]::new()

    $controlStack = New-Object System.Collections.Generic.Stack[object]
    $bashIfStack = New-Object System.Collections.Generic.Stack[object]
    $lastClosedIfFrame = $null
    $lastClausePrograms = New-ProgramSet
    $orChainPrograms = New-ProgramSet

    foreach ($ev in (Split-UnitControlFlow $unit)) {
        if ($ev.kind -eq 'open') {
            $block = [string]$ev.block
            if ($block -eq 'if') {
                $condKind = Get-IfCondKind ([string]$ev.cond)
                $src = New-ProgramSet $lastClausePrograms
                $thenP = if ($condKind -eq 'fail') { New-ProgramSet $src } else { New-ProgramSet }
                $elseP = if ($condKind -eq 'ok') { New-ProgramSet $src } else { New-ProgramSet }
                $controlStack.Push([pscustomobject]@{ block = 'if'; progs = $thenP; elseProgs = $elseP; srcProgs = $src })
                $lastClosedIfFrame = $null
            }
            elseif ($block -eq 'elseif') {
                $condKind = Get-IfCondKind ([string]$ev.cond)
                $src = if ($null -ne $lastClosedIfFrame -and $null -ne $lastClosedIfFrame.srcProgs) { New-ProgramSet $lastClosedIfFrame.srcProgs } else { New-ProgramSet }
                $thenP = if ($condKind -eq 'fail') { New-ProgramSet $src } else { New-ProgramSet }
                $elseP = if ($condKind -eq 'ok') { New-ProgramSet $src } else { New-ProgramSet }
                $controlStack.Push([pscustomobject]@{ block = 'if'; progs = $thenP; elseProgs = $elseP; srcProgs = $src })
                $lastClosedIfFrame = $null
            }
            elseif ($block -eq 'else') {
                $elseP = if ($null -ne $lastClosedIfFrame) { New-ProgramSet $lastClosedIfFrame.elseProgs } else { New-ProgramSet }
                $src = if ($null -ne $lastClosedIfFrame -and $null -ne $lastClosedIfFrame.srcProgs) { New-ProgramSet $lastClosedIfFrame.srcProgs } else { New-ProgramSet }
                $controlStack.Push([pscustomobject]@{ block = 'else'; progs = $elseP; elseProgs = (New-ProgramSet); srcProgs = $src })
                $lastClosedIfFrame = $null
            }
            elseif ($block -eq 'or') {
                $controlStack.Push([pscustomobject]@{ block = 'or'; progs = (New-ProgramSet $orChainPrograms); elseProgs = (New-ProgramSet); srcProgs = (New-ProgramSet) })
                $lastClosedIfFrame = $null
            }
            $lastClausePrograms = New-ProgramSet
            continue
        }
        if ($ev.kind -eq 'close') {
            if ($controlStack.Count -gt 0) {
                $popped = $controlStack.Pop()
                if ($popped.block -eq 'if') { $lastClosedIfFrame = $popped } else { $lastClosedIfFrame = $null }
            }
            $lastClausePrograms = New-ProgramSet
            $orChainPrograms = New-ProgramSet
            continue
        }

        $clause = [string]$ev.text
        $sep = [string]$ev.sep
        if ([string]::IsNullOrWhiteSpace($clause)) { continue }
        $lastClosedIfFrame = $null

        # Handle bash if [! ] cmd; then ...; else ...; fi blocks.
        $trimClause = $clause.Trim()
        if ($trimClause -match '^(?i)fi(?:\s|$)') {
            if ($bashIfStack.Count -gt 0) { [void]$bashIfStack.Pop() }
            $lastClausePrograms = New-ProgramSet
            $orChainPrograms = New-ProgramSet
            continue
        }
        if ($bashIfStack.Count -gt 0 -and $trimClause -match '^(?i)then(?:\s+|$)(.*)$') {
            $bashIfStack.Peek().active = 'then'
            $clause = $Matches[1]
            $trimClause = $clause.Trim()
            if ([string]::IsNullOrWhiteSpace($clause)) { continue }
        }
        elseif ($bashIfStack.Count -gt 0 -and $trimClause -match '^(?i)else(?:\s+|$)(.*)$') {
            $bashIfStack.Peek().active = 'else'
            $clause = $Matches[1]
            $trimClause = $clause.Trim()
            if ([string]::IsNullOrWhiteSpace($clause)) { continue }
        }
        if ($trimClause -match '^(?i)if\s+(!\s+)?(.+)$' -and $trimClause -notmatch '^(?i)if\s*\(') {
            $neg = [bool]$Matches[1]
            $condText = $Matches[2]
            $condProgs = Get-ClauseUsedPrograms $condText
            $thenP = if ($neg) { New-ProgramSet $condProgs } else { New-ProgramSet }
            $elseP = if ($neg) { New-ProgramSet } else { New-ProgramSet $condProgs }
            $bashIfStack.Push([pscustomobject]@{ active = 'cond'; thenProgs = $thenP; elseProgs = $elseP })
            $clause = $condText
        }

        $clauseUsed = Get-ClauseUsedPrograms $clause
        $clauseCovered = New-ProgramSet $unitInherited
        foreach ($p in $clauseUsed) { [void]$clauseCovered.Add($p) }
        if ($sep -eq '||') {
            foreach ($p in $orChainPrograms) { [void]$clauseCovered.Add($p) }
        }
        else {
            $orChainPrograms = New-ProgramSet
        }
        foreach ($frame in $controlStack) {
            foreach ($p in $frame.progs) { [void]$clauseCovered.Add($p) }
        }
        foreach ($bframe in $bashIfStack) {
            if ($bframe.active -eq 'then') {
                foreach ($p in $bframe.thenProgs) { [void]$clauseCovered.Add($p) }
            }
            elseif ($bframe.active -eq 'else') {
                foreach ($p in $bframe.elseProgs) { [void]$clauseCovered.Add($p) }
            }
        }
        foreach ($p in $clauseUsed) { [void]$orChainPrograms.Add($p) }
        $lastClausePrograms = New-ProgramSet $clauseUsed

        $clauseGlobalExcluded = ($globalGuardExcludeRx -and ($clause -match $globalGuardExcludeRx))
        $clauseFirstHead = $null
        $clauseIsPwshFile = $false

        foreach ($seg in (Split-UnquotedSegments $clause)) {
            if ([string]::IsNullOrWhiteSpace($seg)) { continue }
            $s = $seg.Trim().TrimStart('(', '{', ' ')
            if ($s -eq '') { continue }

            if (-not $clauseGlobalExcluded -and $s -match '(?i)(?:\[System\.IO\.File\]|\[IO\.File\]|\bFile)::WriteAllText\b') {
                $unitWriteHead = $true
                $unitWriteCovered = if ($null -eq $unitWriteCovered) { New-ProgramSet $clauseCovered } else {
                    $inter = New-ProgramSet
                    foreach ($p in $unitWriteCovered) { if ($clauseCovered.Contains($p)) { [void]$inter.Add($p) } }
                    $inter
                }
            }

            $tokens = @($s -split '\s+' | Where-Object { $_ -ne '' })
            if ($tokens.Count -eq 0) { continue }

            $i = 0
            while ($i -lt $tokens.Count -and ($tokens[$i] -match '^[A-Za-z_]\w*=' -or $prefixTokens -contains $tokens[$i])) { $i++ }
            if ($i -ge $tokens.Count) { continue }

            $rawHead = $tokens[$i]
            if ($rawHead.StartsWith("'") -or $rawHead.StartsWith('"')) { continue }
            $head = $rawHead.Trim('"', "'")
            if ($head -eq '') { continue }

            $leaf = ([IO.Path]::GetFileName($head)).ToLowerInvariant() -replace '\.exe$', ''
            if ($null -eq $clauseFirstHead) {
                $clauseFirstHead = $leaf
                if ($leaf -in @('pwsh', 'powershell') -and $s -match '(?i)(?:^|\s)-f(?:i|il|ile)?\s|\.ps1["'']?(?:\s|$)') {
                    $clauseIsPwshFile = $true
                }
            }

            if ($leafToProgram.ContainsKey($leaf)) {
                continue
            }

            if ($leaf -eq 'cmd' -and $s -match '(?i)\s/[ck]\s+(?<inner>.+)$') {
                $units.Enqueue([pscustomobject]@{ text = $Matches['inner'].Trim().Trim('"'); inherited = (New-ProgramSet $clauseCovered) })
            }

            if ($leaf -in @('pwsh', 'powershell')) {
                $inner = Extract-PwshCommandBody $s
                if (-not [string]::IsNullOrWhiteSpace($inner)) {
                    $units.Enqueue([pscustomobject]@{ text = $inner; inherited = (New-ProgramSet $clauseCovered) })
                }
                continue
            }

            if (-not $clauseGlobalExcluded -and $leaf -eq 'set-content') {
                $unitWriteHead = $true
                $unitWriteCovered = if ($null -eq $unitWriteCovered) { New-ProgramSet $clauseCovered } else {
                    $inter = New-ProgramSet
                    foreach ($p in $unitWriteCovered) { if ($clauseCovered.Contains($p)) { [void]$inter.Add($p) } }
                    $inter
                }
            }

            if ($leaf -in @('python', 'python3', 'py') -and -not $clauseGlobalExcluded -and $clauseFirstHead -notin @('ssh', 'scp', 'sftp', 'adb', 'wsb', 'fms-agent', 'enter-pssession', 'new-pssession', 'invoke-command', 'icm') -and -not $clauseIsPwshFile) {
                $pyCode = Extract-PythonInlineCode $s
                if (-not [string]::IsNullOrWhiteSpace($pyCode)) {
                    $pyMatch = Get-ReadReplaceWritePyMatch -Code $pyCode -Head $leaf -GlobalExcludeRx $globalGuardExcludeRx
                    if ($null -ne $pyMatch) {
                        $pyInlineMatches.Add([pscustomobject]@{ head = $pyMatch.head; variant = $pyMatch.variant; covered = (New-ProgramSet $clauseCovered) })
                    }
                }
            }

            $unquotedSeg = $null
            $isAddTypeUser32 = $null

            foreach ($fam in $families) {
                $hint = if ($null -ne $fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
                if ([string]::IsNullOrWhiteSpace($hint)) { continue }
                $prog = if ($null -ne $fam.PSObject.Properties['program'] -and $fam.program) { [string]$fam.program } else { 'filedo' }
                $famGuard = ($null -ne $fam.PSObject.Properties['guard'] -and $fam.guard -is [bool] -and $fam.guard)
                $famStage = if ($null -ne $fam.PSObject.Properties['guardStage'] -and $fam.guardStage) { ([string]$fam.guardStage).Trim().ToLowerInvariant() } else { '' }
                $famGuardExcl = ($null -ne $fam.PSObject.Properties['guardExcludeRegex'] -and $fam.guardExcludeRegex -and ($clause -match [string]$fam.guardExcludeRegex))

                # Evaluate guard rules first so proven-unequal exclusions silence both refusal and misleading nudges.
                $guardRuleMatched = $false
                $guardRuleExcluded = $false
                if ($famGuard -and $null -ne $fam.PSObject.Properties['guardRules'] -and $null -ne $fam.guardRules) {
                    foreach ($rule in @($fam.guardRules)) {
                        $rHeads = @($rule.heads | ForEach-Object { ([string]$_).ToLowerInvariant() })
                        if ($null -ne $rule.PSObject.Properties['evaluator'] -and $rule.evaluator) {
                            if ([string]$rule.evaluator -eq 'pipedGci') {
                                if ($rHeads -notcontains $leaf) { continue }
                                $pgRes = Get-PipedGciMatch $clause
                                if ($null -eq $pgRes) { continue }
                                $guardRuleMatched = $true
                                if ($pgRes.action -eq 'exclude' -or $clauseGlobalExcluded -or $famGuardExcl) {
                                    $guardRuleExcluded = $true
                                    break
                                }
                                $ruleStage = if ($null -ne $rule.PSObject.Properties['guardStage'] -and $rule.guardStage) { ([string]$rule.guardStage).Trim().ToLowerInvariant() } else { $famStage }
                                if (Test-GuardStageActive $ruleStage $pilotActive) {
                                    Add-GuardHit $prog $leaf $pgRes.guardHint $pgRes.mcpHint $clauseCovered
                                } else {
                                    Add-FamilyHit $fam $clauseCovered
                                }
                                break
                            }
                            if ([string]$rule.evaluator -eq 'getItemMeta') {
                                if ($rHeads -notcontains $leaf) { continue }
                                $gmRes = Get-ItemMetaMatch $clause
                                if ($null -eq $gmRes) { continue }
                                $guardRuleMatched = $true
                                if ($gmRes.action -eq 'exclude' -or $clauseGlobalExcluded -or $famGuardExcl) {
                                    $guardRuleExcluded = $true
                                    break
                                }
                                $ruleStage = if ($null -ne $rule.PSObject.Properties['guardStage'] -and $rule.guardStage) { ([string]$rule.guardStage).Trim().ToLowerInvariant() } else { $famStage }
                                if (Test-GuardStageActive $ruleStage $pilotActive) {
                                    Add-GuardHit $prog $leaf $gmRes.guardHint $gmRes.mcpHint $clauseCovered
                                } else {
                                    Add-FamilyHit $fam $clauseCovered
                                }
                                break
                            }
                            if ([string]$rule.evaluator -eq 'shellRead') {
                                if ($rHeads -notcontains $leaf) { continue }
                                if (-not (Test-ShellRead $clause $leaf)) { continue }
                                $guardRuleMatched = $true
                                if ($clauseGlobalExcluded -or $famGuardExcl) {
                                    $guardRuleExcluded = $true
                                    break
                                }
                                Add-FamilyHit $fam $clauseCovered
                                $ruleStage = if ($null -ne $rule.PSObject.Properties['guardStage'] -and $rule.guardStage) { ([string]$rule.guardStage).Trim().ToLowerInvariant() } else { $famStage }
                                if (Test-GuardStageActive $ruleStage $pilotActive) {
                                    Add-GuardHit $prog $leaf ([string]$rule.guardHint) ([string]$rule.mcpHint) $clauseCovered
                                }
                                break
                            }
                            continue
                        }
                        if ($rHeads -notcontains $leaf) { continue }
                        $ruleOk = $true
                        if ($null -ne $rule.PSObject.Properties['regex'] -and $rule.regex) {
                            if ($s -notmatch [string]$rule.regex) { $ruleOk = $false }
                        }
                        if ($ruleOk -and $null -ne $rule.PSObject.Properties['unitRegex'] -and $rule.unitRegex) {
                            if ($clause -notmatch [string]$rule.unitRegex) { $ruleOk = $false }
                        }
                        if (-not $ruleOk) { continue }
                        $guardRuleMatched = $true
                        $ruleExcl = ($null -ne $rule.PSObject.Properties['excludeRegex'] -and $rule.excludeRegex -and ($clause -match [string]$rule.excludeRegex))
                        if ($clauseGlobalExcluded -or $famGuardExcl -or $ruleExcl) {
                            $guardRuleExcluded = $true
                            break
                        }
                        $ruleStage = if ($null -ne $rule.PSObject.Properties['guardStage'] -and $rule.guardStage) { ([string]$rule.guardStage).Trim().ToLowerInvariant() } else { $famStage }
                        if ($null -ne $rule.PSObject.Properties['remind'] -and $rule.remind) { Add-FamilyHit $fam $clauseCovered }
                        if (Test-GuardStageActive $ruleStage $pilotActive) {
                            $gHint = if ($null -ne $rule.PSObject.Properties['guardHint'] -and $rule.guardHint) { [string]$rule.guardHint } else { $hint }
                            $mHint = if ($null -ne $rule.PSObject.Properties['mcpHint'] -and $rule.mcpHint) { [string]$rule.mcpHint } else { '' }
                            Add-GuardHit $prog $leaf $gHint $mHint $clauseCovered
                        } else {
                            Add-FamilyHit $fam $clauseCovered
                        }
                        break
                    }
                }
                if ($guardRuleExcluded) { continue }

                $matched = $false
                $heads = @()
                if ($null -ne $fam.PSObject.Properties['bypassHeads'] -and $null -ne $fam.bypassHeads) {
                    $heads += @($fam.bypassHeads | ForEach-Object { ([string]$_).ToLowerInvariant() })
                }
                if ($null -ne $fam.PSObject.Properties['bypassHeadsRequireArg'] -and $null -ne $fam.bypassHeadsRequireArg) {
                    $heads += @($fam.bypassHeadsRequireArg | ForEach-Object { ([string]$_).ToLowerInvariant() })
                }
                if ($heads.Count -gt 0 -and ($heads -contains $leaf)) {
                    $matched = $true
                }

                if (-not $matched -and $null -ne $fam.PSObject.Properties['bypassConditional'] -and $null -ne $fam.bypassConditional) {
                    foreach ($cond in @($fam.bypassConditional)) {
                        $cHeads = @($cond.heads | ForEach-Object { ([string]$_).ToLowerInvariant() })
                        if ($cHeads -notcontains $leaf) { continue }
                        if ($null -ne $cond.PSObject.Properties['regex'] -and $cond.regex) {
                            if ($s -match [string]$cond.regex) { $matched = $true; break }
                        }
                        elseif ($null -ne $cond.PSObject.Properties['allRegex'] -and $null -ne $cond.allRegex) {
                            $allOk = $true
                            foreach ($rx in @($cond.allRegex)) {
                                if ($s -notmatch [string]$rx) { $allOk = $false; break }
                            }
                            if ($allOk) { $matched = $true; break }
                        }
                    }
                }

                $skipUi = ($null -ne $fam.PSObject.Properties['hookSkipUiHeads'] -and $fam.hookSkipUiHeads)
                if (-not $matched -and (-not $skipUi -or ($uiSkipHeads -notcontains $leaf))) {
                    if ($null -ne $fam.PSObject.Properties['bypassPatterns'] -and $null -ne $fam.bypassPatterns) {
                        if ($null -eq $unquotedSeg) { $unquotedSeg = Remove-QuotedStrings $s }
                        foreach ($bp in @($fam.bypassPatterns)) {
                            if ($unquotedSeg -match [string]$bp) { $matched = $true; break }
                        }
                    }
                    if (-not $matched -and $null -ne $fam.PSObject.Properties['hookAddTypeUser32Regex'] -and $fam.hookAddTypeUser32Regex) {
                        if ($null -eq $unquotedSeg) { $unquotedSeg = Remove-QuotedStrings $s }
                        if ($null -eq $isAddTypeUser32) {
                            $isAddTypeUser32 = (($leaf -eq 'add-type' -or $unquotedSeg -match '(?i)\bAdd-Type\b') -and ($s -match '(?i)\buser32\b'))
                        }
                        if ($isAddTypeUser32 -and ($s -match [string]$fam.hookAddTypeUser32Regex)) {
                            $matched = $true
                        }
                    }
                }

                if ($matched -and $null -ne $fam.PSObject.Properties['bypassExcludeRegex'] -and $fam.bypassExcludeRegex) {
                    if ($s -match [string]$fam.bypassExcludeRegex) { $matched = $false }
                }

                if ($matched) {
                    if ($fam.id -eq 'exchange_schedule' -and $clauseCovered.Contains('filedo')) { continue }
                    if ($famGuard -and ($clauseGlobalExcluded -or $famGuardExcl)) { continue }
                    if ($famGuard -and -not $guardRuleMatched -and ($null -eq $fam.PSObject.Properties['guardRules'] -or $null -eq $fam.guardRules)) {
                        if (Test-GuardStageActive $famStage $pilotActive) {
                            $gHint = if ($null -ne $fam.PSObject.Properties['guardHint'] -and $fam.guardHint) { [string]$fam.guardHint } else { $hint }
                            $mHint = if ($null -ne $fam.PSObject.Properties['mcpHint'] -and $fam.mcpHint) { [string]$fam.mcpHint } else { '' }
                            Add-GuardHit $prog $leaf $gHint $mHint $clauseCovered
                        }
                    }
                    Add-FamilyHit $fam $clauseCovered
                }
            }
        }

        if ($null -ne $clauseFirstHead -and -not $clauseIsPwshFile -and $rrwSkipHeads -notcontains $clauseFirstHead -and -not $leafToProgram.ContainsKey($clauseFirstHead) -and -not $clauseGlobalExcluded) {
            $execPsClauses.Add([pscustomobject]@{ text = $clause; covered = (New-ProgramSet $clauseCovered) })
        }
    }

    # `$v = Get-Content <literal>` followed by a printed slice of $v is the same read (CANONR-1211).
    foreach ($fam in $families) {
        if ($execPsClauses.Count -lt 2 -or $null -eq $fam.PSObject.Properties['guardRules']) { continue }
        foreach ($rule in @($fam.guardRules)) {
            if ($null -eq $rule.PSObject.Properties['assignRegex']) { continue }
            for ($ai = 0; $ai -lt $execPsClauses.Count - 1; $ai++) {
                if ([string]$execPsClauses[$ai].text -notmatch [string]$rule.assignRegex) { continue }
                $sliceRx = '^\s*\$' + $Matches[1] + '\['
                if (-not ($execPsClauses | Select-Object -Skip ($ai + 1) | Where-Object { $_.text -match $sliceRx })) { continue }
                Add-FamilyHit $fam $execPsClauses[$ai].covered
                if (Test-GuardStageActive ([string]$rule.guardStage) $pilotActive) {
                    Add-GuardHit ([string]$fam.program) 'get-content' ([string]$rule.guardHint) ([string]$rule.mcpHint) $execPsClauses[$ai].covered
                }
                break
            }
        }
    }

    $rrwMatches = [System.Collections.Generic.List[object]]::new()
    foreach ($pm in $pyInlineMatches) { $rrwMatches.Add($pm) }
    if ($execPsClauses.Count -gt 0) {
        $psTexts = @($execPsClauses | ForEach-Object { [string]$_.text })
        $psMatch = Get-ReadReplaceWritePsMatch -Clauses $psTexts -GlobalExcludeRx $globalGuardExcludeRx
        if ($null -ne $psMatch) {
            $psCovered = New-ProgramSet $execPsClauses[0].covered
            for ($ci = 1; $ci -lt $execPsClauses.Count; $ci++) {
                $nextCov = New-ProgramSet
                foreach ($p in $psCovered) {
                    if ($execPsClauses[$ci].covered.Contains($p)) { [void]$nextCov.Add($p) }
                }
                $psCovered = $nextCov
            }
            $rrwMatches.Add([pscustomobject]@{ head = $psMatch.head; variant = $psMatch.variant; covered = $psCovered })
        }
    }
    if ($rrwMatches.Count -gt 0) {
        foreach ($fam in $families) {
            $famGuard = ($null -ne $fam.PSObject.Properties['guard'] -and $fam.guard -is [bool] -and $fam.guard)
            if (-not $famGuard -or $null -eq $fam.PSObject.Properties['guardRules']) { continue }
            $famStage = if ($null -ne $fam.PSObject.Properties['guardStage'] -and $fam.guardStage) { ([string]$fam.guardStage).Trim().ToLowerInvariant() } else { '' }
            $prog = if ($null -ne $fam.PSObject.Properties['program'] -and $fam.program) { [string]$fam.program } else { 'filedo' }
            $hint = if ($null -ne $fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
            foreach ($rm in $rrwMatches) {
                $targetRule = $null
                foreach ($rule in @($fam.guardRules)) {
                    if ($rule.PSObject.Properties['evaluator'] -and [string]$rule.evaluator -eq 'readReplaceWrite') {
                        $rHeads = @($rule.heads | ForEach-Object { ([string]$_).ToLowerInvariant() })
                        $rVar = if ($rule.PSObject.Properties['variant'] -and $rule.variant) { [string]$rule.variant } else { 'literal' }
                        if (($rHeads -contains $rm.head) -and $rVar -eq $rm.variant) { $targetRule = $rule; break }
                    }
                }
                if ($null -eq $targetRule) { continue }
                $ruleStage = if ($null -ne $targetRule.PSObject.Properties['guardStage'] -and $targetRule.guardStage) { ([string]$targetRule.guardStage).Trim().ToLowerInvariant() } else { $famStage }
                if (Test-GuardStageActive $ruleStage $pilotActive) {
                    $gHint = if ($null -ne $targetRule.PSObject.Properties['guardHint'] -and $targetRule.guardHint) { [string]$targetRule.guardHint } else { $hint }
                    $mHint = if ($null -ne $targetRule.PSObject.Properties['mcpHint'] -and $targetRule.mcpHint) { [string]$targetRule.mcpHint } else { '' }
                    Add-GuardHit $prog $rm.head $gHint $mHint $rm.covered
                } else {
                    Add-FamilyHit $fam $rm.covered
                }
            }
        }
    }

    if ($unitWriteHead -and $unitReplaceExpr) {
        foreach ($fam in $families) {
            if ($null -ne $fam.PSObject.Properties['hookUnitWriteReplace'] -and $fam.hookUnitWriteReplace) {
                Add-FamilyHit $fam $unitWriteCovered
            }
        }
    }
}

$activeGuardHits = @($guardHits)
if ($guardActive -and -not $hasFallbackSignal -and $activeGuardHits.Count -gt 0) {
    $progChecks = @{}
    $runnableHits = New-Object System.Collections.Generic.List[object]
    foreach ($gh in $activeGuardHits) {
        if (-not $progChecks.ContainsKey($gh.program)) {
            $progChecks[$gh.program] = (Test-ExeOnPath $gh.program)
        }
        if ($progChecks[$gh.program]) { $runnableHits.Add($gh) }
    }
    if ($runnableHits.Count -gt 0) {
        $mcpChecks = @{}
        foreach ($gh in $runnableHits) {
            if ($gh.mcpHint -and -not $mcpChecks.ContainsKey($gh.program)) {
                $mcpChecks[$gh.program] = (Test-ProgramMcpAvailable -Program $gh.program -Cwd $cwd -OnPath $true)
            }
        }
        $parts = @($runnableHits | ForEach-Object {
            if ($_.mcpHint -and $mcpChecks.ContainsKey($_.program) -and $mcpChecks[$_.program]) {
                "use '$($_.mcpHint)' (or CLI '$($_.hint)') instead of '$($_.head)'"
            } else {
                "use '$($_.hint)' instead of '$($_.head)'"
            }
        } | Select-Object -Unique)
        $msg = "REFUSED (sza own-programs-first, OWN_PROGRAMS_FIRST.md section 6): $($parts -join '; '). Fallback only with its reason: end the command with '# $($runnableHits[0].program): no-command|refused|not-running <detail>' (no matching command, refused, or not running; a bare marker is refused). Ticket slowness or defects."
        Deny $msg
    }
    # Guarded program is absent from PATH: pass silently instead of refusing or nagging.
    Allow
}

if ($nudgeOff) { Allow }

$activePrograms = [System.Collections.Generic.List[string]]::new()
foreach ($prog in $hitsByProgram.Keys) {
    if ($hitsByProgram[$prog].Count -gt 0) {
        $activePrograms.Add($prog)
    }
}
if ($activePrograms.Count -eq 0) { Allow }

$activeFileDo = $activePrograms.Contains('filedo')
$activeCyrFlip = $activePrograms.Contains('cyrflip')
$exchangeNote = ''
if ($activePrograms.Contains('fms_share_manager')) {
    $exchangeNote = " For $($hitsByProgram['fms_share_manager'] -join '; ') (OWN_PROGRAMS_FIRST.md section 8; test tooling such as the stage machine's or a lab node's ssh stays). A failing or missing FileDO or exchange verb gets a ticket (filedo, fms-lite, or fms-web) and a gap row."
    [void]$activePrograms.Remove('fms_share_manager')
    if ($activePrograms.Count -eq 0) {
        $note = "sza own-programs-first:$exchangeNote Call is allowed; log the shortcoming in ~/.claude/memory/own-programs-gaps.md (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."
        if ($script:isAgy) {
            @{ decision = 'allow'; reason = $note } | ConvertTo-Json -Compress -Depth 4
        } else {
            @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $note } } | ConvertTo-Json -Compress -Depth 4
        }
        exit 0
    }
}
$hints = if ($activeFileDo) { $hitsByProgram['filedo'] } else { @() }
$cyrHints = if ($activeCyrFlip) { $hitsByProgram['cyrflip'] } else { @() }

if ($activeFileDo -and $activeCyrFlip) {
    $note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer FileDO for $($hints -join '; ') and CyrFlip for $($cyrHints -join '; '). Call is allowed; use the fallback only if the program lacks the step, refuses, or is unavailable. Ticket any shortcoming at once and log it in ~/.claude/memory/own-programs-gaps.md (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."
}
elseif ($activeCyrFlip) {
    $note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer CyrFlip for $($cyrHints -join '; '). Call is allowed; use the fallback only if CyrFlip lacks the step, refuses (exit 12 switch-off), or is unavailable, then ticket the shortcoming (not a switch-off) and log a 'Wished command' row in ~/.claude/memory/own-programs-gaps.md (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."
}
elseif ($activeFileDo) {
    $note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer FileDO for $($hints -join '; '). Call is allowed; use the fallback only if FileDO lacks the step, refuses, or is unavailable. Ticket any FileDO error, JSON mismatch, or friction at once and log it in ~/.claude/memory/own-programs-gaps.md with a recommended fix (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."
}
else {
    $parts = foreach ($p in $activePrograms) {
        $label = if ($null -ne $familySpec.programs -and $null -ne $familySpec.programs.PSObject.Properties[$p] -and $familySpec.programs.$p.label) { [string]$familySpec.programs.$p.label } else { $p }
        "$label for $($hitsByProgram[$p] -join '; ')"
    }
    $note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer $($parts -join ' and '). Call is allowed; use the fallback only if the program lacks the step, refuses, or is unavailable. Ticket any shortcoming at once and log it in ~/.claude/memory/own-programs-gaps.md (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."
}

$note += $exchangeNote

if ($script:isAgy) {
    @{ decision = 'allow'; reason = $note } | ConvertTo-Json -Compress -Depth 4
} else {
    @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $note } } | ConvertTo-Json -Compress -Depth 4
}
exit 0
