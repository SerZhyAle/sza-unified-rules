<#
.SYNOPSIS
    CANONR-0915, CANONR-1195, CANONR-1293: the compiled hot path of filedo-cli.ps1 answers as the script does.

.DESCRIPTION
    Runs every read, write, move and exists case twice, with filedo-fast.cs and with FILEDO_CLI_FAST=0, and compares the
    answer or exception type, the files left behind and the statistics rows. Also: a source that does not compile
    leaves the script working, and Windows PowerShell 5.1 loads the same build. Skips with exit 0 without FileDO.
#>
[CmdletBinding()]
param([switch]$LoadOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$lib = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\lib'))
. (Join-Path $lib 'filedo-cli.ps1')

if ($LoadOnly) {
    "fast=$($null -ne (Get-SzaFileDoFast)) text=$((Get-SzaFileDoText (Join-Path $lib 'filedo-fast.cs')).Length)"
    exit 0
}

$script:failed = 0
$script:passed = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL: $Name $Detail"
}

if ($env:OS -ne 'Windows_NT' -or $null -eq (Resolve-SzaFileDoCli)) {
    Write-Host 'filedo-fast: skipped - no FileDO on Windows here'
    exit 0
}
Check 'the compiled path loads' ($null -ne (Get-SzaFileDoFast))
Check 'HasConsole returns a boolean' ((Get-SzaFileDoFast)::HasConsole() -is [bool])

$root = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-fast-' + [guid]::NewGuid().ToString('N'))
$saved = @{}
foreach ($n in 'FILEDO_CLI_STATS_LOG', 'FILEDO_CLI_FAST', 'FILEDO_CLI_MCP_AFTER', 'FILEDO_CLI_ENGINE_SERVE', 'FILEDO_CLI_PROBE_CACHE') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$utf8 = [Text.UTF8Encoding]::new($false)
$cyr = -join [char[]](0x43F, 0x440, 0x438, 0x432, 0x435, 0x442)

function Set-FastMode([string]$Mode) {
    $env:FILEDO_CLI_FAST = $Mode
    Remove-Variable -Scope Script -Name SzaFileDoFastType -ErrorAction Ignore
    Reset-SzaFileDoCliCache
}

function Invoke-Cases([string]$Dir) {
    # One line per case: the answer or the exception type; then the files, then the statistics rows.
    $null = [IO.Directory]::CreateDirectory("$Dir\sub dir")
    [IO.File]::WriteAllText("$Dir\lf.txt", "a`nb`n", $utf8)
    [IO.File]::WriteAllText("$Dir\crlf $cyr.txt", "$cyr `"q`" \ `t`r`nb`r`n", $utf8)
    [IO.File]::WriteAllText("$Dir\mixed.txt", "a`r`nb`nc", $utf8)
    [IO.File]::WriteAllText("$Dir\empty.txt", '', $utf8)
    [IO.File]::WriteAllText("$Dir\bom.txt", "x`n", [Text.UTF8Encoding]::new($true))
    [IO.File]::WriteAllBytes("$Dir\broken.txt", [byte[]](0x61, 0xFF, 0x62, 0x0A))
    [IO.File]::WriteAllText("$Dir\utf16.txt", "wide`r`n", [Text.Encoding]::Unicode)
    [IO.File]::WriteAllBytes("$Dir\bin.dat", [byte[]](0, 1, 2, 0, 255, 0, 7))
    [IO.File]::WriteAllText("$Dir\json.txt", '{"a":"b\u0001"}', $utf8)
    [IO.File]::WriteAllText("$Dir\ctrl.txt", "before`fafter`r`n", $utf8)
    [IO.File]::WriteAllText("$Dir\ctrl-bad.txt", "before`fafter$([char]0xFFFD)`r`n", $utf8)
    $cases = [ordered]@{}
    foreach ($f in 'lf.txt', "crlf $cyr.txt", 'mixed.txt', 'empty.txt', 'bom.txt', 'broken.txt', 'utf16.txt', 'bin.dat', 'json.txt', 'ctrl.txt', 'ctrl-bad.txt', 'absent.txt') {
        $cases["read $f"] = { Get-SzaFileDoText "$Dir\$arg" }
        $cases["exact $f"] = { Get-SzaFileDoText "$Dir\$arg" -PreserveEol }
    }
    $cases['normalize'] = { Get-SzaFileDoText "$Dir\crlf $cyr.txt" -NormalizeEol }
    $cases['strict ok'] = { Get-SzaFileDoText "$Dir\lf.txt" -StrictUtf8 }
    $cases['strict broken'] = { Get-SzaFileDoText "$Dir\broken.txt" -StrictUtf8 }
    $cases['relative'] = { Push-Location -LiteralPath "$Dir\sub dir"; try { Get-SzaFileDoText '..\lf.txt' } finally { Pop-Location } }
    $cases['write new'] = { Set-SzaFileDoText "$Dir\sub dir\w.txt" -Content "$cyr`r`n`"x`" \" }
    $cases['write conflict'] = { Set-SzaFileDoText "$Dir\sub dir\w.txt" -Content 'other' }
    $cases['write replace'] = {
        Set-SzaFileDoText "$Dir\sub dir\w2.txt" -Content 'one' -Replace
        Set-SzaFileDoText "$Dir\sub dir\w2.txt" -Content 'two' -Replace
    }
    $cases['write append'] = { Set-SzaFileDoText "$Dir\sub dir\w2.txt" -Content "`n3" -Append }
    $cases['write empty'] = { Set-SzaFileDoText "$Dir\w0.txt" -Content '' -Replace }
    $cases['write to a folder'] = { Set-SzaFileDoText "$Dir\sub dir" -Content 'x' -Replace }
    $cases['write bom'] = { Set-SzaFileDoText "$Dir\wb.txt" -Content 'x' -Replace -Bom }
    $cases['move'] = { Move-SzaFileDoReplace "$Dir\lf.txt" "$Dir\sub dir\w2.txt" }
    $cases['move equal'] = {
        [IO.File]::WriteAllBytes("$Dir\bom2.txt", [IO.File]::ReadAllBytes("$Dir\bom.txt"))
        Move-SzaFileDoReplace "$Dir\bom2.txt" "$Dir\bom.txt"
    }
    $cases['move absent'] = { Move-SzaFileDoReplace "$Dir\absent.txt" "$Dir\z.txt" }
    $cases['move onto a folder'] = { Move-SzaFileDoReplace "$Dir\mixed.txt" "$Dir\sub dir" }
    $cases['move to no folder'] = { Move-SzaFileDoReplace "$Dir\mixed.txt" "$Dir\none\z.txt" }
    $cases['move onto a held file'] = {
        $hold = [IO.File]::Open("$Dir\json.txt", 'Open', 'Read', 'None')
        try { Move-SzaFileDoReplace "$Dir\mixed.txt" "$Dir\json.txt" } finally { $hold.Dispose() }
    }
    $cases['exists'] = {
        $env:SZA_FAST_TEST_DIR = $Dir
        $ErrorActionPreference = 'Continue'
        Push-Location -LiteralPath "$Dir\sub dir"
        $null = New-PSDrive -Name SzaFastT -PSProvider FileSystem -Root $Dir -Scope Local
        try {
            foreach ($p in "$Dir\mixed.txt", "$Dir\crlf $cyr.txt", "$Dir\sub dir", "$Dir\sub dir\", "$Dir\absent.txt", "$Dir\no\x", '..\mixed.txt', '.', '~',
                'SzaFastT:\mixed.txt', 'NoDrive:\x', 'Env:\SZA_FAST_TEST_DIR', 'HKCU:\Software', '', ' ', $null, "$Dir\mixed.txt ", "$Dir\a`"b", "$Dir\*.txt",
                "$Dir\mixed.txt\", 'C:\Documents and Settings', 'C:\System Volume Information\x', @("$Dir\mixed.txt", "$Dir\absent.txt"), 7) {
                foreach ($t in 'Leaf', 'container-net') {
                    $e = $null
                    $ask = @{ PathType = $t -replace '-net'; DotNet = $t -like '*-net' }
                    $a = try { @(Test-SzaFileDoPath $p @ask -ErrorVariable e -ErrorAction SilentlyContinue) -join '+' } catch { $_.Exception.GetType().Name }
                    "$t=$a/$(@($e).Count)"
                }
            }
            "resolve=$(Test-SzaFileDoPath "$Dir\mixed.txt" -Resolve)"
            "set=$(@(Test-SzaFileDoPaths -Path "$Dir\mixed.txt", "$Dir\absent.txt", $null, "$Dir\sub dir", 'C:\Documents and Settings' -PathType Leaf -ErrorAction SilentlyContinue) -join ',')"
        } finally { Remove-PSDrive -Name SzaFastT; Pop-Location }
    }
    $cases['atomic'] = { Set-SzaFileDoTextAtomic "$Dir\json.txt" -Content $cyr }
    foreach ($name in $cases.Keys) {
        $arg = $name -replace '^\S+ ', ''
        try { $got = 'ok ' + [string](& $cases[$name] 3>$null) } catch { $got = 'threw ' + $_.Exception.GetType().Name }
        "$name => $got"
    }
    foreach ($f in [IO.Directory]::GetFiles($Dir, '*', 'AllDirectories') | Sort-Object) {
        if ($f -like '*stats.jsonl') { continue }
        "file $($f.Substring($Dir.Length)) $([Convert]::ToBase64String([IO.File]::ReadAllBytes($f)))"
    }
    foreach ($row in [IO.File]::ReadAllLines("$Dir\stats.jsonl")) {
        $r = $row | ConvertFrom-Json
        "stat $($r.step) $($r.operation) $($r.way) $($r.exitCode) $($r.reason) $($r.repo) $([int]$r.pid -eq $PID) $($r.ms -ge 0)"
    }
}

try {
    $env:FILEDO_CLI_MCP_AFTER = '0'
    $answers = @{}
    foreach ($mode in '1', '0') {
        $dir = Join-Path $root "run$mode"
        $env:FILEDO_CLI_STATS_LOG = "$dir\stats.jsonl"
        Set-FastMode $mode
        $answers[$mode] = @(Invoke-Cases $dir)
        Check "FILEDO_CLI_FAST=$mode is honoured" (($null -ne (Get-SzaFileDoFast)) -eq ($mode -eq '1'))
    }
    Check 'as many answers' ($answers['1'].Count -eq $answers['0'].Count) "$($answers['1'].Count) and $($answers['0'].Count)"
    for ($i = 0; $i -lt [Math]::Min($answers['1'].Count, $answers['0'].Count); $i++) {
        Check "answer $i" ($answers['1'][$i] -ceq $answers['0'][$i]) "`n  fast:   $($answers['1'][$i])`n  script: $($answers['0'][$i])"
    }

    # Control-char-only UTF-8 is accepted without fallback; control char plus U+FFFD still falls back (CANONR-1216).
    $ctrlLog = Join-Path $root 'ctrl.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $ctrlLog
    foreach ($mode in '1', '0') {
        if ([IO.File]::Exists($ctrlLog)) { [IO.File]::Delete($ctrlLog) }
        Set-FastMode $mode
        $okText = Get-SzaFileDoText "$root\run1\ctrl.txt" -PreserveEol
        $badText = Get-SzaFileDoText "$root\run1\ctrl-bad.txt" -PreserveEol
        $rows = @([IO.File]::ReadAllLines($ctrlLog) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object step -EQ 'read-text-exact')
        Check "control-char-only accepted (fast=$mode)" ($okText -ceq "before`fafter`r`n" -and $rows.Count -eq 2 -and $rows[0].way -eq 'filedo' -and $rows[0].reason -eq '') ($rows | ConvertTo-Json -Compress)
        Check "control-char plus U+FFFD falls back (fast=$mode)" ($badText -ceq "before`fafter$([char]0xFFFD)`r`n" -and $rows.Count -eq 2 -and $rows[1].way -eq 'fallback' -and $rows[1].reason -eq 'utf8-broken') ($rows | ConvertTo-Json -Compress)
    }

    # Several files in one read (CANONR-1293): the texts of single reads, false for an absent file, and no answer at all
    # when a part fails for another reason.
    Set-FastMode '1'
    $fast = Get-SzaFileDoFast
    $cli = Resolve-SzaFileDoCli
    $d = "$root\run1"
    $set = $fast::ReadTexts($cli, [string[]]@("$d\crlf $cyr.txt", "$d\absent.txt", "$d\bom.txt", "$d\empty.txt"))
    Check 'a set answers' $set.Ok $set.Raw
    Check 'a set gives the texts of single reads' ($set.Answers[0] -ceq (Get-SzaFileDoText "$d\crlf $cyr.txt") -and
        $set.Answers[2] -ceq (Get-SzaFileDoText "$d\bom.txt") -and $set.Answers[3] -ceq '')
    Check 'an absent file of a set is false' ($set.Answers[1] -is [bool] -and -not $set.Answers[1])
    $none = $fast::ReadTexts($cli, [string[]]@("$d\absent.txt", "$d\no\x.txt"))
    Check 'a set of absent files answers' ($none.Ok -and @($none.Answers -eq $false).Count -eq 2) $none.Raw
    foreach ($bad in "$d\sub dir", "$d\bin.dat") {
        Check "no answer with $([IO.Path]::GetFileName($bad)) in the set" (-not $fast::ReadTexts($cli, [string[]]@("$d\bom.txt", $bad)).Ok)
    }
    $hold = [IO.File]::Open("$d\bom.txt", 'Open', 'Read', 'None')
    try { Check 'no answer with a held file in the set' (-not $fast::ReadTexts($cli, [string[]]@("$d\absent.txt", "$d\bom.txt")).Ok) } finally { $hold.Dispose() }
    Check 'a path the command line would change is not asked' ($null -eq $fast::ReadTexts($cli, [string[]]@("$d\bom.txt", "$d\a`"b")))

    # A plain read of the fast path counts towards the resident server and yields to it when that is due.
    Remove-Item Env:FILEDO_CLI_ENGINE_SERVE -ErrorAction SilentlyContinue
    $wantRes = if (Test-SzaFileDoCliOperation 'engine serve') { 'engine' } else { 'mcp' }
    $env:FILEDO_CLI_MCP_AFTER = '3'
    $log = Join-Path $root 'mcp.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $log
    Set-FastMode '1'
    foreach ($i in 1..4) { $null = Get-SzaFileDoText "$root\run1\bom.txt" }
    $reasons = @([IO.File]::ReadAllLines($log) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object step -EQ 'read-text-raw' | ForEach-Object reason) -join ','
    Check 'reads 3 and 4 go to the resident server' ($reasons -eq ",,$wantRes,$wantRes") $reasons
    Reset-SzaFileDoCliCache

    # So does an `exists` call.
    [IO.File]::Delete($log)
    Reset-SzaFileDoCliCache
    foreach ($i in 1..4) { $null = Test-SzaFileDoPath "$root\run1\bom.txt" }
    $reasons = @([IO.File]::ReadAllLines($log) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object step -EQ 'exists' | ForEach-Object reason) -join ','
    Check 'exists calls 3 and 4 go to the resident server' ($reasons -eq ",,$wantRes,$wantRes") $reasons
    Reset-SzaFileDoCliCache

    # A child script inherits the functions but has a script scope of its own, where strict mode refuses unset names.
    $env:FILEDO_CLI_MCP_AFTER = $null
    $child = Join-Path $root 'child.ps1'
    [IO.File]::WriteAllText($child, @'
param($Dir)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Set-SzaFileDoText "$Dir\c.txt" -Content 'child' -Replace
Move-SzaFileDoReplace "$Dir\c.txt" "$Dir\d.txt"
Get-SzaFileDoText "$Dir\d.txt"
'@)
    foreach ($mode in '1', '0') {
        Set-FastMode $mode
        $got = try { [string](& $child $root) } catch { $_.Exception.Message }
        Check "a child script with inherited functions (FILEDO_CLI_FAST=$mode)" ($got -ceq 'child') $got
    }
    Set-FastMode '1'

    # A probe cache of another program build is not believed: the program is asked again and the file rewritten.
    $cache = Join-Path $root 'probe.tsv'
    $env:FILEDO_CLI_PROBE_CACHE = $cache
    Reset-SzaFileDoCliCache
    $ops = (Resolve-SzaFileDoCli).Ops.Count
    $good = [IO.File]::ReadAllLines($cache)
    foreach ($line in 0, 2, 3) {
        $stale = [string[]]$good.Clone()
        $stale[$line] = '1'
        [IO.File]::WriteAllLines($cache, $stale, $utf8)
        Reset-SzaFileDoCliCache
        $again = (Resolve-SzaFileDoCli).Ops.Count
        Check "stale probe cache line $line" ($again -eq $ops -and [IO.File]::ReadAllLines($cache)[$line] -ceq $good[$line])
    }

    # A build that fails leaves its note, which stops the next try, and nothing half-made.
    $bad = Join-Path $root 'bad'
    $null = [IO.Directory]::CreateDirectory($bad)
    [IO.File]::WriteAllText("$bad\bad.cs", 'class {')
    & (Join-Path $lib 'filedo-fast-build.ps1') -Source "$bad\bad.cs" -Output "$bad\out\filedo-fast-x.dll"
    $left = @([IO.Directory]::GetFileSystemEntries("$bad\out") | ForEach-Object { [IO.Path]::GetFileName($_) }) -join ','
    Check 'a failed build leaves only its note' ($left -eq 'filedo-fast-x.dll.failed') $left

    $env:FILEDO_CLI_STATS_LOG = '0'
    $five = [string](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -LoadOnly)
    Check 'Windows PowerShell 5.1 loads it' ($five -match '^fast=True text=\d{4,}$') $five
} finally {
    Reset-SzaFileDoCliCache
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    try { [IO.Directory]::Delete($root, $true) } catch { }
}

Write-Host "filedo-fast: $script:passed passed, $script:failed failed"
exit $(if ($script:failed) { 1 } else { 0 })
