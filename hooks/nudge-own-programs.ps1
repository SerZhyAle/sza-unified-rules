<#
nudge-own-programs.ps1 - Claude Code PreToolUse hook (matcher: Bash), shipped by the sza plugin.

Emits a non-blocking one-line reminder when a Bash command uses a system tool for copying, checksums,
or archives, pointing to FileDO (CANONR-0427, owner decision 2026-12-13). Never refuses a command.

Canon home: OWN_PROGRAMS_FIRST.md section 6.

Contract:
  exit 0, no output              = allow silently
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

$usesFileDo = $false
$hits = New-Object System.Collections.Generic.List[string]

foreach ($seg in (Split-UnquotedSegments $scanned)) {
    if ([string]::IsNullOrWhiteSpace($seg)) { continue }
    $s = $seg.Trim().TrimStart('(', '{', ' ')
    if ($s -eq '') { continue }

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

    if ($copyHeads -contains $leaf) {
        if (-not $hits.Contains('copy')) { $hits.Add('copy') }
    }
    elseif ($hashHeads -contains $leaf) {
        if (-not $hits.Contains('checksum')) { $hits.Add('checksum') }
    }
    elseif ($leaf -eq 'certutil' -and ($s -match '(?i)(^|\s)-hashfile(\s|$)')) {
        if (-not $hits.Contains('checksum')) { $hits.Add('checksum') }
    }
    elseif ($archiveHeads -contains $leaf) {
        if (-not $hits.Contains('archive')) { $hits.Add('archive') }
    }
}

if ($usesFileDo -or $hits.Count -eq 0) { Allow }

$hints = New-Object System.Collections.Generic.List[string]
if ($hits.Contains('copy'))     { $hints.Add("copy: 'filedo copy <src> <dst>'") }
if ($hits.Contains('checksum')) { $hints.Add("checksums: 'filedo compare <a> <b> --strict --by-hash' or 'filedo rehash'") }
if ($hits.Contains('archive'))  { $hints.Add("archives/backups: 'filedo backup' / 'filedo restore' / 'filedo secure'") }

$note = "sza own-programs-first (OWN_PROGRAMS_FIRST.md): prefer FileDO for $($hints -join '; '). Call is allowed; use the fallback only if FileDO lacks the step, refuses, or is unavailable (SZA_NO_OWN_PROGRAMS_NUDGE=1 to silence)."

if ($script:isAgy) {
    @{ decision = 'allow'; reason = $note } | ConvertTo-Json -Compress -Depth 4
} else {
    @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $note } } | ConvertTo-Json -Compress -Depth 4
}
exit 0
