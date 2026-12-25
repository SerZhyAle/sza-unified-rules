#requires -Version 7.0
<#
.SYNOPSIS
    Install or check the shared global "Project rules (every repository)" section across all supported agents.

.DESCRIPTION
    Reads the canonical section delimited by <!-- sza-global-rules:start --> and <!-- sza-global-rules:end -->
    from templates/agent-rules.md (single source of truth) and installs or updates ONLY that section inside
    each selected agent's user-level instruction file:
      claude         -> <HomeDir>/.claude/CLAUDE.md
      codex          -> <HomeDir>/.codex/AGENTS.md
      gemini         -> <HomeDir>/.gemini/GEMINI.md
      zcode          -> <HomeDir>/.zcode/AGENTS.md
      vibe           -> <HomeDir>/.vibe/AGENTS.md
      copilot        -> <HomeDir>/.copilot/copilot-instructions.md
      copilot-vscode -> <AppDataDir>/Code/User/prompts/copilot_instruction.instructions.md
      cline          -> <DocumentsDir>/Cline/Rules/sza-global-rules.md
      kimi           -> <HomeDir>/.kimi-code/AGENTS.md

    Also strips any legacy hand-made <!-- own-programs-first:start/end --> block once superseded by the
    canonical section. All other sections and headings in an existing file are preserved untouched. Opt-in:
    never invoked automatically by deploy.ps1 or check-compliance.ps1. Writes UTF-8 without BOM.

    Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
      0  all targets clean, updated, or dry-run completed
      1  -Check found missing or drifted target(s), or a file write failed
      2  could not verify (missing/unreadable template, missing delimiter markers, or invalid -HomeDir)
#>
[CmdletBinding()]
param(
    [switch] $Check,
    [switch] $DryRun,
    [string] $HomeDir = $HOME,
    [string] $AppDataDir = '',
    [string] $DocumentsDir = '',
    [ValidateSet('claude', 'codex', 'gemini', 'zcode', 'vibe', 'copilot', 'copilot-vscode', 'cline', 'kimi')]
    [string[]] $Targets = @('claude', 'codex', 'gemini', 'zcode', 'vibe', 'copilot', 'copilot-vscode', 'cline', 'kimi'),
    [string] $TemplatePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'templates/agent-rules.md')
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

if ([string]::IsNullOrWhiteSpace($HomeDir)) {
    Write-Error 'install-agent-rules: -HomeDir is empty - cannot verify' -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $TemplatePath -PathType Leaf)) {
    Write-Error "install-agent-rules: template not found at '$TemplatePath' - cannot verify" -ErrorAction Continue
    exit 2
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$templateText = Get-SzaFileDoText -Path $TemplatePath -PreserveEol
$m = [regex]::Match($templateText, '(?s)<!--\s*sza-global-rules:start\s*-->\r?\n(.*?)\r?\n<!--\s*sza-global-rules:end\s*-->')
if (-not $m.Success) {
    Write-Error "install-agent-rules: markers sza-global-rules:start/end not found in '$TemplatePath' - cannot verify" -ErrorAction Continue
    exit 2
}
$canonical = ($m.Groups[1].Value -replace "`r`n", "`n").Trim()
if ($canonical -notmatch '^## Project rules \(every repository\)') {
    Write-Error "install-agent-rules: canonical block does not start with '## Project rules (every repository)' - cannot verify" -ErrorAction Continue
    exit 2
}

$isLiveHome = $false
try {
    $isLiveHome = ([IO.Path]::GetFullPath($HomeDir).TrimEnd('\', '/') -ieq [IO.Path]::GetFullPath($HOME).TrimEnd('\', '/'))
} catch { $isLiveHome = $false }

$resolvedAppData = if (-not [string]::IsNullOrWhiteSpace($AppDataDir)) {
    $AppDataDir
} elseif ($isLiveHome -and -not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
    $env:APPDATA
} else {
    Join-Path $HomeDir 'AppData/Roaming'
}

$resolvedDocs = if (-not [string]::IsNullOrWhiteSpace($DocumentsDir)) {
    $DocumentsDir
} elseif ($isLiveHome) {
    $myDocs = [Environment]::GetFolderPath('MyDocuments')
    if (-not [string]::IsNullOrWhiteSpace($myDocs)) { $myDocs } else { Join-Path $HomeDir 'Documents' }
} else {
    Join-Path $HomeDir 'Documents'
}

$targetPath = [ordered]@{
    claude           = Join-Path $HomeDir '.claude/CLAUDE.md'
    codex            = Join-Path $HomeDir '.codex/AGENTS.md'
    gemini           = Join-Path $HomeDir '.gemini/GEMINI.md'
    zcode            = Join-Path $HomeDir '.zcode/AGENTS.md'
    vibe             = Join-Path $HomeDir '.vibe/AGENTS.md'
    copilot          = Join-Path $HomeDir '.copilot/copilot-instructions.md'
    'copilot-vscode' = Join-Path $resolvedAppData 'Code/User/prompts/copilot_instruction.instructions.md'
    cline            = Join-Path $resolvedDocs 'Cline/Rules/sza-global-rules.md'
    kimi             = Join-Path $HomeDir '.kimi-code/AGENTS.md'
}

$sectionRe = [regex]::new('(?ms)^## Project rules \(every repository\)[^\n]*\n.*?(?=\n#{1,2} |\z)')
$legacyOwnRe = [regex]::new('(?ms)\n*(?:^## Own programs first[^\n]*\n+)?<!--\s*own-programs-first:start\s*-->.*?<!--\s*own-programs-first:end\s*-->[ \t]*\n*')
$driftCount = 0
$errorCount = 0
$updatedCount = 0

foreach ($t in ($Targets | Select-Object -Unique)) {
    $filePath = $targetPath[$t]
    if (-not (Test-SzaFileDoPath -Path $filePath -PathType Leaf)) {
        $newText = "# Global agent rules`n`n$canonical`n"
        if ($Check) {
            Write-Host ("DRIFT   {0,-14} {1} (missing file)" -f $t, $filePath)
            $driftCount++
        }
        elseif ($DryRun) {
            Write-Host ("CREATE  {0,-14} {1} (dry-run)" -f $t, $filePath)
            $updatedCount++
        }
        else {
            try {
                $parent = Split-Path -Parent $filePath
                if ($parent -and -not (Test-SzaFileDoPath -Path $parent -PathType Container)) {
                    New-SzaFileDoDirectory -Path $parent -Permanent
                }
                Set-SzaFileDoText -Path $filePath -Content $newText -Replace
                Write-Host ("CREATED {0,-14} {1}" -f $t, $filePath)
                $updatedCount++
            }
            catch {
                Write-Error "install-agent-rules: failed writing '$filePath': $_" -ErrorAction Continue
                $errorCount++
            }
        }
        continue
    }

    $raw = Get-SzaFileDoText -Path $filePath -PreserveEol
    $eol = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
    $norm = $raw -replace "`r`n", "`n"

    $hadLegacy = $legacyOwnRe.IsMatch($norm)
    $cleaned = if ($hadLegacy) { ($legacyOwnRe.Replace($norm, "`n").TrimEnd("`n") + "`n") } else { $norm }

    $match = $sectionRe.Match($cleaned)
    $status = 'ok'
    $nextNorm = $cleaned

    if ($match.Success) {
        $existingTrimmed = $match.Value.TrimEnd("`n", ' ', "`t")
        if ($existingTrimmed -ceq $canonical) {
            $status = if ($hadLegacy) { 'legacy-block' } else { 'ok' }
        }
        else {
            $status = if ($hadLegacy) { 'drift+legacy' } else { 'drift' }
            $prefix = $cleaned.Substring(0, $match.Index)
            $suffix = $cleaned.Substring($match.Index + $match.Length)
            if ($suffix.Length -gt 0) {
                $suffix = "`n" + $suffix.TrimStart("`n")
                $nextNorm = $prefix + $canonical + "`n" + $suffix
            }
            else {
                $nextNorm = $prefix + $canonical + "`n"
            }
        }
    }
    else {
        $status = if ($hadLegacy) { 'missing-section+legacy' } else { 'missing-section' }
        $trimmed = $cleaned.TrimEnd("`n", ' ', "`t")
        if ([string]::IsNullOrEmpty($trimmed)) {
            $nextNorm = $canonical + "`n"
        }
        else {
            $nextNorm = $trimmed + "`n`n" + $canonical + "`n"
        }
    }

    if ($status -eq 'ok') {
        Write-Host ("OK      {0,-14} {1}" -f $t, $filePath)
        continue
    }

    if ($Check) {
        Write-Host ("DRIFT   {0,-14} {1} ({2})" -f $t, $filePath, $status)
        $driftCount++
    }
    elseif ($DryRun) {
        Write-Host ("UPDATE  {0,-14} {1} ({2}, dry-run)" -f $t, $filePath, $status)
        $updatedCount++
    }
    else {
        try {
            $outText = if ($eol -eq "`r`n") { $nextNorm -replace "`n", "`r`n" } else { $nextNorm }
            Set-SzaFileDoText -Path $filePath -Content $outText -Replace
            Write-Host ("UPDATED {0,-14} {1} ({2})" -f $t, $filePath, $status)
            $updatedCount++
        }
        catch {
            Write-Error "install-agent-rules: failed writing '$filePath': $_" -ErrorAction Continue
            $errorCount++
        }
    }
}

if ($errorCount -gt 0) {
    Write-Host "install-agent-rules: FAILED ($errorCount write error(s))"
    exit 1
}
if ($Check -and $driftCount -gt 0) {
    Write-Host "install-agent-rules: DRIFT ($driftCount of $($Targets.Count) target(s) need update)"
    exit 1
}
Write-Host ("install-agent-rules: OK (mode={0} targets={1} changed={2})" -f $(if ($Check) { 'check' } elseif ($DryRun) { 'dry-run' } else { 'apply' }), $Targets.Count, $updatedCount)
exit 0
