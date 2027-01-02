#requires -Version 7.0
<#
.SYNOPSIS
    Read-only launch outcome statistics for a pq agent from runs.jsonl (CANONR-1614).

.DESCRIPTION
    Reads <PortfolioRoot>\runs.jsonl (or -RunsPath), filters by -Agent and optional -Since,
    takes the last -Limit launches (0 = all), classifies judged vs neutral outcomes, and
    reports total launches, judged count, judged share %, breakdown by outcome, and whether
    the target sample size (-Limit) is reached.
#>
param(
    [string]$RunsPath = '',
    [string]$PortfolioRoot = $(if (-not [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $HOME '.sza' 'portfolio' }),
    [string]$Agent = 'local',
    [string]$Since = '',
    [int]$Limit = 50,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($RunsPath)) {
    $RunsPath = Join-Path $PortfolioRoot 'runs.jsonl'
}

$sinceDt = $null
if (-not [string]::IsNullOrWhiteSpace($Since)) {
    $parsed = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($Since, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed)) {
        throw "Invalid -Since value: '$Since'"
    }
    $sinceDt = $parsed
}

function Test-NeutralOutcome([string]$Outcome) {
    if ([string]::IsNullOrWhiteSpace($Outcome)) { return $false }
    if ($Outcome -cin @('limit-hit', 'server-down', 'self-yield', 'ceiling-hit')) { return $true }
    if ($Outcome -like 'cross-audit-*') { return $true }
    return $false
}

$matched = [System.Collections.Generic.List[object]]::new()
if ([IO.File]::Exists($RunsPath)) {
    foreach ($line in [IO.File]::ReadLines($RunsPath)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $row = ConvertFrom-Json -InputObject $line -AsHashtable -ErrorAction Stop
        }
        catch {
            continue
        }
        if ($null -eq $row) { continue }
        $rowAgent = if ($row.Contains('agent') -and $null -ne $row['agent']) { [string]$row['agent'] } else { '' }
        if ($rowAgent -cne $Agent) { continue }
        if ($null -ne $sinceDt) {
            $finRaw = if ($row.Contains('finishedAt') -and $null -ne $row['finishedAt']) { [string]$row['finishedAt'] } else { '' }
            $finDt = [DateTimeOffset]::MinValue
            if ([string]::IsNullOrWhiteSpace($finRaw) -or -not [DateTimeOffset]::TryParse($finRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$finDt)) {
                continue
            }
            if ($finDt -lt $sinceDt) { continue }
        }
        $matched.Add($row)
    }
}

$selected = if ($Limit -gt 0 -and $matched.Count -gt $Limit) {
    $matched.GetRange($matched.Count - $Limit, $Limit)
}
else {
    $matched
}

$total = $selected.Count
$judged = 0
$neutral = 0
$outcomes = [ordered]@{}

foreach ($row in $selected) {
    $outcome = if ($row.Contains('outcome') -and $null -ne $row['outcome']) { [string]$row['outcome'] } else { 'unknown' }
    if (-not $outcomes.Contains($outcome)) { $outcomes[$outcome] = 0 }
    $outcomes[$outcome] = [int]$outcomes[$outcome] + 1
    if (Test-NeutralOutcome $outcome) { $neutral++ } else { $judged++ }
}

$judgedSharePct = if ($total -gt 0) { [Math]::Round(($judged * 100.0) / $total, 1) } else { 0.0 }
$targetReached = if ($Limit -gt 0) { $total -ge $Limit } else { $total -gt 0 }

$result = [ordered]@{
    agent          = $Agent
    runsPath       = $RunsPath
    since          = $Since
    limit          = $Limit
    totalLaunches  = $total
    judgedCount    = $judged
    neutralCount   = $neutral
    judgedSharePct = $judgedSharePct
    targetReached  = $targetReached
    outcomes       = $outcomes
}

if ($Json) {
    $result | ConvertTo-Json -Depth 6
}
else {
    Write-Output "agent: $Agent | launches: $total (target $Limit reached: $targetReached) | judged: $judged ($judgedSharePct%) | neutral: $neutral"
    foreach ($k in $outcomes.Keys) {
        Write-Output "  ${k}: $($outcomes[$k])"
    }
}
