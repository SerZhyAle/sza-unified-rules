#requires -Version 7.0
<#
agy-hooks.ps1 - static validation helpers for the Antigravity hooks.json template and live copy.

Dot-source this file; it defines functions only, sets no preference, and prints nothing:
  - Get-SzaAgyHookToolNames -DispatcherPath <path>
      Extracts sorted unique tool names handled inside `if (mode === 'pretool') { ... }` of agy-hook.cjs.
  - Test-SzaAgyHooksConfig -HooksJsonPath <path> -DispatcherPath <path> [-RepoRoot <path>]
      Returns one diagnostic string per problem (empty when valid):
        - unreadable/invalid JSON config or missing dispatcher
        - no PreToolUse entry invoking `agy-hook.cjs pretool`
        - invalid matcher regex
        - any pretool tool name handled by agy-hook.cjs not covered by a matching PreToolUse entry
        - (when -RepoRoot is set) any `./hooks/<name>.(ps1|cjs|sh)` script path missing under -RepoRoot
#>

function Read-SzaAgyHooksText {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') {
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return [IO.File]::ReadAllText($Path)
}

function Test-SzaAgyHooksFile {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath 'function:Test-SzaFileDoPath') {
        return [bool](Test-SzaFileDoPath -Path $Path -PathType Leaf)
    }
    return [IO.File]::Exists($Path)
}

# Extracts the comment-stripped body of a balanced `{ ... }` block starting at `$OpenBraceIndex`,
# skipping single-, double-, and template-quoted strings (with backslash escapes) plus line/block comments.
function Get-SzaBalancedJsBlock {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][int]$OpenBraceIndex
    )
    $len = $Text.Length
    if ($OpenBraceIndex -lt 0 -or $OpenBraceIndex -ge $len -or $Text[$OpenBraceIndex] -ne '{') {
        return $null
    }
    $sb = [Text.StringBuilder]::new()
    $depth = 0
    $i = $OpenBraceIndex
    while ($i -lt $len) {
        $ch = $Text[$i]
        $next = if (($i + 1) -lt $len) { $Text[$i + 1] } else { [char]0 }

        # Line comment
        if ($ch -eq '/' -and $next -eq '/') {
            $i += 2
            while ($i -lt $len -and $Text[$i] -ne "`n") { $i++ }
            continue
        }
        # Block comment
        if ($ch -eq '/' -and $next -eq '*') {
            $i += 2
            while (($i + 1) -lt $len -and -not ($Text[$i] -eq '*' -and $Text[$i + 1] -eq '/')) { $i++ }
            $i += 2
            [void]$sb.Append(' ')
            continue
        }
        # Single-, double-, or backtick-quoted string literal
        if ($ch -eq "'" -or $ch -eq '"' -or $ch -eq '`') {
            $quote = $ch
            [void]$sb.Append($ch)
            $i++
            while ($i -lt $len) {
                $sc = $Text[$i]
                [void]$sb.Append($sc)
                if ($sc -eq '\' -and ($i + 1) -lt $len) {
                    $i++
                    [void]$sb.Append($Text[$i])
                    $i++
                    continue
                }
                $i++
                if ($sc -eq $quote) { break }
            }
            continue
        }

        if ($ch -eq '{') {
            $depth++
            if ($depth -gt 1) { [void]$sb.Append($ch) }
        }
        elseif ($ch -eq '}') {
            $depth--
            if ($depth -eq 0) { return $sb.ToString() }
            [void]$sb.Append($ch)
        }
        else {
            [void]$sb.Append($ch)
        }
        $i++
    }
    return $null
}

function Get-SzaAgyHookToolNames {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DispatcherPath
    )
    if (-not (Test-SzaAgyHooksFile -Path $DispatcherPath)) {
        throw "dispatcher not found: '$DispatcherPath'"
    }
    $source = Read-SzaAgyHooksText -Path $DispatcherPath
    $headerMatch = [regex]::Match($source, 'if\s*\(\s*mode\s*===\s*[''"]pretool[''"]\s*\)\s*\{')
    if (-not $headerMatch.Success) {
        return @()
    }
    $openIdx = $headerMatch.Index + $headerMatch.Length - 1
    $block = Get-SzaBalancedJsBlock -Text $source -OpenBraceIndex $openIdx
    if ($null -eq $block) {
        return @()
    }

    $found = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

    # name === 'tool' / name == "tool"
    foreach ($m in [regex]::Matches($block, '(?<![.\w$])name\s*===?\s*[''"]([A-Za-z0-9_.-]+)[''"]')) {
        [void]$found.Add($m.Groups[1].Value)
    }
    # 'tool' === name / "tool" == name
    foreach ($m in [regex]::Matches($block, '[''"]([A-Za-z0-9_.-]+)[''"]\s*===?\s*name(?![\w$])')) {
        [void]$found.Add($m.Groups[1].Value)
    }
    # ['tool1', 'tool2'].includes(name)
    foreach ($m in [regex]::Matches($block, '\[([^\]]+)\]\.includes\(\s*name\s*\)')) {
        foreach ($q in [regex]::Matches($m.Groups[1].Value, '[''"]([A-Za-z0-9_.-]+)[''"]')) {
            [void]$found.Add($q.Groups[1].Value)
        }
    }
    # switch (name) { case 'tool': ... }
    foreach ($sw in [regex]::Matches($block, 'switch\s*\(\s*name\s*\)\s*\{')) {
        $swOpen = $sw.Index + $sw.Length - 1
        $swBody = Get-SzaBalancedJsBlock -Text $block -OpenBraceIndex $swOpen
        if ($null -ne $swBody) {
            foreach ($cm in [regex]::Matches($swBody, '\bcase\s+[''"]([A-Za-z0-9_.-]+)[''"]\s*:')) {
                [void]$found.Add($cm.Groups[1].Value)
            }
        }
    }

    $sorted = [string[]]::new($found.Count)
    $found.CopyTo($sorted)
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    return @($sorted)
}

function Test-SzaAgyHooksConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HooksJsonPath,
        [Parameter(Mandatory)][string]$DispatcherPath,
        [string]$RepoRoot = ''
    )
    $problems = [Collections.Generic.List[string]]::new()

    if (-not (Test-SzaAgyHooksFile -Path $DispatcherPath)) {
        $problems.Add("dispatcher not found: '$DispatcherPath'")
        return @($problems)
    }
    if (-not (Test-SzaAgyHooksFile -Path $HooksJsonPath)) {
        $problems.Add("hooks config not found: '$HooksJsonPath'")
        return @($problems)
    }

    $raw = Read-SzaAgyHooksText -Path $HooksJsonPath
    try {
        $doc = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        $problems.Add("invalid JSON in '$HooksJsonPath': $($_.Exception.Message)")
        return @($problems)
    }
    if ($null -eq $doc -or $doc -is [string] -or $doc -is [ValueType] -or $doc -is [array]) {
        $problems.Add("hooks config '$HooksJsonPath' is not a JSON object")
        return @($problems)
    }

    $tools = @(Get-SzaAgyHookToolNames -DispatcherPath $DispatcherPath)
    if ($tools.Count -eq 0) {
        $problems.Add("no pretool tool names found in '$DispatcherPath'")
        return @($problems)
    }

    $preToolEntries = [Collections.Generic.List[object]]::new()
    $commands = [Collections.Generic.List[string]]::new()

    foreach ($groupProp in $doc.PSObject.Properties) {
        $group = $groupProp.Value
        if ($null -eq $group -or $group -is [string] -or $group -is [ValueType] -or $group -is [array]) {
            continue
        }
        foreach ($evName in @('SessionStart', 'PreInvocation', 'PostInvocation', 'Stop')) {
            $evProp = $group.PSObject.Properties[$evName]
            if ($null -ne $evProp -and $null -ne $evProp.Value) {
                foreach ($item in @($evProp.Value)) {
                    if ($null -ne $item -and $item.PSObject.Properties['command'] -and $item.command) {
                        $commands.Add([string]$item.command)
                    }
                }
            }
        }
        $ptuProp = $group.PSObject.Properties['PreToolUse']
        if ($null -ne $ptuProp -and $null -ne $ptuProp.Value) {
            foreach ($entry in @($ptuProp.Value)) {
                if ($null -eq $entry) { continue }
                $hooksProp = $entry.PSObject.Properties['hooks']
                if ($null -eq $hooksProp -or $null -eq $hooksProp.Value) { continue }
                $hasDispatcher = $false
                foreach ($h in @($hooksProp.Value)) {
                    if ($null -eq $h -or -not $h.PSObject.Properties['command'] -or -not $h.command) { continue }
                    $cmd = [string]$h.command
                    $commands.Add($cmd)
                    if ($cmd -match 'agy-hook\.cjs["'']?\s+pretool\b') {
                        $hasDispatcher = $true
                    }
                }
                if ($hasDispatcher) {
                    $matcherProp = $entry.PSObject.Properties['matcher']
                    $matcher = if ($null -ne $matcherProp -and $null -ne $matcherProp.Value) { [string]$matcherProp.Value } else { '' }
                    $preToolEntries.Add([pscustomobject]@{ group = $groupProp.Name; matcher = $matcher })
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        $checkedScripts = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($cmd in $commands) {
            foreach ($m in [regex]::Matches($cmd, '\./hooks/([A-Za-z0-9._-]+\.(?:ps1|cjs|sh))')) {
                $rel = "hooks/$($m.Groups[1].Value)"
                if (-not $checkedScripts.Add($rel)) { continue }
                $full = Join-Path $RepoRoot $rel
                if (-not (Test-SzaAgyHooksFile -Path $full)) {
                    $problems.Add("missing hook script referenced in hooks config: $rel")
                }
            }
        }
    }

    if ($preToolEntries.Count -eq 0) {
        $problems.Add('no PreToolUse entry invokes agy-hook.cjs pretool')
        return @($problems)
    }

    $validMatchers = [Collections.Generic.List[object]]::new()
    foreach ($pe in $preToolEntries) {
        if ([string]::IsNullOrEmpty($pe.matcher)) {
            $validMatchers.Add([pscustomobject]@{ matchAll = $true; regex = $null })
            continue
        }
        try {
            $rx = [regex]::new("^(?:$($pe.matcher))$")
            $validMatchers.Add([pscustomobject]@{ matchAll = $false; regex = $rx })
        }
        catch {
            $problems.Add("invalid PreToolUse matcher regex '$($pe.matcher)': $($_.Exception.Message)")
        }
    }

    if ($validMatchers.Count -gt 0) {
        $missing = [Collections.Generic.List[string]]::new()
        foreach ($tool in $tools) {
            $matched = $false
            foreach ($vm in $validMatchers) {
                if ($vm.matchAll -or $vm.regex.IsMatch($tool)) {
                    $matched = $true
                    break
                }
            }
            if (-not $matched) {
                $missing.Add($tool)
            }
        }
        if ($missing.Count -gt 0) {
            $problems.Add("PreToolUse matcher lacks tool name(s) handled by agy-hook.cjs: $($missing -join ', ')")
        }
    }

    return @($problems)
}
