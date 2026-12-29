# CANONR-1473: clean-repo-temps.ps1 runs the temp cleaner over the registered repositories - settings, dry run, order,
# skip, and the snapshot timer's own call with the idle guard and the log. Writes only under TEMP.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\harness\portfolio\lib\safety-net.ps1')
$fails = 0; $cases = 0
function Check([string]$Name, [bool]$Ok) { $script:cases++; if ($Ok) { Write-Host "PASS $Name" } else { $script:fails++; Write-Host "FAIL $Name" } }

$box = Join-Path ([IO.Path]::GetTempPath()) "sza-repo-temp-$PID"
$portfolio = $env:SZA_PORTFOLIO_ROOT
function New-Aged([string]$Relative, [int]$Days) {
    $path = Join-Path $box $Relative
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $path)
    Set-Content -LiteralPath $path -Value 'x'
    [IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.AddDays(-$Days))
    for ($d = Split-Path $path; $d.Length -gt $box.Length; $d = Split-Path $d) { [IO.Directory]::SetLastWriteTimeUtc($d, [datetime]::UtcNow.AddDays(-$Days)) }
    $path
}
try {
    Check 'repo temp follows the trim switch' (-not (Get-PqRepoTempSettings @{}).enabled -and (Get-PqRepoTempSettings @{ diskGuard = @{ trim = @{ enabled = $true } } }).enabled)
    $off = Get-PqRepoTempSettings @{ diskGuard = @{ trim = @{ enabled = $true; repoTemp = @{ enabled = $false; minIdleHours = 0; deleteAfterDays = 20 } } } }
    Check 'repo temp can be switched off, a zero is no limit value' (-not $off.enabled -and $off.minIdleHours -eq 48 -and $off.deleteAfterDays -eq 20 -and $null -eq $off.archiveAfterDays)

    $env:SZA_PORTFOLIO_ROOT = Join-Path $box 'portfolio'
    foreach ($k in 'one', 'two', 'three') {
        $null = New-Aged "repos\$k\temp\old.log" 9
        $null = New-Aged "repos\$k\temp\S0001\notes.txt" 5
        $null = New-Aged "repos\$k\temp\S0002\notes.txt" 1
        $null = New-Aged "repos\$k\temp\S0003\notes.txt" 30
        Set-Content (Join-Path $box "repos\$k\.sza-profile.json") '{"version":"1"}'
        $null = New-Item -ItemType Directory (Join-Path $box "repos\$k\PLAN")
        Set-Content (Join-Path $box "repos\$k\PLAN\spec-catalog.jsonl") '{"id":"S0001","status":"Verified"}', '{"id":"S0002","status":"Verified"}', '{"id":"S0003","status":"Implemented"}'
    }
    $null = New-Item -ItemType Directory $env:SZA_PORTFOLIO_ROOT
    Set-Content (Join-Path $env:SZA_PORTFOLIO_ROOT 'repos.json') (@{ repos = @('one', 'two', 'three' | ForEach-Object { @{ key = $_; path = (Join-Path $box "repos\$_"); enabled = $true } }) } | ConvertTo-Json -Depth 5)
    Set-Content (Join-Path $env:SZA_PORTFOLIO_ROOT 'safety-net.json') (@{ diskGuard = @{ trim = @{ enabled = $true; repoTemp = @{ skip = @('three') } } } } | ConvertTo-Json -Depth 5)
    Set-Content (Join-Path $env:SZA_PORTFOLIO_ROOT 'repo-temp-last.json') '{"one":"2026-12-01T00:00:00"}'
    $clean = Join-Path $PSScriptRoot '..\harness\portfolio\clean-repo-temps.ps1'
    $tree = { (Get-ChildItem -LiteralPath (Join-Path $box 'repos') -Recurse -Force -File | ForEach-Object FullName) -join '|' }
    $before = & $tree
    $dry = @(& $clean -Key 'two,three')
    Check 'dry run moves nothing and writes no log' ($LASTEXITCODE -eq 0 -and (& $tree) -ceq $before -and -not (Test-Path (Join-Path $env:SZA_PORTFOLIO_ROOT 'safety-net.log')))
    Check 'only the named repository is reported, a skipped one is left out' (@($dry -match '^repo-temp').Count -eq 1 -and $dry[0] -like 'repo-temp two (dry run): archived 2,*')
    $null = & (Join-Path $PSScriptRoot '..\harness\portfolio\snapshot-repos.ps1') # the timer's own script calls the cleaner
    $code = $LASTEXITCODE
    $temp = Join-Path $box 'repos\one\temp'
    Check 'the snapshot timer archives the closed ticket and the stale file' ($code -eq 0 -and -not (Test-Path "$temp\S0001") -and -not (Test-Path "$temp\old.log") -and @(Get-ChildItem "$temp\archive" -Recurse -File).Count -eq 2)
    Check 'a closed ticket written within 48 hours and an open ticket stay' ((Test-Path "$temp\S0002\notes.txt") -and (Test-Path "$temp\S0003\notes.txt"))
    $logged = @((Get-Content (Join-Path $env:SZA_PORTFOLIO_ROOT 'safety-net.log')) -match ' repo-temp ')
    Check 'the skipped repository stays, the others are logged, the one never cleaned first' ((Test-Path (Join-Path $box 'repos\three\temp\S0001')) -and $logged.Count -eq 2 -and $logged[0] -match ' repo-temp two: archived 2,' -and $logged[1] -match ' repo-temp one: archived 2,')
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    if (Test-Path $box) { Remove-Item -Recurse -Force $box }
}
"pq-repo-temp: $($cases - $fails)/$cases passed"
exit $(if ($fails) { 1 } else { 0 })
