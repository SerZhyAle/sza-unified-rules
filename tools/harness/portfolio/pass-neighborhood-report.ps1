<#
.SYNOPSIS
    Whether the prefetched ticket neighborhood shortens robot passes (CANONR-1205, design: CANONR-1154).
.DESCRIPTION
    Reads runs.jsonl, assigns each row's ticket id to the treatment or control arm with
    Test-SzaPassNeighborhoodArm, and returns one object per agent and arm over the Draft and Approved rows
    finished on or after -Since. Writes nothing.
    Verdict per agent: insufficient-data under 50 rows in either arm; keep when the treatment median of
    requests (of seconds when requests are absent) is at most 0.9 of control; otherwise no-effect.
    The SZA_PASS_NEIGHBORHOOD switch at 0 or 1 puts every row in one arm, so the verdict is insufficient-data.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][datetime]$Since,
    [string]$Runs
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\batch\_pass-neighborhood.ps1')

function Get-ReportMedian([object[]]$Values) {
    if ($Values.Count -eq 0) { return $null }
    $sorted = @($Values | Sort-Object)
    $middle = [int][Math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return [double]$sorted[$middle] }
    return ([double]$sorted[$middle - 1] + [double]$sorted[$middle]) / 2
}

if (-not $Runs) {
    $portfolio = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $HOME '.sza/portfolio' }
    $Runs = Join-Path $portfolio 'runs.jsonl'
}
$Runs = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Runs)

$arms = @{}
$cells = [Collections.Generic.SortedDictionary[string, object]]::new()
foreach ($line in [IO.File]::ReadLines($Runs)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try { $row = $line | ConvertFrom-Json } catch { continue }
    if ($row.statusBefore -notin 'Draft', 'Approved' -or $null -eq $row.seconds) { continue }
    if (-not $row.id -or -not $row.agent -or -not $row.finishedAt -or [datetime]$row.finishedAt -lt $Since) { continue }

    $id = [string]$row.id
    if (-not $arms.ContainsKey($id)) { $arms[$id] = if (Test-SzaPassNeighborhoodArm -Id $id) { 'treatment' } else { 'control' } }
    $agent = [string]$row.agent
    if (-not $cells.ContainsKey($agent)) {
        $cells[$agent] = @{}
        foreach ($arm in 'treatment', 'control') {
            $cells[$agent][$arm] = @{
                count = 0; ok = 0
                seconds = [Collections.Generic.List[double]]::new()
                requests = [Collections.Generic.List[double]]::new()
                tokens = [Collections.Generic.List[double]]::new()
            }
        }
    }
    $cell = $cells[$agent][$arms[$id]]
    $cell.count++
    if ($row.outcome -eq 'ok') { $cell.ok++ }
    $cell.seconds.Add([double]$row.seconds)
    $usage = $row.usage
    if ($null -ne $usage.requests) { $cell.requests.Add([double]$usage.requests) }
    if ($null -ne $usage.input -or $null -ne $usage.cacheRead) { $cell.tokens.Add([double]$usage.input + [double]$usage.cacheRead) }
}

foreach ($agent in $cells.Keys) {
    $treatment = $cells[$agent]['treatment']
    $control = $cells[$agent]['control']
    $verdict = 'insufficient-data'
    if ($treatment.count -ge 50 -and $control.count -ge 50) {
        $measure = 'requests'
        if ($treatment.requests.Count -eq 0 -or $control.requests.Count -eq 0) { $measure = 'seconds' }
        $limit = 0.9 * (Get-ReportMedian $control[$measure].ToArray())
        $verdict = if ((Get-ReportMedian $treatment[$measure].ToArray()) -le $limit) { 'keep' } else { 'no-effect' }
    }
    foreach ($arm in 'treatment', 'control') {
        $cell = $cells[$agent][$arm]
        [pscustomobject]@{
            agent          = $agent
            arm            = $arm
            count          = $cell.count
            medianSeconds  = Get-ReportMedian $cell.seconds.ToArray()
            medianRequests = Get-ReportMedian $cell.requests.ToArray()
            medianTokens   = Get-ReportMedian $cell.tokens.ToArray()
            okShare        = if ($cell.count) { [Math]::Round($cell.ok / $cell.count, 3) } else { $null }
            verdict        = $verdict
        }
    }
}
