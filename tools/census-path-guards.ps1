#requires -Version 7.0
<#
.SYNOPSIS
    Census of Test-Path guards by layer, with a rewrite to the FileDO wrapper (CANONR-0878).

.DESCRIPTION
    Reads the AST of every non-test *.ps1, *.psm1 and *.tpl file (the top-level temp, dev and PLAN folders, every
    tests folder and .claude/worktrees are skipped) and sorts each Test-Path call into one kind:

      movable           to be converted, or marked below (wildcard and -IsValid/-NewerThan/-OlderThan included)
      kept              marked '# native-guard: <reason>' on a line of the call, or alone on the line above it
      non-filesystem    a literal Env:, Function:, Variable:, Alias:, registry, Cert: or WSMan: path
      wrapper-internal  the FileDO wrappers themselves
      in-string         Test-Path inside a string (guest and generated code)

    [IO.File]::Exists and [IO.Directory]::Exists (also System.IO.) are counted the same way, with their own movable
    kind 'dotnet-movable' (column 'dotnet'); the other kinds are shared with Test-Path.

    -Rewrite converts the plain form `Test-Path -LiteralPath x [-PathType y]` of movable calls into
    `Test-SzaFileDoPath -Path x [-PathType y]`, parenthesised unless parentheses or an if/while condition already
    hold it. A one-argument .NET call becomes
    `Test-SzaFileDoPath -Path x -PathType Leaf|Container -DotNet`, which answers as .NET does. Encoding, BOM and line endings stay. It does not add the library load: a rewritten file that names no
    filedo-cli or common library is listed as needing one.

.PARAMETER Root
    Repository to read. Default: the one this script lies in.

.PARAMETER Layer
    Only these layers: spec-catalog, portfolio-batch, harness-rest, tools-gates, tools-root, hooks-templates.

.PARAMETER Rewrite
    Convert the plain calls of the chosen layers, then report what is left.

.PARAMETER Sites
    List each movable and kept site as file:line.

.PARAMETER Json
    Print one JSON object with every site instead of text.

.NOTES
    Exit codes: 0 done; 2 the root is missing.
#>
[CmdletBinding()]
param(
    [string]$Root = '',
    [ValidateSet('spec-catalog', 'portfolio-batch', 'harness-rest', 'tools-gates', 'tools-root', 'hooks-templates')]
    [string[]]$Layer = @(),
    [switch]$Rewrite,
    [switch]$Sites,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
if (-not [IO.Directory]::Exists($Root)) { # native-guard: the census runs without the library
    Write-Host "census-path-guards: no such folder: $Root"
    exit 2
}

function Get-GuardSourceFile {
    param([string]$Folder, [string]$Relative = '')
    foreach ($file in [IO.Directory]::GetFiles($Folder)) { # native-guard: the census runs without the library
        $name = [IO.Path]::GetFileName($file)
        if ($name -match '\.(ps1|psm1|tpl)$' -and $name -notmatch '\.tests\.ps1$') {
            [pscustomobject]@{ Full = $file; Rel = $Relative + $name }
        }
    }
    foreach ($dir in [IO.Directory]::GetDirectories($Folder)) { # native-guard: the census runs without the library
        $name = [IO.Path]::GetFileName($dir)
        if ($name -in @('.git', 'node_modules', 'tests')) { continue }
        if (-not $Relative -and $name -in @('temp', 'dev', 'PLAN')) { continue }
        if ($Relative -eq '.claude/' -and $name -eq 'worktrees') { continue }
        Get-GuardSourceFile -Folder $dir -Relative "$Relative$name/"
    }
}

function Get-GuardLayer {
    param([string]$Rel)
    switch -Regex ($Rel) {
        '^tools/harness/spec_catalog/' { return 'spec-catalog' }
        '^tools/harness/(portfolio|batch)/' { return 'portfolio-batch' }
        '^tools/harness/scaffold/templates/' { return 'hooks-templates' }
        '^tools/harness/' { return 'harness-rest' }
        '^(hooks|templates)/' { return 'hooks-templates' }
        '^tools/(.*/)?(check|consolidate|bump|measure|scan|install)-[^/]*$' { return 'tools-gates' }
        default { return 'tools-root' }
    }
}

function Test-GuardOtherProvider {
    param($Command)
    $strings = $Command.FindAll({ param($n)
            $n -is [Management.Automation.Language.StringConstantExpressionAst] -or
            $n -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true)
    foreach ($s in $strings) {
        if ($s.Value -match '(?i)^(Env|Function|Variable|Alias|HKCU|HKLM|HKCR|HKU|Cert|WSMan):|^([\w.]+\\)?Registry::') { return $true }
    }
    return $false
}

function Get-GuardReplacement {
    # The wrapper call for the plain form, or $null when the call is anything else.
    param($Command)
    if ([string]$Command.InvocationOperator -ne 'Unknown' -or $Command.Redirections.Count) { return $null }
    $pipeline = $Command.Parent
    if ($pipeline -isnot [Management.Automation.Language.PipelineAst] -or
        -not [object]::ReferenceEquals($pipeline.PipelineElements[0], $Command)) { return $null }
    $elements = $Command.CommandElements
    $path = $null
    $type = $null
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $parameter = $elements[$i]
        if ($parameter -isnot [Management.Automation.Language.CommandParameterAst]) { return $null }
        $value = $parameter.Argument
        if ($null -eq $value) {
            if (++$i -ge $elements.Count) { return $null }
            $value = $elements[$i]
            if ($value -is [Management.Automation.Language.CommandParameterAst]) { return $null }
        }
        if ($parameter.ParameterName -eq 'LiteralPath' -and $null -eq $path) { $path = $value }
        elseif ($parameter.ParameterName -eq 'PathType' -and $null -eq $type) { $type = $value }
        else { return $null }
    }
    if ($null -eq $path -or $path -is [Management.Automation.Language.ArrayLiteralAst]) { return $null }
    $text = "Test-SzaFileDoPath -Path $($path.Extent.Text)"
    if ($null -ne $type) {
        if ($type.Extent.Text.Trim([char]39, [char]34) -notin @('Any', 'Leaf', 'Container')) { return $null }
        $text += " -PathType $($type.Extent.Text)"
    }
    $holder = $pipeline.Parent
    $held = $pipeline.PipelineElements.Count -eq 1 -and (
        $holder -is [Management.Automation.Language.ParenExpressionAst] -or
        $holder -is [Management.Automation.Language.IfStatementAst] -or
        $holder -is [Management.Automation.Language.WhileStatementAst])
    if ($held) { return $text }
    return "($text)"
}

$dotNetText = '\[(System\.)?IO\.(File|Directory)\]::Exists'

function Get-DotNetReplacement {
    # The wrapper call for a one-argument .NET existence check.
    param($Call)
    if ($null -eq $Call.Arguments -or $Call.Arguments.Count -ne 1) { return $null }
    $argument = $Call.Arguments[0]
    $value = $argument.Extent.Text
    if (-not ($argument -is [Management.Automation.Language.VariableExpressionAst] -or
            $argument -is [Management.Automation.Language.ParenExpressionAst] -or
            $argument -is [Management.Automation.Language.StringConstantExpressionAst] -or
            $argument -is [Management.Automation.Language.ExpandableStringExpressionAst])) { $value = "($value)" }
    $type = if ($Call.Expression.TypeName.FullName -match 'File$') { 'Leaf' } else { 'Container' }
    $text = "Test-SzaFileDoPath -Path $value -PathType $type -DotNet"
    $holder = $Call.Parent
    if ($holder -is [Management.Automation.Language.CommandExpressionAst] -and
        $holder.Parent -is [Management.Automation.Language.PipelineAst] -and
        $holder.Parent.PipelineElements.Count -eq 1 -and
        ($holder.Parent.Parent -is [Management.Automation.Language.IfStatementAst] -or
        $holder.Parent.Parent -is [Management.Automation.Language.WhileStatementAst])) { return $text }
    return "($text)"
}

function Get-GuardSite {
    param($File, [string]$Source)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tokens, [ref]$errors)

    $marks = @{}
    foreach ($comment in $tokens) {
        # A loop, not Where-Object: a pipeline over every token of the repository costs seconds.
        if ($comment.Kind -ne 'Comment' -or $comment.Text -notmatch '#\s*native-guard:\s*(\S.*)$') { continue }
        $reason = $Matches[1].Trim()
        $before = $Source.Substring(0, $comment.Extent.StartOffset)
        $alone = -not $before.Substring($before.LastIndexOf("`n") + 1).Trim()
        $marks[$comment.Extent.StartLineNumber] = @{ Reason = $reason; Alone = $alone }
    }

    $layerName = Get-GuardLayer $File.Rel
    # A hint from the dot-source names only: a wrapper call by itself proves no load.
    $loads = $Source -match 'filedo-cli\.ps1|_profile\.ps1|_lib\.ps1'
    $isWrapper = $File.Rel -match '(^|/)lib/filedo-(cli|mcp|stats-store|fast-build)\.ps1$'

    # One walk for both kinds of node: a scriptblock predicate runs once per node of the file.
    $nodes = $ast.FindAll({ param($n)
            $n -is [Management.Automation.Language.CommandAst] -or
            $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -or
            $n -is [Management.Automation.Language.ExpandableStringExpressionAst] -or
            $n -is [Management.Automation.Language.StringConstantExpressionAst] }, $true)
    $commands = [Collections.Generic.List[object]]::new()
    $strings = [Collections.Generic.List[object]]::new()
    foreach ($node in $nodes) {
        if ($node -is [Management.Automation.Language.CommandAst]) {
            if ($node.GetCommandName() -in @('Test-Path', 'Microsoft.PowerShell.Management\Test-Path')) { $commands.Add($node) }
        } elseif ($node -is [Management.Automation.Language.InvokeMemberExpressionAst]) {
            if ($node.Static -and $node.Expression -is [Management.Automation.Language.TypeExpressionAst] -and
                $node.Expression.TypeName.FullName -match '^(System\.)?IO\.(File|Directory)$' -and
                $node.Member.Extent.Text -eq 'Exists') { $commands.Add($node) }
        } elseif ($node.StringConstantType -ne 'BareWord' -and $node.Value -match "Test-Path|$dotNetText") {
            $strings.Add($node)
        }
    }
    foreach ($command in $commands) {
        $inLoop = $false
        for ($p = $command.Parent; $p; $p = $p.Parent) {
            if ($p -is [Management.Automation.Language.LoopStatementAst]) { $inLoop = $true; break }
            if ($p -is [Management.Automation.Language.ScriptBlockExpressionAst] -and
                $p.Parent -is [Management.Automation.Language.CommandAst] -and
                $p.Parent.GetCommandName() -in @('Where-Object', 'ForEach-Object', '?', '%')) { $inLoop = $true; break }
        }
        $first = $command.Extent.StartLineNumber
        $reason = ''
        foreach ($line in $first..$command.Extent.EndLineNumber) {
            if ($marks.ContainsKey($line)) { $reason = $marks[$line].Reason; break }
        }
        if (-not $reason -and $marks.ContainsKey($first - 1) -and $marks[$first - 1].Alone) { $reason = $marks[$first - 1].Reason }

        $isDotNet = $command -is [Management.Automation.Language.InvokeMemberExpressionAst]
        $kind = if ($isWrapper) { 'wrapper-internal' }
        elseif (-not $isDotNet -and (Test-GuardOtherProvider $command)) { 'non-filesystem' }
        elseif ($reason) { 'kept' }
        elseif ($isDotNet) { 'dotnet-movable' }
        else { 'movable' }
        [pscustomobject]@{
            file = $File.Rel; line = $first; layer = $layerName; kind = $kind; reason = $reason; inLoop = $inLoop
            needsLoad = -not $loads; count = 1; start = $command.Extent.StartOffset; end = $command.Extent.EndOffset
            replacement = if ($kind -eq 'movable') { Get-GuardReplacement $command }
            elseif ($kind -eq 'dotnet-movable') { Get-DotNetReplacement $command } else { $null }
        }
    }

    foreach ($string in $strings) {
        # A string around a real call ("$(Test-Path x)") is that call, not a second one.
        $held = @($commands | Where-Object { $_.Extent.StartOffset -ge $string.Extent.StartOffset -and $_.Extent.EndOffset -le $string.Extent.EndOffset })
        if ($held.Count) { continue }
        [pscustomobject]@{
            file = $File.Rel; line = $string.Extent.StartLineNumber; layer = $layerName; kind = 'in-string'; reason = ''
            inLoop = $false; needsLoad = -not $loads; count = [regex]::Matches($string.Value, "(?i)Test-Path|$dotNetText").Count
            start = $string.Extent.StartOffset; end = $string.Extent.EndOffset; replacement = $null
        }
    }
}

$utf8 = [Text.UTF8Encoding]::new($false, $true)
$all = [Collections.Generic.List[object]]::new()
$rewritten = 0
$rewrittenFiles = [Collections.Generic.List[string]]::new()
$needLoad = [Collections.Generic.List[string]]::new()
$unreadable = [Collections.Generic.List[string]]::new()

foreach ($file in @(Get-GuardSourceFile -Folder $Root | Sort-Object Rel)) {
    if ($Layer.Count -and (Get-GuardLayer $file.Rel) -notin $Layer) { continue }
    $bytes = [IO.File]::ReadAllBytes($file.Full) # native-guard: the census runs without the library
    $bom = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
    try {
        $source = $utf8.GetString($bytes, $bom, $bytes.Length - $bom)
    } catch {
        $unreadable.Add($file.Rel)
        continue
    }
    if ($source -notmatch 'Test-Path|\]::Exists') { continue }
    $found = @(Get-GuardSite -File $file -Source $source)

    if ($Rewrite) {
        $plain = @($found | Where-Object { $_.replacement })
        # A call that holds another one waits for a second run: its offsets move with the inner edit.
        $plain = @($plain | Where-Object { $outer = $_; -not @($plain | Where-Object { $_.start -gt $outer.start -and $_.end -le $outer.end }).Count })
        if ($plain.Count) {
            $text = [Text.StringBuilder]::new($source)
            foreach ($site in @($plain | Sort-Object start -Descending)) {
                [void]$text.Remove($site.start, $site.end - $site.start).Insert($site.start, $site.replacement)
            }
            $body = $utf8.GetBytes($text.ToString())
            $out = [byte[]]::new($bom + $body.Length)
            [Array]::Copy($bytes, 0, $out, 0, $bom)
            [Array]::Copy($body, 0, $out, $bom, $body.Length)
            # native-guard: the census runs without the library
            [IO.File]::WriteAllBytes($file.Full, $out)
            $rewritten += $plain.Count
            $rewrittenFiles.Add($file.Rel)
            if ($plain[0].needsLoad) { $needLoad.Add($file.Rel) }
            $found = @(Get-GuardSite -File $file -Source $text.ToString())
        }
    }
    foreach ($site in $found) { $all.Add($site) }
}

$layerNames = @('spec-catalog', 'portfolio-batch', 'harness-rest', 'tools-gates', 'tools-root', 'hooks-templates')
if ($Layer.Count) { $layerNames = @($layerNames | Where-Object { $_ -in $Layer }) }

function Get-GuardTotal {
    param([string]$Name, [object[]]$Rows)
    $movable = @($Rows | Where-Object kind -EQ 'movable')
    $inString = 0
    foreach ($r in @($Rows | Where-Object kind -EQ 'in-string')) { $inString += $r.count }
    [pscustomobject][ordered]@{
        layer           = $Name
        movable         = $movable.Count
        files           = @($movable | ForEach-Object file | Sort-Object -Unique).Count
        inLoop          = @($movable | Where-Object inLoop).Count
        plain           = @($movable | Where-Object replacement).Count
        dotnet          = @($Rows | Where-Object kind -EQ 'dotnet-movable').Count
        dotnetInLoop    = @($Rows | Where-Object { $_.kind -eq 'dotnet-movable' -and $_.inLoop }).Count
        kept            = @($Rows | Where-Object kind -EQ 'kept').Count
        nonFilesystem   = @($Rows | Where-Object kind -EQ 'non-filesystem').Count
        wrapperInternal = @($Rows | Where-Object kind -EQ 'wrapper-internal').Count
        inString        = $inString
    }
}

$totals = @(foreach ($name in $layerNames) { Get-GuardTotal -Name $name -Rows @($all | Where-Object layer -EQ $name) })
$totals += Get-GuardTotal -Name 'total' -Rows @($all)

if ($Json) {
    [pscustomobject]@{
        root      = $Root
        layers    = $totals
        sites     = @($all | Select-Object file, line, layer, kind, reason, inLoop, needsLoad, count, @{ n = 'plain'; e = { [bool]$_.replacement } })
        rewritten = $rewritten
        files     = @($rewrittenFiles)
        needLoad  = @($needLoad)
        unreadable = @($unreadable)
    } | ConvertTo-Json -Depth 4
    exit 0
}

"census-path-guards: $Root"
($totals | Format-Table -Property * -AutoSize | Out-String -Width 200).Trim()
if ($Sites) {
    foreach ($s in @($all | Where-Object { $_.kind -in @('movable', 'dotnet-movable', 'kept') })) {
        $note = if ($s.reason) { $s.reason } elseif ($s.replacement) { 'plain' } else { 'by hand' }
        "$($s.kind) $($s.file):$($s.line) - $note"
    }
}
if ($Rewrite) {
    "rewritten: $rewritten call(s) in $($rewrittenFiles.Count) file(s)"
    foreach ($f in $needLoad) { "needs the library load: $f" }
}
foreach ($f in $unreadable) { "not UTF-8, skipped: $f" }
exit 0
