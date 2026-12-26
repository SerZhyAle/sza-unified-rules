#requires -Version 7.0
<#
.SYNOPSIS
    Census of native file steps by layer (CANONR-0885).

.DESCRIPTION
    Reads the AST of every non-test *.ps1, *.psm1 and *.tpl file (the top-level temp, dev and PLAN folders, every
    tests folder and .claude/worktrees are skipped) and sorts each native content, listing, move, copy, delete,
    time and zip step into one kind:

      movable           no FileDO call near it: to be converted, or marked below
      kept              marked '# native-guard: <reason>' on a line of the step, or alone on the line above it
      beside-filedo     the enclosing function, if or try names a FileDO wrapper: a fallback, to be verified
      non-filesystem    an Env:, Function:, Variable:, Alias:, registry, Cert: or WSMan: path
      wrapper-internal  the FileDO wrappers themselves

    Instance methods on an object already held ($file.Delete()) are not seen.

.PARAMETER Root
    Repository to read. Default: the one this script lies in.

.PARAMETER Layer
    Only these layers: locks-devices, pq-data, pq-rest, spec-batch, hooks-tools.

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
    [ValidateSet('locks-devices', 'pq-data', 'pq-rest', 'spec-batch', 'hooks-tools')]
    [string[]]$Layer = @(),
    [switch]$Sites,
    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
if (-not [IO.Directory]::Exists($Root)) { # native-guard: the census runs without the library
    Write-Host "census-file-steps: no such folder: $Root"
    exit 2
}

$commandClass = @{
    'Get-Content' = 'content'; 'gc' = 'content'; 'cat' = 'content'; 'type' = 'content'
    'Set-Content' = 'content'; 'Add-Content' = 'content'; 'Out-File' = 'content'; 'Clear-Content' = 'content'; 'Tee-Object' = 'content'
    'Get-ChildItem' = 'list'; 'gci' = 'list'; 'ls' = 'list'; 'dir' = 'list'; 'Get-Item' = 'list'; 'gi' = 'list'
    'Move-Item' = 'move'; 'mv' = 'move'; 'move' = 'move'; 'Rename-Item' = 'move'
    'Remove-Item' = 'delete'; 'rm' = 'delete'; 'del' = 'delete'; 'ri' = 'delete'
    'Copy-Item' = 'copy'; 'cp' = 'copy'; 'copy' = 'copy'
    'Compress-Archive' = 'zip'; 'Expand-Archive' = 'zip'
}
$memberClass = @{}
foreach ($pair in @{
        content = 'ReadAllText', 'ReadAllLines', 'ReadAllBytes', 'ReadLines', 'OpenRead', 'OpenText', 'WriteAllText', 'WriteAllLines', 'WriteAllBytes', 'AppendAllText', 'AppendAllLines', 'OpenWrite', 'Create', 'Open'
        move    = 'Move', 'Replace'
        delete  = @('Delete')
        copy    = @('Copy')
        list    = 'EnumerateFiles', 'EnumerateDirectories', 'EnumerateFileSystemEntries', 'GetFiles', 'GetDirectories', 'GetFileSystemEntries'
        time    = 'SetLastWriteTime', 'SetLastWriteTimeUtc', 'SetCreationTime', 'SetCreationTimeUtc', 'GetLastWriteTime', 'GetLastWriteTimeUtc', 'GetCreationTime', 'GetCreationTimeUtc'
    }.GetEnumerator()) {
    foreach ($member in $pair.Value) { $memberClass[$member] = $pair.Key }
}

function Get-StepSourceFile {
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
        Get-StepSourceFile -Folder $dir -Relative "$Relative$name/"
    }
}

function Get-StepLayer {
    param([string]$Rel)
    switch -Regex ($Rel) {
        '^tools/harness/(locks|devices|chat)/' { return 'locks-devices' }
        '^tools/harness/portfolio/lib/(events|queue-file|inbox[^/]*)\.ps1$' { return 'pq-data' }
        '^tools/harness/portfolio/' { return 'pq-rest' }
        '^tools/harness/scaffold/templates/' { return 'hooks-tools' }
        '^tools/harness/' { return 'spec-batch' }
        default { return 'hooks-tools' }
    }
}

function Get-StepSite {
    param($File, [string]$Source)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tokens, [ref]$errors)

    $marks = @{}
    foreach ($comment in $tokens) {
        if ($comment.Kind -ne 'Comment' -or $comment.Text -notmatch '#\s*native-guard:\s*(\S.*)$') { continue }
        $reason = $Matches[1].Trim()
        $before = $Source.Substring(0, $comment.Extent.StartOffset)
        $alone = -not $before.Substring($before.LastIndexOf("`n") + 1).Trim()
        $marks[$comment.Extent.StartLineNumber] = @{ Reason = $reason; Alone = $alone }
    }

    $isWrapper = $File.Rel -match '(^|/)(lib/filedo-(cli|mcp|stats-store|fast-build)|filedo-stats)\.ps1$'
    $nodes = $ast.FindAll({ param($n)
            $n -is [Management.Automation.Language.CommandAst] -or
            $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -or
            $n -is [Management.Automation.Language.FileRedirectionAst] -or
            $n -is [Management.Automation.Language.AssignmentStatementAst] }, $true)

    foreach ($node in $nodes) {
        $api = $null
        $class = $null
        if ($node -is [Management.Automation.Language.CommandAst]) {
            $name = $node.GetCommandName()
            if ($name) { $name = $name -replace '^Microsoft\.PowerShell\.[\w.]+\\', '' }
            if ($name -and $commandClass.ContainsKey($name)) { $api = $name; $class = $commandClass[$name] }
        } elseif ($node -is [Management.Automation.Language.InvokeMemberExpressionAst]) {
            if ($node.Expression -isnot [Management.Automation.Language.TypeExpressionAst]) { continue }
            $type = $node.Expression.TypeName.FullName -replace '^System\.', ''
            $member = [string]$node.Member.Extent.Text
            if ($type -match '^IO\.(File|Directory)$' -and $memberClass.ContainsKey($member)) { $api = "${type}::$member"; $class = $memberClass[$member] }
            elseif ($type -match 'Zip(File|Archive)') { $api = "${type}::$member"; $class = 'zip' }
            elseif ($type -match '(FileStream|StreamReader|StreamWriter)$' -and $member -eq 'new') { $api = "${type}::new"; $class = 'content' }
        } elseif ($node -is [Management.Automation.Language.FileRedirectionAst]) {
            if ($node.Location.Extent.Text -ne '$null') { $api = 'redirection'; $class = 'content' }
        } elseif ($node.Left.Extent.Text -match '\.(LastWriteTime|LastWriteTimeUtc|CreationTime|CreationTimeUtc)$') {
            $api = 'time-assign'
            $class = 'time'
        }
        if (-not $api) { continue }

        $inLoop = $false
        $beside = $false
        $inFunction = $false
        for ($p = $node.Parent; $p; $p = $p.Parent) {
            if ($p -is [Management.Automation.Language.LoopStatementAst]) { $inLoop = $true }
            $isFunction = -not $inFunction -and $p -is [Management.Automation.Language.FunctionDefinitionAst]
            if ($isFunction) { $inFunction = $true }
            if (($isFunction -or $p -is [Management.Automation.Language.IfStatementAst] -or
                    $p -is [Management.Automation.Language.TryStatementAst]) -and $p.Extent.Text -match '(?:Sza)?FileDo') { $beside = $true }
        }

        $first = $node.Extent.StartLineNumber
        $reason = ''
        foreach ($line in $first..$node.Extent.EndLineNumber) {
            if ($marks.ContainsKey($line)) { $reason = $marks[$line].Reason; break }
        }
        if (-not $reason -and $marks.ContainsKey($first - 1) -and $marks[$first - 1].Alone) { $reason = $marks[$first - 1].Reason }

        $kind = if ($isWrapper) { 'wrapper-internal' }
        elseif ($node.Extent.Text -match '(?i)(?<![$\w{])(Env|Function|Variable|Alias|HKCU|HKLM|HKCR|HKU|Cert|WSMan):|Registry::') { 'non-filesystem' }
        elseif ($reason) { 'kept' }
        elseif ($beside) { 'beside-filedo' }
        else { 'movable' }

        [pscustomobject]@{
            file = $File.Rel; line = $first; layer = Get-StepLayer $File.Rel; class = $class; api = $api
            kind = $kind; reason = $reason; inLoop = $inLoop
        }
    }
}

$all = [Collections.Generic.List[object]]::new()
foreach ($file in @(Get-StepSourceFile -Folder $Root | Sort-Object Rel)) {
    if ($Layer.Count -and (Get-StepLayer $file.Rel) -notin $Layer) { continue }
    $source = [IO.File]::ReadAllText($file.Full) # native-guard: the census runs without the library
    foreach ($site in @(Get-StepSite -File $file -Source $source)) { $all.Add($site) }
}

$layerNames = @('locks-devices', 'pq-data', 'pq-rest', 'spec-batch', 'hooks-tools')
if ($Layer.Count) { $layerNames = @($layerNames | Where-Object { $_ -in $Layer }) }

function Get-StepTotal {
    param([string]$Name, [object[]]$Rows)
    $movable = @($Rows | Where-Object kind -EQ 'movable')
    [pscustomobject][ordered]@{
        layer           = $Name
        movable         = $movable.Count
        files           = @($movable | ForEach-Object file | Sort-Object -Unique).Count
        inLoop          = @($movable | Where-Object inLoop).Count
        beside          = @($Rows | Where-Object kind -EQ 'beside-filedo').Count
        kept            = @($Rows | Where-Object kind -EQ 'kept').Count
        nonFilesystem   = @($Rows | Where-Object kind -EQ 'non-filesystem').Count
        wrapperInternal = @($Rows | Where-Object kind -EQ 'wrapper-internal').Count
    }
}

$totals = @(foreach ($name in $layerNames) { Get-StepTotal -Name $name -Rows @($all | Where-Object layer -EQ $name) })
$totals += Get-StepTotal -Name 'total' -Rows @($all)

if ($Json) {
    [pscustomobject]@{ root = $Root; layers = $totals; sites = @($all) } | ConvertTo-Json -Depth 4
    exit 0
}

"census-file-steps: $Root"
($totals | Format-Table -AutoSize | Out-String -Width 200).Trim()
'movable by class: ' + ((@($all | Where-Object kind -EQ 'movable' | Group-Object class | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" })) -join ', ')
if ($Sites) {
    foreach ($s in @($all | Where-Object { $_.kind -in @('movable', 'kept') })) {
        $note = if ($s.reason) { $s.reason } else { $s.class }
        "$($s.kind) $($s.file):$($s.line) $($s.api) - $note"
    }
}
exit 0
