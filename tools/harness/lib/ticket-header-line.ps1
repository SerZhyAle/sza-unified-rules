# The caller's side of a header line written into an existing ticket (CANONR-1568): `**Complexity:**` (rater.ps1),
# `**Stage:** after-release` (_release-prep.ps1) and the one-digit grade (grade-digit.ps1). Dot-source it.
# Invoke-SzaProgramHeaderLine asks the resident ticket program to run spec_catalog/header-line.ps1 and gives
# @{ lines = <its output> }, or $null - and then the caller writes by itself, as it always did.

. (Join-Path $PSScriptRoot 'ticket-write-client.ps1')

# The project a ticket file belongs to: the nearest folder above it with a profile or a repository, or ''.
function Get-SzaHeaderLineRoot([string]$Path) {
    $folder = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path))
    while ($folder) {
        foreach ($mark in '.sza-profile.json', '.git') {
            $candidate = [IO.Path]::Combine($folder, $mark)
            if ([IO.File]::Exists($candidate) -or [IO.Directory]::Exists($candidate)) { return $folder }
        }
        $folder = [IO.Path]::GetDirectoryName($folder)
    }
    return ''
}

function Invoke-SzaProgramHeaderLine {
    param([AllowEmptyString()][string]$Root, [Parameter(Mandatory)][hashtable]$Change)
    # An empty root would mean the caller's own project, which need not be the ticket's.
    if (-not $Root) { return $null }
    try {
        $Change['WriterScript'] = 'header-line'
        $answer = Get-SzaProgramRun -Harness ([IO.Path]::GetDirectoryName($PSScriptRoot)) -Root ([IO.Path]::GetFullPath($Root)) -Change $Change
        if ($null -eq $answer -or $answer.exit -ne 0) { return $null }
        return @{ lines = [string[]]@($answer.output | Where-Object { $_.s -eq 'out' } | ForEach-Object { [string]$_.t }) }
    }
    catch { return $null }
}

function Set-SzaTicketAgentLine {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Line,
        [string]$Root = ''
    )
    $full = [IO.Path]::GetFullPath($Path)
    if (-not $Root) { $Root = Get-SzaHeaderLineRoot $full }
    $asked = Invoke-SzaProgramHeaderLine -Root $Root -Change @{ Kind = 'Agent'; Path = $full; Line = $Line }
    if ($null -ne $asked -and $asked.lines.Count -eq 1) { return ($asked.lines[0] -ceq 'True') }

    $headerScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'spec_catalog\header-line.ps1'
    $out = & $headerScript -Kind Agent -Path $full -Line $Line
    $last = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) | Select-Object -Last 1
    return ($last -ceq 'True')
}
