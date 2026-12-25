# Trial-mode MCP server config helper for Claude Code robot children (CANONR-0762).
#
# Dot-sourced, never invoked. Defines functions only.
#
# WHY. Under SZA_PQ_TRIAL_CONTEXT=1 (S0041), Claude children launch with --strict-mcp-config so user-scope
# servers do not bloat every session start. That also drops the user-scope `filedo` stdio MCP server set up by
# filedo:FILEDO-1058. This helper checks whether `filedo` is on PATH and, when present (and not already declared
# by the repository's own .mcp.json), writes a per-ticket filedo MCP config beside the pass log so the child
# receives both the repository's .mcp.json (if any) and `filedo mcp` via `--mcp-config <configs...>`.
#
# FAIL-SOFT. When `filedo` is not on PATH, or when writing the per-ticket config file fails, the child still
# receives the repository's .mcp.json (if any) or no --mcp-config and starts normally.
#
# Compatible with PowerShell 5.1 and 7+, and safe to load under Set-StrictMode Latest.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Test-TrialFileDoOnPath {
    <#
    .SYNOPSIS
        Fast PATH scan for the `filedo` executable without invoking Get-Command.
    .PARAMETER PathEnv
        Explicit PATH string (for tests); omitted = the current process PATH.
    #>
    param([string] $PathEnv)

    $rawPath = if ($PSBoundParameters.ContainsKey('PathEnv')) {
        $PathEnv
    } else {
        [Environment]::GetEnvironmentVariable('PATH')
    }
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return $false }

    $exts = if ($env:OS -eq 'Windows_NT') { @('.exe', '.cmd', '.bat', '') } else { @('') }
    foreach ($dir in $rawPath.Split([IO.Path]::PathSeparator)) {
        $d = $dir.Trim().Trim('"')
        if (-not $d) { continue }
        foreach ($ext in $exts) {
            try {
                # native-guard: PATH scan loop (up to ~160 checks; ~20 ms/call vs <0.01 ms native)
                if ([IO.File]::Exists((Join-Path $d ('filedo' + $ext)))) { return $true }
            } catch {
                # Ignore malformed PATH entries.
            }
        }
    }
    return $false
}

function Test-TrialMcpConfigHasServer {
    <#
    .SYNOPSIS
        Whether an MCP JSON config file already defines a server with the given name under mcpServers.
        Fail-soft: returns $false when the file is missing, unreadable, or not valid JSON.
    #>
    param(
        [Parameter(Mandatory)][string] $Path,
        [string] $ServerName = 'filedo'
    )

    if (-not (Test-SzaFileDoPath -Path $Path -PathType Leaf)) { return $false }
    try {
        $text = Get-SzaFileDoText -Path $Path
        if ([string]::IsNullOrWhiteSpace($text)) { return $false }
        $doc = $text | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $doc -or -not ($doc.PSObject.Properties.Name -contains 'mcpServers') -or $null -eq $doc.mcpServers) {
            return $false
        }
        foreach ($prop in $doc.mcpServers.PSObject.Properties) {
            if ([string]$prop.Name -ieq $ServerName) { return $true }
        }
    } catch {
        return $false
    }
    return $false
}

function New-TrialFileDoMcpJson {
    <#
    .SYNOPSIS
        Compact single-line MCP config JSON declaring the `filedo` stdio MCP server.
    #>
    $doc = [ordered]@{
        mcpServers = [ordered]@{
            filedo = [ordered]@{
                type       = 'stdio'
                command    = 'filedo'
                args       = @('mcp')
                alwaysLoad = $true
            }
        }
    }
    return (ConvertTo-Json -InputObject $doc -Depth 4 -Compress)
}

function Resolve-TrialMcpConfigs {
    <#
    .SYNOPSIS
        Resolve the ordered list of --mcp-config file paths for a Claude trial child.
    .DESCRIPTION
        Returns @{ configs; filedoAdded; filedoFile; reason }:
          - includes <RepoRoot>/.mcp.json first when present,
          - appends <RunDir>/<TicketId>.filedo-mcp.json when `filedo` is on PATH and the repository's
            .mcp.json does not already declare a `filedo` server,
          - fails soft (keeps repo .mcp.json only, never throws) when `filedo` is absent or the file
            cannot be written.
    #>
    param(
        [Parameter(Mandatory)][string] $RepoRoot,
        [Parameter(Mandatory)][string] $RunDir,
        [Parameter(Mandatory)][string] $TicketId,
        [string] $PathEnv
    )

    $configs = [System.Collections.Generic.List[string]]::new()
    $repoMcp = Join-Path $RepoRoot '.mcp.json'
    $hasRepoMcp = (Test-SzaFileDoPath -Path $repoMcp -PathType Leaf)
    if ($hasRepoMcp) {
        $configs.Add($repoMcp)
        if (Test-TrialMcpConfigHasServer -Path $repoMcp -ServerName 'filedo') {
            return [pscustomobject]@{
                configs     = [string[]]$configs.ToArray()
                filedoAdded = $false
                filedoFile  = ''
                reason      = 'repo-defines-filedo'
            }
        }
    }

    $hasFileDo = if ($PSBoundParameters.ContainsKey('PathEnv')) {
        Test-TrialFileDoOnPath -PathEnv $PathEnv
    } else {
        Test-TrialFileDoOnPath
    }
    if (-not $hasFileDo) {
        return [pscustomobject]@{
            configs     = [string[]]$configs.ToArray()
            filedoAdded = $false
            filedoFile  = ''
            reason      = 'filedo-not-on-path'
        }
    }

    $safeId = if ([string]::IsNullOrWhiteSpace($TicketId)) { 'pass' } else { $TicketId }
    $filedoFile = Join-Path $RunDir ("{0}.filedo-mcp.json" -f $safeId)
    try {
        if (-not (Test-SzaFileDoPath -Path $RunDir -PathType Container)) {
            if (Test-SzaFileDoPath -Path $RunDir -PathType Leaf) {
                throw "run directory path is an existing file: $RunDir"
            }
            New-SzaFileDoDirectory -Path $RunDir -Permanent
        }
        Set-SzaFileDoText -Path $filedoFile -Content (New-TrialFileDoMcpJson) -Replace
        $configs.Add($filedoFile)
        return [pscustomobject]@{
            configs     = [string[]]$configs.ToArray()
            filedoAdded = $true
            filedoFile  = $filedoFile
            reason      = 'added'
        }
    } catch {
        return [pscustomobject]@{
            configs     = [string[]]$configs.ToArray()
            filedoAdded = $false
            filedoFile  = ''
            reason      = "write-failed: $($_.Exception.Message)"
        }
    }
}
