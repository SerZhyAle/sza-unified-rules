<#
nudge-own-programs.ps1 - Claude Code (Bash, PowerShell), Muse Code (powershell via muse-tool-call.ps1) and
Antigravity PreToolUse hook, shipped by the sza plugin.

Advisory mode (default): emits a non-blocking one-line reminder when a command uses a system tool for copying,
file listing or folder sizes, checksums, deleting or moving, archives, scripted text replacement, sleep-and-poll
loops, or system/process/drive/device queries (FileDO), native screen/window/UI-Automation, input or
Windows-settings patterns (CyrFlip), or reaches another machine by ssh, scp or a PowerShell remote session
(exchange server; bypassExcludeRegex keeps stage, lab and git hosts quiet).

Guard mode (opt-in per project via .sza-profile.json "ownProgramsGuard": true, or globally via
SZA_OWN_PROGRAMS_GUARD=1|on|true): refuses only proven-equal guarded families/rules declared in
tools/own-programs-families.json, naming the exact FileDO replacement command. A family or guardRule with
"guardStage": "pilot" refuses only when the guard is active and the nearest .sza-profile.json also sets
"ownProgramsGuardPilot": true; elsewhere it stays an advisory reminder (an unknown guardStage fails closed to
advisory). Never refuses:
  - proven-unequal or non-FileDO steps (guardExcludeRegex / rule excludeRegex);
  - when filedo is absent from PATH (fast PATH scan, not Get-Command);
  - after a FileDO refusal / explicit fallback signal (filedo in same command, SZA_OWN_PROGRAMS_FALLBACK=1,
    or a '# ...' comment matching fallbackReasonPattern);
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
  SZA_OWN_PROGRAMS_FALLBACK=1                 = per-command fallback pass-through after FileDO refusal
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
$script:HasFileDoCli = [IO.File]::Exists($fdCli)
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

function Split-UnquotedClauses([string]$text) {
    $clauses = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inS = $false; $inD = $false
    $len = $text.Length
    for ($idx = 0; $idx -lt $len; $idx++) {
        $ch = $text[$idx]
        if ($inS) { if ($ch -eq "'") { $inS = $false }; [void]$sb.Append($ch); continue }
        if ($inD) { if ($ch -eq '"') { $inD = $false }; [void]$sb.Append($ch); continue }
        if ($ch -eq "'") { $inS = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq '"') { $inD = $true; [void]$sb.Append($ch); continue }
        if ($ch -eq ';' -or $ch -eq "`n") {
            [void]$clauses.Add($sb.ToString()); [void]$sb.Clear(); continue
        }
        if ($ch -eq '&' -and ($idx + 1) -lt $len -and $text[$idx + 1] -eq '&') {
            [void]$clauses.Add($sb.ToString()); [void]$sb.Clear(); $idx++; continue
        }
        if ($ch -eq '|' -and ($idx + 1) -lt $len -and $text[$idx + 1] -eq '|') {
            [void]$clauses.Add($sb.ToString()); [void]$sb.Clear(); $idx++; continue
        }
        [void]$sb.Append($ch)
    }
    [void]$clauses.Add($sb.ToString())
    return $clauses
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
        if ([IO.File]::Exists($d)) { $d = [IO.Path]::GetDirectoryName($d) }
        while ($d) {
            if ([IO.File]::Exists((Join-Path $d '.sza-profile.json'))) { return $d }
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
        } elseif ([IO.File]::Exists($standIn)) {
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
                if ([IO.File]::Exists((Join-Path $d ($Name + $ext)))) { return $true }
            } catch { }
        }
    }
    return $false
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
if (-not [IO.File]::Exists($familiesPath)) { Allow }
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
    (([string]$env:SZA_OWN_PROGRAMS_FALLBACK).Trim() -in @('1', 'true', 'TRUE', 'on', 'ON')) -or
    ($scanned -match '(?im)(?:^|[;\s&|])(?:\$env:)?SZA_OWN_PROGRAMS_FALLBACK\s*=\s*[''"]?(?:1|true|on)[''"]?(?:\s|;|$)') -or
    ($fallbackRx -and ((Get-UnquotedComments $scanned) -match $fallbackRx))
)

$usedPrograms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$hitsByProgram = [ordered]@{}
$guardHits = [System.Collections.Generic.List[object]]::new()
$seenGuardKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

function Add-FamilyHit($fam) {
    $hint = if ($null -ne $fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
    if ([string]::IsNullOrWhiteSpace($hint)) { return }
    $prog = if ($null -ne $fam.PSObject.Properties['program'] -and $fam.program) { [string]$fam.program } else { 'filedo' }
    if (-not $hitsByProgram.Contains($prog)) {
        $hitsByProgram[$prog] = [System.Collections.Generic.List[string]]::new()
    }
    if (-not $hitsByProgram[$prog].Contains($hint)) {
        $hitsByProgram[$prog].Add($hint)
    }
}

function Add-GuardHit([string]$prog, [string]$head, [string]$gHint) {
    if ([string]::IsNullOrWhiteSpace($gHint)) { return }
    $key = "$prog|$head|$gHint"
    if ($seenGuardKeys.Add($key)) {
        $guardHits.Add([pscustomobject]@{ program = $prog; head = $head; hint = $gHint })
    }
}

$units = New-Object System.Collections.Generic.Queue[string]
$units.Enqueue($scanned)
$seenUnits = 0

while ($units.Count -gt 0 -and $seenUnits -lt 8) {
    $unit = $units.Dequeue()
    $seenUnits++
    $unitWriteHead = $false
    $unitReplaceExpr = (Remove-QuotedStrings $unit) -match '(?i)(?:-replace|\.Replace\s*\()'

    foreach ($clause in (Split-UnquotedClauses $unit)) {
        if ([string]::IsNullOrWhiteSpace($clause)) { continue }
        $clauseGlobalExcluded = ($globalGuardExcludeRx -and ($clause -match $globalGuardExcludeRx))

        foreach ($seg in (Split-UnquotedSegments $clause)) {
            if ([string]::IsNullOrWhiteSpace($seg)) { continue }
            $s = $seg.Trim().TrimStart('(', '{', ' ')
            if ($s -eq '') { continue }

            if ($s -match '(?i)\b(?:\[System\.IO\.File\]|\[IO\.File\]|File)::WriteAllText\b') {
                $unitWriteHead = $true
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
            if ($leafToProgram.ContainsKey($leaf)) {
                [void]$usedPrograms.Add($leafToProgram[$leaf])
                continue
            }

            if ($leaf -in @('pwsh', 'powershell')) {
                $inner = Extract-PwshCommandBody $s
                if (-not [string]::IsNullOrWhiteSpace($inner)) { $units.Enqueue($inner) }
                continue
            }

            if ($leaf -eq 'set-content') { $unitWriteHead = $true }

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
                        if (Test-GuardStageActive $ruleStage $pilotActive) {
                            $gHint = if ($null -ne $rule.PSObject.Properties['guardHint'] -and $rule.guardHint) { [string]$rule.guardHint } else { $hint }
                            Add-GuardHit $prog $leaf $gHint
                        } else {
                            Add-FamilyHit $fam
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
                    if ($famGuard -and ($clauseGlobalExcluded -or $famGuardExcl)) { continue }
                    if ($famGuard -and -not $guardRuleMatched -and ($null -eq $fam.PSObject.Properties['guardRules'] -or $null -eq $fam.guardRules)) {
                        if (Test-GuardStageActive $famStage $pilotActive) {
                            $gHint = if ($null -ne $fam.PSObject.Properties['guardHint'] -and $fam.guardHint) { [string]$fam.guardHint } else { $hint }
                            Add-GuardHit $prog $leaf $gHint
                        }
                    }
                    Add-FamilyHit $fam
                }
            }
        }
    }

    if ($unitWriteHead -and $unitReplaceExpr) {
        foreach ($fam in $families) {
            if ($null -ne $fam.PSObject.Properties['hookUnitWriteReplace'] -and $fam.hookUnitWriteReplace) {
                Add-FamilyHit $fam
            }
        }
    }
}

$activeGuardHits = @($guardHits | Where-Object { -not $usedPrograms.Contains($_.program) })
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
        $parts = @($runnableHits | ForEach-Object { "use '$($_.hint)' instead of '$($_.head)'" } | Select-Object -Unique)
        $msg = "REFUSED (sza own-programs-first, OWN_PROGRAMS_FIRST.md section 6): $($parts -join '; '). Fallback only if the program lacks the step, refuses, or is unavailable (pass '# filedo: <reason>' or SZA_OWN_PROGRAMS_FALLBACK=1; ticket slowness or defects). Disable guard: SZA_OWN_PROGRAMS_GUARD=0 or SZA_HOOKS_OFF=1."
        Deny $msg
    }
    # Guarded program is absent from PATH: pass silently instead of refusing or nagging.
    Allow
}

if ($nudgeOff) { Allow }

$activePrograms = [System.Collections.Generic.List[string]]::new()
foreach ($prog in $hitsByProgram.Keys) {
    if (-not $usedPrograms.Contains($prog) -and $hitsByProgram[$prog].Count -gt 0) {
        $activePrograms.Add($prog)
    }
}
if ($activePrograms.Count -eq 0) { Allow }

$activeFileDo = $activePrograms.Contains('filedo')
$activeCyrFlip = $activePrograms.Contains('cyrflip')
$exchangeNote = ''
if ($activePrograms.Contains('fms_share_manager')) {
    $exchangeNote = " For $($hitsByProgram['fms_share_manager'] -join '; ') (OWN_PROGRAMS_FIRST.md section 8; test tooling such as the stage machine's or a lab node's ssh stays). A failing or missing exchange verb gets an fms-lite or fms-web ticket and a gap row."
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
