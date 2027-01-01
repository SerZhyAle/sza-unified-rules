#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0822, CANONR-1208, CANONR-1209, CANONR-1210: resident `filedo engine serve` and `filedo mcp`
    stdio sessions, 12-call threshold gating, 3-route parity, fallback chain, and lifecycle.

.DESCRIPTION
    Verifies tools/harness/lib/filedo-mcp.ps1 wired through tools/harness/lib/filedo-cli.ps1:
      1. Lazy promotion threshold (default 12): calls 1-11 stay one-shot CLI with no child process;
         call 12 starts one resident client (`engine serve` when declared, else `mcp`) reused across
         subsequent calls (`reason: "engine"` or `"mcp"`).
      2. Exact 3-route parity (`engine serve` == `filedo mcp` == one-shot CLI) across text reads
         (14 shapes, non-ASCII path, missing, binary, -PreserveEol, -StrictUtf8, -Head/-Tail, -MaxBytes,
         Read-SzaFileDoTailText), listings (files/dirs/items, hidden filtering, junctions/links),
         existence checks (Any/Leaf/Container/-Resolve/set), and process queries.
      3. Shared $global: handle across nested dot-sources under Set-StrictMode.
      4. Clean child exit on Close-SzaFileDoMcpClient, Reset-SzaFileDoCliCache, and protocol switch
         via FILEDO_CLI_ENGINE_SERVE=0.
      5. Opt-outs (FILEDO_CLI_MCP=0, FILEDO_CLI_MCP_AFTER=0, FILEDO_CLI_ENGINE_SERVE=0, FILEDO_CLI_DISABLE=1).
      6. Fail-soft circuit-breaker fallback chain: broken `engine serve` -> `filedo mcp` -> one-shot CLI,
         plus schemaVersion != 1 refusal on `engine serve`.
      7. No orphan resident FileDO process when a parent PowerShell process is hard-killed.
      8. AST prefix guard: every function in lib/filedo-mcp.ps1 uses the *-SzaFileDo* prefix.

    Skips live FileDO cases with exit 0 when the installed FileDO lacks both `engine serve` and `mcp`.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$helperPath = Join-Path $repoRoot 'tools\harness\lib\filedo-cli.ps1'
$mcpHelperPath = Join-Path $repoRoot 'tools\harness\lib\filedo-mcp.ps1'
. $helperPath

$script:passed = 0
$script:failed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL: $Name $Detail" -ForegroundColor Red
}

# 0. AST prefix guard on filedo-mcp.ps1
$tokens = $null; $parseErrs = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($mcpHelperPath, [ref]$tokens, [ref]$parseErrs)
Check 'filedo-mcp.ps1 parses cleanly' ($parseErrs.Count -eq 0) (($parseErrs | ForEach-Object { $_.Message }) -join '; ')
$fnNames = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
$badNames = @($fnNames | Where-Object { $_ -notmatch '^[A-Za-z]+-SzaFileDo' })
Check 'all filedo-mcp.ps1 functions use *-SzaFileDo* prefix' ($fnNames.Count -ge 4 -and $badNames.Count -eq 0) ($badNames -join ', ')

$hasEngineServe = Test-SzaFileDoCliOperation 'engine serve'
$hasMcp = Test-SzaFileDoCliOperation 'mcp'
if (-not $hasEngineServe -and -not $hasMcp) {
    Write-Host "filedo-mcp: skipped live cases (FileDO lacks 'engine serve' and 'mcp'); $($script:passed) passed, $($script:failed) failed"
    if ($script:failed -gt 0) { exit 1 }
    exit 0
}
$wantRoute = if ($hasEngineServe) { 'engine' } else { 'mcp' }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-mcp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)
$stateDir = Join-Path $scratch 'fd-state'
[void][IO.Directory]::CreateDirectory($stateDir)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedMcp = $env:FILEDO_CLI_MCP
$savedAfter = $env:FILEDO_CLI_MCP_AFTER
$savedEngine = $env:FILEDO_CLI_ENGINE_SERVE
$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedExe = $env:FILEDO_CLI_EXE
$savedProbeCache = $env:FILEDO_CLI_PROBE_CACHE
$savedStateDir = $env:FILEDO_STATE_DIR

function Read-StatsRows([string]$LogPath) {
    if (-not [IO.File]::Exists($LogPath)) { return @() }
    return @([IO.File]::ReadAllLines($LogPath) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Read-AllShapes([string]$Path, [string[]]$Only = @()) {
    $all = [ordered]@{}
    $readers = [ordered]@{
        text        = { Get-SzaFileDoText -Path $Path }
        normalize   = { Get-SzaFileDoText -Path $Path -NormalizeEol }
        preserve    = { Get-SzaFileDoText -Path $Path -PreserveEol }
        strict      = { Get-SzaFileDoText -Path $Path -StrictUtf8 }
        exact       = { $e = Get-SzaFileDoTextExact -Path $Path; '{0}|{1}|{2}|{3}' -f $e.HasBom, $e.LineEndings, $e.Mixed, $e.Text }
        exactStrict = { $e = Get-SzaFileDoTextExact -Path $Path -StrictUtf8; '{0}|{1}|{2}|{3}' -f $e.HasBom, $e.LineEndings, $e.Mixed, $e.Text }
        lines       = { $l = @(Get-SzaFileDoTextLines -Path $Path); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
        head        = { $l = @(Get-SzaFileDoTextLines -Path $Path -Head 2); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
        tail        = { $l = @(Get-SzaFileDoTextLines -Path $Path -Tail 2); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
    }
    $names = if ($Only.Count -gt 0) { $Only } else { @($readers.Keys) }
    foreach ($name in $names) {
        try { $all[$name] = [string](& $readers[$name]) } catch { $all[$name] = 'threw: ' + $_.Exception.GetType().Name }
    }
    return $all
}

try {
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
    $env:FILEDO_STATE_DIR = $stateDir

    $utf8 = [Text.UTF8Encoding]::new($false)
    $shapes = [ordered]@{
        'bom-crlf.md'         = [byte[]](0xEF, 0xBB, 0xBF) + $utf8.GetBytes("# A`r`nСтрока ёж`r`nthree`r`n")
        'lf.md'               = $utf8.GetBytes("one`ntwo`nthree`n")
        'no-final.md'         = $utf8.GetBytes("one`ntwo")
        'mixed.md'            = $utf8.GetBytes("a`nb`r`nc")
        'cr.md'               = $utf8.GetBytes("a`rb`r")
        'odd.md'              = $utf8.GetBytes("a`r`r`nb`n")
        'empty.md'            = [byte[]]@()
        'bom-only.md'         = [byte[]](0xEF, 0xBB, 0xBF)
        'newline.md'          = $utf8.GetBytes("`n")
        'trailing.md'         = $utf8.GetBytes("one`n`n`n")
        'кириллица [1] ёж.md' = $utf8.GetBytes("привет ёж`nстрока 2`n")
        'broken.md'           = [byte[]](0x61, 0xFF, 0x62, 0x0A)
        'cp1251.md'           = [byte[]](0xEF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x0A)
        'binary.md'           = [byte[]](0, 1, 2, 0, 0, 5)
    }
    $pathMap = [ordered]@{}
    foreach ($name in $shapes.Keys) {
        $p = Join-Path $scratch $name
        [IO.File]::WriteAllBytes($p, [byte[]]$shapes[$name])
        $pathMap[$name] = $p
    }
    $pathMap['absent.md'] = Join-Path $scratch 'absent.md'

    # 1. Default threshold = 12: calls 1..11 stay CLI, 12th starts resident client, 13th-14th reuse same PID
    $threshLog = Join-Path $scratch 'thresh-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $threshLog
    Reset-SzaFileDoCliCache
    $lfPath = $pathMap['lf.md']
    for ($i = 1; $i -le 11; $i++) {
        $txt = Get-SzaFileDoText -Path $lfPath
        Check "threshold read #$i returns text" ($txt -ceq "one`ntwo`nthree")
    }
    $clientBefore = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    $rowsBefore = @(Read-StatsRows $threshLog | Where-Object { $_.operation -eq 'read-text' })
    Check 'no resident client started for reads 1..11' ($null -eq $clientBefore)
    Check 'reads 1..11 logged as one-shot CLI (reason empty)' ($rowsBefore.Count -eq 11 -and (@($rowsBefore | Where-Object { $_.reason -in @('engine', 'mcp') }).Count -eq 0))

    $null = Get-SzaFileDoText -Path $lfPath
    $client12 = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check "read #12 starts resident $wantRoute client" ($null -ne $client12 -and -not $client12.Process.HasExited -and $client12['Protocol'] -ceq $wantRoute) "proto=$($client12['Protocol'])"
    $pid12 = $client12.Process.Id
    $null = Get-SzaFileDoText -Path $lfPath
    $null = Get-SzaFileDoText -Path $lfPath
    $client14 = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check 'reads #13..#14 reuse same resident child PID' ($null -ne $client14 -and $client14.Process.Id -eq $pid12)
    $rowsAfter = @(Read-StatsRows $threshLog | Where-Object { $_.operation -eq 'read-text' })
    Check "reads #12..#14 logged with way=filedo reason=$wantRoute" ((@($rowsAfter | Where-Object { $_.way -eq 'filedo' -and $_.reason -eq $wantRoute }).Count) -eq 3)

    # 2. Shared $global: handle across nested dot-source under StrictMode
    $nestedScript = Join-Path $scratch 'nested-read.ps1'
    [IO.File]::WriteAllText($nestedScript, @(
        'param([string]$Helper, [string]$Target)'
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference = ''Stop'''
        '. $Helper'
        '$t = Get-SzaFileDoText -Path $Target'
        '$c = $ExecutionContext.SessionState.PSVariable.GetValue(''global:SzaFileDoMcpClient'')'
        '[pscustomobject]@{ Text = $t; Pid = $(if ($null -ne $c) { $c.Process.Id } else { -1 }) }'
    ) -join "`n", $utf8)
    $nestedRes = & $nestedScript -Helper $helperPath -Target $lfPath
    Check 'nested dot-source reuses parent resident PID' ($nestedRes.Pid -eq $pid12 -and $nestedRes.Text -ceq "one`ntwo`nthree")

    # 3. Clean exit on Close-SzaFileDoMcpClient and Reset-SzaFileDoCliCache
    Close-SzaFileDoMcpClient
    Check 'Close-SzaFileDoMcpClient clears global handle' ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient'))
    $aliveAfterClose = $false
    try { $null = [Diagnostics.Process]::GetProcessById($pid12); $aliveAfterClose = $true } catch { $aliveAfterClose = $false }
    Check 'Close-SzaFileDoMcpClient terminates child cleanly' (-not $aliveAfterClose)

    $env:FILEDO_CLI_MCP_AFTER = '1'
    $null = Get-SzaFileDoText -Path $lfPath
    $pidAfterReopen = ($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')).Process.Id
    Reset-SzaFileDoCliCache
    $aliveAfterReset = $false
    try { $null = [Diagnostics.Process]::GetProcessById($pidAfterReopen); $aliveAfterReset = $true } catch { $aliveAfterReset = $false }
    Check 'Reset-SzaFileDoCliCache closes child and resets counter' (-not $aliveAfterReset -and [int]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoSingleReadCount')) -eq 0)

    # 4. Parity: one-shot CLI vs primary resident route (engine serve when declared, else mcp) across 14 shapes
    $parityLog = Join-Path $scratch 'parity-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $parityLog
    $cliBaseline = @{}
    $env:FILEDO_CLI_MCP = '0'
    Reset-SzaFileDoCliCache
    $liveCompareKeys = @('bom-crlf.md', 'mixed.md', 'кириллица [1] ёж.md')
    $exactCompareKeys = @('lf.md', 'cr.md', 'bom-only.md', 'broken.md', 'cp1251.md')
    $exactReaders = @('preserve', 'strict', 'exact', 'exactStrict')
    foreach ($k in $liveCompareKeys) { $cliBaseline[$k] = Read-AllShapes $pathMap[$k] 3>$null }
    foreach ($k in $exactCompareKeys) { $cliBaseline[$k] = Read-AllShapes $pathMap[$k] -Only $exactReaders 3>$null }
    $cliBinaryText = Get-SzaFileDoText -Path $pathMap['binary.md']
    $cliAbsentText = try { $null = Get-SzaFileDoText -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $cliAbsentLines = try { $null = Get-SzaFileDoTextLines -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $cliOffset = Read-SzaFileDoTailText -Path $lfPath -Start 4 -Length ([IO.FileInfo]::new($lfPath).Length)
    $cliCapOk = Get-SzaFileDoText -Path $lfPath -MaxBytes 1024
    $cliCapErr = try { $null = Get-SzaFileDoText -Path $lfPath -MaxBytes 5 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }

    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $resPidFirst = 0
    foreach ($k in $pathMap.Keys) {
        if ($k -eq 'absent.md') { continue }
        $got = Read-AllShapes $pathMap[$k] 3>$null
        $cNow = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        if ($resPidFirst -eq 0 -and $null -ne $cNow) { $resPidFirst = $cNow.Process.Id }
        if ($cliBaseline.ContainsKey($k)) {
            foreach ($rName in $cliBaseline[$k].Keys) {
                Check "parity ($wantRoute) $k ($rName)" ($got[$rName] -ceq $cliBaseline[$k][$rName]) "cli=[$($cliBaseline[$k][$rName])] res=[$($got[$rName])]"
            }
        }
    }
    Check "parity ($wantRoute) binary.md falls back cleanly" ((Get-SzaFileDoText -Path $pathMap['binary.md']) -ceq $cliBinaryText)
    $resAbsentText = try { $null = Get-SzaFileDoText -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $resAbsentLines = try { $null = Get-SzaFileDoTextLines -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    Check "parity ($wantRoute) absent.md Get-SzaFileDoText throws FileNotFoundException" ($resAbsentText -ceq $cliAbsentText -and $resAbsentText -ceq 'FileNotFoundException') "cli=[$cliAbsentText] res=[$resAbsentText]"
    Check "parity ($wantRoute) absent.md Get-SzaFileDoTextLines throws" ($resAbsentLines -ceq $cliAbsentLines -and $resAbsentLines -ne 'no-throw') "cli=[$cliAbsentLines] res=[$resAbsentLines]"
    Check 'parity lf.md Lines' ((@(Get-SzaFileDoTextLines -Path $pathMap['lf.md']) -join '|') -ceq 'one|two|three')
    Check 'parity no-final.md PreserveEol' ((Get-SzaFileDoText -Path $pathMap['no-final.md'] -PreserveEol) -ceq "one`ntwo")
    Check 'parity cr.md PreserveEol' ((Get-SzaFileDoText -Path $pathMap['cr.md'] -PreserveEol) -ceq "a`rb`r")
    Check 'parity odd.md PreserveEol' ((Get-SzaFileDoText -Path $pathMap['odd.md'] -PreserveEol) -ceq "a`r`r`nb`n")
    Check 'parity empty.md Lines' (@(Get-SzaFileDoTextLines -Path $pathMap['empty.md']).Count -eq 0)
    $nlLines = @(Get-SzaFileDoTextLines -Path $pathMap['newline.md'])
    Check 'parity newline.md Lines' ($nlLines.Count -eq 1 -and $nlLines[0] -ceq '')
    $trailLines = @(Get-SzaFileDoTextLines -Path $pathMap['trailing.md'])
    Check 'parity trailing.md Lines' ($trailLines.Count -eq 3 -and ($trailLines -join '|') -ceq 'one||')
    Check 'parity trailing.md Tail 2' ((@(Get-SzaFileDoTextLines -Path $pathMap['trailing.md'] -Tail 2) -join '|') -ceq '|')
    $bomOnly = Get-SzaFileDoTextExact -Path $pathMap['bom-only.md']
    Check 'parity bom-only.md Exact' ($bomOnly.HasBom -and $bomOnly.Text -ceq '' -and $bomOnly.LineEndings -ceq 'none')
    Check 'parity cp1251.md falls back cleanly' ((Get-SzaFileDoText -Path $pathMap['cp1251.md'] -PreserveEol).Length -gt 0)

    $resOffset = Read-SzaFileDoTailText -Path $lfPath -Start 4 -Length ([IO.FileInfo]::new($lfPath).Length)
    $resCapOk = Get-SzaFileDoText -Path $lfPath -MaxBytes 1024
    $resCapErr = try { $null = Get-SzaFileDoText -Path $lfPath -MaxBytes 5 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    Check 'parity Read-SzaFileDoTailText offset' ($resOffset -ceq $cliOffset) "cli=[$cliOffset] res=[$resOffset]"
    Check 'parity Get-SzaFileDoText -MaxBytes ok' ($resCapOk -ceq $cliCapOk) "cli=[$cliCapOk] res=[$resCapOk]"
    Check 'parity Get-SzaFileDoText -MaxBytes refusal' ($resCapErr -ceq $cliCapErr -and $resCapErr -ne 'no-throw') "cli=[$cliCapErr] res=[$resCapErr]"
    $cEnd = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check "entire parity sweep used one resident $wantRoute child" ($resPidFirst -gt 0 -and $null -ne $cEnd -and $cEnd.Process.Id -eq $resPidFirst -and $cEnd['Protocol'] -ceq $wantRoute)
    $exactResRows = @(Read-StatsRows $parityLog | Where-Object { $_.step -in @('read-text-exact', 'read-text-exact-meta') -and $_.way -eq 'filedo' -and $_.reason -eq $wantRoute })
    Check "exact reads routed over $wantRoute" ($exactResRows.Count -ge 10) "rows=$($exactResRows.Count)"

    # 4a. Route 2 (filedo mcp via FILEDO_CLI_ENGINE_SERVE=0): parity with CLI + older-schema guard
    if ($hasMcp) {
        $mcpLog = Join-Path $scratch 'mcp-route-stats.jsonl'
        $env:FILEDO_CLI_STATS_LOG = $mcpLog
        $env:FILEDO_CLI_ENGINE_SERVE = '0'
        # Do NOT reset cache here when engine was open: verify FILEDO_CLI_ENGINE_SERVE=0 switches live engine -> mcp cleanly!
        $prevEnginePid = if ($hasEngineServe) { $resPidFirst } else { 0 }
        foreach ($k in $liveCompareKeys) {
            $gotMcp = Read-AllShapes $pathMap[$k] 3>$null
            foreach ($rName in $cliBaseline[$k].Keys) {
                Check "parity (mcp) $k ($rName)" ($gotMcp[$rName] -ceq $cliBaseline[$k][$rName]) "cli=[$($cliBaseline[$k][$rName])] mcp=[$($gotMcp[$rName])]"
            }
        }
        $mcpOff = Read-SzaFileDoTailText -Path $lfPath -Start 4 -Length ([IO.FileInfo]::new($lfPath).Length)
        Check 'parity (mcp) Read-SzaFileDoTailText offset' ($mcpOff -ceq $cliOffset)
        $mcpCli = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        Check 'FILEDO_CLI_ENGINE_SERVE=0 runs on mcp protocol' ($null -ne $mcpCli -and -not $mcpCli.Process.HasExited -and $mcpCli['Protocol'] -ceq 'mcp') "proto=$($mcpCli['Protocol'])"
        if ($prevEnginePid -gt 0) {
            $oldAlive = $false
            try { $null = [Diagnostics.Process]::GetProcessById($prevEnginePid); $oldAlive = $true } catch { $oldAlive = $false }
            Check 'switching engine serve -> mcp closes previous engine child' (-not $oldAlive -and $mcpCli.Process.Id -ne $prevEnginePid)
        }
        $mcpStatRows = @(Read-StatsRows $mcpLog | Where-Object { $_.way -eq 'filedo' -and $_.reason -eq 'mcp' })
        Check 'FILEDO_CLI_ENGINE_SERVE=0 logs reason=mcp' ($mcpStatRows.Count -ge 10) "rows=$($mcpStatRows.Count)"

        $schemaListed = $null -ne $mcpCli -and (Test-SzaFileDoMcpToolListed -Client $mcpCli -Name 'read_text')
        if ($schemaListed) {
            $savedOpts = $mcpCli['ToolOptions']['read_text']
            $oldLog = Join-Path $scratch 'old-schema-stats.jsonl'
            $env:FILEDO_CLI_STATS_LOG = $oldLog
            try {
                $mcpCli['ToolOptions']['read_text'] = @('files', 'head', 'tail', 'offset', 'max-bytes')
                $oldPreserve = Get-SzaFileDoText -Path $pathMap['mixed.md'] -PreserveEol
                $oldExact = Get-SzaFileDoTextExact -Path $pathMap['mixed.md']
                $oldRows = @(Read-StatsRows $oldLog | Where-Object { $_.step -in @('read-text-exact', 'read-text-exact-meta') })
                $stillOpen = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
                Check 'older mcp schema returns exact mixed text via CLI fallback' ($oldPreserve -ceq "a`nb`r`nc" -and $oldExact.Text -ceq "a`nb`r`nc" -and $oldExact.Mixed)
                Check 'older mcp schema sends zero exact reads over MCP and keeps client open' ($oldRows.Count -eq 2 -and @($oldRows | Where-Object { $_.reason -eq 'mcp' }).Count -eq 0 -and $null -ne $stillOpen -and -not $stillOpen.Process.HasExited) "rows=$($oldRows.Count)"
            } finally {
                $mcpCli['ToolOptions']['read_text'] = $savedOpts
            }
        }
        Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
        Reset-SzaFileDoCliCache
    }

    # 4b. Listings (normal + junction/hidden): equal across CLI, engine serve, and mcp
    if ((Test-SzaFileDoService) -or (Test-SzaFileDoListCanWalkWithoutService)) {
        $listDir = Join-Path $scratch 'list'
        [void][IO.Directory]::CreateDirectory((Join-Path $listDir 'sub'))
        [IO.File]::WriteAllText((Join-Path $listDir 'STOP'), 'x')
        [IO.File]::WriteAllText((Join-Path $listDir 'other.txt'), 'x')
        $listAll = {
            @(
                (@(Get-SzaFileDoChildFiles -Path $listDir -Filter 'STOP*') | ForEach-Object Name) -join ','
                (@(Get-SzaFileDoChildDirectories -Path $listDir) | Split-Path -Leaf) -join ','
                (@(Get-SzaFileDoChildItems -Path $listDir) | ForEach-Object Name | Sort-Object) -join ','
            ) -join '|'
        }
        $listLog = Join-Path $scratch 'list-stats.jsonl'
        $env:FILEDO_CLI_STATS_LOG = $listLog
        $env:FILEDO_CLI_MCP = '0'
        Reset-SzaFileDoCliCache
        $listCli = & $listAll
        Remove-Item Env:FILEDO_CLI_MCP
        $env:FILEDO_CLI_MCP_AFTER = '1'
        Reset-SzaFileDoCliCache
        $listRes = & $listAll
        $rows = @(Read-StatsRows $listLog)
        Check "listings ($wantRoute): resident answers equal one-shot answers" ($listCli -ceq 'STOP|sub|other.txt,STOP,sub' -and $listRes -ceq $listCli) "cli=$listCli res=$listRes"
        Check "listings ($wantRoute): the three resident calls are recorded as $wantRoute" (@($rows | Where-Object { $_.PSObject.Properties['reason'] -and $_.reason -eq $wantRoute }).Count -eq 3)

        if ($hasEngineServe -and $hasMcp) {
            $env:FILEDO_CLI_ENGINE_SERVE = '0'
            $listMcp = & $listAll
            Remove-Item Env:FILEDO_CLI_ENGINE_SERVE
            Check 'listings (mcp): answers equal CLI and engine serve' ($listMcp -ceq $listCli) "mcp=$listMcp cli=$listCli"
            Reset-SzaFileDoCliCache
        }

        # 4b2. Folder with a junction and hidden entries: 1 call on engine serve and mcp, parity across all 3 routes
        if ($env:OS -eq 'Windows_NT') {
            $jDir = Join-Path $scratch 'list-junc'
            $jTgt = Join-Path $scratch 'list-junc-target'
            $jHidDir = Join-Path $jDir 'hid'
            [void][IO.Directory]::CreateDirectory((Join-Path $jDir 'sub'))
            [void][IO.Directory]::CreateDirectory($jTgt)
            [void][IO.Directory]::CreateDirectory($jHidDir)
            [IO.File]::SetAttributes($jHidDir, [IO.FileAttributes]::Hidden)
            [IO.File]::WriteAllText((Join-Path $jDir 'a.txt'), 'x')
            [IO.File]::WriteAllText((Join-Path $jDir 'h.txt'), 'x')
            [IO.File]::SetAttributes((Join-Path $jDir 'h.txt'), [IO.FileAttributes]::Hidden)
            $null = cmd /c mklink /J "`"$(Join-Path $jDir 'junc')`"" "`"$jTgt`"" 2>$null

            $jAll = {
                @(
                    (@(Get-SzaFileDoChildFiles -Path $jDir) | ForEach-Object Name | Sort-Object) -join ','
                    (@(Get-SzaFileDoChildDirectories -Path $jDir) | Split-Path -Leaf | Sort-Object) -join ','
                    (@(Get-SzaFileDoChildItems -Path $jDir) | ForEach-Object Name | Sort-Object) -join ','
                ) -join '|'
            }
            $jLog = Join-Path $scratch 'list-junc-stats.jsonl'
            $env:FILEDO_CLI_STATS_LOG = $jLog
            $env:FILEDO_CLI_MCP = '0'
            Reset-SzaFileDoCliCache
            $jCli = & $jAll
            Remove-Item Env:FILEDO_CLI_MCP
            $env:FILEDO_CLI_MCP_AFTER = '1'
            Reset-SzaFileDoCliCache
            $jRes = & $jAll
            Check "listings with junction ($wantRoute): equal to one-shot CLI" ($jCli -ceq 'a.txt|junc,sub|a.txt,junc,sub' -and $jRes -ceq $jCli) "cli=$jCli res=$jRes"
            $jDirect = Invoke-SzaFileDoList -FullPath $jDir -Depth 1 -Type 'dir' -ExcludeHidden -IncludeLinks
            Check "listings with junction ($wantRoute): single resident call with Links and ExcludeHidden" (
                $jDirect.Via -ceq $wantRoute -and $jDirect.Links -and $jDirect.ExcludeHidden
            ) "via=$($jDirect.Via) links=$($jDirect.Links) hid=$($jDirect.ExcludeHidden)"
            $jRows = @(Read-StatsRows $jLog | Where-Object { $_.operation -eq 'list' -and $_.reason -eq $wantRoute })
            Check "listings with junction ($wantRoute): all 3 calls logged as $wantRoute" ($jRows.Count -eq 3) "rows=$($jRows.Count)"

            if ($hasMcp) {
                $env:FILEDO_CLI_ENGINE_SERVE = '0'
                $jMcp = & $jAll
                $jClient = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
                $jListed = $null -ne $jClient -and (Test-SzaFileDoMcpToolListed -Client $jClient -Name 'list')
                Check 'listings with junction (mcp): equal to CLI and engine serve' ($jMcp -ceq $jCli) "mcp=$jMcp cli=$jCli"
                if ($jListed) {
                    $savedListOpts = $jClient['ToolOptions']['list']
                    try {
                        $jClient['ToolOptions']['list'] = @('path', 'depth', 'name', 'type')
                        $oldListRes = Invoke-SzaFileDoList -FullPath $jDir -Depth 1 -Type 'dir' -ExcludeHidden -IncludeLinks
                        $oldViaMcp = [bool]($oldListRes.PSObject.Properties['Via'] -and $oldListRes.Via -eq 'mcp')
                        $oldNames = @($oldListRes.Json.data.entries | ForEach-Object { [string]$_.path } | Sort-Object) -join ','
                        $stillAlive = $null -ne $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient') -and -not $jClient.Process.HasExited
                        Check 'older mcp list schema keeps CLI retry route and client alive' (-not $oldViaMcp -and $oldNames -ceq 'junc,sub' -and $stillAlive) "viaMcp=$oldViaMcp names=$oldNames alive=$stillAlive"
                    } finally {
                        $jClient['ToolOptions']['list'] = $savedListOpts
                    }
                }
                Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
            }
        }
        Reset-SzaFileDoCliCache
        $env:FILEDO_CLI_STATS_LOG = $savedStats
    }

    # 4c. Existence checks: equal across CLI, engine serve, and mcp
    $exDir = Join-Path $scratch 'exists'
    [void][IO.Directory]::CreateDirectory((Join-Path $exDir 'sub'))
    $exPaths = @($lfPath, $exDir, (Join-Path $exDir 'absent'), $pathMap['кириллица [1] ёж.md'], '~', ' ', (Join-Path $exDir 'sub'))
    $exAll = {
        @(
            foreach ($type in 'Any', 'Leaf', 'Container') {
                (@(Test-SzaFileDoPaths -Path $exPaths -PathType $type) -join ',')
                (@($exPaths | ForEach-Object { Test-SzaFileDoPath -Path $_ -PathType $type }) -join ',')
            }
            Test-SzaFileDoPath -Path $lfPath -Resolve
        ) -join '|'
    }
    $exWant = @(
        foreach ($type in 'Any', 'Leaf', 'Container') {
            $row = @($exPaths | ForEach-Object { Test-Path -LiteralPath $_ -PathType $type }) -join ','
            $row
            $row
        }
        $true
    ) -join '|'
    $exLog = Join-Path $scratch 'exists-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $exLog
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $exGot = & $exAll
    Check "exists ($wantRoute): answers equal Test-Path" ($exGot -ceq $exWant) "want=$exWant got=$exGot"
    $exClient = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    $exRows = @(Read-StatsRows $exLog | Where-Object { $_.operation -eq 'exists' -and $_.reason -eq $wantRoute })
    Check "exists ($wantRoute): resident rows recorded and client survives" ($exRows.Count -gt 0 -and $null -ne $exClient -and -not $exClient.Process.HasExited) "rows=$($exRows.Count)"
    if ($hasEngineServe -and $hasMcp) {
        $env:FILEDO_CLI_ENGINE_SERVE = '0'
        $exMcp = & $exAll
        Remove-Item Env:FILEDO_CLI_ENGINE_SERVE
        Check 'exists (mcp): answers equal engine serve and Test-Path' ($exMcp -ceq $exWant)
    }
    $env:FILEDO_CLI_MCP = '0'
    Check 'exists: FILEDO_CLI_MCP=0 answers the same without a client' ((& $exAll) -ceq $exWant -and $null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient'))
    Remove-Item Env:FILEDO_CLI_MCP

    # 4d. Process queries: equal across CLI, engine serve, and mcp
    $procAll = {
        $me = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
        $abs = @(Get-SzaFileDoProcesses -ProcessId 999999)
        $run = Test-SzaFileDoProcessRunning -Name 'pwsh'
        $no = Test-SzaFileDoProcessRunning -Name 'no_such_proc_1210_xyz'
        '{0}|{1}|{2}|{3}|{4}|{5}' -f $me.Count, $(if ($me.Count) { $me[0].ProcessId } else { -1 }), $(if ($me.Count) { $me[0].Name } else { '' }), $abs.Count, $run, $no
    }
    $env:FILEDO_CLI_MCP = '0'
    Reset-SzaFileDoCliCache
    $procCli = & $procAll
    Remove-Item Env:FILEDO_CLI_MCP
    $procLog = Join-Path $scratch 'proc-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $procLog
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $procRes = & $procAll
    $procRows = @(Read-StatsRows $procLog | Where-Object { $_.operation -eq 'query processes' -and $_.reason -eq $wantRoute })
    Check "processes ($wantRoute): answers equal CLI and logged as $wantRoute" ($procRes -ceq $procCli -and $procRows.Count -eq 4) "cli=$procCli res=$procRes rows=$($procRows.Count)"
    if ($hasEngineServe -and $hasMcp) {
        $env:FILEDO_CLI_ENGINE_SERVE = '0'
        $procMcp = & $procAll
        Remove-Item Env:FILEDO_CLI_ENGINE_SERVE
        Check 'processes (mcp): answers equal engine serve and CLI' ($procMcp -ceq $procCli) "mcp=$procMcp cli=$procCli"
    }

    # 5. Opt-outs: FILEDO_CLI_MCP=0 closes open client; FILEDO_CLI_DISABLE=1 falls back natively
    $optLog = Join-Path $scratch 'opt-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $optLog
    $env:FILEDO_CLI_MCP = '0'
    $tOpt = Get-SzaFileDoText -Path $lfPath
    Check 'FILEDO_CLI_MCP=0 closes open client and uses CLI' ($tOpt -ceq "one`ntwo`nthree" -and $null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient'))
    $optRows = @(Read-StatsRows $optLog | Where-Object { $_.operation -eq 'read-text' })
    Check 'FILEDO_CLI_MCP=0 stat row has empty reason' ($optRows.Count -eq 1 -and $optRows[0].way -eq 'filedo' -and $optRows[0].reason -eq '')

    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    $env:FILEDO_CLI_DISABLE = '1'
    $tDis = Get-SzaFileDoText -Path $lfPath
    Check 'FILEDO_CLI_DISABLE=1 reads natively' ($tDis -ceq "one`ntwo`nthree`n")
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

    # 6. Circuit-breaker & 3-tier fallback chain (broken engine serve -> mcp -> one-shot CLI; bad schemaVersion)
    # 6a. Broken engine serve + broken mcp -> trips both breakers and falls back to one-shot CLI on first call
    $stubBoth = Join-Path $scratch 'broken-both-stub.cmd'
    [IO.File]::WriteAllText($stubBoth, (@(
        '@echo off'
        'if "%1"=="commands" ('
        '  echo {"families":[{"operations":[{"name":"engine serve","options":[]},{"name":"mcp","options":[]},{"name":"read-text","options":["nohist"]}]}]}'
        '  exit /b 0'
        ')'
        'if "%1"=="engine" ('
        '  echo NOT_JSON_BROKEN_ENGINE'
        '  exit /b 1'
        ')'
        'if "%1"=="mcp" ('
        '  echo NOT_JSON_BROKEN_MCP'
        '  exit /b 1'
        ')'
        'if "%1"=="read-text" ('
        '  echo {"exitCode":0,"data":{"text":"from-stub-cli","trailingNewline":"none","lineEndings":"none","mixed":false,"hasBroken":false,"encoding":{"name":"utf-8","bom":false}}}'
        '  exit /b 0'
        ')'
        'exit /b 1'
    ) -join "`r`n"), [Text.Encoding]::ASCII)
    $env:FILEDO_CLI_EXE = $stubBoth
    $env:FILEDO_CLI_PROBE_CACHE = '0'
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $fbText = Get-SzaFileDoText -Path $lfPath 3>$null
    $eBrokenRec = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoEngineBrokenExe'))
    $mBrokenRec = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpBrokenExe'))
    Check 'broken engine serve + mcp falls back to one-shot CLI' ($fbText -ceq 'from-stub-cli') "got=$fbText"
    Check 'broken engine serve + mcp trips both per-exe circuit-breakers' ($eBrokenRec -eq [IO.Path]::GetFullPath($stubBoth) -and $mBrokenRec -eq [IO.Path]::GetFullPath($stubBoth)) "e=$eBrokenRec m=$mBrokenRec"
    Check 'subsequent read after circuit-breakers succeeds cleanly' ((Get-SzaFileDoText -Path $lfPath 3>$null) -ceq 'from-stub-cli')
    Check 'tripped breakers keep the resident client off until the retry time' (-not (Test-SzaFileDoMcpReady))
    $global:SzaFileDoResidentRetryAt = [DateTime]::UtcNow.AddSeconds(-1)
    Check 'the resident client is tried again after the retry time' ((Test-SzaFileDoMcpReady) -and $global:SzaFileDoEngineBrokenExe -ceq '' -and $global:SzaFileDoMcpBrokenExe -ceq '')

    # 6b. Engine serve returning schemaVersion != 1 is refused cleanly and falls back to working mcp (live exe via wrapper)
    if ($hasMcp) {
        $realExe = (Resolve-SzaFileDoCli).Exe
        if (-not $realExe -or $realExe -eq [IO.Path]::GetFullPath($stubBoth)) {
            if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
            Reset-SzaFileDoCliCache
            $realExe = (Resolve-SzaFileDoCli).Exe
        }
        $stubBadVer = Join-Path $scratch 'bad-ver-engine-stub.cmd'
        [IO.File]::WriteAllText($stubBadVer, (@(
            '@echo off'
            'if "%1"=="commands" ('
            '  echo {"families":[{"operations":[{"name":"engine serve","options":[]},{"name":"mcp","options":[]},{"name":"read-text","options":["nohist"]}]}]}'
            '  exit /b 0'
            ')'
            'if "%1"=="engine" ('
            '  set /p line='
            '  echo {"schemaVersion":2,"kind":"result","requestId":"r1","exitCode":0,"data":{"text":"bad-ver"}}'
            '  exit /b 0'
            ')'
            'if "%1"=="mcp" ('
            "  `"$realExe`" mcp"
            '  exit /b %ERRORLEVEL%'
            ')'
            "  `"$realExe`" %*"
            'exit /b %ERRORLEVEL%'
        ) -join "`r`n"), [Text.Encoding]::ASCII)
        $failoverLog = Join-Path $scratch 'failover-stats.jsonl'
        $env:FILEDO_CLI_STATS_LOG = $failoverLog
        $env:FILEDO_CLI_EXE = $stubBadVer
        $env:FILEDO_CLI_PROBE_CACHE = '0'
        $env:FILEDO_CLI_MCP_AFTER = '1'
        Reset-SzaFileDoCliCache
        $foText = Get-SzaFileDoText -Path $lfPath 3>$null
        $foClient = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        $foRows = @(Read-StatsRows $failoverLog | Where-Object { $_.operation -eq 'read-text' })
        Check 'engine serve schemaVersion 2 is refused and fails over to live mcp on same call' (
            $foText -ceq "one`ntwo`nthree" -and $null -ne $foClient -and $foClient['Protocol'] -ceq 'mcp' -and
            $foRows.Count -eq 1 -and $foRows[0].reason -eq 'mcp'
        ) "text=[$foText] proto=$($foClient['Protocol']) rows=$($foRows.Count)"
    }

    if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
    if ($null -ne $savedProbeCache) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbeCache } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache

    # 7. Parent hard-kill leaves no orphan resident FileDO process
    $pidFile = Join-Path $scratch 'orphan-check.pid'
    $killScript = Join-Path $scratch 'orphan-parent.ps1'
    [IO.File]::WriteAllText($killScript, @(
        'param([string]$Helper, [string]$Target, [string]$PidOut, [string]$StateDir)'
        '$env:FILEDO_CLI_MCP_AFTER = ''1'''
        '$env:FILEDO_CLI_STATS_LOG = ''0'''
        '$env:FILEDO_STATE_DIR = $StateDir'
        'Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue'
        '. $Helper'
        '$null = Get-SzaFileDoText -Path $Target'
        '$c = $ExecutionContext.SessionState.PSVariable.GetValue(''global:SzaFileDoMcpClient'')'
        'if ($null -ne $c) { [IO.File]::WriteAllText($PidOut, [string]$c.Process.Id) }'
        'Start-Sleep -Seconds 30'
    ) -join "`n", $utf8)
    $parentProc = Start-Process pwsh -ArgumentList @('-NoProfile', '-File', $killScript, '-Helper', $helperPath, '-Target', $lfPath, '-PidOut', $pidFile, '-StateDir', $stateDir) -PassThru -WindowStyle Hidden
    $deadline = [DateTime]::UtcNow.AddSeconds(4)
    while (-not [IO.File]::Exists($pidFile) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 30 }
    $childResPid = if ([IO.File]::Exists($pidFile)) { [int]([IO.File]::ReadAllText($pidFile).Trim()) } else { 0 }
    try { $parentProc.Kill() } catch { }
    $null = $parentProc.WaitForExit(2000)
    $orphanAlive = $false
    if ($childResPid -gt 0) {
        $exitDeadline = [DateTime]::UtcNow.AddMilliseconds(500)
        do {
            try { $null = [Diagnostics.Process]::GetProcessById($childResPid); $orphanAlive = $true } catch { $orphanAlive = $false }
            if (-not $orphanAlive) { break }
            Start-Sleep -Milliseconds 25
        } while ([DateTime]::UtcNow -lt $exitDeadline)
        if ($orphanAlive) { try { Stop-Process -Id $childResPid -Force } catch { } }
    }
    Check "hard-killed parent leaves zero orphan resident $wantRoute process" ($childResPid -gt 0 -and -not $orphanAlive) "pid=$childResPid alive=$orphanAlive"
} finally {
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcp) { $env:FILEDO_CLI_MCP = $savedMcp } else { Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue }
    if ($null -ne $savedAfter) { $env:FILEDO_CLI_MCP_AFTER = $savedAfter } else { Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue }
    if ($null -ne $savedEngine) { $env:FILEDO_CLI_ENGINE_SERVE = $savedEngine } else { Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
    if ($null -ne $savedProbeCache) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbeCache } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStateDir) { $env:FILEDO_STATE_DIR = $savedStateDir } else { Remove-Item Env:FILEDO_STATE_DIR -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "filedo-mcp ($wantRoute): $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
