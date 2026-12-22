#requires -Version 7.0
# CANONR-0674: "is this function loaded" from the function drive. Get-Command on a name that is not loaded makes
# PowerShell search every installed module folder (about 1.3 s); it stays for applications and cmdlets only.
function Test-SzaFunction([string] $Name) { return [bool]($Name -and (Test-Path -LiteralPath "Function:\$Name")) }
