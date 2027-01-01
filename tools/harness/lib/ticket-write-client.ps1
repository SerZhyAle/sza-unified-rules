# The caller's side of the writing actions of pqtickets: `update` (CANONR-1544), `insert` and `capture` (CANONR-1547).
# Dot-sourced by spec_catalog/update.ps1, insert.ps1 and capture-draft.ps1.
# Get-SzaProgramUpdate and Get-SzaProgramNew give the program's answer, or $null - and then the script runs its own code, as it always did:
# the write mode of the project is `files` (nothing is asked), the program does not answer, the change is one it does
# not cover, or anything at all fails on the way. One exception: a change the program took and never answered is
# reported as such (exit 1) when a second run could not tell it from a failure.

# SZA_TICKET_PROGRAM_TRACE names a file that gets one line per asked change: who made it. For the parity suites.
function Add-SzaProgramTrace([string]$Text) {
    if ($env:SZA_TICKET_PROGRAM_TRACE) { [IO.File]::AppendAllText($env:SZA_TICKET_PROGRAM_TRACE, $Text + "`n") }
}

# One request for the project at -Root, or $null. A run the program itself started asks only for a project whose write
# queue its chain does not hold (SZA_TICKET_LANES): a request for a held one would wait for itself.
function Get-SzaProgramRun {
    param([Parameter(Mandatory)][string]$Harness, [string]$Root, [Parameter(Mandatory)][hashtable]$Change,
        [ValidateSet('update', 'insert', 'capture')][string]$Action = 'update')
    $held = @()
    if ($env:SZA_TICKET_IN_PROGRAM -eq '1') {
        $held = @("$env:SZA_TICKET_LANES" -split ';' | Where-Object { $_ })
        if ($held.Count -eq 0) { return $null }
    }
    if ($env:SZA_TICKET_ENGINE -eq 'off') { return $null }
    $portfolio = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($portfolio)) { $portfolio = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza/portfolio' }
    $modeFile = [IO.Path]::Combine($portfolio, 'tickets', 'mode.json')
    if (-not [IO.File]::Exists($modeFile)) { return $null }
    $modes = [IO.File]::ReadAllText($modeFile)
    if ($modes -notmatch '"write"\s*:\s*"program"') { return $null }

    . (Join-Path $PSScriptRoot 'ticket-engine.ps1')
    $foreign = [bool]$Root
    if (-not $foreign) { $Root = Get-SzaProjectRoot }
    # This process holds the catalog lock of that project (Enter-CatalogLock): the program would wait for it in vain.
    if ([int][AppDomain]::CurrentDomain.GetData('SzaCatalogLock:' + [IO.Path]::GetFullPath($Root).TrimEnd('\', '/').ToLowerInvariant()) -gt 0) { return $null }
    $key = Get-SzaTicketProjectKey $Root
    if (-not $key -or $held -ccontains $key) { return $null }
    $own = ($modes | ConvertFrom-Json).projects.PSObject.Properties[$key]
    if ($null -eq $own -or $own.Value.write -cne 'program') { return $null }

    $variables = @{}
    foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[[string]$entry.Key] = [string]$entry.Value }
    # CANONR-1565: a script called by another one (close-and-log.ps1) stays a nested command there: no timing row of its own.
    $variables['SZA_TICKET_TIMING_DEPTH'] = if ($foreign) { '0' } else { "$([int][AppDomain]::CurrentDomain.GetData('SzaCommandTimingDepth'))" }
    # Another project's run starts from its own root and profile, as a process started for it does.
    if ($foreign) { $variables['SZA_PROJECT_ROOT'] = $Root; [void]$variables.Remove('SZA_PROFILE_PATH') }
    $request = @{ project = $key; root = $Root; harness = $Harness; params = $Change; env = $variables }
    if ($Action -ne 'update' -or $Change.ContainsKey('WriterScript')) {
        # A new ticket or a named writer may name files (-TextFile, -BatchFile, -Attach): a relative path means here what it means to the caller.
        $request.cwd = (Get-Location).ProviderPath
        $request.processCwd = [Environment]::CurrentDirectory
    }
    $answer = Invoke-SzaTicketEngine -Action $Action -TimeoutMs 600000 -Arguments $request
    Close-SzaTicketEngine
    if ($null -eq $answer) {
        $what = (@($Change['WriterScript'], $Change['Id'], $Change['Name'], $Change['Slug']) | Where-Object { $_ }) -join ' '
        Add-SzaTicketFallback "$Action ${key} ${what}: $($script:SzaTicketFault)"
        # A plain status or field change may be made twice. A new ticket, a close, a tick or a guarded change may not: the
        # second run would refuse what the first one did and call it a failure.
        $again = $Change['BlockCheck'] -or ($Action -eq 'update' -and -not $Change['WriterScript'] -and -not $Change['ExpectedStatus'])
        if ($script:SzaTicketTaken -and -not $again) {
            Add-SzaProgramTrace 'lost answer'
            $text = "The ticket program took this change ($Action $what) and its answer was lost: $($script:SzaTicketFault). " +
                'The change may be made already. Look at the ledger first and ask again only when it is not there.'
            return [pscustomobject]@{ supported = $true; exit = 1; output = @([pscustomobject]@{ s = 'error'; t = $text }) }
        }
        Add-SzaProgramTrace 'fallback no-answer'
        return $null
    }
    if (-not $answer.supported) { Add-SzaProgramTrace "fallback $($answer.reason)"; return $null }
    Add-SzaProgramTrace 'program'
    return $answer
}

# The bound parameters of a script as the program takes them: no -Help, switches as booleans.
function ConvertTo-SzaProgramChange([Collections.IDictionary]$Bound, [string[]]$Without = @()) {
    $change = @{}
    foreach ($name in $Bound.Keys) {
        if ($name -eq 'Help' -or $Without -contains $name) { continue }
        $value = $Bound[$name]
        $change[$name] = if ($value -is [switch]) { [bool]$value } else { $value }
    }
    return $change
}

function Get-SzaProgramUpdate {
    param([Parameter(Mandatory)][string]$Harness, [Parameter(Mandatory)][Collections.IDictionary]$Bound)
    return Get-SzaProgramRun -Harness $Harness -Change (ConvertTo-SzaProgramChange $Bound)
}

# CANONR-1565: a named writer script of spec_catalog, run by the `update` action in the warm process. -Name is the
# script's file name without .ps1; the program's host holds the list of the names it runs.
function Get-SzaProgramScript {
    param([Parameter(Mandatory)][string]$Harness, [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][Collections.IDictionary]$Bound)
    $change = ConvertTo-SzaProgramChange $Bound ([Management.Automation.PSCmdlet]::CommonParameters)
    $change['WriterScript'] = $Name
    return Get-SzaProgramRun -Harness $Harness -Change $change
}

# CANONR-1547: a new ticket. `insert` runs insert.ps1, `capture` runs capture-draft.ps1. A preview or a prompt stays
# with the caller. -ProjectRoot is left out: the caller has already resolved it into the root that is sent.
function Get-SzaProgramNew {
    param([Parameter(Mandatory)][string]$Harness, [Parameter(Mandatory)][ValidateSet('insert', 'capture')][string]$Action,
        [Parameter(Mandatory)][Collections.IDictionary]$Bound)
    if ($Bound.ContainsKey('WhatIf') -or $Bound.ContainsKey('Confirm')) { return $null }
    $without = @('ProjectRoot') + [Management.Automation.PSCmdlet]::CommonParameters
    return Get-SzaProgramRun -Harness $Harness -Change (ConvertTo-SzaProgramChange $Bound $without) -Action $Action
}

# CANONR-1546: `block-links.ps1 -Check` of another project in the program's warm process of that project. Its printed
# lines, or $null - and then the caller starts the script, as before.
function Get-SzaProgramBlockCheck {
    param([Parameter(Mandatory)][string]$Harness, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Id,
        [string]$Was = '', [switch]$DryRun)
    $answer = Get-SzaProgramRun -Harness $Harness -Root $Root -Change @{ BlockCheck = $true; Id = $Id; Was = $Was; DryRun = [bool]$DryRun }
    if ($null -eq $answer) { return $null }
    return (@($answer.output | ForEach-Object { [string]$_.t }) -join "`n")
}

# The lines of the run in the program, on the streams they were written to.
function Write-SzaProgramAnswer($Answer) {
    foreach ($line in @($Answer.output)) {
        switch ($line.s) {
            'out' { Write-Output ([string]$line.t) }
            'warn' { Write-Warning ([string]$line.t) }
            'error' { Write-Error ([string]$line.t) -ErrorAction Continue }
            default {
                if ($line.c) { Write-Host ([string]$line.t) -ForegroundColor ([ConsoleColor]$line.c) }
                else { Write-Host ([string]$line.t) }
            }
        }
    }
}
