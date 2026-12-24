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
