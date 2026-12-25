#requires -Version 7.0
<#
    CANONR-0874: batch/_pass-processes.ps1 over real processes. A stand-in agent is put into a pass job, starts
    the processes below and exits, so each of them is an orphan of the job. No window is opened.
    Cases:
      1. a sweep in mode 'report' names every one and stops none;
      2. a plain leftover is stopped;
      3. an idle build daemon is stopped and a busy one is kept;
      4. a queue worker (command line naming portfolio/pq.ps1, the same rule as portfolio/sync-project.ps1) is kept;
      5. a process the job does not hold is never named or stopped;
      6. a released job leaves what the sweep kept running;
      7. a process of the job cannot commit more than the cap;
      8. a runner that is killed takes the processes of its job with it.
    Scratch: temp/CANONR-0874. Every process started here is stopped before the suite ends.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$harness = Join-Path $repo 'tools/harness'
. (Join-Path $harness 'lib/filedo-cli.ps1')
. (Join-Path $harness 'batch/_pass-processes.ps1')

if (-not $IsWindows) { Write-Host 'PASS pass-processes: not Windows, no job objects'; exit 0 }

$scratchRoot = [IO.Path]::GetFullPath((Join-Path $repo 'temp/CANONR-0874'))
$fixture = Join-Path $scratchRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory((Join-Path $fixture 'portfolio'))
$pwshExe = (Get-Process -Id $PID).Path
$started = [System.Collections.Generic.List[int]]::new()
$jobs = [System.Collections.Generic.List[object]]::new()
$failures = 0

function Assert-That([bool]$Condition, [string]$Expectation) {
    if ($Condition) { Write-Host "PASS $Expectation" }
    else { Write-Host "FAIL $Expectation"; $script:failures++ }
}

function Start-Quiet([string]$Script) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pwshExe
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', $Script)) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $started.Add($p.Id)
    return $p
}

function Test-Alive([int]$ProcessId) { return $null -ne (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue) }

function Read-Ids([string]$Path, [int]$Count) {
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path -LiteralPath $Path) {
            $lines = @(Get-Content -LiteralPath $Path)
            if ($lines.Count -ge $Count) { return $lines | ForEach-Object { [int]$_ } }
        }
        Start-Sleep -Milliseconds 100
    }
    throw "the stand-in agent did not report $Count process(es) in $Path"
}

# Holds the stand-in until it is in the job, so nothing it starts can be born outside it.
function Get-AgentScript([string[]]$Children, [string]$IdFile, [string]$GoFile) {
    $body = "while (-not (Test-Path -LiteralPath '$GoFile')) { Start-Sleep -Milliseconds 50 }`n"
    foreach ($child in $Children) {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($child))
        $body += @"
`$psi = [System.Diagnostics.ProcessStartInfo]::new('$pwshExe')
foreach (`$a in @('-NoProfile', '-NonInteractive', '-Command', [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$encoded')))) { `$psi.ArgumentList.Add(`$a) }
`$psi.UseShellExecute = `$false
`$psi.CreateNoWindow = `$true
Add-Content -LiteralPath '$IdFile' -Value ([System.Diagnostics.Process]::Start(`$psi).Id)

"@
    }
    return $body
}

try {
    $worker = Join-Path $fixture 'portfolio/pq.ps1'
    Set-Content -LiteralPath $worker -Value 'Start-Sleep -Seconds 90'
    $idFile = Join-Path $fixture 'ids.txt'
    $goFile = Join-Path $fixture 'go'
    $children = @(
        'Start-Sleep -Seconds 90'
        'Start-Sleep -Seconds 90 # GradleDaemon'
        '$until = [DateTime]::UtcNow.AddSeconds(90); while ([DateTime]::UtcNow -lt $until) { } # KotlinCompileDaemon'
        "& '$worker'"
    )
    $outside = Start-Quiet 'Start-Sleep -Seconds 90'
    $agent = Start-Quiet (Get-AgentScript -Children $children -IdFile $idFile -GoFile $goFile)
    $job = New-SzaPassJob -MemoryCapBytes 0
    Add-SzaPassJobProcess -Job $job -Process $agent
    $jobs.Add($job)
    Set-Content -LiteralPath $goFile -Value ''
    $leftover, $idle, $busy, $queue = @(Read-Ids -Path $idFile -Count 4)
    foreach ($p in @($leftover, $idle, $busy, $queue)) { $started.Add($p) }
    [void]$agent.WaitForExit(30000)
    Start-Sleep -Seconds 2 # the idle stand-ins finish starting, so their start-up CPU is not read as work

    $rows = @(Invoke-SzaPassSweep -Job $job -Mode report -GraceSeconds 0 -IdleSeconds 1)
    $named = @($rows.ProcessId)
    Assert-That (@($leftover, $idle, $busy, $queue | Where-Object { $named -contains $_ -and (Test-Alive $_) }).Count -eq 4) '1. report names every process and stops none'

    $rows = @(Invoke-SzaPassSweep -Job $job -GraceSeconds 0 -IdleSeconds 1)
    $byId = @{}
    foreach ($row in $rows) { $byId[$row.ProcessId] = $row }
    Assert-That ($byId[$leftover].Action -eq 'stopped' -and -not (Test-Alive $leftover)) '2. a plain leftover is stopped'
    Assert-That ($byId[$idle].Action -eq 'stopped' -and $byId[$idle].Kind -eq 'build-daemon' -and -not (Test-Alive $idle)) '3a. an idle build daemon is stopped'
    Assert-That ($byId[$busy].Action -eq 'busy' -and (Test-Alive $busy)) '3b. a busy build daemon is kept'
    Assert-That ($byId[$queue].Action -eq 'kept' -and $byId[$queue].Kind -eq 'shared' -and (Test-Alive $queue)) '4. a queue worker is kept'
    Assert-That (-not $byId.ContainsKey($outside.Id) -and (Test-Alive $outside.Id)) '5. a process outside the job is left alone'
    Close-SzaPassJob -Job $job
    Assert-That ((Test-Alive $busy) -and (Test-Alive $queue)) '6. a released job leaves what was kept running'

    $capGo = Join-Path $fixture 'cap-go'
    $capped = Start-Quiet "while (-not (Test-Path -LiteralPath '$capGo')) { Start-Sleep -Milliseconds 50 }; try { [void][Runtime.InteropServices.Marshal]::AllocHGlobal([IntPtr]1GB); exit 0 } catch { exit 7 }"
    $capJob = New-SzaPassJob -MemoryCapBytes 600MB
    Add-SzaPassJobProcess -Job $capJob -Process $capped
    $jobs.Add($capJob)
    Set-Content -LiteralPath $capGo -Value ''
    [void]$capped.WaitForExit(30000)
    Assert-That ($capped.HasExited -and $capped.ExitCode -eq 7) '7. a process of the job cannot commit more than the cap'

    $runnerIds = Join-Path $fixture 'runner-ids.txt'
    $runner = Start-Quiet @"
. '$harness/batch/_pass-processes.ps1'
`$psi = [System.Diagnostics.ProcessStartInfo]::new('$pwshExe')
foreach (`$a in @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 90')) { `$psi.ArgumentList.Add(`$a) }
`$psi.UseShellExecute = `$false
`$psi.CreateNoWindow = `$true
`$child = [System.Diagnostics.Process]::Start(`$psi)
`$job = New-SzaPassJob -MemoryCapBytes 0
Add-SzaPassJobProcess -Job `$job -Process `$child
Set-Content -LiteralPath '$runnerIds' -Value `$child.Id
Start-Sleep -Seconds 90
"@
    $orphan = @(Read-Ids -Path $runnerIds -Count 1)[0]
    $started.Add($orphan)
    $runner.Kill() # the runner alone, not its tree
    [void]$runner.WaitForExit(10000)
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ((Test-Alive $orphan) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
    Assert-That (-not (Test-Alive $orphan)) '8. a killed runner takes the processes of its job with it'
}
finally {
    foreach ($job in $jobs) { try { Close-SzaPassJob -Job $job } catch { } }
    foreach ($p in $started) { Stop-Process -Id $p -Force -ErrorAction SilentlyContinue }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($failures -gt 0) { Write-Host "FAIL pass-processes: $failures case(s)"; exit 1 }
Write-Host 'PASS pass-processes'
exit 0
