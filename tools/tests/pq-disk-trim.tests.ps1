# CANONR-1332: the disk trim deletes only aged Go cache entries and aged scratch folders.
# Cases: dry run, age limits, markers, keep pattern, protected folders, drive root, missing config, throttle.
# Writes only under TEMP.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\harness\portfolio\lib\safety-net.ps1')
$fails = 0; $cases = 0
function Check([string]$Name, [bool]$Ok) { $script:cases++; if ($Ok) { Write-Host "PASS $Name" } else { $script:fails++; Write-Host "FAIL $Name" } }

$box = Join-Path ([IO.Path]::GetTempPath()) "sza-disk-trim-$PID"
$delivery = $env:SZA_DELIVERY_ROOT
function New-Aged([string]$Relative, [int]$Days) {
    $path = Join-Path $box $Relative
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $path)
    Set-Content -LiteralPath $path -Value 'x'
    [IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.AddDays(-$Days))
    for ($d = Split-Path $path; $d.Length -gt $box.Length; $d = Split-Path $d) { [IO.Directory]::SetLastWriteTimeUtc($d, [datetime]::UtcNow.AddDays(-$Days)) }
    $path
}
try {
    $env:SZA_DELIVERY_ROOT = Join-Path $box 'scratch\delivery'
    $old = New-Aged "gocache\ab\$('a' * 64)-d" 5
    $old2 = New-Aged "gocache\cd\$('c' * 64)-a" 5
    $fresh = New-Aged "gocache\ab\$('b' * 64)-a" 0
    $meta = New-Aged 'gocache\trim.txt' 30
    $readme = New-Aged 'gocache\README' 30
    $other = New-Aged 'gocache\ab\notes.log' 30
    $stale = New-Aged 'scratch\stale\sub\out.bin' 5
    $null = New-Aged 'scratch\new\out.bin' 1
    $null = New-Aged 'scratch\mixed\old.bin' 9
    $null = New-Aged 'scratch\mixed\new.bin' 0
    foreach ($m in 'evidence\a.txt', '.git\HEAD', 'PLAN\a.md', 'RELEASES.md', '.keep', 'deep\x\.keep') { $null = New-Aged "scratch\has-$($m -replace '[\\.]', '-')\$m" 9 }
    foreach ($f in 'pinned-one', 'delivery\app', 'repo', 'extra', 'backups') { $null = New-Aged "scratch\$f\a.bin" 9 }
    $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'mine'; path = (Join-Path $box 'scratch\repo') }) }
    $config = @{
        backupDir  = (Join-Path $box 'scratch\backups'); extraRepos = @{ x = (Join-Path $box 'scratch\extra') }
        diskGuard  = @{ trim = @{ enabled = $true; goCacheDir = (Join-Path $box 'gocache'); buildScratchDirs = @((Join-Path $box 'scratch'), (Join-Path $box 'none')); keepPatterns = @('pinned-*') } }
    }
    $all = { @(Get-ChildItem -LiteralPath $box -Recurse -Force -File).Count }

    $before = & $all
    $plan = Get-PqTrimPlan $registry $config
    Check 'plan deletes nothing' ((& $all) -eq $before)
    $names = @($plan.items | ForEach-Object { Split-Path $_.path -Leaf } | Sort-Object)
    $wanted = @((Split-Path $old -Leaf), (Split-Path $old2 -Leaf), 'stale') | Sort-Object
    Check 'only aged entries and the stale folder are candidates' (($names -join ',') -ceq ($wanted -join ','))

    $result = Remove-PqTrimItems $plan.items
    Check 'three removed, none skipped' ($result.removed -eq 3 -and $result.skipped -eq 0 -and $result.freedBytes -gt 0)
    Check 'aged entries and folder are gone' (-not (Test-Path $old) -and -not (Test-Path $old2) -and -not (Test-Path $stale))
    Check 'fresh entry and metadata stay' ((Test-Path $fresh) -and (Test-Path $meta) -and (Test-Path $readme) -and (Test-Path $other))
    Check 'everything else stays' ((& $all) -eq $before - 3)

    $config.diskGuard.trim.goCacheDir = Join-Path $box 'scratch\repo'
    $config.diskGuard.trim.buildScratchDirs = @([IO.Path]::GetPathRoot($box), (Join-Path $box 'scratch\repo'))
    $plan = Get-PqTrimPlan $registry $config
    Check 'drive root and roots inside a repository are refused' ($plan.items.Count -eq 0 -and $plan.refused.Count -eq 3)

    $plan = Get-PqTrimPlan $registry @{}
    Check 'no config is a no-op' ($plan.items.Count -eq 0 -and $plan.refused.Count -eq 0)

    $settings = Get-PqTrimSettings $config
    $stamp = Join-Path $box 'disk-trim-last.json'
    Set-Content $stamp (@{ at = (Get-Date).ToString('s') } | ConvertTo-Json)
    Check 'throttled inside the interval' (-not (Test-PqTrimDue $stamp $settings @()))
    Check 'due after the interval' (Test-PqTrimDue $stamp $settings @() (Get-Date).AddHours(7))
    Check 'due at once on a low drive' (Test-PqTrimDue $stamp $settings @([pscustomobject]@{ low = $true }))
    Check 'never due when disabled' (-not (Test-PqTrimDue $stamp (Get-PqTrimSettings @{}) @([pscustomobject]@{ low = $true })))
}
finally {
    $env:SZA_DELIVERY_ROOT = $delivery
    if (Test-Path $box) { Remove-Item -Recurse -Force $box }
}
"pq-disk-trim: $($cases - $fails)/$cases passed"
exit $(if ($fails) { 1 } else { 0 })
