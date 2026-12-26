<# CANONR-1185: the Start-PqLoop integration case of the rank cache suite, with cases 1-7 of
pq-rank-cache.tests.ps1. Case 8: cache wiring, Step 6 yield/invalidation, -OnlyTicket bypass, state-lock purity.
Same throwaway portfolio root and repository as that suite; takes -KeepScratch. #>
[CmdletBinding()]
param([switch]$KeepScratch)
& (Join-Path $PSScriptRoot 'pq-rank-cache.tests.ps1') -KeepScratch:$KeepScratch -Loop
exit $LASTEXITCODE
