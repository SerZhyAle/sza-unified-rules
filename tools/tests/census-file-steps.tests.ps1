# Tests for CANONR-1415: tools/census-file-steps.ps1 AST fallback-position proof for 'beside-filedo'.
#
# Cases:
#   1. Proven fallback positions classify as 'beside-filedo' (else/elseif, catch, negated not-available guard,
#      early-exit guard in NamedBlockAst/StatementBlockAst, .Available after FileDO call, null-result guard,
#      and project-local *-FileDo* wrapper names).
#   2. Unproven native steps classify as 'movable' (unconditional sibling in function/if/try naming FileDO,
#      positive/negated Test-*FileDoPath*, else of path-existence check, positive capability if body,
#      try body, finally block, non-exiting if, unrelated .Available).
#   3. CANONR-1416: mkdir, attrib, hash, search, CSV/Clixml and redirection sites are counted with their class;
#      pipeline-input Select-String, stream hashing, links and '> $null' are not.
#   4. Existing invariants: '# native-guard:' stays 'kept', node_modules is skipped, missing -Root exits 2.
#
# Touches: throwaway repository under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$census = Join-Path $repoRoot 'tools\census-file-steps.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("census-file-steps-" + [guid]::NewGuid().ToString('N'))
$script:Failed = 0

function Assert-Case {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host "PASS: $Name" } else { Write-Host "FAIL: $Name $Detail"; $script:Failed++ }
}

try {
    $src = Join-Path $scratch 'src'
    $nm = Join-Path $scratch 'node_modules\shim'
    New-Item -ItemType Directory -Force -Path $src, $nm | Out-Null

    $provenScript = @'
function Test-ProvenFallbacks {
    param($p, $a, $b, $d, $force)
    $t1 = if (Test-Path -LiteralPath 'function:Get-SzaFileDoText') { Get-SzaFileDoText -Path $p } else { Get-Content -LiteralPath $p }
    if (Test-SzaFileDoCliOperation 'rm') { 1 } else { Remove-Item -LiteralPath $a }
    $t2 = if ($useFdText) { Get-SzaFileDoText -Path $p } else { Get-Content -LiteralPath $p }
    $items = if ($HasFileDo) { Get-FileDoFiles -Path $d } else { Get-ChildItem -LiteralPath $d }
    if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $p -Content 'x' } elseif ($force) { Set-Content -LiteralPath $p -Value 'x' }
    try { Get-SzaFileDoText -Path $p } catch { Get-Content -LiteralPath $p }
    try { Set-FileDoText -Path $p -Content 'x' } catch { [IO.File]::WriteAllText($p, 'x') }
    if (-not $script:HasFileDoCli) { Get-Content -LiteralPath $p }
    if (-not (Test-SzaFileDoCliOperation 'copy')) { Copy-Item -LiteralPath $a -Destination $b }
    if (-not (Test-Path -LiteralPath 'function:Get-FileDoText')) { Get-Content -LiteralPath $p }
}
function Read-EarlyReturn([string]$p) {
    if ($script:HasFileDo) { return (Get-SzaFileDoText -Path $p) }
    return [IO.File]::ReadAllText($p)
}
function Get-AvailableFallback([string]$p) {
    $r = Invoke-SzaFileDoJson -Operation 'info' -Arguments @($p, 'info')
    if ($r.Available) { return $r }
    Get-Item -LiteralPath $p
}
function Read-NullResultFallback([string]$p) {
    $last = $null
    if (Test-SzaFileDoCliOption -Operation 'read-text' -Option '--base64') {
        $last = Invoke-SzaFileDoJson -Operation 'read-text' -Arguments @($p)
    }
    if ($null -eq $last) {
        [IO.File]::OpenRead($p)
    }
}
'@
    [IO.File]::WriteAllText((Join-Path $src 'proven.ps1'), $provenScript)

    $movableScript = @'
function Test-UnconditionalFixture {
    param($dir, $fixture, $a, $b, $tmp)
    $null = Test-FileDoPath -Path $dir
    Set-Content -LiteralPath $fixture -Value 'data'
    $raw = Get-Content -LiteralPath $fixture -Raw
    Set-FileDoText -Path $a -Content '1'
    $other = Get-Content -LiteralPath $b -Raw
    if (Test-FileDoPath -Path $a) { Remove-Item -LiteralPath $a }
    if (-not (Test-SzaFileDoPath -Path $b)) { Set-Content -LiteralPath $b -Value 'init' }
    if (-not (Test-SzaFileDoPath -Path $b) -and $script:HasFileDo) { Set-Content -LiteralPath $b -Value 'compound' }
    if (Test-SzaFileDoPath -Path $a) { Get-SzaFileDoText -Path $a } else { Set-Content -LiteralPath $a -Value 'default' }
    if (Test-SzaFileDoCliOperation 'copy') { Copy-Item -LiteralPath $a -Destination $b }
    try {
        Get-SzaFileDoText -Path $a
        Set-Content -LiteralPath $b -Value 'inside-try'
    } catch {
        Write-Warning $_
    } finally {
        Remove-Item -LiteralPath $tmp -Force
    }
    if ($script:HasFileDo) { Set-SzaFileDoText -Path $a -Content 'side' }
    Get-Content -LiteralPath $b
}
function Test-PathEarlyReturn([string]$p) {
    if (Test-SzaFileDoPath -Path $p) { return }
    Set-Content -LiteralPath $p -Value 'created'
}
function Test-UnrelatedAvailable($pool, [string]$p) {
    if ($pool.Available) { return 1 } else { Get-Content -LiteralPath $p }
}
'@
    [IO.File]::WriteAllText((Join-Path $src 'movable.ps1'), $movableScript)

    $classScript = @'
function Test-Classes($p, $d, $o, $s) {
    Select-String -LiteralPath $p -Pattern 'x'
    Select-String -Path:$p 'x'
    Select-String 'x' $p
    Select-String -Pattern 'x' $p -Quiet
    Get-FileHash -LiteralPath $p
    Import-Csv -LiteralPath $p
    $o | Export-Csv -LiteralPath $p
    Import-Clixml -LiteralPath $p
    $o | Export-Clixml -LiteralPath $p
    $o > $p
    New-Item -ItemType Directory -Force -Path $d
    ni $d -Type d
    mkdir $d
    [IO.Directory]::CreateDirectory($d)
    [IO.File]::SetAttributes($p, 'Hidden')
    New-Item -ItemType File -Path $p
    $o | Select-String -Pattern 'x'
    $o | Select-String 'x' -Context 1, 2
    Get-FileHash -InputStream $s
    New-Item -ItemType Junction -Path $p -Target $d
    $o > $null
}
'@
    [IO.File]::WriteAllText((Join-Path $src 'classes.ps1'), $classScript)

    $keptScript = "[IO.File]::Delete(`$tmp) # native-guard: cleanup`n"
    [IO.File]::WriteAllText((Join-Path $src 'kept.ps1'), $keptScript)
    [IO.File]::WriteAllText((Join-Path $nm 'ignored.ps1'), "Remove-Item `$p`n")

    $raw = & pwsh -NoProfile -File $census -Root $scratch -Json
    $exitCode = $LASTEXITCODE
    Assert-Case 'census exits 0 on fixture' ($exitCode -eq 0) "exit=$exitCode"
    $data = $raw | ConvertFrom-Json

    $provenSites = @($data.sites | Where-Object file -EQ 'src/proven.ps1')
    $provenNonBeside = @($provenSites | Where-Object kind -NE 'beside-filedo')
    Assert-Case 'all 13 proven fallback sites classify as beside-filedo' (
        $provenSites.Count -eq 13 -and $provenNonBeside.Count -eq 0
    ) ("count=$($provenSites.Count) nonBeside=" + (($provenNonBeside | ForEach-Object { "$($_.line):$($_.api)=$($_.kind)" }) -join ','))

    $movableSites = @($data.sites | Where-Object file -EQ 'src/movable.ps1')
    $movableNonMovable = @($movableSites | Where-Object kind -NE 'movable')
    Assert-Case 'all 13 unproven native sites classify as movable' (
        $movableSites.Count -eq 13 -and $movableNonMovable.Count -eq 0
    ) ("count=$($movableSites.Count) nonMovable=" + (($movableNonMovable | ForEach-Object { "$($_.line):$($_.api)=$($_.kind)" }) -join ','))

    $classSites = @($data.sites | Where-Object file -EQ 'src/classes.ps1' | Sort-Object line)
    $got = ($classSites | ForEach-Object class) -join ','
    $want = 'search,search,search,search,hash,content,content,content,content,content,mkdir,mkdir,mkdir,mkdir,attrib,content'
    Assert-Case 'added classes are counted and the left-out forms are not' ($got -eq $want) "got=$got"

    $keptSites = @($data.sites | Where-Object file -EQ 'src/kept.ps1')
    Assert-Case 'native-guard comment still classifies as kept' (
        $keptSites.Count -eq 1 -and $keptSites[0].kind -eq 'kept'
    ) ("count=$($keptSites.Count)")

    $nmSites = @($data.sites | Where-Object file -match 'node_modules')
    Assert-Case 'node_modules is skipped' ($nmSites.Count -eq 0) "count=$($nmSites.Count)"

    $null = & pwsh -NoProfile -File $census -Root (Join-Path $scratch 'does-not-exist') 2>&1
    Assert-Case 'missing -Root exits 2' ($LASTEXITCODE -eq 2) "exit=$LASTEXITCODE"
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
