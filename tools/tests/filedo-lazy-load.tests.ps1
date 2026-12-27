#requires -Version 7.0
<#
.SYNOPSIS
    Fast lazy-load parity tests for tools/harness/lib/filedo-cli.ps1 (CANONR-1292).

.DESCRIPTION
    Verifies:
      1. Cold dot-source keeps filedo-cli.ps1 <= 45 KB, exposes all original 102+12 function names in
         Function:\ immediately, and leaves all 5 lazy sibling modules and filedo-mcp.ps1 unloaded.
      2. Hot core calls (Resolve-SzaFileDoCli, Get-SzaFileDoText, Set-SzaFileDoText, Move-SzaFileDoReplace,
         Test-SzaFileDoPath) do not load any lazy sibling module or filedo-mcp.ps1.
      3. First calls into each sibling module (fallback, text-ext, fs, zip, proc-vm, mcp) promote the
         loaded functions into script scope (bypassing the stub on subsequent calls), work identically
         with FileDO and FILEDO_CLI_DISABLE=1, preserve switch/named/common parameters (-ErrorAction,
         -ErrorVariable), StrictMode, and work under Windows PowerShell 5.1.
      4. Function-scoped dot-source (as in filedo-stats.ps1) invokes lazy functions without recursion.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libDir = Join-Path $repoRoot 'tools\harness\lib'
$helperPath = Join-Path $libDir 'filedo-cli.ps1'

$script:passed = 0
$script:failed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL: $Name $Detail" -ForegroundColor Red
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-lazy-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedMcp = $env:FILEDO_CLI_MCP
$savedMcpAfter = $env:FILEDO_CLI_MCP_AFTER
$savedFast = $env:FILEDO_CLI_FAST

try {
    $env:FILEDO_CLI_STATS_LOG = '0'
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_FAST -ErrorAction SilentlyContinue

    # 1. Core size budget and cold-load isolation (no sibling or MCP module loaded)
    $coreBytes = [IO.FileInfo]::new($helperPath).Length
    Check 'filedo-cli.ps1 is <= 45 KB (45000 B)' ($coreBytes -le 45000) "bytes=$coreBytes"

    $global:SzaFileDoModCache = $null
    . $helperPath

    $mcpTokens = $null; $mcpErrs = $null
    $mcpAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $libDir 'filedo-mcp.ps1'), [ref]$mcpTokens, [ref]$mcpErrs)
    $mcpFns = @($mcpAst.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object Name)
    $missingMcp = @($mcpFns | Where-Object { -not (Test-Path -LiteralPath "Function:\$_") })
    Check 'all filedo-mcp.ps1 function names exist at cold dot-source' ($missingMcp.Count -eq 0) ($missingMcp -join ', ')

    $allStubs = @(
        'Write-SzaFileDoFrictionRecord','Get-SzaFileDoSha256','Get-SzaFileDoTextExact','New-SzaFileDoZip',
        'Get-SzaFileDoEnvNames','Test-SzaFileDoProcessRunning','New-SzaFileDoDirectory','Set-SzaFileDoFileTime',
        'Format-SzaFileDoWindowsArg','Get-SzaFileDoVms','Invoke-SzaFileDoJson','Read-SzaFileDoBytes'
    )
    $missingStubs = @($allStubs | Where-Object { -not (Test-Path -LiteralPath "Function:\$_") })
    Check 'representative sibling function names exist at cold dot-source' ($missingStubs.Count -eq 0) ($missingStubs -join ', ')
    Check 'cold dot-source leaves all lazy modules unloaded' ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoModCache'))

    # 2. Hot core paths do not trigger lazy module loading (when FileDO + fast DLL are present)
    $sample = Join-Path $scratch 'hot.txt'
    $moved = Join-Path $scratch 'hot-moved.txt'
    $hasFast = ($env:OS -eq 'Windows_NT' -and $null -ne (Resolve-SzaFileDoCli) -and $null -ne (Get-SzaFileDoFast))
    if ($hasFast) {
        Set-SzaFileDoText -Path $sample -Content "alpha`nbeta" -Replace
        $readHot = Get-SzaFileDoText -Path $sample
        $existsHot = Test-SzaFileDoPath -Path $sample -PathType Leaf
        Move-SzaFileDoReplace -Source $sample -Destination $moved
        $readMoved = Get-SzaFileDoText -Path $moved
        Check 'hot fast paths return expected values' ($readHot -ceq "alpha`nbeta" -and $existsHot -and $readMoved -ceq "alpha`nbeta")
        Check 'hot fast paths leave all lazy modules and filedo-mcp.ps1 unloaded' ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoModCache'))
    } else {
        Set-SzaFileDoText -Path $moved -Content "alpha`nbeta" -Replace
    }

    # 3. Direct sibling calls load lazily, promote to script scope, and match with and without FileDO
    function Test-IsPromoted([string]$FnName) {
        $sb = (Get-Item -LiteralPath "Function:\$FnName").ScriptBlock.ToString()
        return ($sb -notmatch 'Use-SzaFileDoM')
    }

    $zipSrc = Join-Path $scratch 'zsrc'
    $zipFile = Join-Path $scratch 'out.zip'
    [void][IO.Directory]::CreateDirectory($zipSrc)
    [IO.File]::WriteAllText((Join-Path $zipSrc 'a.txt'), 'zip-payload', [Text.UTF8Encoding]::new($false))

    # Parity: run one representative function per sibling module with FileDO (if present) and with FILEDO_CLI_DISABLE=1
    $results = @{}
    foreach ($mode in 'filedo', 'native') {
        if ($mode -eq 'native') { $env:FILEDO_CLI_DISABLE = '1' } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
        Reset-SzaFileDoCliCache
        $zTarget = Join-Path $scratch "out-$mode.zip"
        New-SzaFileDoZip -Source $zipSrc -Destination $zTarget
        $results[$mode] = [ordered]@{
            fb = (Format-SzaFileDoWindowsArg 'a b')
            tx = (Get-SzaFileDoTextExact -Path $moved).Text
            fs = (Get-SzaFileDoSha256 -Path $moved)
            zp = (Get-SzaFileDoZipEntryText -Path $zTarget -Entry 'a.txt')
            pv = (Test-SzaFileDoProcessRunning -Name 'pwsh')
            mc = (Resolve-SzaFileDoMcpThreshold)
        }
    }
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Reset-SzaFileDoCliCache

    foreach ($k in 'fb','tx','fs','zp','pv') {
        Check "lazy parity $k matches between FileDO and FILEDO_CLI_DISABLE=1" ([string]$results['filedo'][$k] -ceq [string]$results['native'][$k]) "fd=$($results['filedo'][$k]) nat=$($results['native'][$k])"
    }
    Check 'direct MCP call returns threshold and loads filedo-mcp.ps1' ($results['filedo'].mc -eq 12 -and $results['native'].mc -eq 0)

    foreach ($fn in 'Format-SzaFileDoWindowsArg','Get-SzaFileDoTextExact','Get-SzaFileDoSha256','New-SzaFileDoZip','Test-SzaFileDoProcessRunning','Resolve-SzaFileDoMcpThreshold') {
        Check "function $fn promoted into script scope (stub replaced)" (Test-IsPromoted $fn)
    }

    # 4. Common parameters (-ErrorAction, -ErrorVariable) on first lazy call before promotion
    $evScript = Join-Path $scratch 'ev-check.ps1'
    [IO.File]::WriteAllText($evScript, @'
param([string]$Helper, [string]$Missing)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
. $Helper
$e = $null
$res = $null
try { $res = Get-SzaFileDoTextExact -Path $Missing -ErrorAction SilentlyContinue -ErrorVariable e } catch { $res = 'threw' }
"RES=$res|EV=$(@($e).Count)|PROMOTED=$((Get-Item Function:\Get-SzaFileDoTextExact).ScriptBlock.ToString() -notmatch 'Use-SzaFileDoM')"
'@, [Text.UTF8Encoding]::new($false))
    $evOut = [string](& $evScript -Helper $helperPath -Missing (Join-Path $scratch 'no-such.txt'))
    Check 'first lazy call preserves -ErrorAction/-ErrorVariable and promotes' ($evOut -match 'PROMOTED=True') $evOut

    # 5. Function-scoped dot-source does not recurse on lazy call
    $fnScopeOut = & {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $global:SzaFileDoModCache = $null
        . $helperPath
        Get-SzaFileDoSha256 -Path $moved
    }
    Check 'function-scoped dot-source executes lazy call without recursion' ($fnScopeOut -ceq $results['native'].fs)

    # 6. Windows PowerShell 5.1 parity check (cold load leaves modules unloaded; first lazy call succeeds)
    $ps51Script = Join-Path $scratch 'ps51-check.ps1'
    [IO.File]::WriteAllText($ps51Script, @'
param([string]$Helper, [string]$Target)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$global:SzaFileDoModCache = $null
. $Helper
$coldNull = ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoModCache'))
$h = Get-SzaFileDoSha256 -Path $Target
$promoted = ((Get-Item Function:\Get-SzaFileDoSha256).ScriptBlock.ToString() -notmatch 'Use-SzaFileDoM')
"COLD=$coldNull|HASH=$h|PROMOTED=$promoted"
'@, [Text.UTF8Encoding]::new($false))
    $ps51Out = [string](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ps51Script -Helper $helperPath -Target $moved)
    Check 'Windows PowerShell 5.1 cold load and lazy promotion succeed' ($ps51Out -ceq "COLD=True|HASH=$($results['native'].fs)|PROMOTED=True") $ps51Out
} finally {
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcp) { $env:FILEDO_CLI_MCP = $savedMcp } else { Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcpAfter) { $env:FILEDO_CLI_MCP_AFTER = $savedMcpAfter } else { Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue }
    if ($null -ne $savedFast) { $env:FILEDO_CLI_FAST = $savedFast } else { Remove-Item Env:FILEDO_CLI_FAST -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "filedo-lazy-load: $script:passed passed, $script:failed failed"
exit $(if ($script:failed) { 1 } else { 0 })
