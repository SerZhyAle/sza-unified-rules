<#
.SYNOPSIS
    PqStop.exe (tools/harness/portfolio/gui/stop) compiles and, with no window, lists a worker, stops its
    children and force-kills it, over a throwaway portfolio and throwaway processes.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ('pqstop-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'run'))
$fails = 0
$cases = 0
function Assert-That([bool]$Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:fails++; Write-Host "FAIL $Name" -ForegroundColor Red }
}
function Wait-Until([scriptblock]$Condition) {
    $until = [DateTime]::UtcNow.AddSeconds(5)
    while (-not (& $Condition)) {
        if ([DateTime]::UtcNow -gt $until) { return $false }
        [Threading.Thread]::Sleep(50)
    }
    return $true
}

$worker = $null
$childId = 0
$previousRoot = $env:SZA_PORTFOLIO_ROOT
try {
    $null = & (Join-Path $repo 'tools\harness\portfolio\gui\stop\build.ps1') build -OutDir $sandbox
    $exe = Join-Path $sandbox 'PqStop.exe'
    Assert-That ([IO.File]::Exists($exe)) 'builds with no warning'

    # The stand-in worker: a parent that owns one child, both only waiting.
    $childFile = Join-Path $sandbox 'child.pid'
    $body = "`$p = Start-Process ping.exe -ArgumentList '-n','60','127.0.0.1' -PassThru -WindowStyle Hidden; [IO.File]::WriteAllText('$childFile', [string]`$p.Id); [Threading.Thread]::Sleep(60000)"
    $worker = Start-Process pwsh -ArgumentList '-NoProfile', '-EncodedCommand', ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($body))) -PassThru -WindowStyle Hidden
    Assert-That (Wait-Until { [IO.File]::Exists($childFile) -and (Get-Item $childFile).Length -gt 0 }) 'stand-in worker started its child'
    $childId = [int][IO.File]::ReadAllText($childFile)

    $state = [ordered]@{ pid = $worker.Id; startedAt = $worker.StartTime.ToUniversalTime().ToString('o'); repository = 'demo'; ticket = 'DEMO-0001' }
    $stateFile = Join-Path $sandbox 'run\worker-1.json'
    [IO.File]::WriteAllText($stateFile, ($state | ConvertTo-Json))
    # A dead worker's file and a reused pid must both be ignored.
    [IO.File]::WriteAllText((Join-Path $sandbox 'run\worker-2.json'), (@{ pid = $PID; startedAt = '2000-01-01T00:00:00Z' } | ConvertTo-Json))

    $env:SZA_PORTFOLIO_ROOT = $sandbox
    $listed = @(& $exe --list | Out-String -Stream | Where-Object { $_ })
    Assert-That ($listed.Count -eq 1 -and $listed[0] -match "^worker 1 pid $($worker.Id) demo:DEMO-0001 ") 'lists the live worker only'

    $out = & $exe --stop 1 | Out-String
    Assert-That ($out -match 'worker 1: \d+ processes ended, 0 refused') '--stop reports'
    Assert-That (Wait-Until { -not (Get-Process -Id $childId -ErrorAction Ignore) }) '--stop ends the child'
    Assert-That (-not $worker.HasExited) '--stop leaves the worker to clean up'
    $stop = [IO.File]::ReadAllText((Join-Path $sandbox 'STOP-worker__1')) | ConvertFrom-Json
    Assert-That ($stop.level -ceq 'kill') '--stop writes the stop file pq reads'

    $out = & $exe --kill 1 | Out-String
    Assert-That (Wait-Until { $worker.HasExited }) '--kill ends the worker'

    $out = & $exe --kill 2 | Out-String
    Assert-That ($out -match 'worker 2 is not running' -and (Get-Process -Id $PID)) 'a reused pid is never killed'
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $previousRoot
    if ($childId) { Stop-Process -Id $childId -Force -ErrorAction Ignore }
    if ($worker -and -not $worker.HasExited) { $worker.Kill($true) }
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction Ignore
}

if ($fails) { Write-Host "pq-stop: $fails of $cases cases failed" -ForegroundColor Red; exit 1 }
Write-Host "pq-stop: $cases cases passed"
exit 0
