[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments)]
    [string[]]$Url,
    [string]$PagesRepo,
    [string]$PagesBuildType = 'workflow',
    [int]$TimeoutSec = 20,
    [switch]$Json
)

# Read-only pre-submission probe of the store-facing URLs of any channel (CANONR-0527).
#
# Pass every URL the submission shows to users or reviewers (privacy policy, support, homepage), as the
# listing or console holds it: each must answer HTTP 200 after redirects. -PagesRepo <owner/name> also
# requires that repository's GitHub Pages build_type (default `workflow`). winget manifest folders have
# their own reader, Winget-Preflight.ps1, whose status and Pages probes are reused here.
# Exit codes: 0 every check passed; 1 at least one check failed, could not be read, or no URL was given.
# Nothing is written anywhere.

# Dot-sourcing binds the sibling's param() in this scope and would reset the same-named values above.
$own = @{ PagesRepo = $PagesRepo; PagesBuildType = $PagesBuildType; TimeoutSec = $TimeoutSec; Json = $Json }
. (Join-Path $PSScriptRoot 'Winget-Preflight.ps1')
foreach ($name in $own.Keys) { Set-Variable -Name $name -Value $own[$name] }

function Invoke-StoreUrlPreflight {
    param([string[]]$Urls, [string]$Repo, [string]$BuildType, [int]$Timeout)
    $checks = [System.Collections.Generic.List[object]]::new()
    $list = @($Urls | Where-Object { $_ } | ForEach-Object { $_ -split '\s+' } | Where-Object { $_ } | Select-Object -Unique)
    if ($list.Count -eq 0) {
        $checks.Add([pscustomobject]@{ check = 'url'; target = '(none)'; ok = $false; detail = 'no URL given' })
    }
    foreach ($item in $list) {
        if ($item -match '__[A-Z0-9_]+__|REPLACE_' -or $item -notmatch '^https?://') {
            $checks.Add([pscustomobject]@{ check = 'url'; target = $item; ok = $false; detail = 'unsubstituted or not http(s)' })
            continue
        }
        $code = Get-UrlStatus $item $Timeout
        $checks.Add([pscustomobject]@{ check = 'url'; target = $item; ok = ($code -eq 200); detail = "HTTP $code" })
    }
    if ($Repo) {
        $actual = Get-PagesBuildType $Repo
        $detail = if ($null -eq $actual) { 'Pages source unreadable (gh missing, no Pages site, or no access)' } else { "build_type $actual, expected $BuildType" }
        $checks.Add([pscustomobject]@{ check = 'pages'; target = $Repo; ok = ($actual -ceq $BuildType); detail = $detail })
    }
    return , $checks
}

if ($MyInvocation.InvocationName -ne '.') {
    $result = Invoke-StoreUrlPreflight $Url $PagesRepo $PagesBuildType $TimeoutSec
    $failed = @($result | Where-Object { -not $_.ok })
    $verdict = if ($failed.Count -eq 0) { 'PASS' } else { 'FAIL' }
    if ($Json) {
        ConvertTo-Json ([ordered]@{ verdict = $verdict; checks = @($result) }) -Depth 4 -Compress | Write-Output
    } else {
        foreach ($c in $result) { Write-Output ("{0} {1} {2}: {3}" -f ($(if ($c.ok) { 'ok  ' } else { 'FAIL' })), $c.check, $c.target, $c.detail) }
        Write-Output "store url preflight: $verdict ($($failed.Count) failed of $($result.Count))"
    }
    exit ($(if ($failed.Count -eq 0) { 0 } else { 1 }))
}
