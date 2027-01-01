#requires -Version 7.0
<#
.SYNOPSIS
    Shared detector for owner actions parked in BlockExternal (CANONR-0430).

.DESCRIPTION
    Dot-sourced helper for check-block-note.ps1 and portfolio/lib/doctor.ps1. Identifies
    BlockExternal status notes whose active wait is an owner action (console click, sign-in,
    attended session, literal DO:/Q: token) rather than an external party outside the portfolio.
    Trailing post-wait follow-up clauses ("after approval ...", "clears when ...") are ignored so
    legitimate external review waits with next-step reminders are not flagged.
#>

function Get-BlockExternalOwnerAction {
    param([AllowNull()][AllowEmptyString()][string]$Note = '')
    if ([string]::IsNullOrWhiteSpace($Note)) { return $null }

    # The wording is data: block-note-patterns.json.
    $words = ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'block-note-patterns.json')) | ConvertFrom-Json).externalOwnerAction

    if ($Note -cmatch $words.literalToken) {
        return [pscustomobject]@{ matched = $true; signal = 'literal DO:/Q: token' }
    }

    $activeNote = $Note -replace $words.trailingFollowUp, ''
    if ([string]::IsNullOrWhiteSpace($activeNote)) { return $null }

    if (@($words.ownerAction | Where-Object { $activeNote -match $_ }).Count -gt 0) {
        return [pscustomobject]@{ matched = $true; signal = 'owner action' }
    }

    if (@($words.ownerSession | Where-Object { $activeNote -match $_ }).Count -gt 0) {
        return [pscustomobject]@{ matched = $true; signal = 'owner sign-in / attended session' }
    }

    return $null
}
