#requires -Version 7.0
<#
.SYNOPSIS
    Fast targeted tests for CANONR-0536 (a robot child starts without the owner's other plugins):
    the settings overlay builder in batch/_lean-plugins.ps1.

      1. Plugins: every listed plugin but the canon's own and the CLI's built-in ones is turned off,
         already-disabled ones included (a project may enable them); the canon plugin and the built-ins
         are never named.
      2. Skills: every skill the CLI syncs from the account (a folder with a SKILL.md two levels under
         skills/synced) is turned off under its anthropic-skills: name, except the browser tools' usage
         rules; the chart skill the CLI ships is turned off; a folder with no SKILL.md is ignored.
      3. The canon plugin alone and no synced folder still answers the chart skill; a listing that does
         not parse, and no CLI to ask, answer a fail-soft null, never a throw; an empty listing yields no ids.
      4. The listing is read from the CLI: a fake CLI that prints a plugin list is asked once per process
         and remembered; a CLI that exits non-zero answers null.
      5. The overlay is one compact JSON document with exactly the keys enabledPlugins and skillOverrides.

    Every case calls the functions directly against throwaway folders and a fake CLI. Nothing starts a real
    model and nothing touches the owner's configuration. The suite is designed to stay under the 5 s line;
    it takes -KeepScratch to leave the throwaway folders for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$harness = Join-Path $SourceRoot 'tools/harness'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('canonr0536-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

. (Join-Path $harness 'batch/_lean-plugins.ps1')

function New-ConfigDir([string]$Name, [string[]]$Skills, [string[]]$NoSkillFile = @()) {
    $dir = Join-Path $scratch $Name
    $bucket = Join-Path $dir 'skills/synced/bucket-1'
    New-Item -ItemType Directory -Force -Path $bucket | Out-Null
    foreach ($s in $Skills) {
        New-Item -ItemType Directory -Force -Path (Join-Path $bucket $s) | Out-Null
        Set-Content -LiteralPath (Join-Path $bucket "$s/SKILL.md") -Value "---`nname: $s`n---`n" -Encoding utf8
    }
    foreach ($s in $NoSkillFile) { New-Item -ItemType Directory -Force -Path (Join-Path $bucket $s) | Out-Null }
    return $dir
}

$listing = @(
    @{ id = 'sza@sza-unified-rules'; enabled = $true },
    @{ id = 'claude-code-setup@claude-plugins-official'; enabled = $true },
    @{ id = 'codex@openai-codex'; enabled = $false },
    @{ id = 'engineering@synced'; enabled = $true },
    @{ id = 'productivity@synced'; enabled = $true },
    @{ id = 'cc-plugin-privacy@builtin'; enabled = $true }
) | ConvertTo-Json -Compress

try {
    Test-Case 'every plugin but the canon and the built-ins is turned off, disabled ones too' {
        $ids = Get-LeanPluginList -ListJson $listing
        Assert-That ($ids.Count -eq 6) "the listing yielded $($ids.Count) ids, not 6"
        $r = New-LeanPassSettings -PluginIds $ids -ConfigDir (Join-Path $scratch 'no-such-config')
        $doc = $r.json | ConvertFrom-Json -AsHashtable
        $off = @($doc.enabledPlugins.Keys | Sort-Object)
        $want = @('claude-code-setup@claude-plugins-official', 'codex@openai-codex', 'engineering@synced', 'productivity@synced')
        Assert-That (($off -join ',') -ceq ($want -join ',')) "turned off: $($off -join ', ')"
        foreach ($k in $off) { Assert-That ($doc.enabledPlugins[$k] -eq $false) "$k is not false" }
        Assert-That (-not $doc.enabledPlugins.ContainsKey('sza@sza-unified-rules')) 'the canon plugin was named'
        Assert-That (-not $doc.enabledPlugins.ContainsKey('cc-plugin-privacy@builtin')) 'a built-in plugin was named'
        Assert-That ($r.plugins -eq 4) "the plugin count is $($r.plugins)"
    }

    Test-Case 'synced account skills and the chart skill are turned off, the browser rules and a SKILL-less folder are not' {
        $cfg = New-ConfigDir 'cfg-skills' @('docx', 'pdf', 'deep-research', 'chrome-browser', 'built-in-browser') @('stray-folder')
        $r = New-LeanPassSettings -PluginIds @('sza@sza-unified-rules') -ConfigDir $cfg
        $doc = $r.json | ConvertFrom-Json -AsHashtable
        Assert-That (-not $doc.ContainsKey('enabledPlugins')) 'enabledPlugins was written with nothing to turn off'
        $keys = @($doc.skillOverrides.Keys | Sort-Object)
        $want = @('anthropic-skills:deep-research', 'anthropic-skills:docx', 'anthropic-skills:pdf', 'dataviz')
        Assert-That (($keys -join ',') -ceq ($want -join ',')) "skills off: $($keys -join ', ')"
        foreach ($k in $keys) { Assert-That ($doc.skillOverrides[$k] -ceq 'off') "$k is '$($doc.skillOverrides[$k])', not off" }
        Assert-That ($r.skills -eq 4) "the skill count is $($r.skills)"
        # The bare name of a synced skill is never used: it would also turn off a CLI skill of the same name.
        Assert-That (-not $doc.skillOverrides.ContainsKey('deep-research')) 'a synced skill was named bare'
    }

    Test-Case 'the canon plugin alone still answers the chart skill; an unreadable or empty listing answers null' {
        $r = New-LeanPassSettings -PluginIds @('sza@sza-unified-rules') -ConfigDir (Join-Path $scratch 'no-such-config')
        $doc = $r.json | ConvertFrom-Json -AsHashtable
        Assert-That ((@($doc.skillOverrides.Keys) -join ',') -ceq 'dataviz') 'the chart skill alone was not answered'
        Assert-That ($null -eq (Get-LeanPluginList -ListJson 'not json at all')) 'an unparsable listing did not answer null'
        Assert-That ($null -eq (New-LeanPassSettings -PluginIds $null -ClaudePath '' -ConfigDir $scratch)) 'no CLI and no ids did not answer null'
        $empty = Get-LeanPluginList -ListJson '[]'
        Assert-That ($null -ne $empty -and @($empty).Count -eq 0) 'an empty listing did not answer an empty list'
    }

    Test-Case 'the listing is asked of the CLI once per process; a CLI that fails answers null' {
        $good = Join-Path $scratch 'good'
        New-Item -ItemType Directory -Path $good | Out-Null
        Set-Content -LiteralPath (Join-Path $good 'plugins.json') -Value $listing -Encoding utf8
        Set-Content -LiteralPath (Join-Path $good 'count.txt') -Value '' -Encoding ascii
        # The fake CLI answers `plugin list --json` from a file and counts how often it was asked.
        @'
@echo off
if "%~1"=="plugin" (
  echo x>>"%~dp0count.txt"
  type "%~dp0plugins.json"
  exit /b 0
)
exit /b 9
'@ | Set-Content -LiteralPath (Join-Path $good 'claude.cmd') -Encoding ascii
        $script:LeanPluginListCache = $null
        $first = Get-LeanPluginList -ClaudePath (Join-Path $good 'claude.cmd') -WorkingDirectory $good
        $second = Get-LeanPluginList -ClaudePath (Join-Path $good 'claude.cmd') -WorkingDirectory $good
        Assert-That ($first.Count -eq 6 -and $second.Count -eq 6) "the CLI listing yielded $($first.Count) then $($second.Count) ids"
        $asked = @(Get-Content -LiteralPath (Join-Path $good 'count.txt') | Where-Object { $_ -match 'x' }).Count
        Assert-That ($asked -eq 1) "the CLI was asked $asked times, not once"

        $bad = Join-Path $scratch 'bad'
        New-Item -ItemType Directory -Path $bad | Out-Null
        "@echo off`r`nexit /b 1`r`n" | Set-Content -LiteralPath (Join-Path $bad 'claude.cmd') -Encoding ascii
        $script:LeanPluginListCache = $null
        Assert-That ($null -eq (Get-LeanPluginList -ClaudePath (Join-Path $bad 'claude.cmd') -WorkingDirectory $bad)) 'a failing CLI did not answer null'
        $script:LeanPluginListCache = $null
    }

    Test-Case 'the overlay is one compact JSON document with only the two known keys' {
        $cfg = New-ConfigDir 'cfg-shape' @('xlsx')
        $r = New-LeanPassSettings -PluginIds @('engineering@synced') -ConfigDir $cfg
        Assert-That ($r.json -notmatch "[\r\n]") 'the overlay spans lines'
        $doc = $r.json | ConvertFrom-Json -AsHashtable
        Assert-That ((@($doc.Keys | Sort-Object) -join ',') -ceq 'enabledPlugins,skillOverrides') "keys: $(@($doc.Keys) -join ', ')"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host ("lean-plugins: {0} case(s), {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
