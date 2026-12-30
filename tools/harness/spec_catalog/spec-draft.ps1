<#
.SYNOPSIS
    Forwarder to portfolio/spec-draft.ps1, for callers that look for it beside update.ps1.

.DESCRIPTION
    Passes every argument on unchanged and returns the same exit code. -Help prints the real script's help.
#>
$global:LASTEXITCODE = 0
& (Join-Path $PSScriptRoot '../portfolio/spec-draft.ps1') @args
exit $LASTEXITCODE
