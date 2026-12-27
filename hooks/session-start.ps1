<#
session-start.ps1 - inject the canon's hard invariants into the session context.

Fires only when the working directory belongs to a repo that has adopted the canon (an .sza-canon.json
stamp at the repo root). That keeps the injection self-limiting: an unrelated project never pays for it,
and an SZA project always carries the hard invariants.

It also appends the type memory of the session's user (tools/memory/memory.ps1): the index of every
<memory root>/types/<tag>/ whose type.json matches this stamp's overlay, channels, site kind or role. The memory
root is SZA_MEMORY_ROOT, else <claude home>/memory; no folder there means nothing is appended.

The Claude CLI keeps only a preview of a hook text past 10,000 characters, counted per hook. hooks.json therefore
registers this script twice: -Part Invariants and -Part TypeMemory. A type memory of 9,000 characters or more names
the folders and index files instead of quoting them. -Part All (the default, for Muse Code and Antigravity, which
register the script once) keeps both in one output.

Under Muse Code (MUSE_PLUGIN_ROOT set) an output near that host's 16384-byte ceiling names the type memory folder
instead of quoting the indexes, so the invariants are never lost with it.

When the plugin runs from a cache folder named by its version and a higher version folder sits beside it, one
line asks for a session restart.

Exits 0 with the SessionStart hookSpecificOutput shape, or 0 with no output when the repo is not an
adopter. It can never block a session.
#>
param([ValidateSet('All', 'Invariants', 'TypeMemory')][string]$Part = 'All')
$ErrorActionPreference = 'Stop'

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }
else {
    function Test-SzaFileDoPath([string]$Path, [string]$PathType = 'Any') { Test-Path -LiteralPath $Path -PathType $PathType } # native-guard: library absent
    function Test-SzaFileDoPaths([string[]]$Path) { foreach ($p in $Path) { Test-Path -LiteralPath $p } } # native-guard: library absent
}

function Read-SessionText([string]$Path) {
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return (Get-Content -LiteralPath $Path -Raw -Encoding utf8)
}

# Several files in one compiled call (CANONR-1304): single reads in a row would load lazy modules and start the
# resident FileDO server. A path with no text here is left to Read-SessionText.
function Read-SessionTexts([string[]]$Path) {
    $map = @{}
    if ($script:HasFileDoCli -and $null -ne ($cli = Resolve-SzaFileDoCli) -and $null -ne ($fast = Get-SzaFileDoFast)) {
        $run = $fast::ReadTexts($cli, [string[]]@($Path | ForEach-Object { ConvertTo-SzaFileDoFullPath $_ }))
        if ($null -ne $run -and $run.Ok) {
            for ($i = 0; $i -lt $Path.Count; $i++) { if ($run.Answers[$i] -is [string]) { $map[$Path[$i]] = $run.Answers[$i] } }
        }
    }
    return $map
}

function Get-SessionDirectories([string]$Path, [switch]$IncludeHidden) {
    if ($null -ne ($cli = Resolve-SzaFileDoCli) -and $null -ne ($fast = Get-SzaFileDoFast)) {
        $run = $fast::ChildDirectories($cli, (ConvertTo-SzaFileDoFullPath $Path), [bool]$IncludeHidden)
        if ($null -ne $run -and $run.Ok) { return $run.Answers }
    }
    $WarningPreference = 'SilentlyContinue'
    return (Get-SzaFileDoChildDirectories -Path $Path -IncludeHidden:$IncludeHidden)
}

try {
    $raw = [Console]::In.ReadToEnd()
    $cwd = $null
    $isAgy = $false
    if ($raw) {
        try {
            $inObj = $raw | ConvertFrom-Json
            if ($null -ne $inObj) {
                $isAgy = ($null -ne $inObj.PSObject.Properties['hookEventName']) -or ($null -ne $inObj.PSObject.Properties['workspacePaths'])
                if ($null -ne $inObj.PSObject.Properties['cwd']) { $cwd = [string]$inObj.cwd }
                if (-not $cwd -and $null -ne $inObj.PSObject.Properties['workspacePaths'] -and @($inObj.workspacePaths).Count -gt 0) {
                    $cwd = [string]$inObj.workspacePaths[0]
                }
            }
        } catch { $cwd = $null }
    }
    if (-not $cwd) { $cwd = (Get-Location).Path }

    # Walk up to the repo root, stopping at the drive root.
    $dir = $cwd
    $stamp = $null
    $ancestors = @(while ($dir) {
            $dir
            $parent = Split-Path $dir -Parent
            $dir = if ($parent -ne $dir) { $parent } else { $null }
        })
    # Per level: the stamp, then the .git that ends the walk.
    $marks = @(foreach ($a in $ancestors) { Join-Path $a '.sza-canon.json'; Join-Path $a '.git' })
    $there = @(Test-SzaFileDoPaths -Path $marks)
    for ($i = 0; $i -lt $ancestors.Count; $i++) {
        $dir = $ancestors[$i]
        if ($there[2 * $i]) { $stamp = $marks[2 * $i]; break }
        if ($there[2 * $i + 1]) { break }
    }

    if ($isAgy -and $dir -and $null -ne $inObj) {
        try {
            $convId = if ($null -ne $inObj.PSObject.Properties['conversationId']) { [string]$inObj.conversationId } else { '' }
            $txPath = if ($null -ne $inObj.PSObject.Properties['transcriptPath']) { [string]$inObj.transcriptPath } else { '' }
            if ($convId -and $txPath -and $txPath -notmatch '[\\/]antigravity-cli[\\/]') {
                $slug = [regex]::Replace([string]$dir, '[^A-Za-z0-9]', '-').ToLowerInvariant()
                $occDir = Join-Path ([Environment]::GetFolderPath('UserProfile')) ".gemini\sza-occupancy\$slug"
                if ($script:HasFileDoCli) {
                    $WarningPreference = 'SilentlyContinue'
                    New-SzaFileDoDirectory -Path $occDir -Permanent
                } elseif (-not [IO.Directory]::Exists($occDir)) { # native-guard: FileDO-absent fallback
                    $null = [IO.Directory]::CreateDirectory($occDir)
                }
                $occJson = ([ordered]@{ transcript = $txPath; workspace = $dir } | ConvertTo-Json -Compress)
                $occFile = Join-Path $occDir "$convId.json"
                if ($script:HasFileDoCli) {
                    $WarningPreference = 'SilentlyContinue'
                    Set-SzaFileDoText -Path $occFile -Content $occJson -Replace
                } else {
                    [IO.File]::WriteAllText($occFile, $occJson, (New-Object System.Text.UTF8Encoding $false))
                }
            }
        } catch { }
    }

    if (-not $stamp) { exit 0 }

    $pluginRoot = Split-Path $PSScriptRoot -Parent
    $invariants = Join-Path $pluginRoot 'rules/INVARIANTS.md'
    if (-not (Test-SzaFileDoPath -Path $invariants)) {
        $linkTarget = ''
        $usedFileDoInfo = $false
        if ($script:HasFileDoCli) {
            $WarningPreference = 'SilentlyContinue'
            $infoRes = Invoke-SzaFileDoJson -Operation 'info' -Arguments @($PSScriptRoot, 'info') -AllowExitCodes @(0, 11)
            if ($infoRes.Available) {
                $usedFileDoInfo = $true
                if ($infoRes.Ok -and $infoRes.Json.data -and $infoRes.Json.data.PSObject.Properties['isLink'] -and $infoRes.Json.data.isLink -and $infoRes.Json.data.linkTarget) {
                    $linkTarget = [string]$infoRes.Json.data.linkTarget
                }
            }
        }
        if (-not $usedFileDoInfo) {
            $hookDirItem = Get-Item -LiteralPath $PSScriptRoot -Force -ErrorAction SilentlyContinue
            if ($hookDirItem -and $hookDirItem.Target) { $linkTarget = [string](@($hookDirItem.Target)[0]) }
        }
        if ($linkTarget) {
            $realRoot = Split-Path $linkTarget -Parent
            $invariants = Join-Path $realRoot 'rules/INVARIANTS.md'
            if (-not $script:HasFileDoCli) {
                $realFdCli = Join-Path $realRoot 'tools/harness/lib/filedo-cli.ps1'
                if ([IO.File]::Exists($realFdCli)) { # native-guard: probes for the library before it is loaded
                    . $realFdCli
                    $script:HasFileDoCli = $true
                }
            }
        }
    }
    if (-not (Test-SzaFileDoPath -Path $invariants)) { exit 0 }

    $texts = Read-SessionTexts @($invariants, $stamp)
    $text = if ($texts.ContainsKey($invariants)) { $texts[$invariants] } else { Read-SessionText $invariants }

    $overlay = ''
    $model = ''
    $parsed = $null
    try {
        $parsed = $(if ($texts.ContainsKey($stamp)) { $texts[$stamp] } else { Read-SessionText $stamp }) | ConvertFrom-Json
        if ($parsed.overlay) { $overlay = " Overlay $($parsed.overlay -join ',')." }
        if ($parsed.canon -and $parsed.canon.model) { $model = " Consumption model: $($parsed.canon.model)." }
    }
    catch { }

    # Type memory (tools/memory/memory.ps1): the index of every memory type whose type.json matches this stamp.
    # The global index reaches every session through the user's CLAUDE.md import; a type index has no such
    # route, because it depends on the project, so it rides here. A broken type folder is skipped, never fatal.
    $typeMemory = ''
    $typeNames = ''
    try {
        $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude' }
        $memRoot = if ($env:SZA_MEMORY_ROOT) { $env:SZA_MEMORY_ROOT } else { Join-Path $claudeHome 'memory' }
        $typesDir = Join-Path $memRoot 'types'
        if ($parsed -and (Test-SzaFileDoPath -Path $typesDir)) {
            $have = @{ overlay = @($parsed.overlay); channels = @($parsed.channels); site = @($parsed.site.kind); role = @($parsed.role) }
            $typeDirs = if ($script:HasFileDoCli) {
                @(Get-SessionDirectories -Path $typesDir | Sort-Object { [IO.Path]::GetFileName($_) })
            } else {
                @(Get-ChildItem -LiteralPath $typesDir -Directory | Sort-Object Name | ForEach-Object FullName)
            }
            $files = @(foreach ($t in $typeDirs) { Join-Path $t 'type.json'; Join-Path $t 'MEMORY.md' })
            $there = @(if ($files.Count) { Test-SzaFileDoPaths -Path $files })
            $present = @(for ($i = 0; $i -lt $files.Count; $i++) { if ($there[$i]) { $files[$i] } })
            $texts = if ($present.Count -gt 1) { Read-SessionTexts $present } else { @{} }
            $at = -2
            foreach ($tPath in $typeDirs) {
                $at += 2
                try {
                    $tName = [IO.Path]::GetFileName($tPath)
                    $spec = Join-Path $tPath 'type.json'
                    $index = Join-Path $tPath 'MEMORY.md'
                    if (-not $there[$at] -or -not $there[$at + 1]) { continue }
                    $def = $(if ($texts.ContainsKey($spec)) { $texts[$spec] } else { Read-SessionText $spec }) | ConvertFrom-Json
                    $hit = $false
                    foreach ($key in 'overlay', 'channels', 'site', 'role') {
                        # An absent key reads as $null on both sides, and @($null) contains $null.
                        $want = @($def.match.$key | Where-Object { $_ })
                        if($want.Count -and @($want | Where-Object { $have[$key] -contains $_ }).Count) { $hit = $true }
                    }
                    if (-not $hit) { continue }
                    $lines = $(if ($texts.ContainsKey($index)) { $texts[$index] } else { Read-SessionText $index }).TrimEnd()
                    if (-not $lines) { continue }
                    $typeMemory += "`n## Type memory: $tName - $($def.title)`nFiles in ``$tPath``; read one before acting on its line.`n$lines`n"
                    $typeNames += "`n## Type memory: $tName - $($def.title)`nFiles in ``$tPath``; index ``$index``.`n"
                }
                catch { }
            }
        }
    }
    catch { $typeMemory = ''; $typeNames = '' }

    $header = @"
This repository has adopted the SZA Unified Rules canon.$overlay$model
The full rule set and working skills ship with the ``sza`` plugin.
The lines below are the hard invariants; everything else lives in the reference docs and the skills.

"@

    # A session keeps the plugin version it started with. Installed from the cache, the plugin root is the folder
    # sza/<version>; a higher sibling means this session runs superseded code. Folder names only, to stay fast.
    try {
        $running = $null
        if ([version]::TryParse((Split-Path $pluginRoot -Leaf), [ref]$running)) {
            $newest = $running
            $siblings = if ($script:HasFileDoCli) {
                @(Get-SessionDirectories -Path (Split-Path $pluginRoot -Parent) -IncludeHidden)
            } else {
                @([IO.Directory]::GetDirectories((Split-Path $pluginRoot -Parent)))
            }
            foreach ($d in $siblings) {
                $v = $null
                if ([version]::TryParse([IO.Path]::GetFileName($d), [ref]$v) -and $v -gt $newest) { $newest = $v }
            }
            if ($newest -gt $running) { $header += "`nplugin cache is older than installed ${newest}: restart the session`n" }
        }
    }
    catch { }

    function ConvertTo-HookJson([string]$context) {
        $payload = if ($isAgy) {
            [pscustomobject]@{
                injectSteps = @(
                    [pscustomobject]@{
                        systemMessage = [pscustomobject]@{
                            systemMessage = $context
                        }
                    }
                )
            }
        } else {
            [pscustomobject]@{
                hookSpecificOutput = [pscustomobject]@{
                    hookEventName     = 'SessionStart'
                    additionalContext = $context
                }
            }
        }
        $payload | ConvertTo-Json -Depth 5 -Compress
    }
    $context = switch ($Part) {
        'Invariants' { $header + $text }
        'TypeMemory' {
            if ($typeMemory.Length -lt 9000) { $typeMemory }
            else { "Type memory is too long to quote here. Read each index below before acting in its area.`n$typeNames" }
        }
        default { $header + $text + $typeMemory }
    }
    if (-not $context) { exit 0 }
    $json = ConvertTo-HookJson $context

    # Muse Code discards the whole output of a hook whose stdout passes 16384 bytes, invariants included
    # (verified 2026-12-19, Muse Code 1.5.1). The optional part gives way first: the type memory is named, not quoted.
    if ($Part -eq 'All' -and $env:MUSE_PLUGIN_ROOT -and $typeMemory -and [Text.Encoding]::UTF8.GetByteCount($json) -gt 16000) {
        $json = ConvertTo-HookJson ($header + $text + "`nType memory is over this host's limit: read the MEMORY.md of the folders under ``$typesDir`` that match this repository.`n")
    }

    # Write the BYTES, not the string: a redirected stdout inherits the console code page, and on a
    # Cyrillic Windows console (866 where this was measured) that maps the canon's own section sign and
    # Cyrillic letters onto single bytes the reader then decodes as UTF-8. The result is a control
    # character inside a JSON string, so the whole injection is discarded with a parse error and the
    # invariants never reach the session - measured 2026-09-18 as 420 discarded injections across 391
    # sessions, all of them silent except the error banner.
    $bytes = (New-Object System.Text.UTF8Encoding $false).GetBytes($json + "`n")
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
    exit 0
}
catch {
    Write-Error "sza session-start hook: $_" -ErrorAction Continue
    exit 1
}
