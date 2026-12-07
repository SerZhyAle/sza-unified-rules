# What a context-handoff marker claims, and whether the claim holds; and the pass ceiling that ends a pass.
#
# Dot-sourced by run-spec-queue.ps1, never invoked. Pure functions, no state, no I/O.
#
# WHY IT EXISTS. A child that finds its context large writes `<tempDir>/<id>/context-handoff.json` and ends,
# and the runner relaunches the ticket with a fresh context (spec-to-audit, "Context handoff"). The marker's
# `tokens` is the child's own figure and nothing measured it: a Codex child, which has no reading of its
# context, wrote `tokens: 0` at the end of every pass of one ticket on 2026-11-20 - five handoffs in six
# minutes, each ~50k tokens, each ending at a planning phase boundary with no source edited. The runner took
# every marker at its word, and a handoff is no idle run, so nothing took the ticket out of the loop but the
# cap of 6. A handoff is now a claim ("my context is large"), and it holds only with a figure at or above the
# minimum; a marker without one is an ordinary end of a pass and is judged as such (idle series, drop for
# this run).
#
# Compatible with PowerShell 5.1 and 7+, and safe under Set-StrictMode Latest.

# The least context a child may claim when it hands the ticket over. S4264 measured over 2026-10-08..15 that
# 37.4% of /spec-all requests ran above 300k tokens; 150k is half of that line - below it a fresh context
# saves little and costs a full re-read of the spec, the rules and the files.
$script:ContextHandoffMinTokens = 150000

function ConvertTo-HandoffTokens {
    <#
        The marker's `tokens` as a whole number, or $null when it is no figure. Accepts a JSON number or the
        shapes an agent writes by hand: "51,710", "51 710", "120k", "1.2m". Zero is a figure (a child that
        says it measured nothing); a negative number, text and an absent value are not.
    #>
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        if ($Value -lt 0) { return $null }
        return [long][Math]::Floor([double]$Value)
    }
    $text = ([string]$Value).Trim() -replace '[,\s_]', ''
    if ($text -notmatch '^(?<n>\d+(?:\.\d+)?)(?<u>[kKmM])?$') { return $null }
    $number = [double]::Parse($Matches['n'], [Globalization.CultureInfo]::InvariantCulture)
    $unit = $Matches['u']
    if ($unit -ieq 'k') { $number *= 1000 }
    elseif ($unit -ieq 'm') { $number *= 1000000 }
    return [long][Math]::Floor($number)
}

# THE PASS CEILING (TASK-FLOW 0.56 section 32, HARNESS-PROFILE 0.26 rule 17). A reached ceiling ends the pass: the
# launch is `ceiling-hit`, no handoff marker is written and nothing is relaunched. Until 0.56 the runner wrote a
# marker at the ceiling and relaunched the ticket with a fresh context up to six times - 69 of the 95 markers of
# 2026-11-27..12-06 came from the ceiling, and the 40 passes with more than one launch took 54.2 h and USD 273.88.
# The ceiling now measures the launches a child's own handoffs chain together, and its cost line follows the level.

# What the Claude Code CLI prints when --max-budget-usd stops it: the text form, then the JSON form's error and
# subtype (CLI 2.1.337, probed 2026-12-07). Read in the tail of the output only, beside a non-zero exit.
$script:CliBudgetStopPatterns = @('^Error: Exceeded USD budget', 'Reached maximum budget', '"subtype":"error_max_budget_usd"')
$script:CliBudgetTailLines = 40

function Get-PassCeilingPart {
    param($Object, [string] $Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Resolve-PassCeiling {
    <#
        The ceiling of one ticket as two plain numbers @{ minutes; usd }, or $null when the whole ceiling is off.
        -Ceiling is `runner.passCeiling` as the profile gives it; `usd` is one number or a map by level. -Level is the
        ticket's level at the launch (light, medium or hard); an empty or unknown one takes the map's `hard` value.
        A value that is absent, $null or 0 comes back as $null, which no measurement reaches.
    #>
    param($Ceiling, [string] $Level)
    if ($null -eq $Ceiling -or ($Ceiling -is [ValueType] -and $Ceiling -eq 0)) { return $null }
    $minutes = Get-PassCeilingPart $Ceiling 'minutes'
    $usd = Get-PassCeilingPart $Ceiling 'usd'
    if ($null -ne $usd -and $usd -isnot [ValueType]) {
        $key = if ($Level -cin @('light', 'medium', 'hard')) { $Level } else { 'hard' }
        $usd = Get-PassCeilingPart $usd $key
    }
    $minutes = if ($null -ne $minutes -and [double]$minutes -gt 0) { [double]$minutes } else { $null }
    $usd = if ($null -ne $usd -and [double]$usd -gt 0) { [double]$usd } else { $null }
    return [pscustomobject]@{ minutes = $minutes; usd = $usd }
}

function Test-PassCeiling {
    <# The threshold reached by this measurement, or no value while the pass may continue. #>
    param([double] $Minutes, $Usd, $Ceiling)
    if ($null -eq $Ceiling -or ($Ceiling -is [ValueType] -and $Ceiling -eq 0)) { return }
    $limit = Get-PassCeilingPart $Ceiling 'minutes'
    if ($null -ne $limit -and $limit -gt 0 -and $Minutes -ge $limit) { return 'minutes' }
    $limit = Get-PassCeilingPart $Ceiling 'usd'
    if ($null -ne $limit -and $limit -is [ValueType] -and $limit -gt 0 -and $null -ne $Usd -and $Usd -ge $limit) { return 'usd' }
}

function Get-PassCeilingSpend {
    <#
        What one ticket's handoff chain has spent, the launch in hand included (TASK-FLOW 0.56 item D). -Spent is the
        chain's record so far, @{ minutes; usd } or $null; -Minutes and -Usd are this launch's ($null when its cost is
        unknown). Minutes add up. A cost the runner cannot compute adds nothing, so `usd` is a lower bound, and $null
        while no launch of the chain has a known cost - an unknown cost is never read as reached.
    #>
    param($Spent, [double] $Minutes, $Usd)
    $spentMinutes = [double](Get-PassCeilingPart $Spent 'minutes')
    $spentUsd = Get-PassCeilingPart $Spent 'usd'
    $total = $null
    if ($null -ne $spentUsd) { $total = [double]$spentUsd }
    if ($null -ne $Usd) { $total = [double]$Usd + $(if ($null -ne $total) { $total } else { 0.0 }) }
    return [pscustomobject]@{ minutes = $spentMinutes + $Minutes; usd = $total }
}

function Get-PassCeilingBudget {
    <#
        What is left of the cost ceiling for the next launch of a chain, for the CLI's --max-budget-usd; $null when no
        cost ceiling applies. Never below one cent, so a chain at its line still passes a value the CLI accepts - the
        runner does not relaunch such a chain anyway.
    #>
    param($Ceiling, $Spent)
    $limit = Get-PassCeilingPart $Ceiling 'usd'
    if ($null -eq $limit -or $limit -isnot [ValueType] -or $limit -le 0) { return $null }
    $used = Get-PassCeilingPart $Spent 'usd'
    $left = [double]$limit - $(if ($null -ne $used) { [double]$used } else { 0.0 })
    return [Math]::Round([Math]::Max(0.01, $left), 2)
}

function Test-BudgetStop {
    <#
        Did the Claude Code CLI end the child at the budget the runner passed (TASK-FLOW 0.56 item E)? Only for a child
        given -Budget that exited non-zero: its output's tail carries the CLI's budget message, or the measured cost is
        at or above the budget. The tail alone, because a pass may well print those words while it works.
    #>
    param($Budget, $ExitCode, [string] $LogBody, $MeasuredUsd)
    if ($null -eq $Budget -or $null -eq $ExitCode -or [int]$ExitCode -eq 0) { return $false }
    if ($LogBody) {
        $lines = @($LogBody -split "\r?\n" | Where-Object { $_.Trim() })
        $tail = $lines | Select-Object -Last $script:CliBudgetTailLines
        foreach ($line in $tail) {
            foreach ($pattern in $script:CliBudgetStopPatterns) {
                if ($line.Trim() -match $pattern) { return $true }
            }
        }
    }
    return ($null -ne $MeasuredUsd -and [double]$MeasuredUsd -ge [double]$Budget)
}

function Test-ContextHandoffClaim {
    <#
        Does a marker deserve the relaunch? Valid only when its `tokens` is a figure at or above -MinTokens.
        Returns @{ Valid; Tokens; Reason } - Tokens is $null when there is no figure, Reason is empty when valid.
    #>
    param(
        $Handoff,
        [long] $MinTokens = $script:ContextHandoffMinTokens
    )
    $raw = $null
    if ($null -ne $Handoff) {
        $property = $Handoff.PSObject.Properties['tokens']
        if ($null -ne $property) { $raw = $property.Value }
    }
    $tokens = ConvertTo-HandoffTokens $raw
    if ($null -eq $tokens) {
        return [pscustomobject]@{ Valid = $false; Tokens = $null; Reason = 'the marker carries no token figure' }
    }
    if ($tokens -lt $MinTokens) {
        return [pscustomobject]@{ Valid = $false; Tokens = $tokens; Reason = ('{0} tokens is below the {1} a handoff needs' -f $tokens, $MinTokens) }
    }
    return [pscustomobject]@{ Valid = $true; Tokens = $tokens; Reason = '' }
}
