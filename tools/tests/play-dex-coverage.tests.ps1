# Tests for CANONR-0468: tools/check-play-dex-coverage.ps1 (Google Play code size and coverage).
#
# Every case runs against throwaway bundle zips built here; several bundles share one call of the
# check, which runs in this process (one more call goes through "pwsh -File").
#
# Cases:
#   1.  App bundle above 10 MB with coverage 63.7 / 57.5 / 63.3 -> PASS line carries the three figures.
#   2.  Above the threshold, optimization 20.0% -> FAIL naming the bundle and the figure, exit 1.
#   3.  Above the threshold, no R8 report (shrinking off) -> FAIL, exit 1.
#   4.  Below the threshold, no R8 report -> PASS, "below threshold".
#   5.  Exactly 10,000,000 bytes passes, 10,000,001 fails (more than 10 MB).
#   6.  Dex entries of every module are summed; a .dex outside */dex/ is not counted.
#   7.  The same 20 MB bundle fails as an app and passes as a game; a game above 50 MB with low figures fails.
#   8.  Margin: 8.5 MB warns "within 20%"; a figure of 30% on a 12 MB bundle warns "within 10 points"; both pass.
#   9.  Unreadable R8 report, a stats key missing, or not a zip above/at the check -> NOT CHECKED, exit 3;
#       an unreadable report below the threshold still passes.
#   10. A FAIL together with a NOT CHECKED -> exit 1; a comma-joined -Bundle value is split.
#   11. A folder argument reads its .aab files, not recursively.
#   12. Bad invocation (no -Bundle, no -Kind, a wrong -Kind, a missing path, an empty folder) -> exit 2.
#
# Touches: throwaway files under the temp folder (removed unless -KeepScratch).

[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gate = Join-Path $repoRoot 'tools\check-play-dex-coverage.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("play-dex-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $scratch | Out-Null
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$script:Failed = 0

function New-R8Json {
    param([double]$NoObf, [double]$NoOpt, [double]$NoShr)
    $o = [System.Globalization.CultureInfo]::InvariantCulture
    return '{"options":{"isShrinkingEnabled":true},"stats":{"noObfuscationPercentage":' + $NoObf.ToString($o) +
        ',"noOptimizationPercentage":' + $NoOpt.ToString($o) + ',"noShrinkingPercentage":' + $NoShr.ToString($o) + '},"version":"9.2.14"}'
}

# Builds a bundle zip. -Entries: ordered map of entry name -> byte count of zeros, or a string for a text entry.
function New-Aab {
    param([string]$Path, [System.Collections.Specialized.OrderedDictionary]$Entries)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $chunk = [byte[]]::new(1048576)
    $fs = [IO.File]::Create($Path)
    try {
        $zip = [IO.Compression.ZipArchive]::new($fs, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $Entries.Keys) {
                $e = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Fastest)
                $s = $e.Open()
                try {
                    $v = $Entries[$name]
                    if ($v -is [string]) {
                        $b = [Text.Encoding]::UTF8.GetBytes($v); $s.Write($b, 0, $b.Length)
                    }
                    else {
                        $left = [int64]$v
                        while ($left -gt 0) {
                            $n = [int][math]::Min($left, $chunk.Length)
                            $s.Write($chunk, 0, $n); $left -= $n
                        }
                    }
                }
                finally { $s.Dispose() }
            }
        }
        finally { $zip.Dispose() }
    }
    finally { $fs.Dispose() }
    return $Path
}

function New-Entries {
    param([int64[]]$Dex, $R8 = $null, [string]$Extra = '')
    $m = [ordered]@{}
    for ($i = 0; $i -lt $Dex.Count; $i++) { $m["base/dex/classes$(if ($i) { $i + 1 }).dex"] = $Dex[$i] }
    if ($null -ne $R8) { $m['BUNDLE-METADATA/com.android.tools/r8.json'] = [string]$R8 }
    return $m
}

function Assert-Case {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host "PASS: $Name" } else { Write-Host "FAIL: $Name $Detail"; $script:Failed++ }
}

# The output line of one bundle, or '' when it has none.
function Get-BundleLine {
    param([string]$Out, [string]$Name)
    foreach ($l in ($Out -split "\r?\n")) { if ($l.StartsWith("play-dex: $Name - ")) { return $l } }
    return ''
}

function Get-WarnLine {
    param([string]$Out, [string]$Name)
    foreach ($l in ($Out -split "\r?\n")) { if ($l.StartsWith("play-dex: WARN $Name - ")) { return $l } }
    return ''
}

try {
    $good = New-R8Json 36.3 42.5 36.7
    $poor = New-R8Json 36.3 80 36.7
    $near = New-R8Json 70 20 20   # obfuscation 30.0%, the others 80.0%
    $mb = 1000000L

    # Fixtures. Folder "a" is for the pass set, "b" for the fail set, and so on.
    $f = @{}
    $f.pass = New-Aab (Join-Path $scratch 'a\pass.aab') (New-Entries @(12 * $mb) $good)
    $f.below = New-Aab (Join-Path $scratch 'a\below.aab') (New-Entries @(5 * $mb))
    $f.exact = New-Aab (Join-Path $scratch 'a\exact.aab') (New-Entries @(10000000L))
    $f.assets = New-Aab (Join-Path $scratch 'a\assets.aab') ([ordered]@{ 'base/dex/classes.dex' = (5 * $mb); 'base/assets/other.dex' = (9 * $mb) })
    $f.margin = New-Aab (Join-Path $scratch 'a\margin.aab') (New-Entries @(8500000L) $good)
    $f.close = New-Aab (Join-Path $scratch 'a\close.aab') (New-Entries @(12 * $mb) $near)
    $f.belowbad = New-Aab (Join-Path $scratch 'a\belowbad.aab') (New-Entries @(5 * $mb) '{not json')

    $f.low = New-Aab (Join-Path $scratch 'b\low.aab') (New-Entries @(12 * $mb) $poor)
    $f.noreport = New-Aab (Join-Path $scratch 'b\noreport.aab') (New-Entries @(12 * $mb))
    $f.over = New-Aab (Join-Path $scratch 'b\over.aab') (New-Entries @(10000001L))
    $f.sum = New-Aab (Join-Path $scratch 'b\sum.aab') ([ordered]@{ 'base/dex/classes.dex' = (6 * $mb); 'base/dex/classes2.dex' = (3 * $mb); 'feature/dex/classes.dex' = (2 * $mb) })
    $f.mid = New-Aab (Join-Path $scratch 'b\mid.aab') (New-Entries @(20 * $mb))

    $f.garbage = New-Aab (Join-Path $scratch 'c\garbage.aab') (New-Entries @(12 * $mb) '{not json')
    $f.nokey = New-Aab (Join-Path $scratch 'c\nokey.aab') (New-Entries @(12 * $mb) '{"stats":{"noObfuscationPercentage":10,"noOptimizationPercentage":10}}')
    $notzip = Join-Path $scratch 'c\notzip.aab'
    New-Item -ItemType Directory -Force -Path (Split-Path $notzip) | Out-Null
    Set-Content -LiteralPath $notzip -Value 'this is not a zip'

    $f.big = New-Aab (Join-Path $scratch 'e\big.aab') (New-Entries @(51 * $mb) $poor)
    $f.mid2 = Join-Path $scratch 'e\mid.aab'
    Copy-Item -LiteralPath $f.mid -Destination $f.mid2
    $f.gpass = New-Aab (Join-Path $scratch 'e\gpass.aab') (New-Entries @(30 * $mb))

    $folder = Join-Path $scratch 'folder'
    New-Aab (Join-Path $folder 'ok.aab') (New-Entries @(12 * $mb) $good) | Out-Null
    New-Aab (Join-Path $folder 'bad.aab') (New-Entries @(12 * $mb) $poor) | Out-Null
    New-Aab (Join-Path $folder 'deep\hidden.aab') (New-Entries @(12 * $mb) $poor) | Out-Null
    $emptyDir = Join-Path $scratch 'empty'
    New-Item -ItemType Directory -Force -Path $emptyDir | Out-Null

    # Calls: name -> parameters. The gate runs in this process (its "exit" only ends the script, so
    # $LASTEXITCODE is the verdict), which keeps the suite far under the fast-tier line; one more call
    # goes through "pwsh -File" with space-separated paths, the way the release skill starts it.
    $calls = [ordered]@{
        A = @{ Kind = 'app'; Bundle = @($f.pass, $f.below, $f.exact, $f.assets, $f.margin, $f.close, $f.belowbad) }
        B = @{ Kind = 'app'; Bundle = @($f.pass, $f.low, $f.noreport, $f.over, $f.sum, $f.mid) }
        C = @{ Kind = 'app'; Bundle = @($f.garbage, $f.nokey, $notzip, $f.pass) }
        D = @{ Kind = 'app'; Bundle = @(($f.low + ',' + $notzip)) }
        E = @{ Kind = 'game'; Bundle = @($f.gpass, $f.mid2, $f.big) }
        F = @{ Kind = 'app'; Bundle = @($folder) }
        N1 = @{ Kind = 'app' }
        N2 = @{ Bundle = @($f.pass) }
        N3 = @{ Kind = 'tool'; Bundle = @($f.pass) }
        N4 = @{ Kind = 'app'; Bundle = @((Join-Path $scratch 'missing.aab')) }
        N5 = @{ Kind = 'app'; Bundle = @($emptyDir) }
    }
    $results = @{}
    # The in-process calls read bundles with the native fallback, which keeps the suite fast; the "pwsh -File"
    # call below reads them through FileDO, the way a release does.
    $savedFileDo = $env:FILEDO_CLI_DISABLE
    $env:FILEDO_CLI_DISABLE = '1'
    foreach ($name in $calls.Keys) {
        $p = $calls[$name]
        $global:LASTEXITCODE = $null
        $text = & $gate @p *>&1 | Out-String
        $results[$name] = [pscustomobject]@{ Name = $name; Code = $global:LASTEXITCODE; Out = $text }
    }
    $env:FILEDO_CLI_DISABLE = $savedFileDo
    $text = & pwsh -NoProfile -File $gate -Kind app -Bundle $f.pass $f.low 2>&1 | Out-String
    $results['G'] = [pscustomobject]@{ Name = 'G'; Code = $LASTEXITCODE; Out = $text }

    $A = $results['A']; $B = $results['B']; $C = $results['C']; $D = $results['D']; $E = $results['E']; $F = $results['F']; $G = $results['G']

    # 1
    $l = Get-BundleLine $A.Out 'pass.aab'
    Assert-Case 'above 10 MB with good coverage -> PASS with the three figures' ($A.Code -eq 0 -and $l -match 'code 12\.0 MB, app, threshold 10\.0 MB' -and $l -match 'obfuscation 63\.7%' -and $l -match 'optimization 57\.5%' -and $l -match 'shrinking 63\.3%' -and $l -match '- PASS$') "code=$($A.Code) line=$l"
    # 4
    $l = Get-BundleLine $A.Out 'below.aab'
    Assert-Case 'below the threshold, no R8 report -> PASS, says so' ($l -match 'below threshold' -and $l -match '- PASS$') "line=$l"
    # 5
    $l = Get-BundleLine $A.Out 'exact.aab'
    Assert-Case 'exactly 10,000,000 bytes -> below threshold' ($l -match 'below threshold' -and $l -match 'code 10\.0 MB') "line=$l"
    $l = Get-BundleLine $B.Out 'over.aab'
    Assert-Case '10,000,001 bytes -> above, no report -> FAIL' ($l -match '- FAIL') "line=$l"
    # 6
    $l = Get-BundleLine $A.Out 'assets.aab'
    Assert-Case 'a .dex outside */dex/ is not counted (5 MB, not 14 MB)' ($l -match 'code 5\.0 MB' -and $l -match 'below threshold') "line=$l"
    $l = Get-BundleLine $B.Out 'sum.aab'
    Assert-Case 'dex entries of every module are summed (11 MB) -> FAIL without a report' ($l -match 'code 11\.0 MB' -and $l -match '- FAIL') "line=$l"
    # 2, 3
    $l = Get-BundleLine $B.Out 'low.aab'
    Assert-Case 'optimization 20.0% -> FAIL naming the figure' ($B.Code -eq 1 -and $l -match '- FAIL' -and $l -match 'optimization 20\.0%') "code=$($B.Code) line=$l"
    $l = Get-BundleLine $B.Out 'noreport.aab'
    Assert-Case 'above the threshold with no R8 report -> FAIL, shrinking off' ($l -match 'no R8 report' -and $l -match '- FAIL') "line=$l"
    $l = Get-BundleLine $B.Out 'pass.aab'
    Assert-Case 'a passing bundle beside failing ones stays PASS' ($l -match '- PASS$') "line=$l"
    # 7
    $l = Get-BundleLine $B.Out 'mid.aab'
    Assert-Case '20 MB without a report as an app -> FAIL' ($l -match 'code 20\.0 MB, app' -and $l -match '- FAIL') "line=$l"
    $l = Get-BundleLine $E.Out 'mid.aab'
    Assert-Case 'the same 20 MB as a game -> below threshold, PASS' ($l -match 'code 20\.0 MB, game, threshold 50\.0 MB' -and $l -match 'below threshold' -and $l -match '- PASS$') "line=$l"
    $l = Get-BundleLine $E.Out 'big.aab'
    Assert-Case 'a game above 50 MB with optimization 20.0% -> FAIL, exit 1' ($E.Code -eq 1 -and $l -match 'code 51\.0 MB' -and $l -match '- FAIL' -and $l -match 'optimization 20\.0%') "code=$($E.Code) line=$l"
    # 8
    $w = Get-WarnLine $A.Out 'margin.aab'
    Assert-Case '8.5 MB -> WARN within 20% of the threshold, still PASS' ($w -match 'within 20%' -and (Get-BundleLine $A.Out 'margin.aab') -match '- PASS$') "warn=$w"
    $w = Get-WarnLine $A.Out 'close.aab'
    Assert-Case 'a figure of 30% on a 12 MB bundle -> WARN within 10 points, still PASS' ($w -match 'within 10 points of 25%' -and $w -match 'obfuscation 30\.0%' -and (Get-BundleLine $A.Out 'close.aab') -match '- PASS$') "warn=$w"
    Assert-Case 'a bundle far below the threshold gets no WARN' ((Get-WarnLine $A.Out 'below.aab') -eq '') ''
    Assert-Case 'set A (all pass, warnings only) exits 0' ($A.Code -eq 0 -and $A.Out -match 'check-play-dex-coverage: PASS - 7 bundle') "code=$($A.Code)"
    # 9
    foreach ($n in 'garbage.aab', 'nokey.aab', 'notzip.aab') {
        $l = Get-BundleLine $C.Out $n
        Assert-Case "$n -> NOT CHECKED" ($l -match 'NOT CHECKED') "line=$l"
    }
    Assert-Case 'only NOT CHECKED and PASS -> exit 3' ($C.Code -eq 3 -and $C.Out -match 'check-play-dex-coverage: NOT CHECKED - 3 of 4') "code=$($C.Code)"
    $l = Get-BundleLine $A.Out 'belowbad.aab'
    Assert-Case 'unreadable report below the threshold -> still PASS' ($l -match 'below threshold' -and $l -match '- PASS$') "line=$l"
    # 10
    Assert-Case 'FAIL together with NOT CHECKED -> exit 1; comma-joined value split into two bundles' ($D.Code -eq 1 -and (Get-BundleLine $D.Out 'low.aab') -match '- FAIL' -and (Get-BundleLine $D.Out 'notzip.aab') -match 'NOT CHECKED') "code=$($D.Code) out=$($D.Out)"
    # 11
    Assert-Case 'a folder reads its .aab files (2), not recursively; one fails -> exit 1' ($F.Code -eq 1 -and (Get-BundleLine $F.Out 'ok.aab') -match '- PASS$' -and (Get-BundleLine $F.Out 'bad.aab') -match '- FAIL' -and (Get-BundleLine $F.Out 'hidden.aab') -eq '') "code=$($F.Code) out=$($F.Out)"
    Assert-Case 'pwsh -File with -Bundle a b -Kind: both bundles read, one FAIL -> exit 1' ($G.Code -eq 1 -and (Get-BundleLine $G.Out 'pass.aab') -match '- PASS$' -and (Get-BundleLine $G.Out 'low.aab') -match '- FAIL') "code=$($G.Code) out=$($G.Out)"
    # 12
    foreach ($n in 'N1', 'N2', 'N3', 'N4', 'N5') {
        Assert-Case "bad invocation $n -> exit 2" ($results[$n].Code -eq 2) "code=$($results[$n].Code)"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
