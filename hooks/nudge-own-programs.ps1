<#
nudge-own-programs.ps1 - Claude Code / Antigravity PreToolUse hook (matcher: Bash), shipped by the sza plugin.

Emits a non-blocking one-line reminder when a Bash command uses a system tool for copying, file listing
or folder sizes, checksums, deleting or moving, archives, scripted text replacement, sleep-and-poll loops,
or system/process/drive/device queries, pointing to FileDO (CANONR-0427, CANONR-0447). Never refuses a command.

Canon home: OWN_PROGRAMS_FIRST.md section 6.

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

$scanned = Remove-HeredocBodies $cmd
$prefixTokens = @('sudo', 'time', 'nice', 'command', 'env', 'builtin', 'exec', '\')
$copyHeads = @('cp', 'xcopy', 'robocopy', 'copy-item')
$hashHeads = @('sha256sum', 'sha1sum', 'sha512sum', 'md5sum', 'cksum', 'get-filehash')
$archiveHeads = @('tar', 'zip', 'unzip', '7z', '7za', 'compress-archive', 'expand-archive')
$listHeads = @('du', 'get-childitem', 'gci', 'tree')
$deleteMoveHeads = @('rm', 'del', 'rmdir', 'erase', 'remove-item', 'mv', 'move', 'move-item', 'ren', 'rename-item')
$waitHeads = @('sleep', 'start-sleep')
$sysQueryHeads = @(
    'get-process', 'gps', 'get-ciminstance', 'get-wmiobject', 'gwmi',
    'get-psdrive', 'get-volume', 'get-disk', 'get-pnpdevice', 'get-computerinfo',
    'tasklist', 'wmic', 'systeminfo', 'driverquery',
    'ps', 'top', 'df', 'uname', 'lscpu', 'free', 'uptime'
)

$usesFileDo = $false
$hits = New-Object System.Collections.Generic.List[string]
function Add-Hit([string]$kind) {
    if (-not $hits.Contains($kind)) { $hits.Add($kind) }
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
        if ($leaf -eq 'filedo') { $usesFileDo = $true; continue }

        if ($leaf -in @('pwsh', 'powershell')) {
            $inner = Extract-PwshCommandBody $s
            if (-not [string]::IsNullOrWhiteSpace($inner)) { $units.Enqueue($inner) }
            continue
        }

        if ($leaf -eq 'set-content') { $unitWriteHead = $true }

        if ($copyHeads -contains $leaf) {
            Add-Hit 'copy'
        }
        elseif ($hashHeads -contains $leaf) {
            Add-Hit 'checksum'
        }
        elseif ($leaf -eq 'certutil' -and ($s -match '(?i)(^|\s)-hashfile(\s|$)')) {
            Add-Hit 'checksum'
        }
        elseif ($archiveHeads -contains $leaf) {
            Add-Hit 'archive'
        }
        elseif ($listHeads -contains $leaf) {
            Add-Hit 'list_size'
        }
        elseif ($leaf -eq 'ls' -and ($s -match '(^|\s)-[A-Za-z]*[lRSth]')) {
            Add-Hit 'list_size'
        }
        elseif ($leaf -eq 'dir' -and ($s -match '(?i)(^|\s)/s(\s|$)')) {
            Add-Hit 'list_size'
        }
        elseif ($deleteMoveHeads -contains $leaf) {
            Add-Hit 'delete_move'
        }
        elseif ($leaf -eq 'sed' -and ($s -match '(^|\s)-i' -or $s -match '(^|\s)["'']?s[/|#]')) {
            Add-Hit 'replace_text'
        }
        elseif ($leaf -eq 'perl' -and ($s -match '(^|\s)-[A-Za-z]*[ip]')) {
            Add-Hit 'replace_text'
        }
        elseif ($leaf -in @('python', 'python3', 'py') -and ($s -match '(?i)\.replace\(') -and ($s -match '(?i)(write_text|\.write\()')) {
            Add-Hit 'replace_text'
        }
        elseif ($waitHeads -contains $leaf) {
            Add-Hit 'wait_poll'
        }
        elseif ($leaf -eq 'timeout' -and ($s -match '(?i)(^|\s)/t(\s|$)')) {
            Add-Hit 'wait_poll'
        }
        elseif ($sysQueryHeads -contains $leaf) {
            Add-Hit 'sys_query'
        }
        elseif ($leaf -eq 'pnputil' -and ($s -match '(?i)(^|\s)/enum-devices(\s|$)')) {
            Add-Hit 'sys_query'
        }
    }

    if ($unitWriteHead -and $unitReplaceExpr) {
        Add-Hit 'replace_text'
    }
}

if ($usesFileDo -or $hits.Count -eq 0) { Allow }

$hints = New-Object System.Collections.Generic.List[string]
if ($hits.Contains('copy'))         { $hints.Add("copy: 'filedo copy <src> <dst> [replace] --json'") }
if ($hits.Contains('list_size'))    { $hints.Add("listing/sizes: 'filedo list <dir> --json' or 'filedo sizes <dir> --json'") }
if ($hits.Contains('checksum'))     { $hints.Add("checksums: 'filedo hash <path> [--expect <hex>] --json' or 'filedo compare <a> <b> --strict --by-hash --json'") }
if ($hits.Contains('delete_move'))  { $hints.Add("delete/move: 'filedo delete <target>.. --yes --json' / 'filedo move <src>.. <dst> --yes --json' (Recycle Bin + 'filedo undo')") }
if ($hits.Contains('archive'))      { $hints.Add("archives/backups: 'filedo backup' / 'filedo restore' / 'filedo secure'") }
if ($hits.Contains('replace_text')) { $hints.Add("text replacement: 'filedo replace-text <file>.. --old-file <f> --new-file <f> --json' (keeps encoding/EOL; inspect with 'filedo text-info')") }
if ($hits.Contains('wait_poll'))    { $hints.Add("waiting: 'filedo wait <path> --exists|--absent|--stable|--unlocked|--contains <text> --timeout <dur> --json' or '--pid <N>'") }
if ($hits.Contains('sys_query'))    { $hints.Add("system/process/drive/device queries: 'filedo query system|cpu|processes|drives|devices --json'") }

$note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer FileDO for $($hints -join '; '). Call is allowed; use the fallback only if FileDO lacks the step, refuses, or is unavailable. Log any FileDO error, JSON mismatch, or friction in ~/.claude/memory/own-programs-gaps.md and recommend a FileDO fix (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."

if ($script:isAgy) {
    @{ decision = 'allow'; reason = $note } | ConvertTo-Json -Compress -Depth 4
} else {
    @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $note } } | ConvertTo-Json -Compress -Depth 4
}
exit 0
