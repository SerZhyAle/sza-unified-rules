# skip-cache.ps1 - Persistent skip cache for /spec-next between sessions
#
# Problem this solves:
#   /spec-next session 1 skips S0240 (tier-5 epic), S0242 (owner gate), S0245 (vr child).
#   Session 2 starts at 12:55, top-3 candidates are still S0240/S0242/S0245.
#   Without a persistent cache, the same skip questions get asked every session.
#
# Storage: temp/spec-next-skip-cache.json
# Schema (one record per skipped Sxxxx):
#   {
#     "S0240": { "reason": "tier-5-epic", "skipped_at": "2026-05-18T13:24:00", "expires": "2026-05-25T13:24:00" },
#     "S0242": { "reason": "owner-gate",  "skipped_at": "...", "expires": "..." }
#   }
#
# Default TTL: 7 days. Expired entries are pruned on read.
# Manual reset: -Reset clears the file.
#
# Usage:
#   skip-cache.ps1 -Action add    -Id Sxxxx -Reason "tier-5-epic" [-Ttl 7]
#   skip-cache.ps1 -Action remove -Id Sxxxx
#   skip-cache.ps1 -Action list                                # prints active skips as JSON
#   skip-cache.ps1 -Action check  -Id Sxxxx                   # exit 0 if active skip, 1 otherwise (also prints reason)
#   skip-cache.ps1 -Action reset                              # clear all entries
#
# Exit codes (S1070):
#   0 - action done (for -Action check: an active skip exists).
#   1 - substantive answer "no" (-Action check: no active skip for this id).
#   2 - bad arguments: -Id missing or malformed, -Reason missing for 'add'.
#       Distinct from 1 on purpose - a typo'd id must not read as "not skipped".

[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory = $true, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('add', 'remove', 'list', 'check', 'reset')]
    [string]$Action,

    [Parameter(Position = 1)][string]$Id,
    [Parameter(Position = 2)][string]$Reason = '',
    [Parameter(Position = 3)][int]$Ttl = 7,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoFileTime)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$ErrorActionPreference = 'Stop'

$root = (Get-SzaProjectRoot)
$tempDir = (Get-SzaPath 'tempDir')
if (-not (Test-SzaFileDoPath -Path $tempDir)) {
    New-SzaFileDoDirectory -Path $tempDir -Permanent
}
$cachePath = (Get-SzaPath 'skipCache')

function Read-Cache {
    if (-not (Test-SzaFileDoPath -Path $cachePath)) {
        return @{}
    }
    try {
        $raw = Get-SzaFileDoText -Path $cachePath
        if (-not $raw -or $raw.Trim() -eq '') { return @{} }
        $parsed = $raw | ConvertFrom-Json
        $hash = @{}
        foreach ($prop in $parsed.PSObject.Properties) {
            $hash[$prop.Name] = $prop.Value
        }
        return $hash
    }
    catch {
        Write-Warning "Cache file malformed, treating as empty: $_"
        return @{}
    }
}

function Write-Cache([hashtable]$cache) {
    if ($cache.Count -eq 0) {
        # Write empty object so subsequent reads parse cleanly.
        Set-SzaFileDoText -Path $cachePath -Content ('{}' + [Environment]::NewLine) -Replace
        return
    }
    $obj = [PSCustomObject]@{}
    foreach ($key in ($cache.Keys | Sort-Object)) {
        Add-Member -InputObject $obj -MemberType NoteProperty -Name $key -Value $cache[$key]
    }
    $json = $obj | ConvertTo-Json -Depth 5
    Set-SzaFileDoText -Path $cachePath -Content ($json + [Environment]::NewLine) -Replace
}

function Prune-Expired([hashtable]$cache) {
    $now = Get-Date
    $live = @{}
    foreach ($key in $cache.Keys) {
        $entry = $cache[$key]
        if (-not $entry.expires) { $live[$key] = $entry; continue }
        try {
            $exp = [DateTime]::Parse($entry.expires)
            if ($exp -gt $now) { $live[$key] = $entry }
        }
        catch {
            # Bad expiry → keep, conservative
            $live[$key] = $entry
        }
    }
    return $live
}

if ($Action -ne 'list' -and $Action -ne 'reset') {
    if (-not $Id) {
        Write-Error "-Id is required for action '$Action'" -ErrorAction Continue
        exit 2
    }
    if (-not (Test-SzaTicketId $Id)) {
        Write-Error "Invalid -Id '$Id' (must match $(Get-SzaTicketIdDisplay))" -ErrorAction Continue
        exit 2
    }
}

$cache = Read-Cache
$readCount = $cache.Count
$cache = Prune-Expired $cache
# list and check are reads: they persist the prune only when it removed an entry, so a read-only caller
# (spec-next-preflight.ps1, the portfolio picker) never creates or rewrites the cache file.
$pruned = $cache.Count -ne $readCount

switch ($Action) {
    'add' {
        if (-not $Reason) {
            Write-Error "-Reason is required for action 'add'" -ErrorAction Continue
            exit 2
        }
        $now = Get-Date
        $expires = $now.AddDays($Ttl)
        $cache[$Id] = [PSCustomObject]@{
            reason     = $Reason
            skipped_at = $now.ToString('s')
            expires    = $expires.ToString('s')
        }
        Write-Cache $cache
        Write-Host "skip-cache: added $Id (reason=$Reason, ttl=${Ttl}d)" -ForegroundColor DarkGray
    }
    'remove' {
        if ($cache.ContainsKey($Id)) {
            $cache.Remove($Id) | Out-Null
            Write-Cache $cache
            Write-Host "skip-cache: removed $Id" -ForegroundColor DarkGray
        }
        else {
            Write-Host "skip-cache: $Id not in cache" -ForegroundColor DarkGray
        }
    }
    'list' {
        # Always emit JSON for machine consumption.
        if ($pruned) { Write-Cache $cache }  # prune side effect persists
        if ($cache.Count -eq 0) { Write-Output '{}'; exit 0 }
        $obj = [PSCustomObject]@{}
        foreach ($key in ($cache.Keys | Sort-Object)) {
            Add-Member -InputObject $obj -MemberType NoteProperty -Name $key -Value $cache[$key]
        }
        $obj | ConvertTo-Json -Depth 5 -Compress
    }
    'check' {
        if ($pruned) { Write-Cache $cache }
        if ($cache.ContainsKey($Id)) {
            $entry = $cache[$Id]
            Write-Output "$Id|$($entry.reason)|$($entry.expires)"
            exit 0
        }
        exit 1
    }
    'reset' {
        Write-Cache @{}
        Write-Host "skip-cache: reset (0 entries)" -ForegroundColor DarkGray
    }
}

exit 0
