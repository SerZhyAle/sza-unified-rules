<#
.SYNOPSIS
    The answers of today's picker, for `pqtickets next --compare`.
.DESCRIPTION
    Reads one repository path per input line and prints one JSON line for it: ok, message, ms, payload - what the
    dispatcher gets from Invoke-PqPicker -RankProjection. Reads only. Ends at the end of the input. The ticket program
    starts it with SZA_TICKET_ENGINE=off, so that the scripts answer and not the program itself.
.EXAMPLE
    'C:\work\my-repo' | pwsh -NoProfile -File picker-answers.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$in = [IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8)
$out = [IO.StreamWriter]::new([Console]::OpenStandardOutput(), $utf8)
$out.NewLine = "`n"
. (Join-Path $PSScriptRoot 'lib/picker.ps1')

while ($null -ne ($path = $in.ReadLine())) {
    if ($path.Trim().Length -eq 0) { continue }
    try {
        # Each line is a new question: nothing read for the one before may answer it.
        Reset-PqPreflightCache
        # Nothing but the answer may reach the output.
        $r = Invoke-PqPicker -RepoPath $path.Trim() -RankProjection 6>$null 3>$null
        $answer = [ordered]@{ ok = [bool]$r.ok; message = [string]$r.message; ms = $r.ms; payload = $r.payload }
    }
    catch { $answer = [ordered]@{ ok = $false; message = $_.Exception.Message; ms = 0; payload = $null } }
    $out.WriteLine(($answer | ConvertTo-Json -Compress -Depth 12))
    $out.Flush()
}
exit 0
