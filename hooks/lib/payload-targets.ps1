<#
payload-targets.ps1 - the hook payload, and the files an Edit, Write or FileDO write_text / replace_text call would change.

Dot-sourced by guard-docs.ps1, guard-domain-scope.ps1 and guard-rules-budget.ps1; defines one list and functions.
A FileDO call with `host` changes another computer and a dry run writes nothing: neither has a target.
#>

$SzaFileDoTextTools = @('mcp__filedo__write_text', 'mcp__filedo__replace_text')

function Read-SzaHookPayload {
    # The payload is UTF-8, but Console.In decodes it by the console code page (866 or 1251 on a Russian Windows), and a
    # non-ASCII path or text then matches nothing. A text that was not read that way is not valid UTF-8 and stays as it is.
    $raw = [Console]::In.ReadToEnd()
    $page = [Console]::InputEncoding
    if ($page.CodePage -eq 65001) { return $raw }
    try { return [Text.UTF8Encoding]::new($false, $true).GetString($page.GetBytes($raw)) } catch { return $raw }
}

function Expand-SzaWildcardPath([string]$Path) {
    # FileDO's wildcards: * and ? within one segment each; [ is a plain character.
    $full = [IO.Path]::GetFullPath($Path)
    $found = @([IO.Path]::GetPathRoot($full))
    foreach ($segment in $full.Substring($found[0].Length).Split([char[]]'\/', [StringSplitOptions]::RemoveEmptyEntries)) {
        $found = @(foreach ($dir in $found) {
                if ($segment -notmatch '[*?]') { [IO.Path]::Combine($dir, $segment) }
                elseif ([IO.Directory]::Exists($dir)) { [IO.Directory]::GetFileSystemEntries($dir, $segment) } # native-guard: hook hot path
            })
    }
    foreach ($file in $found) { if ([IO.File]::Exists($file)) { $file } } # native-guard: hook hot path
}

function Get-SzaPayloadTargets {
    # One object per file: path (a relative one joined to BaseDir) and item (the tool input, or its writes[] row).
    param([string]$Tool, $ToolInput, [string]$BaseDir)
    if ($null -eq $ToolInput) { return }
    $rows = if ($Tool -cnotin $SzaFileDoTextTools) { @{ path = $ToolInput.file_path; item = $ToolInput } }
    elseif ($ToolInput.host) { }
    elseif ($Tool -ceq 'mcp__filedo__replace_text') {
        if ($ToolInput.'dry-run' -ne $true) { foreach ($p in @($ToolInput.paths)) { @{ path = $p; item = $ToolInput; expand = $true } } }
    }
    elseif ($ToolInput.writes) { foreach ($w in @($ToolInput.writes)) { @{ path = $w.path; item = $w } } }
    else { @{ path = $ToolInput.path; item = $ToolInput } }

    foreach ($row in @($rows)) {
        $path = [string]$row.path
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (-not [IO.Path]::IsPathRooted($path)) { $path = Join-Path $BaseDir $path }
        $files = if ($row.expand -and $path -match '[*?]') { Expand-SzaWildcardPath $path } else { $path }
        foreach ($file in @($files)) { [pscustomobject]@{ path = [string]$file; item = $row.item } }
    }
}
