# AST-based forwarder-target function collision detector for check-compliance.ps1 (SZA-PROF02, CANONR-0802).
#
# Discovers tracked PowerShell forwarder scripts that dot-source a target resolved under <CanonRoot>/tools/harness/,
# follows transitive top-level dot-sources inside that harness tree via the PowerShell AST, and reports any
# top-level function name also defined at top level by a non-forwarder tracked PowerShell script in the repository.
#
# Reads files only; never executes target or repository scripts.

if (-not (Get-Command Test-SzaFileDoPath -ErrorAction SilentlyContinue)) {
    $fileDoLib = Join-Path $PSScriptRoot '../harness/lib/filedo-cli.ps1'
    # native-guard: runs before the library is loaded
    if (Test-Path -LiteralPath $fileDoLib -PathType Leaf) { . $fileDoLib }
    else {
        function Test-SzaFileDoPath {
            param([string]$Path, [string]$PathType = 'Any')
            Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
        }
        function Test-SzaFileDoPaths {
            param([AllowEmptyCollection()][object[]]$Path, [string]$PathType = 'Any')
            foreach ($p in $Path) { Test-SzaFileDoPath -Path $p -PathType $PathType }
        }
    }
}

$script:SzaHarnessRootSentinel = '__SZA_HARNESS_ROOT__'
$script:SzaForwarderCueRegex = '(?i)SZA_HARNESS_ROOT|CLAUDE_PLUGIN_ROOT|tools[\\/]harness|plugins[\\/]cache|szaFwd|harness'
$script:SzaFunctionCueRegex = '(?i)\b(function|filter)\b'
$script:SzaHarnessRelFromPathRegex = '(?i)(?:^|[\\/])tools[\\/]harness[\\/](.+)$'

function Get-SzaNormalizedFullPath {
    param([Parameter(Mandatory)][string]$Path)
    try {
        return [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    }
    catch {
        return $null
    }
}

function Test-SzaPathUnderRoot {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root
    )
    $fullPath = Get-SzaNormalizedFullPath $Path
    $fullRoot = Get-SzaNormalizedFullPath $Root
    if (-not $fullPath -or -not $fullRoot) { return $false }
    if ($fullPath.Equals($fullRoot, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $prefix = $fullRoot + [IO.Path]::DirectorySeparatorChar
    return $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Test-SzaAstIsTopLevel {
    param(
        [Parameter(Mandatory)]$Node,
        [switch]$AllowScriptBlockInsideIf
    )
    $p = $Node.Parent
    while ($null -ne $p) {
        if ($p -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $false }
        if ($p -is [System.Management.Automation.Language.TypeDefinitionAst]) { return $false }
        if ($p -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { return $false }
        if ($p -is [System.Management.Automation.Language.DataStatementAst]) { return $false }
        $p = $p.Parent
    }
    return $true
}

function Test-SzaAstIsInvocationNameGuarded {
    param([Parameter(Mandatory)]$Node)
    $child = $Node
    $p = $Node.Parent
    while ($null -ne $p) {
        if ($p -is [System.Management.Automation.Language.IfStatementAst]) {
            $clauses = @($p.Clauses)
            for ($i = 0; $i -lt $clauses.Count; $i++) {
                $cond = $clauses[$i].Item1
                $body = $clauses[$i].Item2
                if ($child.Extent.StartOffset -ge $body.Extent.StartOffset -and
                    $child.Extent.EndOffset -le $body.Extent.EndOffset) {
                    if ($cond.Extent.Text -match '\bInvocationName\b') { return $true }
                    for ($j = 0; $j -lt $i; $j++) {
                        if ($clauses[$j].Item1.Extent.Text -match '\bInvocationName\b') { return $true }
                    }
                    break
                }
            }
            if ($null -ne $p.ElseClause -and
                $child.Extent.StartOffset -ge $p.ElseClause.Extent.StartOffset -and
                $child.Extent.EndOffset -le $p.ElseClause.Extent.EndOffset) {
                foreach ($cl in $clauses) {
                    if ($cl.Item1.Extent.Text -match '\bInvocationName\b') { return $true }
                }
            }
        }
        $child = $p
        $p = $p.Parent
    }
    return $false
}

function Get-SzaTopLevelFunctions {
    param([Parameter(Mandatory)]$Ast)
    $list = [Collections.Generic.List[object]]::new()
    $fns = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
    foreach ($fn in $fns) {
        if (-not (Test-SzaAstIsTopLevel $fn)) { continue }
        $list.Add([pscustomobject]@{
            Name = [string]$fn.Name
            Line = [int]$fn.Extent.StartLineNumber
        })
    }
    return $list.ToArray()
}

function Test-SzaHarnessLibraryShape {
    param([Parameter(Mandatory)]$Ast)
    if ($null -ne $Ast.ParamBlock -and $Ast.ParamBlock.Parameters.Count -gt 0) {
        return $false
    }
    $exits = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true))
    foreach ($ex in $exits) {
        if (-not (Test-SzaAstIsTopLevel $ex)) { continue }
        if (-not (Test-SzaAstIsInvocationNameGuarded $ex)) { return $false }
    }
    return $true
}

function Join-SzaSentinelPath {
    param(
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Child
    )
    $b = $Base.Replace('\', '/').TrimEnd('/')
    $c = $Child.Replace('\', '/').TrimStart('/')
    if (-not $c) { return $b }
    $parts = [Collections.Generic.List[string]]::new()
    foreach ($seg in (($b + '/' + $c) -split '/')) {
        if (-not $seg -or $seg -eq '.') { continue }
        if ($seg -eq '..') {
            if ($parts.Count -le 1) { return $null }
            $parts.RemoveAt($parts.Count - 1)
            continue
        }
        $parts.Add($seg)
    }
    if ($parts.Count -eq 0) { return $null }
    if ($parts[0] -cne $script:SzaHarnessRootSentinel) { return $null }
    return ($parts -join '/')
}

function Split-SzaSentinelParent {
    param([Parameter(Mandatory)][string]$Value)
    $norm = $Value.Replace('\', '/').TrimEnd('/')
    $idx = $norm.LastIndexOf('/')
    if ($idx -lt 0) { return $null }
    $parent = $norm.Substring(0, $idx)
    if ($parent -cne $script:SzaHarnessRootSentinel -and -not $parent.StartsWith($script:SzaHarnessRootSentinel + '/', [StringComparison]::Ordinal)) {
        return $null
    }
    return $parent
}

function ConvertTo-SzaSentinelFromLiteral {
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $norm = $Value.Replace('\', '/').Trim()
    if ($norm -ceq $script:SzaHarnessRootSentinel) { return $script:SzaHarnessRootSentinel }
    if ($norm.StartsWith($script:SzaHarnessRootSentinel + '/', [StringComparison]::Ordinal)) {
        return (Join-SzaSentinelPath -Base $script:SzaHarnessRootSentinel -Child $norm.Substring($script:SzaHarnessRootSentinel.Length))
    }
    if ($norm -match '(?i)(?:^|[\\/])tools[\\/]harness$') {
        return $script:SzaHarnessRootSentinel
    }
    if ($norm -match $script:SzaHarnessRelFromPathRegex) {
        return (Join-SzaSentinelPath -Base $script:SzaHarnessRootSentinel -Child $Matches[1])
    }
    return $null
}

function Add-SzaVarValues {
    param(
        [Parameter(Mandatory)][hashtable]$Map,
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyCollection()][string[]]$Values
    )
    if (-not $Values -or @($Values).Count -eq 0) { return }
    if (-not $Map.ContainsKey($Name)) {
        $Map[$Name] = [Collections.Generic.List[string]]::new()
    }
    $list = $Map[$Name]
    foreach ($v in $Values) {
        if ($null -eq $v -or $v -eq '') { continue }
        $exists = $false
        foreach ($cur in $list) {
            if ($cur -ceq $v) { $exists = $true; break }
        }
        if (-not $exists) { $list.Add($v) }
    }
}

function Get-SzaPlainLiteralValues {
    param(
        $Expr,
        [Parameter(Mandatory)][hashtable]$PlainVars
    )
    if ($null -eq $Expr) { return @() }
    if ($Expr -is [System.Management.Automation.Language.PipelineAst]) {
        if ($Expr.PipelineElements.Count -ne 1) { return @() }
        return @(Get-SzaPlainLiteralValues -Expr $Expr.PipelineElements[0] -PlainVars $PlainVars)
    }
    if ($Expr -is [System.Management.Automation.Language.ParenExpressionAst]) {
        return @(Get-SzaPlainLiteralValues -Expr $Expr.Pipeline -PlainVars $PlainVars)
    }
    if ($Expr -is [System.Management.Automation.Language.CommandExpressionAst]) {
        return @(Get-SzaPlainLiteralValues -Expr $Expr.Expression -PlainVars $PlainVars)
    }
    if ($Expr -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        return @([string]$Expr.Value)
    }
    if ($Expr -is [System.Management.Automation.Language.VariableExpressionAst]) {
        $vp = [string]$Expr.VariablePath.UserPath
        if ($PlainVars.ContainsKey($vp)) { return @($PlainVars[$vp]) }
        return @()
    }
    if ($Expr -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        $text = [string]$Expr.Extent.Text
        if ($text.Length -lt 2) { return @() }
        $inner = $text.Substring(1, $text.Length - 2)
        $baseOffset = $Expr.Extent.StartOffset + 1
        $nested = @($Expr.NestedExpressions | Sort-Object { $_.Extent.StartOffset } -Descending)
        foreach ($ne in $nested) {
            $vals = @(Get-SzaPlainLiteralValues -Expr $ne -PlainVars $PlainVars)
            if ($vals.Count -ne 1) { return @() }
            $start = $ne.Extent.StartOffset - $baseOffset
            $len = $ne.Extent.EndOffset - $ne.Extent.StartOffset
            if ($start -lt 0 -or ($start + $len) -gt $inner.Length) { return @() }
            $inner = $inner.Substring(0, $start) + $vals[0] + $inner.Substring($start + $len)
        }
        return @($inner)
    }
    if ($Expr -is [System.Management.Automation.Language.CommandAst] -and $Expr.GetCommandName() -ieq 'Join-Path') {
        $acc = @()
        $first = $true
        for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
            $el = $Expr.CommandElements[$i]
            if ($el -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
            $vals = @(Get-SzaPlainLiteralValues -Expr $el -PlainVars $PlainVars)
            if ($vals.Count -eq 0) { return @() }
            if ($first) {
                $acc = @($vals)
                $first = $false
            }
            else {
                $next = [Collections.Generic.List[string]]::new()
                foreach ($a in $acc) {
                    if ([string]::IsNullOrEmpty($a)) { continue }
                    foreach ($b in $vals) {
                        if ([string]::IsNullOrEmpty($b)) { continue }
                        $next.Add((Join-Path $a $b))
                    }
                }
                if ($next.Count -eq 0) { return @() }
                $acc = @($next.ToArray())
            }
        }
        return $acc
    }
    if ($Expr -is [System.Management.Automation.Language.CommandAst] -and $Expr.GetCommandName() -ieq 'Split-Path') {
        $isParent = $true
        $targetExpr = $null
        for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
            $el = $Expr.CommandElements[$i]
            if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                if ($el.ParameterName -ine 'Parent' -and $el.ParameterName -ine 'Path' -and $el.ParameterName -ine 'LiteralPath') {
                    $isParent = $false
                }
                continue
            }
            if ($null -eq $targetExpr) { $targetExpr = $el }
        }
        if (-not $isParent -or $null -eq $targetExpr) { return @() }
        $tVals = @(Get-SzaPlainLiteralValues -Expr $targetExpr -PlainVars $PlainVars)
        $out = [Collections.Generic.List[string]]::new()
        foreach ($tv in $tVals) {
            if ($tv) { $out.Add((Split-Path -Parent $tv)) }
        }
        return $out.ToArray()
    }
    return @()
}

function Resolve-SzaForwarderExprSentinels {
    param(
        $Expr,
        [Parameter(Mandatory)][hashtable]$SentinelVars,
        [Parameter(Mandatory)][hashtable]$PlainVars,
        [Parameter(Mandatory)][hashtable]$FnReturnSentinels
    )
    if ($null -eq $Expr) { return @() }
    if ($Expr -is [System.Management.Automation.Language.PipelineAst]) {
        if ($Expr.PipelineElements.Count -eq 1) {
            return @(Resolve-SzaForwarderExprSentinels -Expr $Expr.PipelineElements[0] -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
        }
        $last = $Expr.PipelineElements[$Expr.PipelineElements.Count - 1]
        if ($last -is [System.Management.Automation.Language.CommandAst] -and
            $last.GetCommandName() -in @('ForEach-Object', '%', 'ForEach')) {
            $hits = [Collections.Generic.List[string]]::new()
            $calls = @($last.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ieq 'Join-Path'
            }, $true))
            foreach ($c in $calls) {
                $res = @(Resolve-SzaForwarderExprSentinels -Expr $c -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
                foreach ($r in $res) { if (-not $hits.Contains($r)) { $hits.Add($r) } }
            }
            return $hits.ToArray()
        }
        return @()
    }
    if ($Expr -is [System.Management.Automation.Language.ParenExpressionAst]) {
        return @(Resolve-SzaForwarderExprSentinels -Expr $Expr.Pipeline -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
    }
    if ($Expr -is [System.Management.Automation.Language.ArrayExpressionAst]) {
        $hits = [Collections.Generic.List[string]]::new()
        if ($null -ne $Expr.SubExpression) {
            foreach ($st in $Expr.SubExpression.Statements) {
                $res = @(Resolve-SzaForwarderExprSentinels -Expr $st -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
                foreach ($r in $res) { if (-not $hits.Contains($r)) { $hits.Add($r) } }
            }
        }
        return $hits.ToArray()
    }
    if ($Expr -is [System.Management.Automation.Language.IfStatementAst]) {
        $hits = [Collections.Generic.List[string]]::new()
        foreach ($cl in $Expr.Clauses) {
            foreach ($st in $cl.Item2.Statements) {
                $res = @(Resolve-SzaForwarderExprSentinels -Expr $st -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
                foreach ($r in $res) { if (-not $hits.Contains($r)) { $hits.Add($r) } }
            }
        }
        if ($null -ne $Expr.ElseClause) {
            foreach ($st in $Expr.ElseClause.Statements) {
                $res = @(Resolve-SzaForwarderExprSentinels -Expr $st -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
                foreach ($r in $res) { if (-not $hits.Contains($r)) { $hits.Add($r) } }
            }
        }
        return $hits.ToArray()
    }
    if ($Expr -is [System.Management.Automation.Language.CommandExpressionAst]) {
        return @(Resolve-SzaForwarderExprSentinels -Expr $Expr.Expression -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
    }
    if ($Expr -is [System.Management.Automation.Language.VariableExpressionAst]) {
        $vp = [string]$Expr.VariablePath.UserPath
        if ($vp -ieq 'env:SZA_HARNESS_ROOT') { return @($script:SzaHarnessRootSentinel) }
        if ($SentinelVars.ContainsKey($vp)) { return @($SentinelVars[$vp]) }
        return @()
    }
    if ($Expr -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        $s = ConvertTo-SzaSentinelFromLiteral ([string]$Expr.Value)
        if ($s) { return @($s) }
        return @()
    }
    if ($Expr -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        $rawText = [string]$Expr.Extent.Text
        if ($rawText.Length -lt 2) { return @() }
        $inner = $rawText.Substring(1, $rawText.Length - 2)
        $baseOffset = $Expr.Extent.StartOffset + 1
        $nested = @($Expr.NestedExpressions | Sort-Object { $_.Extent.StartOffset } -Descending)
        foreach ($ne in $nested) {
            $sentVals = @(Resolve-SzaForwarderExprSentinels -Expr $ne -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
            $plainVals = @(if ($sentVals.Count -eq 0) { Get-SzaPlainLiteralValues -Expr $ne -PlainVars $PlainVars })
            $rep = if ($sentVals.Count -eq 1) { $sentVals[0] } elseif ($plainVals.Count -eq 1) { $plainVals[0] } else { '' }
            $start = $ne.Extent.StartOffset - $baseOffset
            $len = $ne.Extent.EndOffset - $ne.Extent.StartOffset
            if ($start -ge 0 -and ($start + $len) -le $inner.Length -and $rep) {
                $inner = $inner.Substring(0, $start) + $rep + $inner.Substring($start + $len)
            }
        }
        $s = ConvertTo-SzaSentinelFromLiteral $inner
        if ($s) { return @($s) }
        return @()
    }
    if ($Expr -is [System.Management.Automation.Language.CommandAst]) {
        $cmdName = $Expr.GetCommandName()
        if ($cmdName -and $FnReturnSentinels.ContainsKey($cmdName)) {
            return @($FnReturnSentinels[$cmdName])
        }
        if ($cmdName -ieq 'Join-Path') {
            $elems = [Collections.Generic.List[object]]::new()
            for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
                $el = $Expr.CommandElements[$i]
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
                $elems.Add($el)
            }
            if ($elems.Count -lt 2) { return @() }
            $firstSent = @(Resolve-SzaForwarderExprSentinels -Expr $elems[0] -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
            if ($firstSent.Count -gt 0) {
                $acc = @($firstSent)
                for ($i = 1; $i -lt $elems.Count; $i++) {
                    $children = @(Get-SzaPlainLiteralValues -Expr $elems[$i] -PlainVars $PlainVars)
                    if ($children.Count -eq 0) { return @() }
                    $next = [Collections.Generic.List[string]]::new()
                    foreach ($a in $acc) {
                        foreach ($ch in $children) {
                            $j = Join-SzaSentinelPath -Base $a -Child $ch
                            if ($j -and -not $next.Contains($j)) { $next.Add($j) }
                        }
                    }
                    $acc = @($next.ToArray())
                    if ($acc.Count -eq 0) { return @() }
                }
                return $acc
            }
            $childParts = [Collections.Generic.List[string]]::new()
            for ($i = 1; $i -lt $elems.Count; $i++) {
                $pv = @(Get-SzaPlainLiteralValues -Expr $elems[$i] -PlainVars $PlainVars)
                if ($pv.Count -ne 1) { return @() }
                $childParts.Add($pv[0])
            }
            $joinedChild = ($childParts -join '/')
            $s = ConvertTo-SzaSentinelFromLiteral $joinedChild
            if ($s) { return @($s) }
            return @()
        }
        if ($cmdName -ieq 'Split-Path') {
            $isParent = $true
            $targetExpr = $null
            for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
                $el = $Expr.CommandElements[$i]
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                    if ($el.ParameterName -ine 'Parent' -and $el.ParameterName -ine 'Path' -and $el.ParameterName -ine 'LiteralPath') {
                        $isParent = $false
                    }
                    continue
                }
                if ($null -eq $targetExpr) { $targetExpr = $el }
            }
            if (-not $isParent -or $null -eq $targetExpr) { return @() }
            $sentVals = @(Resolve-SzaForwarderExprSentinels -Expr $targetExpr -SentinelVars $SentinelVars -PlainVars $PlainVars -FnReturnSentinels $FnReturnSentinels)
            $out = [Collections.Generic.List[string]]::new()
            foreach ($sv in $sentVals) {
                $parent = Split-SzaSentinelParent $sv
                if ($parent -and -not $out.Contains($parent)) { $out.Add($parent) }
            }
            return $out.ToArray()
        }
    }
    return @()
}

function Get-SzaForwarderTargets {
    param(
        [Parameter(Mandatory)]$Ast,
        [Parameter(Mandatory)][string]$FilePath
    )
    $dots = @($Ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.CommandAst] -and
        $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
    }, $true) | Where-Object { Test-SzaAstIsTopLevel $_ })
    if ($dots.Count -eq 0) { return @() }

    $fileDir = Split-Path -Parent $FilePath
    $plainVars = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $plainVars['PSScriptRoot'] = $fileDir
    $sentinelVars = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $fnReturnSentinels = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)

    # Collect top-level helper functions that return a harness path sentinel (e.g. Find-ReleaseLedgerScript).
    $topFns = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
        Where-Object { Test-SzaAstIsTopLevel $_ })
    foreach ($fn in $topFns) {
        $fnSent = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
        $fnPlain = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
        $fnPlain['PSScriptRoot'] = $fileDir
        $fnAssigns = @($fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))
        for ($pass = 0; $pass -lt 2; $pass++) {
            foreach ($a in $fnAssigns) {
                if ($a.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
                $vn = [string]$a.Left.VariablePath.UserPath
                $sv = @(Resolve-SzaForwarderExprSentinels -Expr $a.Right -SentinelVars $fnSent -PlainVars $fnPlain -FnReturnSentinels $fnReturnSentinels)
                if ($sv.Count -gt 0) { Add-SzaVarValues -Map $fnSent -Name $vn -Values $sv }
                $pv = @(Get-SzaPlainLiteralValues -Expr $a.Right -PlainVars $fnPlain)
                if ($pv.Count -eq 1 -and -not $fnPlain.ContainsKey($vn)) { $fnPlain[$vn] = $pv[0] }
            }
        }
        $retHits = [Collections.Generic.List[string]]::new()
        $returns = @($fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.ReturnStatementAst] }, $true))
        foreach ($ret in $returns) {
            if ($null -eq $ret.Pipeline) { continue }
            $sv = @(Resolve-SzaForwarderExprSentinels -Expr $ret.Pipeline -SentinelVars $fnSent -PlainVars $fnPlain -FnReturnSentinels $fnReturnSentinels)
            foreach ($s in $sv) { if ($s -cne $script:SzaHarnessRootSentinel -and -not $retHits.Contains($s)) { $retHits.Add($s) } }
        }
        # Also handle functions that emit Join-Path ... 'tools/harness/...' directly without `return`.
        if ($retHits.Count -eq 0) {
            $calls = @($fn.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ieq 'Join-Path'
            }, $true))
            foreach ($c in $calls) {
                $sv = @(Resolve-SzaForwarderExprSentinels -Expr $c -SentinelVars $fnSent -PlainVars $fnPlain -FnReturnSentinels $fnReturnSentinels)
                foreach ($s in $sv) { if ($s -cne $script:SzaHarnessRootSentinel -and -not $retHits.Contains($s)) { $retHits.Add($s) } }
            }
        }
        if ($retHits.Count -gt 0) {
            $fnReturnSentinels[[string]$fn.Name] = $retHits.ToArray()
        }
    }

    # Two fixed-point passes over top-level assignments and foreach bindings resolve forwarder chains cleanly.
    $assigns = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true) |
        Where-Object { Test-SzaAstIsTopLevel $_ })
    $foreaches = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ForEachStatementAst] }, $true) |
        Where-Object { Test-SzaAstIsTopLevel $_ })

    for ($pass = 0; $pass -lt 4; $pass++) {
        $changed = $false
        foreach ($a in $assigns) {
            if ($a.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $vn = [string]$a.Left.VariablePath.UserPath
            $beforeCount = if ($sentinelVars.ContainsKey($vn)) { $sentinelVars[$vn].Count } else { 0 }
            $sv = @(Resolve-SzaForwarderExprSentinels -Expr $a.Right -SentinelVars $sentinelVars -PlainVars $plainVars -FnReturnSentinels $fnReturnSentinels)
            if ($sv.Count -gt 0) {
                Add-SzaVarValues -Map $sentinelVars -Name $vn -Values $sv
                if ($sentinelVars[$vn].Count -gt $beforeCount) { $changed = $true }
            }
            $pv = @(Get-SzaPlainLiteralValues -Expr $a.Right -PlainVars $plainVars)
            if ($pv.Count -eq 1 -and -not $plainVars.ContainsKey($vn)) {
                $plainVars[$vn] = $pv[0]
                $changed = $true
            }
        }
        foreach ($fe in $foreaches) {
            $vn = [string]$fe.Variable.VariablePath.UserPath
            $beforeCount = if ($sentinelVars.ContainsKey($vn)) { $sentinelVars[$vn].Count } else { 0 }
            $sv = @(Resolve-SzaForwarderExprSentinels -Expr $fe.Condition -SentinelVars $sentinelVars -PlainVars $plainVars -FnReturnSentinels $fnReturnSentinels)
            if ($sv.Count -gt 0) {
                Add-SzaVarValues -Map $sentinelVars -Name $vn -Values $sv
                if ($sentinelVars[$vn].Count -gt $beforeCount) { $changed = $true }
            }
        }
        if (-not $changed) { break }
    }

    $results = [Collections.Generic.List[object]]::new()
    $seenKey = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($cmd in $dots) {
        if ($cmd.CommandElements.Count -lt 1) { continue }
        $sentVals = @(Resolve-SzaForwarderExprSentinels -Expr $cmd.CommandElements[0] -SentinelVars $sentinelVars -PlainVars $plainVars -FnReturnSentinels $fnReturnSentinels)
        $guarded = Test-SzaAstIsInvocationNameGuarded $cmd
        foreach ($sv in $sentVals) {
            if ($sv -ceq $script:SzaHarnessRootSentinel) { continue }
            if (-not $sv.StartsWith($script:SzaHarnessRootSentinel + '/', [StringComparison]::Ordinal)) { continue }
            $rel = $sv.Substring($script:SzaHarnessRootSentinel.Length + 1)
            if (-not $rel.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) { continue }
            $key = "$rel|$guarded"
            if ($seenKey.Add($key)) {
                $results.Add([pscustomobject]@{
                    TargetRel         = $rel
                    InvocationGuarded = $guarded
                })
            }
        }
    }
    return $results.ToArray()
}

function Get-SzaStaticLocalDotSources {
    param(
        [Parameter(Mandatory)]$Ast,
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][hashtable]$SeedPlainVars
    )
    $dots = @($Ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.CommandAst] -and
        $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
    }, $true) | Where-Object { Test-SzaAstIsTopLevel $_ })
    if ($dots.Count -eq 0) { return @() }

    $fileDir = Split-Path -Parent $FilePath
    $plainVars = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $SeedPlainVars.Keys) { $plainVars[$k] = $SeedPlainVars[$k] }
    $plainVars['PSScriptRoot'] = $fileDir

    $assigns = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true) |
        Where-Object { Test-SzaAstIsTopLevel $_ })
    for ($pass = 0; $pass -lt 2; $pass++) {
        foreach ($a in $assigns) {
            if ($a.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $vn = [string]$a.Left.VariablePath.UserPath
            if ($plainVars.ContainsKey($vn)) { continue }
            $pv = @(Get-SzaPlainLiteralValues -Expr $a.Right -PlainVars $plainVars)
            if ($pv.Count -eq 1) { $plainVars[$vn] = $pv[0] }
        }
    }

    $refs = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($cmd in $dots) {
        if ($cmd.CommandElements.Count -lt 1) { continue }
        $vals = @(Get-SzaPlainLiteralValues -Expr $cmd.CommandElements[0] -PlainVars $plainVars)
        foreach ($v in $vals) {
            if ([string]::IsNullOrWhiteSpace($v)) { continue }
            $cand = if ([IO.Path]::IsPathRooted($v)) { $v } else { Join-Path $fileDir $v }
            $full = Get-SzaNormalizedFullPath $cand
            if ($full -and $seen.Add($full)) { $refs.Add($full) }
        }
    }
    return $refs.ToArray()
}

function Get-SzaParsedHarnessFile {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [Parameter(Mandatory)][string]$HarnessRoot,
        [Parameter(Mandatory)][hashtable]$Cache
    )
    $key = Get-SzaNormalizedFullPath $FullPath
    if (-not $key) { return $null }
    if ($Cache.ContainsKey($key)) { return $Cache[$key] }
    if (-not (Test-SzaFileDoPath -Path $key -PathType Leaf)) {
        $Cache[$key] = $null
        return $null
    }
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($key, [ref]$tokens, [ref]$errors)
    if ($null -eq $ast) {
        $Cache[$key] = $null
        return $null
    }
    $seed = @{
        'HarnessRoot'           = $HarnessRoot
        'Root'                  = $HarnessRoot
        'SzaHarnessRoot'        = $HarnessRoot
        'Script:SzaHarnessRoot' = $HarnessRoot
    }
    $info = [pscustomobject]@{
        FullPath       = $key
        RelPath        = [IO.Path]::GetRelativePath($HarnessRoot, $key).Replace('\', '/')
        Functions      = @(Get-SzaTopLevelFunctions $ast)
        DotSources     = @(Get-SzaStaticLocalDotSources -Ast $ast -FilePath $key -SeedPlainVars $seed)
        IsLibraryShape = (Test-SzaHarnessLibraryShape $ast)
    }
    $Cache[$key] = $info
    return $info
}

function Get-SzaForwarderFunctionCollisions {
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [AllowEmptyCollection()][AllowNull()][string[]]$TrackedFiles,
        [Parameter(Mandatory)][string]$HarnessRoot
    )
    $normRepo = Get-SzaNormalizedFullPath $RepoRoot
    $normHarness = Get-SzaNormalizedFullPath $HarnessRoot
    if (-not $normRepo -or -not $normHarness -or -not (Test-SzaFileDoPath -Path $normHarness -PathType Container)) {
        return @()
    }
    $ps1Files = @($TrackedFiles | Where-Object { $_ -and $_ -match '\.ps1$' })
    if ($ps1Files.Count -eq 0) { return @() }

    # Pass 1: discover dot-sourced harness forwarders using AST on cue-bearing scripts only.
    $forwarderEntries = [Collections.Generic.List[object]]::new()
    $forwarderPathSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $forwarderRelSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $dotSourcedForwarders = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $projectScripts = [Collections.Generic.List[object]]::new()

    # One FileDO call holds every script's text for both passes; without FileDO each pass reads natively.
    $useFileDo = Test-Path -LiteralPath 'function:Add-SzaFileDoTextCache'
    if ($useFileDo) {
        Add-SzaFileDoTextCache -Path @(foreach ($rel in $ps1Files) { Get-SzaNormalizedFullPath (Join-Path $normRepo $rel) })
    }

    # One existence answer per script for both passes.
    $scriptPaths = @(@(foreach ($rel in $ps1Files) { Get-SzaNormalizedFullPath (Join-Path $normRepo $rel) }) | Where-Object { $_ })
    $scriptThere = @(Test-SzaFileDoPaths -Path $scriptPaths -PathType Leaf)
    $isScriptFile = @{}
    for ($i = 0; $i -lt $scriptPaths.Count; $i++) { $isScriptFile[$scriptPaths[$i]] = $scriptThere[$i] }

    foreach ($rel in $ps1Files) {
        $normRel = $rel.Replace('\', '/')
        $full = Get-SzaNormalizedFullPath (Join-Path $normRepo $rel)
        if (-not $full -or -not $isScriptFile[$full]) { continue }
        $raw = try { if ($useFileDo) { Get-SzaFileDoText -Path $full -PreserveEol } else { [IO.File]::ReadAllText($full) } } catch { continue }

        $hasFwdCue = ($raw -match $script:SzaForwarderCueRegex) -and (
            ($raw -match '(?m)(?:^|[;{])\s*\.\s+') -or ($raw -match '\.\s+\$')
        )
        $hasFnCue = $raw -match $script:SzaFunctionCueRegex
        if (-not $hasFwdCue -and -not $hasFnCue) { continue }

        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$errors)
        if ($null -eq $ast) { continue }

        if ($hasFwdCue) {
            $targets = @(Get-SzaForwarderTargets -Ast $ast -FilePath $full)
            if ($targets.Count -gt 0) {
                $resolvedTargets = [Collections.Generic.List[object]]::new()
                foreach ($t in $targets) {
                    $cand = Get-SzaNormalizedFullPath (Join-Path $normHarness $t.TargetRel)
                    if ($cand -and (Test-SzaPathUnderRoot -Path $cand -Root $normHarness) -and (Test-SzaFileDoPath -Path $cand -PathType Leaf)) {
                        $resolvedTargets.Add([pscustomobject]@{
                            TargetRel         = $t.TargetRel.Replace('\', '/')
                            TargetFull        = $cand
                            InvocationGuarded = [bool]$t.InvocationGuarded
                        })
                    }
                }
                if ($resolvedTargets.Count -gt 0) {
                    [void]$forwarderPathSet.Add($full)
                    [void]$forwarderRelSet.Add($normRel)
                    $forwarderEntries.Add([pscustomobject]@{
                        Rel     = $normRel
                        Full    = $full
                        Targets = $resolvedTargets.ToArray()
                    })
                    continue
                }
            }
        }

        if ($hasFnCue) {
            $fns = @(Get-SzaTopLevelFunctions $ast)
            if ($fns.Count -gt 0) {
                $projectScripts.Add([pscustomobject]@{
                    Rel       = $normRel
                    Full      = $full
                    Functions = $fns
                    DotCue    = ($raw -match '(?m)^\s*\.\s+')
                })
            }
        }
    }

    if ($forwarderEntries.Count -eq 0) { return @() }

    # Pass 2: collect active forwarder targets. Dual-mode forwarders (`if ($MyInvocation.InvocationName -eq '.')`)
    # apply when the resolved harness script has library AST shape or another tracked script dot-sources the forwarder.
    $harnessCache = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $needsCallerCheck = $false
    foreach ($fe in $forwarderEntries) {
        foreach ($t in $fe.Targets) {
            if ($t.InvocationGuarded) {
                $info = Get-SzaParsedHarnessFile -FullPath $t.TargetFull -HarnessRoot $normHarness -Cache $harnessCache
                if ($null -ne $info -and -not $info.IsLibraryShape) {
                    $needsCallerCheck = $true
                    break
                }
            }
        }
        if ($needsCallerCheck) { break }
    }

    if ($needsCallerCheck) {
        $repoSeed = @{
            'repoRoot'    = $normRepo
            'root'        = $normRepo
            'ScriptRoot'  = $normRepo
            'projectRoot' = $normRepo
        }
        foreach ($rel in $ps1Files) {
            $normRel = $rel.Replace('\', '/')
            if ($forwarderRelSet.Contains($normRel)) { continue }
            $full = Get-SzaNormalizedFullPath (Join-Path $normRepo $rel)
            if (-not $full -or -not $isScriptFile[$full]) { continue }
            $raw = try { if ($useFileDo) { Get-SzaFileDoText -Path $full -PreserveEol } else { [IO.File]::ReadAllText($full) } } catch { continue }
            if ($raw -notmatch '\.\s+') { continue }
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$errors)
            if ($null -eq $ast) { continue }
            foreach ($dep in @(Get-SzaStaticLocalDotSources -Ast $ast -FilePath $full -SeedPlainVars $repoSeed)) {
                if ($forwarderPathSet.Contains($dep)) {
                    [void]$dotSourcedForwarders.Add($dep)
                }
            }
        }
    }

    # Pass 3: walk transitive dot-sources under HarnessRoot and index exported top-level function names.
    $exportedByName = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($fe in ($forwarderEntries | Sort-Object Rel)) {
        foreach ($t in ($fe.Targets | Sort-Object TargetRel)) {
            $rootInfo = Get-SzaParsedHarnessFile -FullPath $t.TargetFull -HarnessRoot $normHarness -Cache $harnessCache
            if ($null -eq $rootInfo) { continue }
            if ($t.InvocationGuarded -and -not $rootInfo.IsLibraryShape -and -not $dotSourcedForwarders.Contains($fe.Full)) {
                continue
            }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $queue = [Collections.Generic.Queue[string]]::new()
            if ($seen.Add($rootInfo.FullPath)) { $queue.Enqueue($rootInfo.FullPath) }
            while ($queue.Count -gt 0) {
                $curPath = $queue.Dequeue()
                $curInfo = Get-SzaParsedHarnessFile -FullPath $curPath -HarnessRoot $normHarness -Cache $harnessCache
                if ($null -eq $curInfo) { continue }
                foreach ($fn in $curInfo.Functions) {
                    if (-not $exportedByName.ContainsKey($fn.Name)) {
                        $exportedByName[$fn.Name] = [Collections.Generic.List[object]]::new()
                    }
                    $entries = $exportedByName[$fn.Name]
                    $dup = $false
                    foreach ($e in $entries) {
                        if ($e.HarnessFile -ieq $curInfo.RelPath -and $e.Forwarder -ieq $fe.Rel -and $e.TargetFile -ieq $rootInfo.RelPath) {
                            $dup = $true; break
                        }
                    }
                    if (-not $dup) {
                        $entries.Add([pscustomobject]@{
                            Forwarder   = $fe.Rel
                            TargetFile  = $rootInfo.RelPath
                            HarnessFile = $curInfo.RelPath
                        })
                    }
                }
                foreach ($dep in $curInfo.DotSources) {
                    if ((Test-SzaPathUnderRoot -Path $dep -Root $normHarness) -and $seen.Add($dep)) {
                        $queue.Enqueue($dep)
                    }
                }
            }
        }
    }

    if ($exportedByName.Count -eq 0) { return @() }

    # Pass 4: intersect project-defined top-level functions against exported harness functions.
    $findings = [Collections.Generic.List[object]]::new()
    $emitted = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($ps in ($projectScripts | Sort-Object Rel)) {
        foreach ($fn in ($ps.Functions | Sort-Object Line, Name)) {
            if (-not $exportedByName.ContainsKey($fn.Name)) { continue }
            $byHarness = @($exportedByName[$fn.Name] | Group-Object HarnessFile | Sort-Object Name)
            foreach ($grp in $byHarness) {
                $first = @($grp.Group | Sort-Object Forwarder, TargetFile)[0]
                $dedupKey = "$($fn.Name)|$($grp.Name)|$($ps.Rel)|$($fn.Line)"
                if (-not $emitted.Add($dedupKey)) { continue }
                $findings.Add([pscustomobject]@{
                    functionName   = [string]$fn.Name
                    forwarder      = [string]$first.Forwarder
                    extraForwarders = [int]([Math]::Max(0, $grp.Group.Count - 1))
                    targetFile     = [string]$first.TargetFile
                    harnessFile    = [string]$first.HarnessFile
                    projectFile    = [string]$ps.Rel
                    projectLine    = [int]$fn.Line
                })
            }
        }
    }

    return @($findings | Sort-Object projectFile, projectLine, functionName, harnessFile, forwarder)
}
