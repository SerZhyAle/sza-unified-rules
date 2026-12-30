#requires -Version 7.0
<#
.SYNOPSIS
    Install or check the Codex hooks (AGENT-MESSAGES 0.1, FileDO program guard) from templates/codex-hooks.json.

.DESCRIPTION
    Single source of truth: templates/codex-hooks.json, rendered with the resolved -HooksDir
    (replacing {{HOOKS_DIR}}) and merged non-destructively into <HomeDir>/.codex/hooks.json
    (or $env:CODEX_HOME/hooks.json when -HomeDir is not explicitly passed, or -TargetPath).
    Preserves unrelated events and non-managed entries. Never modifies config.toml. Writes
    UTF-8 without BOM.

    Codex requires interactive /hooks trust approval for newly installed or modified hooks
    (or --dangerously-bypass-hook-trust for headless automation).

    Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
      0  target clean, created, updated, or dry-run completed
      1  template invalid, -Check found missing or drifted managed entry, or write failed
      2  cannot verify (empty -HomeDir, missing template/-HooksDir/hook scripts, or invalid JSON)
#>
[CmdletBinding()]
param(
    [switch] $Check,
    [switch] $DryRun,
    [string] $HomeDir = $HOME,
    [string] $TargetPath = '',
    [string] $TemplatePath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'templates/codex-hooks.json'),
    [string] $HooksDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'hooks')
)
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$explicitHome = $PSBoundParameters.ContainsKey('HomeDir')
if ([string]::IsNullOrWhiteSpace($TargetPath) -and [string]::IsNullOrWhiteSpace($HomeDir)) {
    if ($explicitHome -or [string]::IsNullOrWhiteSpace($env:CODEX_HOME)) {
        Write-Error 'install-codex-hooks: -HomeDir is empty - cannot verify' -ErrorAction Continue
        exit 2
    }
}
if (-not (Test-SzaFileDoPath -Path $TemplatePath -PathType Leaf)) {
    Write-Error "install-codex-hooks: template not found at '$TemplatePath' - cannot verify" -ErrorAction Continue
    exit 2
}
if ([string]::IsNullOrWhiteSpace($HooksDir) -or -not (Test-SzaFileDoPath -Path $HooksDir -PathType Container)) {
    Write-Error "install-codex-hooks: hooks directory not found at '$HooksDir' - cannot verify" -ErrorAction Continue
    exit 2
}

$fullHooksDir = [IO.Path]::GetFullPath($HooksDir).TrimEnd('\', '/')
$guardScript = Join-Path $fullHooksDir 'guard-agent-messages.ps1'
$stopScript = Join-Path $fullHooksDir 'on-stop-agent-messages.ps1'
$programScript = Join-Path $fullHooksDir 'guard-filedo-mcp-program.ps1'
if (-not (Test-SzaFileDoPath -Path $programScript -PathType Leaf)) {
    Write-Error "install-codex-hooks: missing hook script '$programScript' - cannot verify" -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $guardScript -PathType Leaf)) {
    Write-Error "install-codex-hooks: missing hook script '$guardScript' - cannot verify" -ErrorAction Continue
    exit 2
}
if (-not (Test-SzaFileDoPath -Path $stopScript -PathType Leaf)) {
    Write-Error "install-codex-hooks: missing hook script '$stopScript' - cannot verify" -ErrorAction Continue
    exit 2
}

function Test-JsonObject($Obj) {
    return ($null -ne $Obj -and $Obj -isnot [string] -and $Obj -isnot [ValueType] -and $Obj -isnot [array])
}

function Get-EntryCommandStrings($Entry) {
    $cmds = [Collections.Generic.List[string]]::new()
    if (-not (Test-JsonObject $Entry)) { return @() }
    $hp = $Entry.PSObject.Properties['hooks']
    if ($null -eq $hp -or $null -eq $hp.Value) { return @() }
    foreach ($h in @($hp.Value)) {
        if (-not (Test-JsonObject $h)) { continue }
        foreach ($prop in @('command', 'commandWindows')) {
            $p = $h.PSObject.Properties[$prop]
            if ($null -ne $p -and $null -ne $p.Value) {
                $cmds.Add([string]$p.Value)
            }
        }
    }
    return @($cmds)
}

function Test-ManagedEntry($Entry, [string]$ScriptPattern) {
    foreach ($cmd in @(Get-EntryCommandStrings $Entry)) {
        if ($cmd -match $ScriptPattern) { return $true }
    }
    return $false
}

function Test-HandlerMatches($Actual, $Expected) {
    if (-not (Test-JsonObject $Actual) -or -not (Test-JsonObject $Expected)) { return $false }
    $actualNames = @($Actual.PSObject.Properties.Name)
    $expectedNames = @($Expected.PSObject.Properties.Name)
    if ($actualNames.Count -ne $expectedNames.Count) { return $false }
    foreach ($name in $expectedNames) {
        $ap = $Actual.PSObject.Properties[$name]
        if ($null -eq $ap) { return $false }
        $ep = $Expected.PSObject.Properties[$name]
        if ("$($ap.Value)" -cne "$($ep.Value)") { return $false }
    }
    return $true
}

function Test-EntryMatches($Actual, $Expected) {
    if (-not (Test-JsonObject $Actual) -or -not (Test-JsonObject $Expected)) { return $false }
    $actualNames = @($Actual.PSObject.Properties.Name)
    $expectedNames = @($Expected.PSObject.Properties.Name)
    if ($actualNames.Count -ne $expectedNames.Count) { return $false }
    foreach ($name in $expectedNames) {
        if ($name -ceq 'hooks') { continue }
        $ap = $Actual.PSObject.Properties[$name]
        $ep = $Expected.PSObject.Properties[$name]
        if ($null -eq $ap -or "$($ap.Value)" -cne "$($ep.Value)") { return $false }
    }
    $ah = @($Actual.hooks)
    $eh = @($Expected.hooks)
    if ($ah.Count -ne $eh.Count) { return $false }
    for ($i = 0; $i -lt $eh.Count; $i++) {
        if (-not (Test-HandlerMatches $ah[$i] $eh[$i])) { return $false }
    }
    return $true
}

function Format-RenderedHooksObject($Doc, [string]$HooksDirForward) {
    $cmdEscape = $HooksDirForward.Replace('"', '\"')
    $winEscape = $HooksDirForward.Replace("'", "''")
    $events = [ordered]@{}
    foreach ($evName in @('PreToolUse', 'Stop')) {
        $entriesOut = [Collections.Generic.List[object]]::new()
        $evProp = $Doc.hooks.PSObject.Properties[$evName]
        if ($null -ne $evProp -and $null -ne $evProp.Value) {
            foreach ($entry in @($evProp.Value)) {
                $handlersOut = [Collections.Generic.List[object]]::new()
                foreach ($h in @($entry.hooks)) {
                    $hObj = [ordered]@{}
                    foreach ($p in $h.PSObject.Properties) {
                        $val = $p.Value
                        if ($p.Name -ceq 'command' -and $val -is [string]) {
                            $val = $val.Replace('{{HOOKS_DIR}}', $cmdEscape)
                        }
                        elseif ($p.Name -ceq 'commandWindows' -and $val -is [string]) {
                            $val = $val.Replace('{{HOOKS_DIR}}', $winEscape)
                        }
                        elseif ($val -is [string]) {
                            $val = $val.Replace('{{HOOKS_DIR}}', $HooksDirForward)
                        }
                        $hObj[$p.Name] = $val
                    }
                    $handlersOut.Add([pscustomobject]$hObj)
                }
                $eObj = [ordered]@{}
                foreach ($ep in $entry.PSObject.Properties) {
                    if ($ep.Name -ceq 'hooks') {
                        $eObj['hooks'] = @($handlersOut.ToArray())
                    }
                    else {
                        $eObj[$ep.Name] = $ep.Value
                    }
                }
                $entriesOut.Add([pscustomobject]$eObj)
            }
        }
        $events[$evName] = @($entriesOut.ToArray())
    }
    return [pscustomobject]@{ hooks = [pscustomobject]$events }
}

$templateRaw = Get-SzaFileDoText -Path $TemplatePath -PreserveEol
try {
    $templateDoc = $templateRaw | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Error "install-codex-hooks: template '$TemplatePath' is not valid JSON - cannot verify: $_" -ErrorAction Continue
    exit 2
}
if (-not (Test-JsonObject $templateDoc) -or -not $templateDoc.PSObject.Properties['hooks'] -or -not (Test-JsonObject $templateDoc.hooks)) {
    Write-Error "install-codex-hooks: template '$TemplatePath' must be a JSON object with a 'hooks' object - cannot verify" -ErrorAction Continue
    exit 2
}

$templateProblems = [Collections.Generic.List[string]]::new()
$preProp = $templateDoc.hooks.PSObject.Properties['PreToolUse']
$stopProp = $templateDoc.hooks.PSObject.Properties['Stop']
$preEntries = if ($null -ne $preProp -and $null -ne $preProp.Value) { @($preProp.Value) } else { @() }
$stopEntries = if ($null -ne $stopProp -and $null -ne $stopProp.Value) { @($stopProp.Value) } else { @() }

$preNames = @('guard-agent-messages.ps1', 'guard-filedo-mcp-program.ps1')
foreach ($name in $preNames) {
    $hits = @($preEntries | Where-Object { Test-ManagedEntry $_ ([regex]::Escape($name)) })
    if ($hits.Count -ne 1) {
        $templateProblems.Add("expected 1 PreToolUse entry referencing $name, found $($hits.Count)")
        continue
    }
    $preCmds = @(Get-EntryCommandStrings $hits[0])
    if ($preCmds.Count -eq 0 -or @($preCmds | Where-Object { $_ -notmatch '(?<!\S)-Codex(?!\S)' }).Count -gt 0) {
        $templateProblems.Add("PreToolUse $name commands must include -Codex")
    }
}

$stopManagedTpl = @($stopEntries | Where-Object { Test-ManagedEntry $_ 'on-stop-agent-messages\.ps1' })
if ($stopManagedTpl.Count -ne 1) {
    $templateProblems.Add("expected 1 Stop entry referencing on-stop-agent-messages.ps1, found $($stopManagedTpl.Count)")
}

if ($templateProblems.Count -gt 0) {
    foreach ($p in $templateProblems) {
        Write-Host "FAIL    template       $TemplatePath ($p)"
    }
    Write-Host 'install-codex-hooks: REFUSED (template failed validation)'
    exit 1
}

$hooksDirForward = $fullHooksDir.Replace('\', '/')
$renderedDoc = Format-RenderedHooksObject -Doc $templateDoc -HooksDirForward $hooksDirForward
$canonicalStop = $renderedDoc.hooks.Stop[0]

$resolvedTarget = if (-not [string]::IsNullOrWhiteSpace($TargetPath)) {
    $TargetPath
}
elseif (-not $explicitHome -and -not [string]::IsNullOrWhiteSpace($env:CODEX_HOME)) {
    Join-Path $env:CODEX_HOME 'hooks.json'
}
else {
    Join-Path $HomeDir '.codex/hooks.json'
}

$trustNote = 'Trust the installed hooks in Codex with /hooks (or pass --dangerously-bypass-hook-trust for automation).'

if (-not (Test-SzaFileDoPath -Path $resolvedTarget -PathType Leaf)) {
    if ($Check) {
        Write-Host "DRIFT   codex-hooks    $resolvedTarget (missing file)"
        Write-Host 'install-codex-hooks: DRIFT (1 target needs update)'
        exit 1
    }
    if ($DryRun) {
        Write-Host "CREATE  codex-hooks    $resolvedTarget (dry-run)"
        Write-Host 'install-codex-hooks: OK (mode=dry-run changed=1)'
        exit 0
    }
    try {
        $parent = Split-Path -Parent $resolvedTarget
        if ($parent -and -not (Test-SzaFileDoPath -Path $parent -PathType Container)) {
            New-SzaFileDoDirectory -Path $parent -Permanent
        }
        $outText = (($renderedDoc | ConvertTo-Json -Depth 16) -replace "`r`n", "`n").TrimEnd("`n") + "`n"
        Set-SzaFileDoText -Path $resolvedTarget -Content $outText -Replace
        Write-Host "CREATED codex-hooks    $resolvedTarget"
        Write-Host $trustNote
    }
    catch {
        Write-Error "install-codex-hooks: failed writing '$resolvedTarget': $_" -ErrorAction Continue
        exit 1
    }
    Write-Host 'install-codex-hooks: OK (mode=apply changed=1)'
    exit 0
}

$targetRaw = Get-SzaFileDoText -Path $resolvedTarget -PreserveEol
$eol = if ($targetRaw.Contains("`r`n")) { "`r`n" } else { "`n" }
try {
    $targetDoc = $targetRaw | ConvertFrom-Json -ErrorAction Stop
}
catch {
    Write-Error "install-codex-hooks: target '$resolvedTarget' is not valid JSON - cannot verify: $_" -ErrorAction Continue
    exit 2
}
if (-not (Test-JsonObject $targetDoc)) {
    Write-Error "install-codex-hooks: target '$resolvedTarget' is not a JSON object - cannot verify" -ErrorAction Continue
    exit 2
}

$hooksObj = $null
if ($targetDoc.PSObject.Properties['hooks']) {
    if (-not (Test-JsonObject $targetDoc.hooks)) {
        Write-Error "install-codex-hooks: target '$resolvedTarget' has a non-object 'hooks' field - cannot verify" -ErrorAction Continue
        exit 2
    }
    $hooksObj = $targetDoc.hooks
}

$reasons = [Collections.Generic.List[string]]::new()
$managedSpecs = @(
    foreach ($name in $preNames) {
        $pattern = [regex]::Escape($name)
        @{ Event = 'PreToolUse'; Name = $name; Pattern = $pattern; Canonical = @($renderedDoc.hooks.PreToolUse | Where-Object { Test-ManagedEntry $_ $pattern })[0] }
    }
    @{ Event = 'Stop'; Name = 'on-stop-agent-messages.ps1'; Pattern = 'on-stop-agent-messages\.ps1'; Canonical = $canonicalStop }
)

$mergedHooks = [ordered]@{}
if ($null -ne $hooksObj) {
    foreach ($p in $hooksObj.PSObject.Properties) {
        $mergedHooks[$p.Name] = $p.Value
    }
}

foreach ($spec in $managedSpecs) {
    $evName = $spec.Event
    $pat = $spec.Pattern
    $canonEntry = $spec.Canonical
    $existingList = if ($mergedHooks.Contains($evName) -and $null -ne $mergedHooks[$evName]) {
        @($mergedHooks[$evName])
    }
    else {
        @()
    }

    $managedHits = [Collections.Generic.List[object]]::new()
    $keptEntries = [Collections.Generic.List[object]]::new()
    foreach ($e in $existingList) {
        if (Test-ManagedEntry $e $pat) {
            $managedHits.Add($e)
        }
        else {
            $keptEntries.Add($e)
        }
    }

    if ($managedHits.Count -eq 0) {
        $reasons.Add("$evName missing managed entry $($spec.Name)")
    }
    elseif ($managedHits.Count -gt 1) {
        $reasons.Add("$evName has $($managedHits.Count) managed entries for $($spec.Name) (expected 1)")
    }
    elseif (-not (Test-EntryMatches $managedHits[0] $canonEntry)) {
        $reasons.Add("$evName managed entry $($spec.Name) differs from template")
    }

    $nextList = [Collections.Generic.List[object]]::new()
    $replaced = $false
    foreach ($e in $existingList) {
        if (Test-ManagedEntry $e $pat) {
            if (-not $replaced) {
                $nextList.Add($canonEntry)
                $replaced = $true
            }
        }
        else {
            $nextList.Add($e)
        }
    }
    if (-not $replaced) {
        $nextList.Add($canonEntry)
    }
    $mergedHooks[$evName] = @($nextList.ToArray())
}

if ($reasons.Count -eq 0) {
    Write-Host "OK      codex-hooks    $resolvedTarget"
    $mode = if ($Check) { 'check' } elseif ($DryRun) { 'dry-run' } else { 'apply' }
    Write-Host "install-codex-hooks: OK (mode=$mode changed=0)"
    exit 0
}

$reasonText = $reasons -join '; '
if ($Check) {
    Write-Host "DRIFT   codex-hooks    $resolvedTarget ($reasonText)"
    Write-Host 'install-codex-hooks: DRIFT (1 target needs update)'
    exit 1
}
if ($DryRun) {
    Write-Host "UPDATE  codex-hooks    $resolvedTarget ($reasonText, dry-run)"
    Write-Host 'install-codex-hooks: OK (mode=dry-run changed=1)'
    exit 0
}

$mergedTop = [ordered]@{}
foreach ($tp in $targetDoc.PSObject.Properties) {
    if ($tp.Name -ceq 'hooks') {
        $mergedTop['hooks'] = [pscustomobject]$mergedHooks
    }
    else {
        $mergedTop[$tp.Name] = $tp.Value
    }
}
if (-not $mergedTop.Contains('hooks')) {
    $mergedTop['hooks'] = [pscustomobject]$mergedHooks
}

try {
    $normJson = (([pscustomobject]$mergedTop | ConvertTo-Json -Depth 16) -replace "`r`n", "`n").TrimEnd("`n") + "`n"
    $outText = if ($eol -eq "`r`n") { $normJson -replace "`n", "`r`n" } else { $normJson }
    Set-SzaFileDoText -Path $resolvedTarget -Content $outText -Replace
    Write-Host "UPDATED codex-hooks    $resolvedTarget ($reasonText)"
    Write-Host $trustNote
}
catch {
    Write-Error "install-codex-hooks: failed writing '$resolvedTarget': $_" -ErrorAction Continue
    exit 1
}
Write-Host 'install-codex-hooks: OK (mode=apply changed=1)'
exit 0
