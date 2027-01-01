<#
.SYNOPSIS
  Select spec catalog records by id, status, free text, or minimum priority.
.NOTES
  -Query is the canonical free-text parameter shared by the catalog and registry
  query CLIs; -Name / -Text / -Search are accepted as aliases so older callers work.
  Exit codes: 0 ok (including zero matches - an empty result is a normal answer).
  A miss is not an error, so the exit code cannot tell hit from miss. With -Format json a miss
  prints the string '[]' - non-empty, so truthy - and a single hit prints one object, not an
  array. A caller (a cleanup check, "is S1234 gone?") parses the output and tests the count:
  `@(& select.ps1 -Id S1234 -Format json | ConvertFrom-Json).Count -eq 0`.
#>
[CmdletBinding()]
param(
    [string] $Id,
    [string] $Status,             # a word of the profile's grammar.statusVocabulary
    [Alias('Name','Text','Search')]
    [string] $Query,
    [int]    $MinPriority = -1,
    [switch] $IncludeArchived,
    [ValidateSet('table','json','tsv')]
    [string] $Format = 'table',
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

if ($PSBoundParameters.ContainsKey('Status')) {
    $refusal = Get-SzaStatusRefusal $Status
    if ($refusal) { Write-Error $refusal -ErrorAction Continue; exit 1 }
}

. (Join-Path $PSScriptRoot '_lib.ps1')
$cmdTimer = Start-SzaCommandTiming -Command 'select'
$exitCode = 0
try {
    Repair-PendingOverviewRefresh -Quiet -SkipPortfolio

    if ($Id) {
        if (-not (Test-SzaTicketId $Id)) { throw "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))." }
        # Single-id lookup always resolves across both journals (archive fallback),
        # so an archived ticket stays addressable without -IncludeArchived.
        $rec = Find-Record -Id $Id
        $records = if ($rec) { @($rec) } else { @() }
    } else {
        $records = Read-Catalog -IncludeArchived:$IncludeArchived
    }
    if ($Status) { $records = $records | Where-Object { $_.status -eq $Status } }
    if ($Query)  { $records = $records | Where-Object { $_.name -like $Query } }
    if ($MinPriority -ge 0) { $records = $records | Where-Object { [int]$_.priority -ge $MinPriority } }

    switch ($Format) {
        'json' {
            if (-not $records) { Write-Output '[]'; return }
            $records | ConvertTo-Json -Depth 5 -Compress
        }
        'tsv' {
            $headers = 'id','name','status','priority','tier','file','created','updated','days'
            Write-Output ($headers -join "`t")
            foreach ($r in $records) {
                $tier = if ($r.PSObject.Properties.Name -contains 'tier') { $r.tier } else { '' }
                $days = Get-DaysSinceUpdated -Updated $r.updated
                $row = @($r.id, $r.name, $r.status, $r.priority, $tier, $r.file, $r.created, $r.updated, $days)
                Write-Output ($row -join "`t")
            }
        }
        default {
            if (-not $records) { Write-Output '(no records)'; return }
            $records `
                | Select-Object id, name, status, priority, tier, file, created, updated, `
                    @{ Name = 'days'; Expression = { Get-DaysSinceUpdated -Updated $_.updated } } `
                | Format-Table -AutoSize
        }
    }
} catch {
    $exitCode = 1
    Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $exitCode
    throw
}
Complete-SzaCommandTiming -Timer $cmdTimer -ExitCode $exitCode
