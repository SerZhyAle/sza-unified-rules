#requires -Version 7.0
<#
.SYNOPSIS
    Permission hook of the daily mail reading: lets one Gmail search with one fixed query through and refuses every other call.

.DESCRIPTION
    The owner allowed the unattended daily run to look for Reddit's reply letters and nothing else in the mailbox
    (CANONR-0432). The search tool itself accepts any query, so the limit stands here, before the call, and not in the
    prompt. tools/daily-console-lib.ps1 installs this script as a PreToolUse hook for all tools of that one run.

    Reads the hook event as JSON on stdin. Exit 0 - the call is the allowed search, or one of the two the CLI needs around it
    (loading that tool's definition, handing in the answer). Exit 2 - refused, the reason on stderr; an event that cannot be
    read is refused too.

.PARAMETER Tool
    Full name of the only tool that may run.

.PARAMETER Query
    The only query it may run with, compared as text.
#>
param(
    [string] $Tool = '',
    [string] $Query = ''
)

try {
    $hookEvent = [Console]::In.ReadToEnd() | ConvertFrom-Json -Depth 20
    $called = [string]$hookEvent.tool_name
    if (-not $Tool -or -not $Query) { throw 'the guard was started without its tool and query' }
    $asked = $hookEvent.tool_input
    # The CLI's own two: loading the definition of the allowed tool, and handing in the answer.
    if ($called -ceq 'StructuredOutput' -or ($called -ceq 'ToolSearch' -and [string]$asked.query -ceq "select:$Tool")) { exit 0 }
    if ($called -cne $Tool) { throw "this run may only call $Tool, not $called" }
    $names = @($asked.PSObject.Properties.Name)
    foreach ($n in $names) { if ($n -cnotin @('query', 'pageSize', 'view')) { throw "the parameter $n is not allowed" } }
    if ($names -cnotcontains 'query' -or [string]$asked.query -cne $Query) { throw "the only allowed query is: $Query" }
    exit 0
} catch {
    [Console]::Error.WriteLine("daily-mail-guard: refused - $($_.Exception.Message)")
    exit 2
}
