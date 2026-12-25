<#
muse-global-memory.ps1 - the second SessionStart hook of the Muse Code package (.muse-plugin/plugin.json).

A Claude Code session gets the user's global memory index through an `@` import in ~/.claude/CLAUDE.md. Muse Code
loads that file but does not expand the import (verified 2026-12-19, Muse Code 1.5.1), so the index rides here -
in every repository, as the import does. It is a hook of its own because Muse discards the whole output of a hook
whose stdout passes 16384 bytes: beside the invariants of session-start.ps1 the index would push both over.

The memory root is SZA_MEMORY_ROOT, else <claude home>/memory. An index too long for the ceiling is cut at a line
and says where the rest is. No index means no output. Claude Code never runs this file. Escape hatch: SZA_HOOKS_OFF=1.

Exit codes: 0 always - a session start is never worth blocking.
#>

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }
else {
    function Test-SzaFileDoPath([string]$Path, [string]$PathType = 'Any') { Test-Path -LiteralPath $Path -PathType $PathType } # native-guard: library absent
}

try {
    $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude' }
    $memRoot = if ($env:SZA_MEMORY_ROOT) { $env:SZA_MEMORY_ROOT } else { Join-Path $claudeHome 'memory' }
    $index = Join-Path $memRoot 'MEMORY.md'
    if (-not (Test-SzaFileDoPath -Path $index -PathType Leaf)) { exit 0 }
    $indexText = if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        Get-SzaFileDoText -Path $index -PreserveEol
    } else { Get-Content -LiteralPath $index -Raw -Encoding utf8 }
    $lines = @($indexText.TrimEnd() -split "\r?\n")
    if (-not ($lines -join '').Trim()) { exit 0 }

    $keep = $lines.Count
    do {
        $body = $lines[0..($keep - 1)] -join "`n"
        if ($keep -lt $lines.Count) { $body += "`n($($lines.Count - $keep) more lines: read ``$index``)" }
        $json = [pscustomobject]@{
            hookSpecificOutput = [pscustomobject]@{
                hookEventName     = 'SessionStart'
                additionalContext = "## Global memory`nFiles in ``$memRoot``; read one before acting on its line.`n$body`n"
            }
        } | ConvertTo-Json -Depth 4 -Compress
        $keep--
    } while ($keep -gt 0 -and [Text.Encoding]::UTF8.GetByteCount($json) -gt 16000)

    # Bytes, not the string: a redirected stdout inherits the console code page (see session-start.ps1).
    $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($json + "`n")
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
}
catch { }
exit 0
