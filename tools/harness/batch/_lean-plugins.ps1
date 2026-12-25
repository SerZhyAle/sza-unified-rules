# The lean plugin set of one robot child (CANONR-0536).
#
# Dot-sourced, never invoked. Defines functions only; the one thing it remembers is the answer of the
# CLI's plugin listing, per process.
#
# WHY. A Claude Code child lists, at the start of every request, every skill and every tool of every plugin
# the OWNER installed for their own sessions (engineering, productivity, a desktop helper, plugin management,
# the document and office skills, the chart skill, and the connectors those plugins bring). A robot pass uses
# none of them - its lifecycle is the canon's own skills - yet it re-reads that list on each of its requests.
# Measured 2026-12-17: about 56 skills, about 30,000 characters, about 7,000 tokens per request.
#
# HOW. A settings overlay the child is started with (`--settings <file>`), never a file the owner's own sessions
# read: `enabledPlugins` turns every installed plugin except the canon's (and the CLI's own built-in ones) off,
# and `skillOverrides` turns off the account's synced skills (they are not a plugin) and the chart skill, which the
# CLI ships. The overlay names no connector, no tool and no model: the context trial (SZA_PQ_TRIAL_CONTEXT) still
# owns MCP and tool control, and the two switches are independent.
#
# FAIL-SOFT. A CLI that cannot list its plugins, or lists none to turn off, yields no overlay and the child
# launches exactly as before - a lean set is a saving, never a precondition of a pass.
#
# Compatible with PowerShell 5.1 and 7+, and safe to load under Set-StrictMode Latest.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:LeanPluginListCache = $null

# The canon's own plugin keeps its skills; the CLI's built-in plugins are its own features, not the owner's.
$script:LeanKeepPluginPattern = '^sza@|@builtin$'

# The prefix the CLI gives the skills it syncs from the owner's account, and the CLI-shipped skills a robot
# has no use for. A skillOverrides key must match one skill exactly (a wildcard is read as a name that is
# not there), so the synced ones are enumerated from disk by Get-LeanSyncedSkillNames.
$script:LeanSyncedSkillPrefix = 'anthropic-skills:'
$script:LeanBuiltinSkillsOff = @('dataviz')
# Synced skills a robot keeps: the usage rules of the browser tools, which stay for it because site checks use them.
$script:LeanSyncedSkillsKept = @('chrome-browser', 'built-in-browser')

function Get-LeanPluginList {
    <#
    .SYNOPSIS
        The ids of the plugins the CLI knows, from `<cli> plugin list --json`, or $null when it cannot say.
    .PARAMETER ClaudePath
        The CLI to ask.
    .PARAMETER WorkingDirectory
        Where to ask: a project-scope plugin is listed for the project it was installed in.
    .PARAMETER ListJson
        The listing itself, for a caller that already holds it (a test); the CLI is then not started.
    #>
    param(
        [string] $ClaudePath = '',
        [string] $WorkingDirectory = '',
        [string] $ListJson = ''
    )

    $text = $ListJson
    if ([string]::IsNullOrWhiteSpace($text)) {
        if ($null -ne $script:LeanPluginListCache) { return , $script:LeanPluginListCache }
        if ([string]::IsNullOrWhiteSpace($ClaudePath)) { return $null }
        try {
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $ClaudePath
            foreach ($a in @('plugin', 'list', '--json')) { $psi.ArgumentList.Add($a) }
            if ($WorkingDirectory -and (Test-SzaFileDoPath -Path $WorkingDirectory -PathType Container)) { $psi.WorkingDirectory = $WorkingDirectory }
            $psi.UseShellExecute = $false
            $psi.RedirectStandardInput = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            $proc.StandardInput.Close()
            $out = $proc.StandardOutput.ReadToEndAsync()
            $err = $proc.StandardError.ReadToEndAsync()
            if (-not $proc.WaitForExit(30000)) {
                $procName = ''; try { $procName = "$($proc.ProcessName).exe" } catch { }
                $stopped = $false
                if (Test-SzaFunction Stop-SzaFileDoProcess) {
                    try { $null = Stop-SzaFileDoProcess -ProcessId $proc.Id -Name $procName -Tree -Force; $stopped = $true } catch { }
                }
                if (-not $stopped) { & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null }
                return $null
            }
            if ($proc.ExitCode -ne 0) { return $null }
            [void]$err.Wait(2000)
            $text = [string]$out.Result
        } catch {
            return $null
        }
    }

    try { $rows = @($text | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
    $ids = @()
    foreach ($row in $rows) {
        if ($null -ne $row -and $row.PSObject.Properties.Name -contains 'id' -and -not [string]::IsNullOrWhiteSpace([string]$row.id)) {
            $ids += [string]$row.id
        }
    }
    if ([string]::IsNullOrWhiteSpace($ListJson)) { $script:LeanPluginListCache = [string[]]$ids }
    return , ([string[]]$ids)
}

function Get-LeanSyncedSkillNames {
    <#
    .SYNOPSIS
        The names of the skills the CLI syncs from the owner's account: every folder holding a SKILL.md two
        levels under <config dir>/skills/synced. Empty when the folder is not there.
    #>
    param([string] $ConfigDir = '')

    if ([string]::IsNullOrWhiteSpace($ConfigDir)) {
        $ConfigDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    }
    $root = Join-Path $ConfigDir 'skills/synced'
    if (-not (Test-SzaFileDoPath -Path $root -PathType Container)) { return @() }
    $queries = @(foreach ($bucket in @(Get-SzaFileDoChildDirectories -Path $root)) { @{ Path = $bucket; Type = 'dir' } })
    $found = Get-SzaFileDoListingSet -Query $queries
    $skillDirs = [Collections.Generic.List[string]]::new()
    $manifestPaths = [Collections.Generic.List[string]]::new()
    foreach ($skills in $found) {
        foreach ($skill in $skills) {
            $skillDirs.Add([string]$skill)
            $manifestPaths.Add((Join-Path $skill 'SKILL.md'))
        }
    }
    $names = @()
    if ($manifestPaths.Count -gt 0) {
        $hasManifest = @(Test-SzaFileDoPaths -Path $manifestPaths.ToArray() -PathType Leaf)
        $names = @(for ($i = 0; $i -lt $skillDirs.Count; $i++) {
                if ($hasManifest[$i]) { [IO.Path]::GetFileName($skillDirs[$i]) }
            })
    }
    return @($names | Sort-Object -Unique)
}

function New-LeanPassSettings {
    <#
    .SYNOPSIS
        The settings overlay of a lean robot child, as @{ json; plugins; skills }, or $null when there is nothing
        to turn off or the CLI could not list its plugins.
    .PARAMETER ClaudePath
        The CLI to ask for its plugins.
    .PARAMETER WorkingDirectory
        The project the pass runs in.
    .PARAMETER PluginIds
        The plugin ids already known (a test); the CLI is then not started.
    .PARAMETER ConfigDir
        The CLI's config folder, for the synced skills; empty = CLAUDE_CONFIG_DIR, else ~/.claude.
    #>
    param(
        [string] $ClaudePath = '',
        [string] $WorkingDirectory = '',
        [string[]] $PluginIds = $null,
        [string] $ConfigDir = ''
    )

    $ids = if ($null -ne $PluginIds) { @($PluginIds) } else { Get-LeanPluginList -ClaudePath $ClaudePath -WorkingDirectory $WorkingDirectory }
    if ($null -eq $ids) { return $null }

    $plugins = [ordered]@{}
    foreach ($id in @($ids | Sort-Object -Unique)) {
        if ($id -notmatch $script:LeanKeepPluginPattern) { $plugins[$id] = $false }
    }
    $skills = [ordered]@{}
    foreach ($name in @(Get-LeanSyncedSkillNames -ConfigDir $ConfigDir)) {
        if ($script:LeanSyncedSkillsKept -notcontains $name) { $skills[$script:LeanSyncedSkillPrefix + $name] = 'off' }
    }
    foreach ($name in $script:LeanBuiltinSkillsOff) { $skills[$name] = 'off' }
    if ($plugins.Count -eq 0 -and $skills.Count -eq 0) { return $null }

    $doc = [ordered]@{}
    if ($plugins.Count -gt 0) { $doc['enabledPlugins'] = $plugins }
    if ($skills.Count -gt 0) { $doc['skillOverrides'] = $skills }
    return @{
        json    = (ConvertTo-Json -InputObject $doc -Depth 4 -Compress)
        plugins = $plugins.Count
        skills  = $skills.Count
    }
}
