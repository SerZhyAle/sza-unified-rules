# The owner's window to a provider (CANONR-1524): while one is open the robots leave that provider to the owner. Each
# window writes run\owner-window__<agent>__<pid>.json naming its own process, and a marker whose process is gone holds
# nothing, so a window closed by its cross needs no clean-up.
#
# Dot-source this file after paths.ps1; it defines functions only, sets no preference and prints nothing.
#
#   Test-PqOwnerWindow -Agent <name>              whether an owner window of the provider is open now.
#   Open-PqOwnerWindow -Agent <name> [-Project]   writes this process's marker and returns its path.
#   Close-PqOwnerWindow -Path <marker>            removes it.
#   Wait-PqOwnerTurn -Agent <name> -Record <rec>  returns when no robot pass runs on the provider (needs agents.ps1).

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Test-PqProcessAlive)) { . (Join-Path $PSScriptRoot 'state-read.ps1') }

function Get-PqOwnerWindowFiles([Parameter(Mandatory)][string]$Agent) {
    $dir = Join-Path (Get-PqRoot) 'run'
    if (-not [IO.Directory]::Exists($dir)) { return @() } # native-guard: polled by the provider choice
    return @([IO.Directory]::EnumerateFiles($dir, "owner-window__${Agent}__*.json")) # native-guard: polled by the provider choice
}

function Test-PqOwnerWindowLive([string]$Path) {
    $state = Read-PqState $Path
    if ($null -eq $state) { return $false }
    return (Test-PqProcessAlive ([int](Get-PqValue $state 'pid' 0)) (Get-PqValue $state 'startedAt'))
}

function Test-PqOwnerWindow([Parameter(Mandatory)][string]$Agent) {
    foreach ($file in @(Get-PqOwnerWindowFiles $Agent)) {
        if (Test-PqOwnerWindowLive $file) { return $true }
    }
    return $false
}

function Open-PqOwnerWindow {
    param([Parameter(Mandatory)][string]$Agent, [string]$Project = '')
    Assert-PqSegment 'Agent' $Agent
    $dir = Join-Path (Get-PqRoot) 'run'
    if (-not [IO.Directory]::Exists($dir)) { New-SzaFileDoDirectory -Path $dir -Permanent } # native-guard: one look per window
    # Markers of windows closed by their cross are cleared by the next window.
    foreach ($file in @(Get-PqOwnerWindowFiles $Agent)) {
        if (-not (Test-PqOwnerWindowLive $file)) { Remove-SzaFileDoItem -Path $file -Permanent -IgnoreErrors }
    }
    $path = Join-Path $dir "owner-window__${Agent}__$PID.json"
    $state = [ordered]@{
        agent     = $Agent
        pid       = $PID
        startedAt = (Get-SzaFileDoProcessStart -ProcessId $PID).Utc.ToString('o')
        project   = $Project
    }
    Set-SzaFileDoText -Path $path -Content ($state | ConvertTo-Json -Compress) -Replace
    return $path
}

function Close-PqOwnerWindow([string]$Path) {
    if ($Path) { Remove-SzaFileDoItem -Path $Path -Permanent -IgnoreErrors }
}

# A pass that already runs finishes first. Two quiet looks cover a pass picked just before the marker was written.
function Wait-PqOwnerTurn {
    param([Parameter(Mandatory)][string]$Agent, [AllowNull()]$Record = $null, [int]$SettleMs = 3000, [int]$PollMs = 5000)
    $quiet = 0
    $said = $false
    while ($quiet -lt 2) {
        if ((Get-PqAgentLiveCount -Name $Agent -AgentRecord $Record) -gt 0) {
            if (-not $said) { Write-Host "A robot pass is running on '$Agent' - the session opens when it ends (Ctrl+C gives up)."; $said = $true }
            $quiet = 0
            Start-Sleep -Milliseconds $PollMs
        }
        elseif (++$quiet -lt 2) { Start-Sleep -Milliseconds $SettleMs }
    }
}
