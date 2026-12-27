#requires -Version 7.0
<#
.SYNOPSIS
    Lazy-load drift guard for filedo-cli.ps1 and spec_catalog/_lib.ps1 (CANONR-1295).

.DESCRIPTION
    In one process, no child processes:
      1. Dot-sourcing filedo-cli.ps1 loads neither filedo-mcp.ps1 nor any lazy sibling module.
      2. Every function of the core, of the sibling modules and of filedo-mcp.ps1 exists in Function:\ right after
         that dot-source; every lazy stub points at its module's function, declares the same parameters and resolves.
      3. Dot-sourcing _profile.ps1 + spec_catalog/_lib.ps1 and running Find-Record loads no lazy library part
         (write, gate, queue and the other leaves).

    Reads this repository's ticket journal and writes nothing.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $repoRoot 'tools\harness'
$libDirFd = Join-Path $harness 'lib'

$script:passed = 0
$script:failed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL: $Name $Detail" -ForegroundColor Red
}

function Get-TopFunctions([string]$Path) {
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] })
}

function Get-ParameterNames($Ast) {
    # A function definition or a scriptblock body; parameters are in the parentheses or in param().
    $list = @()
    if ($Ast -is [Management.Automation.Language.FunctionDefinitionAst]) {
        if ($Ast.Parameters) { $list = @($Ast.Parameters) }
        $Ast = $Ast.Body
    }
    if (-not $list -and $Ast.ParamBlock) { $list = @($Ast.ParamBlock.Parameters) }
    (@($list | ForEach-Object { $_.Name.VariablePath.UserPath }) | Sort-Object) -join ','
}

$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedRoot = $env:SZA_PROJECT_ROOT
try {
    $env:FILEDO_CLI_STATS_LOG = '0'
    $env:SZA_PROJECT_ROOT = $repoRoot

    # 1. Cold dot-source
    $global:SzaFileDoModCache = $null
    $global:SzaFileDoMcpClient = $null
    . (Join-Path $libDirFd 'filedo-cli.ps1')
    Check 'filedo-cli.ps1 loads no lazy module and no filedo-mcp.ps1' ($null -eq $global:SzaFileDoModCache -and $null -eq $global:SzaFileDoMcpClient)

    # Hooks: a normal allow call parses no lazy module (CANONR-1304). Each runs in its own process.
    if ($env:OS -eq 'Windows_NT' -and $null -ne (Resolve-SzaFileDoCli)) {
        $long = Join-Path $libDirFd 'filedo-cli.ps1'
        $calls = [ordered]@{
            'guard-uncapped-read.ps1' = @{ tool_input = @{ file_path = $long } }
            'on-user-prompt.ps1'      = @{ prompt = 'hello'; transcript_path = $long }
            'session-start.ps1'       = @{ cwd = $repoRoot }
        }
        foreach ($hook in $calls.Keys) {
            $path = Join-Path $repoRoot "hooks\$hook"
            $code = "`$null = & '$path'; 'MODULES=' + (@(`$global:SzaFileDoModCache.Keys | Where-Object { `$_ } | ForEach-Object { Split-Path `$_ -Leaf }) -join ',')"
            $out = [string](@($calls[$hook] | ConvertTo-Json -Compress | & pwsh -NoProfile -Command $code)[-1])
            Check "$hook allow call loads no lazy module" ($out -ceq 'MODULES=') $out
        }
    }

    # 2. Exports and stubs
    $modules = @{ fb = 'filedo-fallback.ps1'; tx = 'filedo-text-ext.ps1'; fs = 'filedo-fs.ps1'; zp = 'filedo-zip.ps1'; pv = 'filedo-proc-vm.ps1'; mc = 'filedo-mcp.ps1' }
    $real = @{}
    foreach ($key in $modules.Keys) {
        foreach ($fn in Get-TopFunctions (Join-Path $libDirFd $modules[$key])) { $real[$fn.Name] = @{ Key = $key; Ast = $fn } }
    }
    $all = @($real.Keys) + @(Get-TopFunctions (Join-Path $libDirFd 'filedo-cli.ps1') | ForEach-Object Name)
    $missing = @($all | Where-Object { -not (Test-Path -LiteralPath "Function:\$_") })
    Check 'every FileDO function exists right after the dot-source' ($real.Count -gt 50 -and $missing.Count -eq 0) "modules=$($real.Count) missing=$($missing -join ', ')"

    $stubs = @{}
    $bad = [Collections.Generic.List[string]]::new()
    foreach ($name in $real.Keys) {
        $item = Get-Item -LiteralPath "Function:\$name" -ErrorAction Ignore
        if ($null -eq $item) { continue }
        $m = [regex]::Match($item.ScriptBlock.ToString(), "Use-SzaFileDoM\s+(?:-Key\s+)?'?(\w+)'?\s+(?:-Target\s+)?'?([\w-]+)'?")
        if (-not $m.Success) { continue }   # a core function that a module also defines
        if ($m.Groups[1].Value -cne $real[$name].Key -or $m.Groups[2].Value -cne $name) { $bad.Add("$name (wrong target)"); continue }
        $stubs[$name] = $item.ScriptBlock
        $realNames = Get-ParameterNames $real[$name].Ast
        $stubNames = Get-ParameterNames $item.ScriptBlock.Ast
        if ($stubNames -and $stubNames -ne $realNames) { $bad.Add("$name (stub [$stubNames] module [$realNames])") }
    }
    Check 'every lazy stub targets its module function with the same parameters' ($stubs.Count -gt 50 -and $bad.Count -eq 0) "stubs=$($stubs.Count) $($bad -join '; ')"

    # 3. Read-only ticket library (before any stub is resolved, so nothing here is preloaded by section 4)
    $global:szaPartLoads = [Collections.Generic.List[string]]::new()
    $breakpoint = Set-PSBreakpoint -Command Import-SzaSpecCatalogPart -Action { $global:szaPartLoads.Add('load') }
    try {
        . (Join-Path $harness '_profile.ps1')
        . (Join-Path $harness 'spec_catalog\_lib.ps1')
        $first = (Read-Catalog)[0]
        $found = Find-Record -Id $first.id
    } finally {
        Remove-PSBreakpoint -Breakpoint $breakpoint
    }
    Check 'Find-Record answers from the lean library' ($null -ne $found -and $found.id -ceq $first.id)
    Check 'Find-Record loads no write, gate or leaf part' ($global:szaPartLoads.Count -eq 0) "loads=$($global:szaPartLoads.Count)"
    Check 'write helper is still a stub' ((Get-Item -LiteralPath Function:\Write-Catalog).ScriptBlock.ToString().Contains('Import-SzaSpecCatalogPart'))

    # 4. First call: each stub's module loads and hands back the real function
    $unresolved = @(foreach ($name in $stubs.Keys) {
            $block = Use-SzaFileDoM $real[$name].Key $name
            if ($null -eq $block -or $block.ToString().Contains('Use-SzaFileDoM')) { $name }
        })
    Check 'every lazy stub resolves to a real function' ($unresolved.Count -eq 0) ($unresolved -join ', ')
    Check 'first call through a stub works' ((Format-SzaFileDoWindowsArg 'a b') -ceq '"a b"')
} finally {
    $env:FILEDO_CLI_STATS_LOG = $savedStats
    $env:SZA_PROJECT_ROOT = $savedRoot
}

Write-Host "lazy-load-budget: $script:passed passed, $script:failed failed"
exit $(if ($script:failed) { 1 } else { 0 })
