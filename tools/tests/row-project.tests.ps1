#requires -Version 7.0
<#
.SYNOPSIS
    A project of one registry row takes its first ticket (CANONR-1554, TASK-FLOW 0.104 section 79).
.DESCRIPTION
    A temporary folder with no file of its own and one record in a scratch repos.json. A capture through the resident
    program (write mode `program`) makes the ledger files, the template, the ticket and, with the program's answer in
    hand, the projection puts the queue row. Then `pqtickets compare`, validate.ps1, and with the program stopped
    select.ps1 and a second ticket through spec-draft.ps1. Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

$harness = $script:SzaParityHarness
$work = Join-Path ([IO.Path]::GetTempPath()) ('row-project-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $work 'portfolio'
$project = Join-Path $work 'newproj'
$variables = @{
    SZA_PORTFOLIO_ROOT = $portfolio; SZA_HARNESS_ROOT = $harness; SZA_PQ_NO_PROJECTION = $null; SZA_PQ_IN_SYNC = $null
    SZA_SYNC_MODE = 'async'; SZA_PROFILE_PATH = $null; SZA_PROJECT_ROOT = $null; SZA_SPEC_CATALOG_DIR = $null
    SZA_TICKET_ENGINE = $null; SZA_TICKET_IN_PROGRAM = $null; SZA_TICKET_LANES = $null; SZA_TICKET_SOURCE = $null
    SZA_PASS_TICKET = $null; SZA_ROBOT_THROTTLE_GUARD = $null; SZA_PQ_SCRIPT = $null; SZA_CMD_TIMINGS_PATH = $null
    SZA_TICKET_PROGRAM_TRACE = (Join-Path $work 'trace.log'); SZA_AGENT_ID = 'row-test'; SZA_AGENT_HOST_WALK = '0'
}
$saved = @{}
foreach ($name in $variables.Keys) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $variables[$name])
}
$server = $null
$location = Get-Location
try {
    [void][IO.Directory]::CreateDirectory($project)
    $row = [ordered]@{ key = 'newproj'; path = $project; prefix = 'NEWPRJ'; scheme = 'canon-ticket'; enabled = $false }
    Write-SzaParityText (Join-Path $portfolio 'repos.json') (([ordered]@{ schemaVersion = '1.0'; repos = @($row) } | ConvertTo-Json -Depth 4) + "`n")
    $state = @{ Dll = (Build-SzaTicketApp) }
    $null = & dotnet $state.Dll mode --write program --project newproj
    Assert-That ($LASTEXITCODE -eq 0) 'mode: the row is a project of the program'
    # The queue file belongs to the portfolio, not to the project: every real portfolio has one.
    $init = (& pwsh -NoProfile -File (Join-Path $harness 'portfolio\pq.ps1') queue -Init *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0) "pq queue -Init: $init"
    $server = Start-SzaParityServer $state

    Set-Location -LiteralPath $project
    $words = "The first ticket of a new project.`nВторая строка."
    $out = (& pwsh -NoProfile -File (Join-Path $harness 'spec_catalog\capture-draft.ps1') -Slug first-ticket -Text $words *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0 -and $out -match 'NEWPRJ-0001') "capture: exit $LASTEXITCODE`: $out"
    $trace = if ([IO.File]::Exists($env:SZA_TICKET_PROGRAM_TRACE)) { [IO.File]::ReadAllText($env:SZA_TICKET_PROGRAM_TRACE) } else { '' }
    Assert-That ($trace -match '(?m)^program') "capture: made by the program (trace: $trace; output: $out)"
    $made = @([IO.Directory]::GetFiles($project, '*', 'AllDirectories') | ForEach-Object { [IO.Path]::GetRelativePath($project, $_).Replace('\', '/') } |
            Where-Object { $_ -notlike 'temp/*' } | Sort-Object)
    Write-Host "files after the first ticket: $($made -join ', ')"
    foreach ($file in 'PLAN/spec-catalog.jsonl', 'PLAN/spec-catalog-archive.jsonl', 'PLAN/spec-catalog-burned-ids.jsonl', 'PLAN/TICKET_TEMPLATE.md', 'PLAN/NEWPRJ-0001_first-ticket.md') {
        Assert-That ($made -ccontains $file) "capture: $file exists"
    }
    Assert-That (-not ($made | Where-Object { $_ -match '\.sza-|CLAUDE\.md|AGENTS\.md' })) 'capture: no stamp, profile or rule file'
    $queue = Join-Path $portfolio 'PORTFOLIO_QUEUE.md'
    # The program only asks for the projection; the flusher it starts makes it.
    . (Join-Path $harness 'spec_catalog\_sync-dirty.ps1')
    for ($i = 0; $i -lt 300 -and -not [IO.File]::ReadAllText($queue).Contains('NEWPRJ-0001'); $i++) { Start-Sleep -Milliseconds 100 }
    Assert-That ([IO.File]::Exists($queue) -and [IO.File]::ReadAllText($queue).Contains('NEWPRJ-0001')) "capture: the queue row ($(if ([IO.File]::Exists($queue)) { [IO.File]::ReadAllText($queue) } else { 'no queue file' }))"

    $compare = (& dotnet $state.Dll compare --project newproj *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0 -and $compare -match '\b0 differences') "compare: exit $LASTEXITCODE`: $compare"
    $validate = (& pwsh -NoProfile -File (Join-Path $harness 'spec_catalog\validate.ps1') *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0) "validate: exit $LASTEXITCODE`: $validate"
    $list = (& pwsh -NoProfile -File (Join-Path $harness 'portfolio\pq.ps1') list *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0 -and $list -match '\bnewproj\b') "pq list: exit $LASTEXITCODE`: $list"

    for ($i = 0; $i -lt 300 -and (Test-SzaFlusherMutexHeld -PortfolioRoot $portfolio); $i++) { Start-Sleep -Milliseconds 100 }
    $null = & dotnet $state.Dll stop
    [void]$server.WaitForExit(10000)
    $env:SZA_TICKET_ENGINE = 'off'
    $select = (& pwsh -NoProfile -File (Join-Path $harness 'spec_catalog\select.ps1') -Id NEWPRJ-0001 -Format json *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0 -and $select -match '"NEWPRJ-0001"') "select, program stopped: exit $LASTEXITCODE`: $select"
    Write-SzaParityText (Join-Path $work 'second.txt') 'Second.'
    $second = (& pwsh -NoProfile -File (Join-Path $harness 'portfolio\spec-draft.ps1') -Slug second-ticket -TextFile (Join-Path $work 'second.txt') *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0 -and $second -match 'NEWPRJ-0002' -and $second -notmatch 'no-task-flow') "spec-draft, program stopped: exit $LASTEXITCODE`: $second"
    $moved = (& pwsh -NoProfile -File (Join-Path $harness 'spec_catalog\update.ps1') -Id NEWPRJ-0001 -Status Approved *>&1 | Out-String)
    Assert-That ($LASTEXITCODE -eq 0) "update, program stopped: exit $LASTEXITCODE`: $moved"
}
finally {
    Set-Location -LiteralPath $location.Path
    Close-SzaTicketEngine
    if ($server -and -not $server.HasExited) { $server.Kill($true) }
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    # The program's warm process ends a moment after the program does and holds the folder until then.
    for ($i = 0; $i -lt 100 -and [IO.Directory]::Exists($work); $i++) {
        try { [IO.Directory]::Delete($work, $true) } catch { Start-Sleep -Milliseconds 100 }
    }
    if ([IO.Directory]::Exists($work)) { Write-Host "left behind: $work" }
}

Write-Host "row-project: $($script:cases - $script:failed) / $($script:cases) passed"
exit ($script:failed ? 1 : 0)
