#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0818: many files read with one FileDO call answer as one read per file does.

.DESCRIPTION
    Every shape of file is read once by itself and once after Add-SzaFileDoTextCache, through the three readers of
    tools/harness/lib/filedo-cli.ps1, and the two answers are compared. Counts the FileDO calls from the stats log.
    Skips with exit 0 where the installed FileDO cannot read a set of files.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\harness\lib\filedo-cli.ps1')

$script:failed = 0
$script:passed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL: $Name $Detail"
}

if (-not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--keep-eol') -or
    -not (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--only')) {
    Write-Host 'filedo-batch: skipped - no FileDO that reads a set of files'
    exit 0
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-batch-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($scratch)
$savedLog = $env:FILEDO_CLI_STATS_LOG
$env:FILEDO_CLI_STATS_LOG = Join-Path $scratch 'stats.jsonl'

function Get-ReadCalls {
    if (-not [IO.File]::Exists($env:FILEDO_CLI_STATS_LOG)) { return 0 }
    return @([IO.File]::ReadAllLines($env:FILEDO_CLI_STATS_LOG) | Where-Object { $_ -match '"operation":"read-text"' }).Count
}

function Read-Answers([string]$Path) {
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
    $utf8 = [Text.UTF8Encoding]::new($false)
    $shapes = [ordered]@{
        'bom-crlf.md'  = [byte[]](0xEF, 0xBB, 0xBF) + $utf8.GetBytes("# A`r`nСтрока ёж`r`nthree`r`n")
        'lf.md'        = $utf8.GetBytes("one`ntwo`n")
        'no-final.md'  = $utf8.GetBytes("one`ntwo")
        'mixed.md'     = $utf8.GetBytes("a`nb`r`nc")
        'cr.md'        = $utf8.GetBytes("a`rb`r")
        'odd.md'       = $utf8.GetBytes("a`r`r`nb`n")
        'empty.md'     = [byte[]]@()
        'bom-only.md'  = [byte[]](0xEF, 0xBB, 0xBF)
        'newline.md'   = $utf8.GetBytes("`n")
        'trailing.md'  = $utf8.GetBytes("one`n`n`n")
        'name [1] x.md' = $utf8.GetBytes("spaces and brackets`n")
        'cp1251.md'    = [byte[]](0xEF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, 0x0A)
        'binary.md'    = [byte[]](0, 1, 2, 0, 0, 5)
    }
    $paths = @(foreach ($name in $shapes.Keys) {
            $p = Join-Path $scratch $name
            [IO.File]::WriteAllBytes($p, [byte[]]$shapes[$name])
            $p
        })
    $paths += Join-Path $scratch 'absent.md'

    $single = @{}
    # A single read of an absent file warns; the answers are what is compared.
    foreach ($p in $paths) { $single[$p] = Read-Answers $p 3>$null }

    $before = Get-ReadCalls
    Add-SzaFileDoTextCache -Path $paths
    Check 'the whole set is one FileDO call' ((Get-ReadCalls) -eq $before + 1) "calls: $((Get-ReadCalls) - $before)"

    $clean = @($paths | Where-Object { [IO.Path]::GetFileName($_) -notin @('cp1251.md', 'binary.md', 'absent.md') })
    $before = Get-ReadCalls
    foreach ($p in $clean) {
        $held = Read-Answers $p
        foreach ($name in $held.Keys) {
            Check "$([IO.Path]::GetFileName($p)) $name answers as a single read" ($held[$name] -ceq $single[$p][$name]) "single=[$($single[$p][$name])] held=[$($held[$name])]"
        }
    }
    Check 'held files start no FileDO' ((Get-ReadCalls) -eq $before) "calls: $((Get-ReadCalls) - $before)"
    foreach ($p in @($paths | Where-Object { $_ -notin $clean })) {
        $held = Read-Answers $p 3>$null
        foreach ($name in $held.Keys) {
            Check "$([IO.Path]::GetFileName($p)) $name is read the single way" ($held[$name] -ceq $single[$p][$name]) "single=[$($single[$p][$name])] held=[$($held[$name])]"
        }
    }

    $changed = Join-Path $scratch 'lf.md'
    [IO.File]::WriteAllText($changed, "changed text`n", $utf8)
    Check 'a changed file is read again' ((Get-SzaFileDoText -Path $changed) -ceq 'changed text')
    $sameSize = Join-Path $scratch 'trailing.md'
    [IO.File]::WriteAllText($sameSize, "two`n`n`n", $utf8)
    [IO.File]::SetLastWriteTimeUtc($sameSize, [DateTime]::UtcNow.AddSeconds(2))
    Check 'a file of the same size with a new time is read again' ((Get-SzaFileDoText -Path $sameSize -PreserveEol) -ceq "two`n`n`n")

    # Over the command-line length: more than one group, still every file.
    $long = 'n' * 150
    $many = @(for ($i = 0; $i -lt 250; $i++) {
            $p = Join-Path $scratch "$long-$i.md"
            [IO.File]::WriteAllText($p, "file $i`n", $utf8)
            $p
        })
    $before = Get-ReadCalls
    Add-SzaFileDoTextCache -Path $many
    $calls = (Get-ReadCalls) - $before
    Check '250 long names take a few calls' ($calls -ge 1 -and $calls -le 4) "calls: $calls"
    $before = Get-ReadCalls
    $wrong = @(for ($i = 0; $i -lt 250; $i++) { if ((Get-SzaFileDoText -Path $many[$i]) -cne "file $i") { $i } })
    Check '250 files are all held with their own text' ($wrong.Count -eq 0 -and (Get-ReadCalls) -eq $before)

    # CANONR-1481: uncached single reads stay on the compiled fast path once the text store exists.
    if ($env:OS -eq 'Windows_NT' -and $null -ne (Get-SzaFileDoFast)) {
        $savedMcpAfter = [Environment]::GetEnvironmentVariable('FILEDO_CLI_MCP_AFTER')
        $savedEngineServe = [Environment]::GetEnvironmentVariable('FILEDO_CLI_ENGINE_SERVE')
        $bp = $null
        try {
            $env:FILEDO_CLI_MCP_AFTER = '0'
            Reset-SzaFileDoCliCache
            $held1 = Join-Path $scratch 'held1.md'
            $held2 = Join-Path $scratch 'held2.md'
            $uncached = Join-Path $scratch 'uncached.md'
            [IO.File]::WriteAllText($held1, "h1`r`nh2`r`n", $utf8)
            [IO.File]::WriteAllText($held2, "old-content`n", $utf8)
            [IO.File]::WriteAllText($uncached, "u1`r`nu2`r`n", $utf8)
            Add-SzaFileDoTextCache -Path @($held1, $held2)

            $script:fullReadCalls = 0
            $bp = Set-PSBreakpoint -Command Read-SzaFileDoTextFull -Action { $script:fullReadCalls++ }

            $before = Get-ReadCalls
            $uPlain = Get-SzaFileDoText -Path $uncached
            $uExact = Get-SzaFileDoText -Path $uncached -PreserveEol
            $uNorm = Get-SzaFileDoText -Path $uncached -NormalizeEol
            $uStrict = Get-SzaFileDoText -Path $uncached -StrictUtf8
            Push-Location -LiteralPath $scratch
            try { $uRel = Get-SzaFileDoText -Path 'uncached.md' } finally { Pop-Location }
            Check 'CANONR-1481 uncached reads return exact expected texts' (
                $uPlain -ceq "u1`nu2" -and $uExact -ceq "u1`r`nu2`r`n" -and
                $uNorm -ceq "u1`nu2`n" -and $uStrict -ceq "u1`nu2" -and $uRel -ceq "u1`nu2"
            ) "plain=[$uPlain] exact=[$uExact] norm=[$uNorm] strict=[$uStrict] rel=[$uRel]"
            Check 'CANONR-1481 uncached reads skip Read-SzaFileDoTextFull when store exists' ($script:fullReadCalls -eq 0) "fullReadCalls=$($script:fullReadCalls)"
            Check 'CANONR-1481 uncached reads each execute one FileDO call' ((Get-ReadCalls) -eq ($before + 5)) "calls: $((Get-ReadCalls) - $before)"

            $before = Get-ReadCalls
            $hAbs = Get-SzaFileDoText -Path $held1
            Push-Location -LiteralPath $scratch
            try { $hRel = Get-SzaFileDoText -Path 'held1.md' -PreserveEol } finally { Pop-Location }
            Check 'CANONR-1481 held file served from store for abs and rel paths' (
                $hAbs -ceq "h1`nh2" -and $hRel -ceq "h1`r`nh2`r`n" -and (Get-ReadCalls) -eq $before
            ) "abs=[$hAbs] rel=[$hRel] calls=$((Get-ReadCalls) - $before)"

            [IO.File]::WriteAllText($held2, "fresh-v2`n", $utf8)
            $evicted = Get-SzaFileDoText -Path $held2
            $script:fullReadCalls = 0
            $afterEvict = Get-SzaFileDoText -Path $held2
            Check 'CANONR-1481 stale entry evicts and subsequent read takes fast path' (
                $evicted -ceq 'fresh-v2' -and $afterEvict -ceq 'fresh-v2' -and $script:fullReadCalls -eq 0
            ) "evicted=[$evicted] after=[$afterEvict] fullReadCalls=$($script:fullReadCalls)"

            Reset-SzaFileDoCliCache
            $env:FILEDO_CLI_MCP_AFTER = '3'
            Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
            Add-SzaFileDoTextCache -Path @($held1, $held2)
            $null = Get-SzaFileDoText -Path $held1
            $null = Get-SzaFileDoText -Path $held1
            Check 'CANONR-1481 held hits do not increment single-read counter or open MCP' (
                [int]$global:SzaFileDoSingleReadCount -eq 0 -and $null -eq $global:SzaFileDoMcpClient
            ) "count=$($global:SzaFileDoSingleReadCount)"
            $script:fullReadCalls = 0
            $null = Get-SzaFileDoText -Path $uncached
            $null = Get-SzaFileDoText -Path $uncached
            $midCount = [int]$global:SzaFileDoSingleReadCount
            $midFull = $script:fullReadCalls
            $null = Get-SzaFileDoText -Path $uncached
            Check 'CANONR-1481 uncached reads count toward MCP threshold and yield at 3' (
                $midFull -eq 0 -and $midCount -eq 2 -and $script:fullReadCalls -eq 1
            ) "midFull=$midFull midCount=$midCount finalFull=$($script:fullReadCalls)"
        } finally {
            if ($null -ne $bp) { Remove-PSBreakpoint -Breakpoint $bp }
            Reset-SzaFileDoCliCache
            [Environment]::SetEnvironmentVariable('FILEDO_CLI_MCP_AFTER', $savedMcpAfter)
            [Environment]::SetEnvironmentVariable('FILEDO_CLI_ENGINE_SERVE', $savedEngineServe)
        }
    }

    $env:FILEDO_CLI_DISABLE = '1'
    try {
        Add-SzaFileDoTextCache -Path $many
        Check 'disabled FileDO reads natively' ((Get-SzaFileDoText -Path $many[0]) -ceq "file 0`n")
    } finally {
        $env:FILEDO_CLI_DISABLE = $null
    }
} finally {
    $env:FILEDO_CLI_STATS_LOG = $savedLog
    Reset-SzaFileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "filedo-batch: $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
exit 0
