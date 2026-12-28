#requires -Version 7.0
<#
.SYNOPSIS
    Census of native file steps by layer (CANONR-0885).

.DESCRIPTION
    Reads the AST of every non-test *.ps1, *.psm1 and *.tpl file (the top-level temp, dev and PLAN folders, every
    tests folder and .claude/worktrees are skipped) and sorts each native content (Import-/Export-Csv and -Clixml
    and output redirection to a file included), listing, move, copy, delete, time, zip, mkdir, attrib, hash and
    search (Select-String over a file) step into one kind:

      movable           no FileDO call near it: to be converted, or marked below
      kept              marked '# native-guard: <reason>' on a line of the step, or alone on the line above it
      beside-filedo     in a proven FileDO fallback (else/elseif, catch, not-available guard, or after an exiting FileDO guard)
      non-filesystem    an Env:, Function:, Variable:, Alias:, registry, Cert: or WSMan: path
      wrapper-internal  the FileDO wrappers themselves

    Instance methods on an object already held ($file.Delete()) are not seen.

    Left out on purpose: Select-String over pipeline or -InputObject input and Get-FileHash -InputStream (no file
    is named), New-Item of a symbolic link, junction or hard link, attribute reads (GetAttributes), existence
    checks (census-path-guards.ps1 counts them) and redirection to $null.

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
    'Import-Csv' = 'content'; 'Export-Csv' = 'content'; 'Import-Clixml' = 'content'; 'Export-Clixml' = 'content'
    'mkdir' = 'mkdir'; 'md' = 'mkdir'; 'New-Item' = 'mkdir'; 'ni' = 'mkdir'
    'Get-FileHash' = 'hash'; 'Select-String' = 'search'; 'sls' = 'search'
}
$memberClass = @{}
foreach ($pair in @{
        content = 'ReadAllText', 'ReadAllLines', 'ReadAllBytes', 'ReadLines', 'OpenRead', 'OpenText', 'WriteAllText', 'WriteAllLines', 'WriteAllBytes', 'AppendAllText', 'AppendAllLines', 'OpenWrite', 'Create', 'Open'
        move    = 'Move', 'Replace'
        delete  = @('Delete')
        copy    = @('Copy')
        list    = 'EnumerateFiles', 'EnumerateDirectories', 'EnumerateFileSystemEntries', 'GetFiles', 'GetDirectories', 'GetFileSystemEntries'
        mkdir   = @('CreateDirectory')
        attrib  = @('SetAttributes')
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

function Test-StepCallsFileDoWrapper {
    param($AstNode)
    if ($null -eq $AstNode) { return $false }
    $hit = $AstNode.Find({ param($n)
            if ($n -isnot [Management.Automation.Language.CommandAst]) { return $false }
            $cmdName = $n.GetCommandName()
            if (-not $cmdName) { return $false }
            return ($cmdName -match '(?:Sza)?FileDo' -and $cmdName -notmatch '^Test-(?:Sza)?FileDoPaths?$')
        }, $true)
    return ($null -ne $hit)
}

function Test-StepSimpleVarOrMember {
    param($CondAst)
    if ($CondAst -isnot [Management.Automation.Language.PipelineAst]) { return $false }
    if ($CondAst.PipelineElements.Count -ne 1) { return $false }
    $elem = $CondAst.PipelineElements[0]
    if ($elem -isnot [Management.Automation.Language.CommandExpressionAst]) { return $false }
    $expr = $elem.Expression
    while ($expr -is [Management.Automation.Language.ParenExpressionAst]) {
        if ($expr.Pipeline -isnot [Management.Automation.Language.PipelineAst] -or $expr.Pipeline.PipelineElements.Count -ne 1) { return $false }
        $inner = $expr.Pipeline.PipelineElements[0]
        if ($inner -isnot [Management.Automation.Language.CommandExpressionAst]) { return $false }
        $expr = $inner.Expression
    }
    return ($expr -is [Management.Automation.Language.VariableExpressionAst] -or
        $expr -is [Management.Automation.Language.MemberExpressionAst])
}

function Test-StepFileDoGuardCondition {
    param($CondAst, [bool]$AllowAvailableMember = $false)
    if ($null -eq $CondAst) { return $false }
    $text = $CondAst.Extent.Text
    if ($text -match '(?i)function:[^\s''"]*FileDo') { return $true }
    if ($text -match '(?i)\bGet-Command\b[^\r\n]*FileDo') { return $true }
    if ($text -match '(?i)\bTest-(?:Sza)?FileDo(?!Paths?\b)\w*') { return $true }
    if ($text -match '(?i)\$(?:(?:script|global|local|private|env):)?[\w]*FileDo[\w]*') { return $true }
    if ($AllowAvailableMember -and $text -match '(?i)\$\w+\.Available\b') { return $true }
    return $false
}

function Test-StepNegatedFileDoGuard {
    param($CondAst, [bool]$AllowAvailableMember = $false)
    if (-not (Test-StepFileDoGuardCondition -CondAst $CondAst -AllowAvailableMember $AllowAvailableMember)) { return $false }
    $text = $CondAst.Extent.Text
    $guardAtom = '(?:Test-Path\s+[^\r\n]*function:[^\s''"]*FileDo|Get-Command[^\r\n]*FileDo|Test-(?:Sza)?FileDo(?!Paths?\b)\w*|\$(?:(?:script|global|local|private|env):)?[\w]*FileDo[\w]*)'
    if ($AllowAvailableMember) { $guardAtom = "(?:$guardAtom|\$\w+\.Available\b)" }
    if ($text -match "(?i)(?:-not\s+|!)\s*\(?\s*$guardAtom") { return $true }
    if ($text -match '(?i)\$null\s*-eq\s*\(?[^\r\n]*FileDo|FileDo[^\r\n]*-eq\s*\$null\b') { return $true }
    if ($text -match '(?i)\$(?:(?:script|global|local|private):)?[\w]*FileDo[\w]*\s*-eq\s*\$false\b|\$false\s*-eq\s*\$(?:(?:script|global|local|private):)?[\w]*FileDo[\w]*') { return $true }
    return $false
}

function Test-StepPositiveFileDoClause {
    param($CondAst, $BodyAst, [bool]$AllowAvailableMember = $false)
    if ((Test-StepFileDoGuardCondition -CondAst $CondAst -AllowAvailableMember $AllowAvailableMember) -and
        -not (Test-StepNegatedFileDoGuard -CondAst $CondAst -AllowAvailableMember $AllowAvailableMember)) {
        return $true
    }
    if ((Test-StepSimpleVarOrMember -CondAst $CondAst) -and (Test-StepCallsFileDoWrapper -AstNode $BodyAst)) {
        return $true
    }
    return $false
}

function Test-StepBlockExits {
    param($BlockAst)
    if ($null -eq $BlockAst) { return $false }
    $hit = $BlockAst.Find({ param($n)
            $n -is [Management.Automation.Language.ReturnStatementAst] -or
            $n -is [Management.Automation.Language.ThrowStatementAst] -or
            $n -is [Management.Automation.Language.ContinueStatementAst] -or
            $n -is [Management.Automation.Language.BreakStatementAst] -or
            $n -is [Management.Automation.Language.ExitStatementAst]
        }, $false)
    return ($null -ne $hit)
}

function Get-StepNullGuardVar {
    param($CondAst)
    if ($null -eq $CondAst) { return $null }
    $text = $CondAst.Extent.Text.Trim()
    if ($text -match '^\$null\s*-eq\s*\$([A-Za-z_]\w*)$') { return $Matches[1] }
    if ($text -match '^\$([A-Za-z_]\w*)\s*-eq\s*\$null$') { return $Matches[1] }
    return $null
}

function Test-StepHasPrecedingFileDoCall {
    param($StatementAst)
    $block = $StatementAst.Parent
    if ($block -isnot [Management.Automation.Language.StatementBlockAst] -and
        $block -isnot [Management.Automation.Language.NamedBlockAst]) { return $false }
    foreach ($s in $block.Statements) {
        if ([object]::ReferenceEquals($s, $StatementAst)) { break }
        if (Test-StepCallsFileDoWrapper -AstNode $s) { return $true }
    }
    return $false
}

function Test-StepFallbackPosition {
    param($Node)
    for ($child = $Node; $null -ne $child.Parent; $child = $child.Parent) {
        $p = $child.Parent
        if ($p -is [Management.Automation.Language.TryStatementAst]) {
            foreach ($cc in $p.CatchClauses) {
                if ([object]::ReferenceEquals($cc, $child)) {
                    if (Test-StepCallsFileDoWrapper -AstNode $p.Body) { return $true }
                    break
                }
            }
        } elseif ($p -is [Management.Automation.Language.IfStatementAst]) {
            $hasPrevFd = Test-StepHasPrecedingFileDoCall -StatementAst $p
            if ($null -ne $p.ElseClause -and [object]::ReferenceEquals($p.ElseClause, $child)) {
                foreach ($c in $p.Clauses) {
                    if (Test-StepPositiveFileDoClause -CondAst $c.Item1 -BodyAst $c.Item2 -AllowAvailableMember $hasPrevFd) { return $true }
                }
            } else {
                for ($k = 0; $k -lt $p.Clauses.Count; $k++) {
                    if (-not [object]::ReferenceEquals($p.Clauses[$k].Item2, $child)) { continue }
                    if (Test-StepNegatedFileDoGuard -CondAst $p.Clauses[$k].Item1 -AllowAvailableMember $hasPrevFd) { return $true }
                    for ($j = 0; $j -lt $k; $j++) {
                        if (Test-StepPositiveFileDoClause -CondAst $p.Clauses[$j].Item1 -BodyAst $p.Clauses[$j].Item2 -AllowAvailableMember $hasPrevFd) { return $true }
                    }
                    $nullVar = Get-StepNullGuardVar -CondAst $p.Clauses[$k].Item1
                    if ($nullVar -and ($p.Parent -is [Management.Automation.Language.StatementBlockAst] -or
                            $p.Parent -is [Management.Automation.Language.NamedBlockAst])) {
                        $assignRe = '(?i)\$' + [regex]::Escape($nullVar) + '\s*='
                        foreach ($s in $p.Parent.Statements) {
                            if ([object]::ReferenceEquals($s, $p)) { break }
                            if ($s -is [Management.Automation.Language.IfStatementAst] -and $s.Extent.Text -match $assignRe) {
                                foreach ($sc in $s.Clauses) {
                                    if ((Test-StepFileDoGuardCondition -CondAst $sc.Item1 -AllowAvailableMember $hasPrevFd) -or
                                        (Test-StepCallsFileDoWrapper -AstNode $sc.Item2)) { return $true }
                                }
                            }
                        }
                    }
                    break
                }
            }
        } elseif ($p -is [Management.Automation.Language.StatementBlockAst] -or
            $p -is [Management.Automation.Language.NamedBlockAst]) {
            $curIdx = -1
            for ($i = 0; $i -lt $p.Statements.Count; $i++) {
                if ([object]::ReferenceEquals($p.Statements[$i], $child)) { $curIdx = $i; break }
            }
            if ($curIdx -gt 0) {
                $seenFdCall = $false
                for ($i = 0; $i -lt $curIdx; $i++) {
                    $prev = $p.Statements[$i]
                    if ($prev -is [Management.Automation.Language.IfStatementAst]) {
                        foreach ($c in $prev.Clauses) {
                            if ((Test-StepPositiveFileDoClause -CondAst $c.Item1 -BodyAst $c.Item2 -AllowAvailableMember $seenFdCall) -and
                                (Test-StepBlockExits -BlockAst $c.Item2)) { return $true }
                        }
                    }
                    if (-not $seenFdCall -and (Test-StepCallsFileDoWrapper -AstNode $prev)) { $seenFdCall = $true }
                }
            }
        }
    }
    return $false
}

# The parameter of a command whose name the pattern matches, with the value given to it.
function Get-StepParameter {
    param($CommandAst, [string]$Pattern)
    $elements = $CommandAst.CommandElements
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $e = $elements[$i]
        if ($e -isnot [Management.Automation.Language.CommandParameterAst] -or $e.ParameterName -notmatch $Pattern) { continue }
        $value = if ($e.Argument) { $e.Argument } elseif ($i + 1 -lt $elements.Count) { $elements[$i + 1] } else { $null }
        return [pscustomobject]@{ Value = $value }
    }
    return $null
}

# Select-String reads a file when a path is bound by name, or by position after the pattern.
function Test-StepSearchesFile {
    param($CommandAst)
    if (Get-StepParameter -CommandAst $CommandAst -Pattern '^(Path|LiteralPath|PSPath|LP|Lit\w*)$') { return $true }
    $positional = 0
    $elements = $CommandAst.CommandElements
    for ($i = 1; $i -lt $elements.Count; $i++) {
        $e = $elements[$i]
        if ($e -is [Management.Automation.Language.CommandParameterAst]) {
            if ($e.ParameterName -match '^Pat') { $positional++ }
            if (-not $e.Argument -and $e.ParameterName -notmatch '^(Q|A|Si|Ca|N|L|R)') { $i++ }
        } elseif ($e -isnot [Management.Automation.Language.VariableExpressionAst] -or -not $e.Splatted) {
            $positional++
        }
    }
    return ($positional -ge 2)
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
            if ($class -eq 'search' -and -not (Test-StepSearchesFile -CommandAst $node)) { $api = $null }
            if ($class -eq 'hash' -and (Get-StepParameter -CommandAst $node -Pattern '^In')) { $api = $null }
            if ($name -in @('New-Item', 'ni')) {
                $itemType = Get-StepParameter -CommandAst $node -Pattern '^(It\w*|Ty\w*)$'
                $typeText = if ($itemType -and $itemType.Value) { $itemType.Value.Extent.Text.Trim('''', '"') } else { '' }
                if ($typeText -match '^(SymbolicLink|Junction|HardLink)$') { $api = $null }
                elseif ($typeText -notmatch '^(Directory|d)$') { $class = 'content' }
            }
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
        for ($p = $node.Parent; $p; $p = $p.Parent) {
            if ($p -is [Management.Automation.Language.LoopStatementAst]) { $inLoop = $true; break }
        }
        $beside = Test-StepFallbackPosition -Node $node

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
