#requires -Version 7.0
<#
.SYNOPSIS
  The one reporter of a night run: records the run for `pq brief` and keeps one open ticket for a red check.

.DESCRIPTION
  A runner calls `-Action Start` before its first step, so a killed run is visible, and `-Action Report` with its
  verdict at the end. A red verdict reopens the closed ticket until a green run ends the streak.
  An open ticket gets a note only when its failing list changes. Archived tickets stay closed.

  -Action Watch names the result file of a project whose runner does not report yet.

  Exit codes: 0 recorded (green or red); 1 the ticket could not be filed or updated; 2 bad invocation.

.PARAMETER Project
  Registry key of the project.

.PARAMETER Check
  Kebab-case ticket name of this check, for example bugfix-nightly-red.

.PARAMETER Verdict
  green, red or oldTree (the run tested something else than the files on disk).

.PARAMETER FailureFile
  UTF-8 file, one failing item per line (test names, gate names, error lines).

.PARAMETER LogFile
  A build log; only its real error lines are taken.

.PARAMETER ProjectRoot
  The project folder. Default: the registry path of -Project.

.PARAMETER DraftScript
  Replacement for spec-draft.ps1 (tests).
.PARAMETER UpdateScript
  Replacement for spec_catalog/update.ps1 (tests).
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][ValidateSet('Start', 'Report', 'Watch')][string] $Action,
    [Parameter(Mandatory)][string] $Project,
    [string] $Check = '',
    [ValidateSet('green', 'red', 'oldTree')][string] $Verdict = 'green',
    [string] $FailureFile = '',
    [string] $LogFile = '',
    [string] $ResultFile = '',
    [string] $ProjectRoot = '',
    [string] $Complexity = '45 - red night check, cause not analysed yet',
    [ValidateRange(0, 100)][int] $Priority = 90,
    [string] $DraftScript = '',
    [string] $UpdateScript = (Join-Path $PSScriptRoot '../spec_catalog/update.ps1')
)

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib/paths.ps1')
. (Join-Path $PSScriptRoot 'lib/night.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

function Stop-Report([int]$Code, [string]$Message) {
    Write-Host "night-report: $Message"
    exit $Code
}

# Only the lines that say what broke: compiler errors, and the first detail of each Gradle failure block.
function Get-ErrorLines([string]$Path) {
    $lines = Get-SzaFileDoTextLines -Path $Path
    $found = [Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -cmatch '^e: |^error[ :\[]|: (fatal )?error [A-Z]+\d+:|: error: ') { $found.Add($line.Trim()); continue }
        if ($line -cnotmatch '^\* What went wrong') { continue }
        for ($j = $i + 1; $j -lt $lines.Count -and $lines[$j] -cnotmatch '^\* '; $j++) {
            if ($lines[$j] -cmatch '^\s*> ' -and $lines[$j] -cnotmatch 'A failure occurred|Compilation error\. See log') {
                $found.Add($lines[$j].Trim()); break
            }
        }
    }
    $result = @($found | Select-Object -Unique | Select-Object -First 40)
    if (-not $result.Count) { $result = @($lines | Where-Object { $_.Trim() } | Select-Object -Last 20) }
    return $result
}

# The rows of this check in the live and archived ledgers, oldest first.
function Get-CheckTicket([string]$Root, [string]$Name) {
    $specs = 'PLAN'
    $profilePath = Join-Path $Root '.sza-profile.json'
    if (Test-SzaFileDoPath -Path $profilePath -PathType Leaf -DotNet) {
        $declared = (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profilePath)).paths.specsDir
        if ($declared) { $specs = [string]$declared }
    }
    $pattern = '^' + [regex]::Escape($Name) + '(-\d+)?$'
    foreach ($file in 'spec-catalog-archive.jsonl', 'spec-catalog.jsonl') {
        $path = Join-Path $Root $specs $file
        if (-not [IO.File]::Exists($path)) { continue } # native-guard: per-item loop, the wrapper costs about 21 ms per call
        foreach ($line in (Get-SzaFileDoTextLines -Path $path)) {
            if (-not $line.Contains($Name)) { continue }
            $row = ConvertFrom-Json -InputObject $line
            if ([string]$row.name -cmatch $pattern) { $row }
        }
    }
}

function Add-TicketNote([string]$Path, [string[]]$Block) {
    $text = Get-SzaFileDoText -Path $Path -PreserveEol
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $insert = ($Block -join $eol) + $eol
    $audit = [regex]::Match($text, '(?m)^## Last Audit')
    $text = if ($audit.Success) { $text.Insert($audit.Index, $insert + $eol) } else { $text.TrimEnd() + $eol + $eol + $insert }
    Set-SzaFileDoText -Path $Path -Content $text -Replace
}

$now = [DateTimeOffset]::Now
$stamp = $now.ToString('o')

if ($Action -ceq 'Watch') {
    if (-not $ResultFile) { Stop-Report 2 '-Action Watch needs -ResultFile' }
    Update-PqNight { param($doc) $doc.watch[$Project] = $ResultFile }
    Stop-Report 0 "watching $Project ($ResultFile)"
}

if ($Action -ceq 'Start') {
    Update-PqNight {
        param($doc)
        $row = $doc.rows[$Project] ?? @{}
        $row['state'] = 'started'
        $row['at'] = $stamp
        $doc.rows[$Project] = $row
    }
    Stop-Report 0 "$Project started"
}

$failures = @()
if ($Verdict -ceq 'red') {
    if (-not $Check -or $Check -cnotmatch '^[a-z0-9][a-z0-9_-]*$') { Stop-Report 2 'a red verdict needs -Check <kebab-case name>' }
    $source = if ($FailureFile) { $FailureFile } else { $LogFile }
    if (-not $source -or -not (Test-SzaFileDoPath -Path $source -PathType Leaf -DotNet)) { Stop-Report 2 'a red verdict needs an existing -FailureFile or -LogFile' }
    $failures = @(if ($FailureFile) { Get-SzaFileDoTextLines -Path $FailureFile | ForEach-Object Trim | Where-Object { $_ } | Sort-Object -CaseSensitive -Unique }
        else { Get-ErrorLines $LogFile })
    if (-not $failures.Count) { Stop-Report 2 "no failing item in $source" }
    if (-not $ProjectRoot) {
        $repos = (Find-PqRegisteredRepo -ProjectRoot $PSScriptRoot).registry.repos
        $ProjectRoot = [string](@($repos | Where-Object { [string]$_.key -ceq $Project }) | Select-Object -First 1).path
    }
    if (-not $ProjectRoot -or -not (Test-SzaFileDoPath -Path $ProjectRoot -PathType Container)) { Stop-Report 2 "no project folder for '$Project'" }
}

# The verdict is stored before any ticket work, so a failed filing still shows the red night.
$previous = @{}
Update-PqNight {
    param($doc)
    $row = $doc.rows[$Project] ?? @{}
    foreach ($k in @($row.Keys)) { $previous[$k] = $row[$k] }
    $row['state'] = $Verdict
    $row['at'] = $stamp
    if ($Verdict -ceq 'red') { if (-not $row['redSince']) { $row['redSince'] = $stamp } }
    elseif ($Verdict -ceq 'green') {
        foreach ($k in 'redSince', 'ticket', 'failures') { $row.Remove($k) }
        $row['lastGreenAt'] = $stamp
    }
    $doc.rows[$Project] = $row
}
if ($Verdict -cne 'red') { Stop-Report 0 "$Project $Verdict" }

$tickets = @(Get-CheckTicket $ProjectRoot $Check)
$closed = @('Implemented', 'Verified', 'Archived')
$open = @($tickets | Where-Object { $_.status -cnotin $closed }) | Select-Object -Last 1
$last = $tickets | Select-Object -Last 1
$at = $now.ToString('yyyy-MM-dd HH:mm')
$fence = '```'

$reopened = $false
if (-not $open -and $last) {
    $candidate = $tickets | Where-Object { $_.id -ceq $previous['ticket'] -and $_.status -cne 'Archived' } | Select-Object -Last 1
    if (-not $candidate -and $last.status -ceq 'Implemented') {
        # Older runners did not record green runs. Only a later green proves recovery.
        $green = ConvertTo-PqNightTime $previous['lastGreenAt']
        $updated = ConvertTo-PqNightTime $last.updated
        if (-not $green -or -not $updated -or $green -le $updated) { $candidate = $last }
    }
    if ($candidate) {
        . (Join-Path $PSScriptRoot 'lib/picker.ps1')
        $id = [string]$candidate.id
        $note = "Night check '$Check' still red ($at): $($failures.Count) failing"
        $result = Invoke-PqRepoChild -RepoPath $ProjectRoot -Script $UpdateScript -Arguments @(
            '-Id', $id, '-Status', 'Broken', '-StatusNote', $note
        ) -ExtraEnv @{ SZA_PASS_LEASE = $null }
        if ($result.timedOut -or $result.code -ne 0) {
            Stop-Report 1 "could not reopen $id (exit $($result.code)): $($result.stderr) $($result.stdout)"
        }
        # The catalog moves the spec on reopen. Only the refreshed row knows its path.
        $open = Get-CheckTicket $ProjectRoot $Check | Where-Object { $_.id -ceq $id -and $_.status -ceq 'Broken' } | Select-Object -Last 1
        if (-not $open) { Stop-Report 1 "$id missing or not Broken after update" }
        $reopened = $true
    }
}

if ($open) {
    $ticket = [string]$open.id
    $before = @(if ([string]$previous['ticket'] -ceq $ticket) { $previous['failures'] })
    $new = @($failures | Where-Object { $_ -cnotin $before })
    $gone = @($before | Where-Object { $_ -cnotin $failures })
    if ($reopened -or $new.Count -or $gone.Count) {
        $reason = if ($reopened) { 'still red - reopened' } else { 'the failing list changed' }
        $spec = Join-Path $ProjectRoot ([string]$open.file)
        if (-not (Test-SzaFileDoPath -Path $spec -PathType Leaf -DotNet)) { Stop-Report 1 "$ticket is open but its spec file is missing: $spec" }
        Add-TicketNote $spec (@("### Night run ${at}: $reason", '', "New: $($new.Count), gone: $($gone.Count). Failing now ($($failures.Count)):", '', $fence) + $failures + @($fence))
        $said = "$ticket updated"
    }
    else { $said = "$ticket is open, same failing list" }
}
else {
    $names = @($tickets | ForEach-Object { [string]$_.name })
    $slug = $Check
    for ($n = 2; $names -ccontains $slug; $n++) { $slug = "$Check-$n" }
    $body = @("The nightly check '$Check' is red ($at).")
    if ($last) { $body += "Regression of $($last.id), which is $($last.status): the check is still red." }
    $body += @('', "Failing ($($failures.Count)):", '', $fence) + $failures + @($fence)
    $textFile = [IO.Path]::GetTempFileName()
    $previousSource = $env:SZA_TICKET_SOURCE
    try {
        Set-SzaFileDoText -Path $textFile -Content ($body -join "`n") -Replace
        $env:SZA_TICKET_SOURCE = 'robot'
        if (-not $DraftScript) { $DraftScript = Join-Path $PSScriptRoot 'spec-draft.ps1' }
        $output = @(& pwsh -NoProfile -File $DraftScript -Project $ProjectRoot -Slug $slug -TextFile $textFile -Priority $Priority -Complexity $Complexity 2>&1 | ForEach-Object { "$_" })
        $draftExit = $LASTEXITCODE
    }
    finally {
        $env:SZA_TICKET_SOURCE = $previousSource
        Remove-SzaFileDoItem -Path $textFile -Permanent -NoUndo -IgnoreErrors
    }
    $match = [regex]::Match(($output -join "`n"), '(?m)^drafted [^:\s]+:(\S+)')
    if (-not $match.Success) {
        $output | Out-Host
        Stop-Report 1 "the ticket was not filed (spec-draft exit $draftExit)"
    }
    $ticket = $match.Groups[1].Value
    $said = "$ticket filed as $slug"
}

Update-PqNight {
    param($doc)
    $doc.rows[$Project]['ticket'] = $ticket
    $doc.rows[$Project]['failures'] = $failures
}
Stop-Report 0 "$Project red - $said"