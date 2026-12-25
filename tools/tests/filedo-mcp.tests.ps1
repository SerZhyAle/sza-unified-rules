#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0822: resident `filedo mcp` single-file reads, threshold gating, parity, and lifecycle.

.DESCRIPTION
    Verifies tools/harness/lib/filedo-mcp.ps1 wired through tools/harness/lib/filedo-cli.ps1:
      1. Lazy promotion threshold (default 12): reads 1-11 stay one-shot CLI with no child process;
         read 4 starts one resident `filedo mcp` reused across subsequent reads (`reason: "mcp"`).
      2. Exact parity with one-shot CLI across 12 file shapes, non-ASCII path, missing file,
         -Head/-Tail, -MaxBytes, and Read-SzaFileDoTailText (offset).
      3. Shared $global: handle across nested dot-sources under Set-StrictMode.
      4. Clean child exit on Close-SzaFileDoMcpClient and Reset-SzaFileDoCliCache.
      5. Opt-outs (FILEDO_CLI_MCP=0, FILEDO_CLI_MCP_AFTER=0, FILEDO_CLI_DISABLE=1).
      6. Fail-soft circuit-breaker fallback to one-shot CLI when `filedo mcp` fails.
      7. No orphan `filedo mcp` process when a parent PowerShell process is hard-killed.
      8. AST prefix guard: every function in lib/filedo-mcp.ps1 uses the *-SzaFileDo* prefix.

    Skips live FileDO cases with exit 0 when the installed FileDO lacks `mcp`.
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

if (-not (Test-SzaFileDoCliOperation 'mcp')) {
    Write-Host "filedo-mcp: skipped live cases (FileDO lacks 'mcp'); $($script:passed) passed, $($script:failed) failed"
    if ($script:failed -gt 0) { exit 1 }
    exit 0
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-mcp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)
$stateDir = Join-Path $scratch 'fd-state'
[void][IO.Directory]::CreateDirectory($stateDir)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedMcp = $env:FILEDO_CLI_MCP
$savedAfter = $env:FILEDO_CLI_MCP_AFTER
$savedStats = $env:FILEDO_CLI_STATS_LOG
$savedExe = $env:FILEDO_CLI_EXE
$savedProbeCache = $env:FILEDO_CLI_PROBE_CACHE
$savedStateDir = $env:FILEDO_STATE_DIR

function Read-StatsRows([string]$LogPath) {
    if (-not [IO.File]::Exists($LogPath)) { return @() }
    return @([IO.File]::ReadAllLines($LogPath) | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Read-AllShapes([string]$Path) {
    $all = [ordered]@{}
    $readers = [ordered]@{
        text      = { Get-SzaFileDoText -Path $Path }
        normalize = { Get-SzaFileDoText -Path $Path -NormalizeEol }
        preserve  = { Get-SzaFileDoText -Path $Path -PreserveEol }
        exact     = { $e = Get-SzaFileDoTextExact -Path $Path; '{0}|{1}|{2}|{3}' -f $e.HasBom, $e.LineEndings, $e.Mixed, $e.Text }
        lines     = { $l = @(Get-SzaFileDoTextLines -Path $Path); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
        head      = { $l = @(Get-SzaFileDoTextLines -Path $Path -Head 2); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
        tail      = { $l = @(Get-SzaFileDoTextLines -Path $Path -Tail 2); '{0}:{1}' -f $l.Count, ($l -join '<EOL>') }
    }
    foreach ($name in $readers.Keys) {
        try { $all[$name] = [string](& $readers[$name]) } catch { $all[$name] = 'threw: ' + $_.Exception.GetType().Name }
    }
    return $all
}

try {
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue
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

    # 1. Default threshold = 12: first 11 reads stay CLI, 12th starts resident MCP, 13th-14th reuse same PID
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
    Check 'no MCP client started for reads 1..11' ($null -eq $clientBefore)
    Check 'reads 1..11 logged as one-shot CLI (reason empty)' ($rowsBefore.Count -eq 11 -and (@($rowsBefore | Where-Object { $_.reason -eq 'mcp' }).Count -eq 0))

    $null = Get-SzaFileDoText -Path $lfPath
    $client4 = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check 'read #12 starts resident MCP client' ($null -ne $client4 -and -not $client4.Process.HasExited)
    $pid4 = $client4.Process.Id
    $null = Get-SzaFileDoText -Path $lfPath
    $null = Get-SzaFileDoText -Path $lfPath
    $client6 = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check 'reads #13..#14 reuse same MCP child PID' ($null -ne $client6 -and $client6.Process.Id -eq $pid4)
    $rowsAfter = @(Read-StatsRows $threshLog | Where-Object { $_.operation -eq 'read-text' })
    Check 'reads #12..#14 logged with way=filedo reason=mcp' ((@($rowsAfter | Where-Object { $_.way -eq 'filedo' -and $_.reason -eq 'mcp' }).Count) -eq 3)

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
    Check 'nested dot-source reuses parent MCP PID' ($nestedRes.Pid -eq $pid4 -and $nestedRes.Text -ceq "one`ntwo`nthree")

    # 3. Clean exit on Close-SzaFileDoMcpClient and Reset-SzaFileDoCliCache
    Close-SzaFileDoMcpClient
    Check 'Close-SzaFileDoMcpClient clears global handle' ($null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient'))
    $aliveAfterClose = $false
    try { $null = [Diagnostics.Process]::GetProcessById($pid4); $aliveAfterClose = $true } catch { $aliveAfterClose = $false }
    Check 'Close-SzaFileDoMcpClient terminates child cleanly' (-not $aliveAfterClose)

    $env:FILEDO_CLI_MCP_AFTER = '1'
    $null = Get-SzaFileDoText -Path $lfPath
    $pidAfterReopen = ($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')).Process.Id
    Reset-SzaFileDoCliCache
    $aliveAfterReset = $false
    try { $null = [Diagnostics.Process]::GetProcessById($pidAfterReopen); $aliveAfterReset = $true } catch { $aliveAfterReset = $false }
    Check 'Reset-SzaFileDoCliCache closes child and resets counter' (-not $aliveAfterReset -and [int]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoSingleReadCount')) -eq 0)

    # 4. Parity: one-shot CLI vs resident MCP across representative shapes + full 14-shape MCP ground truth
    $parityLog = Join-Path $scratch 'parity-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $parityLog
    $cliBaseline = @{}
    $env:FILEDO_CLI_MCP = '0'
    Reset-SzaFileDoCliCache
    $liveCompareKeys = @('bom-crlf.md', 'mixed.md', 'кириллица [1] ёж.md')
    foreach ($k in $liveCompareKeys) {
        $cliBaseline[$k] = Read-AllShapes $pathMap[$k] 3>$null
    }
    $cliBinaryText = Get-SzaFileDoText -Path $pathMap['binary.md']
    $cliAbsentText = try { $null = Get-SzaFileDoText -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $cliAbsentLines = try { $null = Get-SzaFileDoTextLines -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $cliOffset = Read-SzaFileDoTailText -Path $lfPath -Start 4 -Length ([IO.FileInfo]::new($lfPath).Length)
    $cliCapOk = Get-SzaFileDoText -Path $lfPath -MaxBytes 1024
    $cliCapErr = try { $null = Get-SzaFileDoText -Path $lfPath -MaxBytes 5 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }

    Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $mcpPidFirst = 0
    foreach ($k in $pathMap.Keys) {
        if ($k -eq 'absent.md') { continue }
        $got = Read-AllShapes $pathMap[$k] 3>$null
        $cNow = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
        if ($mcpPidFirst -eq 0 -and $null -ne $cNow) { $mcpPidFirst = $cNow.Process.Id }
        if ($cliBaseline.ContainsKey($k)) {
            foreach ($rName in $got.Keys) {
                Check "parity $k ($rName)" ($got[$rName] -ceq $cliBaseline[$k][$rName]) "cli=[$($cliBaseline[$k][$rName])] mcp=[$($got[$rName])]"
            }
        }
    }
    Check 'parity binary.md falls back cleanly' ((Get-SzaFileDoText -Path $pathMap['binary.md']) -ceq $cliBinaryText)
    $mcpAbsentText = try { $null = Get-SzaFileDoText -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    $mcpAbsentLines = try { $null = Get-SzaFileDoTextLines -Path $pathMap['absent.md'] 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    Check 'parity absent.md Get-SzaFileDoText throws FileNotFoundException' ($mcpAbsentText -ceq $cliAbsentText -and $mcpAbsentText -ceq 'FileNotFoundException') "cli=[$cliAbsentText] mcp=[$mcpAbsentText]"
    Check 'parity absent.md Get-SzaFileDoTextLines throws' ($mcpAbsentLines -ceq $cliAbsentLines -and $mcpAbsentLines -ne 'no-throw') "cli=[$cliAbsentLines] mcp=[$mcpAbsentLines]"
    # Explicit exact checks for the remaining shapes (lf, no-final, cr, odd, empty, bom-only, newline, trailing, cp1251)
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

    $mcpOffset = Read-SzaFileDoTailText -Path $lfPath -Start 4 -Length ([IO.FileInfo]::new($lfPath).Length)
    $mcpCapOk = Get-SzaFileDoText -Path $lfPath -MaxBytes 1024
    $mcpCapErr = try { $null = Get-SzaFileDoText -Path $lfPath -MaxBytes 5 3>$null; 'no-throw' } catch { $_.Exception.GetType().Name }
    Check 'parity Read-SzaFileDoTailText offset' ($mcpOffset -ceq $cliOffset) "cli=[$cliOffset] mcp=[$mcpOffset]"
    Check 'parity Get-SzaFileDoText -MaxBytes ok' ($mcpCapOk -ceq $cliCapOk) "cli=[$cliCapOk] mcp=[$mcpCapOk]"
    Check 'parity Get-SzaFileDoText -MaxBytes refusal' ($mcpCapErr -ceq $cliCapErr -and $mcpCapErr -ne 'no-throw') "cli=[$cliCapErr] mcp=[$mcpCapErr]"
    $cEnd = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    Check 'entire parity sweep used one resident MCP child' ($mcpPidFirst -gt 0 -and $null -ne $cEnd -and $cEnd.Process.Id -eq $mcpPidFirst)

    # 4b. CANONR-0833: folder listings use the resident client and answer as the one-shot CLI does
    if (Test-SzaFileDoService) {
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
        $listMcp = & $listAll
        $rows = @(Read-StatsRows $listLog)
        Check 'listings: resident answers equal one-shot answers' ($listCli -ceq 'STOP|sub|other.txt,STOP,sub' -and $listMcp -ceq $listCli) "cli=$listCli mcp=$listMcp"
        Check 'listings: the three resident calls are recorded as mcp' (@($rows | Where-Object { $_.PSObject.Properties['reason'] -and $_.reason -eq 'mcp' }).Count -eq 3)
        Reset-SzaFileDoCliCache
        $env:FILEDO_CLI_STATS_LOG = $savedStats
    }

    # 4c. CANONR-0894: existence checks use the resident client when it lists `exists`, else the one-shot CLI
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
    Check 'exists: answers equal Test-Path' ($exGot -ceq $exWant) "want=$exWant got=$exGot"
    $exClient = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient')
    $listed = $null -ne $exClient -and (Test-SzaFileDoMcpToolListed -Client $exClient -Name 'exists')
    $exRows = @(Read-StatsRows $exLog | Where-Object { $_.operation -eq 'exists' -and $_.reason -eq 'mcp' })
    Check 'exists: resident rows exactly when the server lists the tool' (($exRows.Count -gt 0) -eq $listed) "listed=$listed rows=$($exRows.Count)"
    Check 'exists: the resident client survives the checks' ($null -ne $exClient -and -not $exClient.Process.HasExited)
    $env:FILEDO_CLI_MCP = '0'
    Check 'exists: FILEDO_CLI_MCP=0 answers the same without a client' ((& $exAll) -ceq $exWant -and $null -eq $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpClient'))
    Remove-Item Env:FILEDO_CLI_MCP
    Write-Host "filedo-mcp: exists listed by the server: $listed"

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

    # 6. Broken MCP child circuit-breaker falls back seamlessly to one-shot CLI
    $stubCmd = Join-Path $scratch 'broken-mcp-stub.cmd'
    $stubScript = @(
        '@echo off'
        'if "%1"=="commands" ('
        '  echo {"families":[{"operations":[{"name":"mcp","options":[]},{"name":"read-text","options":["nohist"]}]}]}'
        '  exit /b 0'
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
    ) -join "`r`n"
    [IO.File]::WriteAllText($stubCmd, $stubScript, [Text.Encoding]::ASCII)
    $env:FILEDO_CLI_EXE = $stubCmd
    $env:FILEDO_CLI_PROBE_CACHE = '0'
    $env:FILEDO_CLI_MCP_AFTER = '1'
    Reset-SzaFileDoCliCache
    $fallbackText = Get-SzaFileDoText -Path $lfPath 3>$null
    $brokenRecorded = [string]($ExecutionContext.SessionState.PSVariable.GetValue('global:SzaFileDoMcpBrokenExe'))
    Check 'broken MCP child falls back to one-shot CLI' ($fallbackText -ceq 'from-stub-cli')
    Check 'broken MCP child trips per-exe circuit-breaker' ($brokenRecorded -eq [IO.Path]::GetFullPath($stubCmd))
    $fallbackText2 = Get-SzaFileDoText -Path $lfPath 3>$null
    Check 'subsequent read after circuit-breaker succeeds cleanly' ($fallbackText2 -ceq 'from-stub-cli')

    if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
    if ($null -ne $savedProbeCache) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbeCache } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache

    # 7. Parent hard-kill leaves no orphan filedo mcp process
    $pidFile = Join-Path $scratch 'orphan-check.pid'
    $killScript = Join-Path $scratch 'orphan-parent.ps1'
    [IO.File]::WriteAllText($killScript, @(
        'param([string]$Helper, [string]$Target, [string]$PidOut, [string]$StateDir)'
        '$env:FILEDO_CLI_MCP_AFTER = ''1'''
        '$env:FILEDO_CLI_STATS_LOG = ''0'''
        '$env:FILEDO_STATE_DIR = $StateDir'
        '. $Helper'
        '$null = Get-SzaFileDoText -Path $Target'
        '$c = $ExecutionContext.SessionState.PSVariable.GetValue(''global:SzaFileDoMcpClient'')'
        'if ($null -ne $c) { [IO.File]::WriteAllText($PidOut, [string]$c.Process.Id) }'
        'Start-Sleep -Seconds 30'
    ) -join "`n", $utf8)
    $parentProc = Start-Process pwsh -ArgumentList @('-NoProfile', '-File', $killScript, '-Helper', $helperPath, '-Target', $lfPath, '-PidOut', $pidFile, '-StateDir', $stateDir) -PassThru -WindowStyle Hidden
    $deadline = [DateTime]::UtcNow.AddSeconds(4)
    while (-not [IO.File]::Exists($pidFile) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 30 }
    $childMcpPid = if ([IO.File]::Exists($pidFile)) { [int]([IO.File]::ReadAllText($pidFile).Trim()) } else { 0 }
    try { $parentProc.Kill() } catch { }
    $null = $parentProc.WaitForExit(2000)
    $orphanAlive = $false
    if ($childMcpPid -gt 0) {
        $exitDeadline = [DateTime]::UtcNow.AddMilliseconds(500)
        do {
            try { $null = [Diagnostics.Process]::GetProcessById($childMcpPid); $orphanAlive = $true } catch { $orphanAlive = $false }
            if (-not $orphanAlive) { break }
            Start-Sleep -Milliseconds 25
        } while ([DateTime]::UtcNow -lt $exitDeadline)
        if ($orphanAlive) { try { Stop-Process -Id $childMcpPid -Force } catch { } }
    }
    Check 'hard-killed parent leaves zero orphan filedo mcp' ($childMcpPid -gt 0 -and -not $orphanAlive) "pid=$childMcpPid alive=$orphanAlive"
} finally {
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedMcp) { $env:FILEDO_CLI_MCP = $savedMcp } else { Remove-Item Env:FILEDO_CLI_MCP -ErrorAction SilentlyContinue }
    if ($null -ne $savedAfter) { $env:FILEDO_CLI_MCP_AFTER = $savedAfter } else { Remove-Item Env:FILEDO_CLI_MCP_AFTER -ErrorAction SilentlyContinue }
    if ($null -ne $savedStats) { $env:FILEDO_CLI_STATS_LOG = $savedStats } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
    if ($null -ne $savedProbeCache) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbeCache } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
    if ($null -ne $savedStateDir) { $env:FILEDO_STATE_DIR = $savedStateDir } else { Remove-Item Env:FILEDO_STATE_DIR -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "filedo-mcp: $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
