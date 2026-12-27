# CANONR-1205: the arm report over a fixture runs.jsonl.
$ErrorActionPreference = 'Stop'
$harness = Join-Path $PSScriptRoot '..\harness'
$report = Join-Path $harness 'portfolio\pass-neighborhood-report.ps1'
. (Join-Path $harness 'batch\_pass-neighborhood.ps1')

$script:failed = 0
function Assert-Report([string]$Name, [bool]$Condition) {
    if ($Condition) { Write-Host "PASS $Name" } else { Write-Host "FAIL $Name"; $script:failed++ }
}

$previousSwitch = $env:SZA_PASS_NEIGHBORHOOD
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-neighborhood-report-' + [guid]::NewGuid().ToString('N'))
try {
    # Neither 0 nor 1: the hash split, whatever the user-level switch says.
    $env:SZA_PASS_NEIGHBORHOOD = 'hash'
    $null = New-Item -ItemType Directory -Path $scratch

    $ids = @{ treatment = $null; control = $null }
    for ($n = 1; -not ($ids.treatment -and $ids.control); $n++) {
        $arm = if (Test-SzaPassNeighborhoodArm -Id "TICKET-$n") { 'treatment' } else { 'control' }
        $ids[$arm] = "TICKET-$n"
    }

    $lines = [Collections.Generic.List[string]]::new()
    function Add-FixtureRows([string]$Agent, [string]$Arm, [int]$Count, [int]$Seconds, $Requests, [string]$At = '2026-03-10T12:00:00', [string]$Status = 'Draft') {
        for ($i = 0; $i -lt $Count; $i++) {
            $row = [ordered]@{ id = $ids[$Arm]; agent = $Agent; statusBefore = $Status; outcome = $(if ($i % 2) { 'ok' } else { 'no-progress' }); seconds = $Seconds; finishedAt = $At }
            if ($null -ne $Requests) { $row.usage = @{ input = 100; cacheRead = 900; requests = $Requests } }
            $lines.Add(($row | ConvertTo-Json -Compress))
        }
    }
    Add-FixtureRows keeper treatment 50 100 9
    Add-FixtureRows keeper control 50 100 10
    Add-FixtureRows flat treatment 50 50 19
    Add-FixtureRows flat control 50 100 20
    Add-FixtureRows thin treatment 49 10 1
    Add-FixtureRows thin control 50 100 10
    Add-FixtureRows bare treatment 50 90 $null
    Add-FixtureRows bare control 50 100 $null
    Add-FixtureRows thin treatment 5 10 1 '2026-02-01T12:00:00'
    Add-FixtureRows thin treatment 5 10 1 '2026-03-10T12:00:00' 'In Progress'
    $lines.Add('not json')
    $runs = Join-Path $scratch 'runs.jsonl'
    [IO.File]::WriteAllLines($runs, $lines)

    $result = @(& $report -Since '2026-03-01' -Runs $runs)
    $of = { param($agent, $arm) $result | Where-Object { $_.agent -eq $agent -and $_.arm -eq $arm } }
    Assert-Report 'keep on requests' ((& $of keeper treatment).verdict -eq 'keep')
    Assert-Report 'no-effect on requests although seconds halved' ((& $of flat treatment).verdict -eq 'no-effect')
    Assert-Report 'insufficient-data under 50 rows' ((& $of thin control).verdict -eq 'insufficient-data')
    Assert-Report '-Since and statusBefore filter rows' ((& $of thin treatment).count -eq 49)
    Assert-Report 'rows without usage fall back to seconds' ((& $of bare treatment).verdict -eq 'keep' -and $null -eq (& $of bare treatment).medianRequests -and $null -eq (& $of bare treatment).medianTokens)
    $keeper = & $of keeper control
    Assert-Report 'medians and ok share' ($keeper.medianSeconds -eq 100 -and $keeper.medianRequests -eq 10 -and $keeper.medianTokens -eq 1000 -and $keeper.okShare -eq 0.5)

    $earlier = @(& $report -Since '2026-01-01' -Runs $runs)
    Assert-Report 'an earlier -Since admits the older rows' (($earlier | Where-Object { $_.agent -eq 'thin' -and $_.arm -eq 'treatment' }).count -eq 54)
} finally {
    $env:SZA_PASS_NEIGHBORHOOD = $previousSwitch
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
if ($script:failed) { exit 1 }
exit 0
