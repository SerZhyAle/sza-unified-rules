# CANONR-1330: a low-free-space fixture makes the safety net, pq doctor and pq brief warn; a healthy one passes.
# Cases: safety net, doctor and brief on both fixtures, settings override, unreadable drive. Writes only under TEMP.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\harness\portfolio\lib\safety-net.ps1')
$fails = 0; $cases = 0
function Check([string]$Name, [bool]$Ok) { $script:cases++; if ($Ok) { Write-Host "PASS $Name" } else { $script:fails++; Write-Host "FAIL $Name" } }
function Set-FreeGb([int]$Gb) {
    $global:PqDiskReader = { param($Roots) foreach ($r in $Roots) { [pscustomobject]@{ root = $r; freeBytes = $Gb * 1GB; totalBytes = 330GB } } }.GetNewClosure()
}

$box = Join-Path ([IO.Path]::GetTempPath()) "sza-disk-guard-$PID"
try {
    $repo = Join-Path $box 'repo'
    $null = New-Item -ItemType Directory -Force -Path $repo
    $registry = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'mine'; path = $repo }) }

    Set-FreeGb 5
    $net = @(Get-PqSafetyNetLines $registry -Root $box | Where-Object { $_ -match ' disk - ' })
    Check 'safety net names drive and free GB' ($net.Count -ge 1 -and $net[0] -cmatch '^WARN \S+ disk - 5\.0 GB free of 330\.0 GB \(below 20 GB\)$')
    $doctor = @(Get-PqDoctorSafetyLines $registry -Root $box) -join "`n"
    Check 'doctor warns' ($doctor -cmatch 'WARN \S+ disk - 5\.0 GB free' -and $doctor -cnotmatch 'PASS disk')
    $brief = @(Get-PqBriefSafetyLines $registry -Root $box)
    Check 'brief warns first' ($brief[0] -cmatch 'LOW DISK SPACE' -and $brief[1] -cmatch 'disk - 5\.0 GB free')

    Set-FreeGb 100
    Check 'safety net quiet' (-not (@(Get-PqSafetyNetLines $registry -Root $box) -match ' disk - '))
    Check 'doctor passes' ((@(Get-PqDoctorSafetyLines $registry -Root $box) -join "`n") -cmatch 'PASS disk - \d+ drive\(s\) above 20 GB')
    Check 'brief quiet on disk' (-not (@(Get-PqBriefSafetyLines $registry -Root $box) -match 'disk'))

    Set-Content (Join-Path $box 'safety-net.json') (@{ diskGuard = @{ warnFreeGb = 200 } } | ConvertTo-Json)
    Check 'warnFreeGb is read' ((@(Get-PqSafetyNetLines $registry -Root $box) -join "`n") -cmatch 'below 200 GB')

    $global:PqDiskReader = { }
    Check 'unreadable drive claims no PASS' ((@(Get-PqDoctorSafetyLines $registry -Root $box) -join "`n") -cnotmatch 'PASS disk')

    $global:PqDiskReader = $null
    Check 'real reader answers' (@(Get-PqDiskStates -Paths @($repo) -Config @{} | Where-Object readable).Count -ge 1)
}
finally {
    $global:PqDiskReader = $null
    if (Test-Path $box) { Remove-Item -Recurse -Force $box }
}
"pq-disk-guard: $($cases - $fails)/$cases passed"
exit $(if ($fails) { 1 } else { 0 })
