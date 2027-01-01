#requires -Version 7.0
<#
.SYNOPSIS
    Run one harness script for pqtickets: a call an agent made through FileDO (`draft`, `status`).

.DESCRIPTION
    Started by portfolio/gui/tickets/Relay.cs, not by hand. Reads {"script":"<path>","params":{..}} from the standard
    input to its end, runs the script in this process and prints one line: {"agentRun":1,"exit":<n>,"lines":[..]}.
    The parameters travel as JSON, so no quoting of a shell touches the words of a request.

.Exit codes
    0 the script ran; its own exit code stands in the line
    1 the request could not be read
#>
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
$request = [IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8).ReadToEnd() | ConvertFrom-Json -AsHashtable -DateKind String
$stdout = [Console]::Out
$console = [IO.StringWriter]::new()
$lines = [Collections.Generic.List[string]]::new()
$splat = $request.params
$code = 0
# A script judges a failure by the preference a fresh process has, as when an agent starts it.
$ErrorActionPreference = 'Continue'
$global:LASTEXITCODE = 0
try {
    [Console]::SetOut($console)
    & $request.script @splat *>&1 | ForEach-Object { $lines.AddRange([string[]]("$_" -split "`r?`n")) }
    $code = $global:LASTEXITCODE
}
catch [Management.Automation.ParameterBindingException] { $lines.Add($_.Exception.Message); $code = 2 }
catch { $lines.Add("$_"); $code = 1 }
finally { [Console]::SetOut($stdout) }
$lines.AddRange([string[]]($console.ToString() -split "`r?`n"))
$said = @($lines | ForEach-Object { ($_ -replace "`e\[[0-9;]*m", '').TrimEnd() } | Where-Object { $_ })
$stdout.WriteLine(([ordered]@{ agentRun = 1; exit = [int]$code; lines = $said } | ConvertTo-Json -Compress -Depth 3))
$stdout.Flush()
exit 0
