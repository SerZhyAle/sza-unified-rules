<#
nudge-own-programs.ps1 - Claude Code / Antigravity PreToolUse hook (matcher: Bash), shipped by the sza plugin.

Emits a non-blocking one-line reminder when a Bash command uses a system tool for copying, file listing
or folder sizes, checksums, deleting or moving, archives, scripted text replacement, sleep-and-poll loops,
or system/process/drive/device queries, pointing to FileDO (CANONR-0427, CANONR-0447), or uses native
screen/window/UI-Automation, input or Windows-settings patterns, pointing to CyrFlip (CANONR-0486,
CANONR-0503), or reaches another machine by ssh, scp or a PowerShell remote session, pointing to the exchange
server's commands (CANONR-0523; a family's bypassExcludeRegex keeps stage, lab and git hosts quiet).
Never refuses a command.

Canon home: OWN_PROGRAMS_FIRST.md section 6. Shared family table: tools/own-programs-families.json.

Contract:
  exit 0, no output              = allow silently (or {"decision":"allow"} in Antigravity)
  exit 0, JSON additionalContext = allow with a one-line reminder (never refuses)
Fail-open on any parse error. Escape hatches: SZA_HOOKS_OFF=1, SZA_NO_OWN_PROGRAMS_NUDGE=1.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  always (advisory only; never blocks a tool call)
#>

$script:isAgy = $false

function Allow {
    if ($script:isAgy) { [Console]::Out.WriteLine('{"decision":"allow"}') }
    exit 0
}

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { Allow }
if ($env:SZA_NO_OWN_PROGRAMS_NUDGE -in @('1', 'true', 'TRUE')) { Allow }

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

function Extract-PwshCommandBody([string]$seg) {
    $m = [regex]::Match($seg, '(?i)(?:^|\s)-(?:command|c)\s+(?:"((?:[^"\\]|\\.)*)"|''([^'']*)''|(.+))$')
    if (-not $m.Success) { return $null }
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
    } else {
        $cmd = [string]($payload.tool_input.command)
    }
} catch {
    Allow
}

if ([string]::IsNullOrWhiteSpace($cmd)) { Allow }

$familiesPath = if (-not [string]::IsNullOrWhiteSpace($env:SZA_OWN_PROGRAMS_FAMILIES)) {
    $env:SZA_OWN_PROGRAMS_FAMILIES
} else {
    Join-Path (Split-Path -Parent $PSScriptRoot) 'tools/own-programs-families.json'
}
if (-not [IO.File]::Exists($familiesPath)) { Allow }
try {
    $familySpec = [IO.File]::ReadAllText($familiesPath, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -Depth 12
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

$scanned = Remove-HeredocBodies $cmd
$prefixTokens = @('sudo', 'time', 'nice', 'command', 'env', 'builtin', 'exec', '\')

$usedPrograms = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$hitsByProgram = [ordered]@{}
function Add-FamilyHit($fam) {
    $hint = if ($fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
    if ([string]::IsNullOrWhiteSpace($hint)) { return }
    $prog = if ($fam.PSObject.Properties['program'] -and $fam.program) { [string]$fam.program } else { 'filedo' }
    if (-not $hitsByProgram.Contains($prog)) {
        $hitsByProgram[$prog] = [System.Collections.Generic.List[string]]::new()
    }
    if (-not $hitsByProgram[$prog].Contains($hint)) {
        $hitsByProgram[$prog].Add($hint)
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

    foreach ($seg in (Split-UnquotedSegments $unit)) {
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
            $hint = if ($fam.PSObject.Properties['hookHint']) { [string]$fam.hookHint } else { '' }
            if ([string]::IsNullOrWhiteSpace($hint)) { continue }

            $matched = $false
            $heads = @()
            if ($fam.PSObject.Properties['bypassHeads'] -and $null -ne $fam.bypassHeads) {
                $heads += @($fam.bypassHeads | ForEach-Object { ([string]$_).ToLowerInvariant() })
            }
            if ($fam.PSObject.Properties['bypassHeadsRequireArg'] -and $null -ne $fam.bypassHeadsRequireArg) {
                $heads += @($fam.bypassHeadsRequireArg | ForEach-Object { ([string]$_).ToLowerInvariant() })
            }
            if ($heads.Count -gt 0 -and ($heads -contains $leaf)) {
                $matched = $true
            }

            if (-not $matched -and $fam.PSObject.Properties['bypassConditional'] -and $null -ne $fam.bypassConditional) {
                foreach ($cond in @($fam.bypassConditional)) {
                    $cHeads = @($cond.heads | ForEach-Object { ([string]$_).ToLowerInvariant() })
                    if ($cHeads -notcontains $leaf) { continue }
                    if ($cond.PSObject.Properties['regex'] -and $cond.regex) {
                        if ($s -match [string]$cond.regex) { $matched = $true; break }
                    }
                    elseif ($cond.PSObject.Properties['allRegex'] -and $null -ne $cond.allRegex) {
                        $allOk = $true
                        foreach ($rx in @($cond.allRegex)) {
                            if ($s -notmatch [string]$rx) { $allOk = $false; break }
                        }
                        if ($allOk) { $matched = $true; break }
                    }
                }
            }

            $skipUi = $fam.PSObject.Properties['hookSkipUiHeads'] -and $fam.hookSkipUiHeads
            if (-not $matched -and (-not $skipUi -or ($uiSkipHeads -notcontains $leaf))) {
                if ($fam.PSObject.Properties['bypassPatterns'] -and $null -ne $fam.bypassPatterns) {
                    if ($null -eq $unquotedSeg) { $unquotedSeg = Remove-QuotedStrings $s }
                    foreach ($bp in @($fam.bypassPatterns)) {
                        if ($unquotedSeg -match [string]$bp) { $matched = $true; break }
                    }
                }
                if (-not $matched -and $fam.PSObject.Properties['hookAddTypeUser32Regex'] -and $fam.hookAddTypeUser32Regex) {
                    if ($null -eq $unquotedSeg) { $unquotedSeg = Remove-QuotedStrings $s }
                    if ($null -eq $isAddTypeUser32) {
                        $isAddTypeUser32 = (($leaf -eq 'add-type' -or $unquotedSeg -match '(?i)\bAdd-Type\b') -and ($s -match '(?i)\buser32\b'))
                    }
                    if ($isAddTypeUser32 -and ($s -match [string]$fam.hookAddTypeUser32Regex)) {
                        $matched = $true
                    }
                }
            }

            if ($matched -and $fam.PSObject.Properties['bypassExcludeRegex'] -and $fam.bypassExcludeRegex) {
                if ($s -match [string]$fam.bypassExcludeRegex) { $matched = $false }
            }

            if ($matched) { Add-FamilyHit $fam }
        }
    }

    if ($unitWriteHead -and $unitReplaceExpr) {
        foreach ($fam in $families) {
            if ($fam.PSObject.Properties['hookUnitWriteReplace'] -and $fam.hookUnitWriteReplace) {
                Add-FamilyHit $fam
            }
        }
    }
}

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
