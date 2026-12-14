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

    if ($Note -cmatch '(?<![A-Za-z])(?:DO:\s*\S|Q:\s*[^?]*\?)') {
        return [pscustomobject]@{ matched = $true; signal = 'literal DO:/Q: token' }
    }

    $activeNote = $Note -replace '(?is)(?:^|[.;:\s])(?:after\s+(?:approval|merge|review|publication|it\s+is\s+sent)|once\s+approved|clears\s+when|unblocks?\s+(?:on|when)|resumes?\s+(?:on|when))\b.*$', ''
    if ([string]::IsNullOrWhiteSpace($activeNote)) { return $null }

    if (
        ($activeNote -match '(?i)\b(?:the\s+)?(?:owner|user)\s+(?:must|needs?\s+to|has\s+to|to)\s+(?:click|press|sign\s*-?\s*in|log\s*-?\s*in|authenticate|register|open|confirm|approve|allow|grant|export|close|run|start|connect|pair|create|enable|verify|submit|arrange)\b') -or
        ($activeNote -match '(?i)\bowner\s+(?:clicks?|presses?|signs?\s*-?\s*in|logs?\s*-?\s*in|console\s+click|sign-?in|login|walk\b|go\s+(?:for|to)\b|action\b|attended\s+(?:session|sitting))\b') -or
        ($activeNote -match '(?i)\b(?:awaiting|waiting\s+(?:for|on))\s+(?:the\s+)?owner(?:' + "'" + 's)?\s+(?:click|sign-?in|login|console|approval|go\b|decision|action|confirm|session|walk|consent|2fa|password|registration)\b')
    ) {
        return [pscustomobject]@{ matched = $true; signal = 'owner action' }
    }

    if (
        ($activeNote -match '(?i)\b(?:attended\s+(?:agent\s+)?(?:session|sitting)|signed-?in\s+(?:chrome|browser|session|avd|emulator))\b') -or
        ($activeNote -match '(?i)\b(?:sign\s*-?\s*in|log\s*-?\s*in)\s+(?:to|in|on|the|your)\s+(?:google|microsoft|samsung|meta|play\s+console|partner\s+center|edge|chrome|apple|store|console|account|test\s+google)\b') -or
        ($activeNote -match '(?i)\b(?:owner(?:' + "'" + 's)?|manual)\s+(?:console\s+)?(?:click|sign-?in|login|2fa|two-?factor|registration)\b')
    ) {
        return [pscustomobject]@{ matched = $true; signal = 'owner sign-in / attended session' }
    }

    return $null
}
