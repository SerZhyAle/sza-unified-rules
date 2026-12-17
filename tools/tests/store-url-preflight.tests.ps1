$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Store-Url-Preflight.ps1"
$script:codes = @{}
$script:buildType = 'workflow'
function Get-UrlStatus([string]$Url, [int]$Timeout) { if ($script:codes.ContainsKey($Url)) { return $script:codes[$Url] }; return 200 }
function Get-PagesBuildType([string]$Repo) { return $script:buildType }
function Check([string]$Name, [string[]]$Urls, [int]$ExpectedRows, [int]$ExpectedFailures, [string]$Repo = '') {
    $checks = Invoke-StoreUrlPreflight $Urls $Repo 'workflow' 5
    $failed = @($checks | Where-Object { -not $_.ok })
    if ($checks.Count -ne $ExpectedRows -or $failed.Count -ne $ExpectedFailures) {
        throw "$Name failed: expected $ExpectedRows rows / $ExpectedFailures failures, got $($checks.Count) / $($failed.Count)"
    }
}
$site = 'https://example.test/', 'https://example.test/privacy.html', 'https://example.test/support.html'
Check 'all 200' $site 3 0
Check 'duplicates probed once' ($site + $site[0]) 3 0
Check 'one quoted list' @($site -join ' ') 3 0
$script:codes[$site[1]] = 404
Check 'privacy 404' $site 3 1
$script:codes[$site[2]] = 0
Check 'support unreachable' $site 3 2
$script:codes = @{}
Check 'unsubstituted token' @('https://example.test/REPLACE_ME', '__PRIVACY_URL__') 2 2
Check 'no url' @() 1 1
Check 'pages workflow' $site 4 0 'Pub/Site'
$script:buildType = 'legacy'
Check 'pages legacy' $site 4 1 'Pub/Site'
$script:buildType = $null
Check 'pages unreadable' $site 4 1 'Pub/Site'

# The script entry itself: parameters survive the dot-sourced sibling; no network is touched.
$entry = Join-Path $PSScriptRoot '../Store-Url-Preflight.ps1'
$out = & pwsh -NoProfile -File $entry -Json -TimeoutSec 5 '__A__' 'not-a-url'
if ($LASTEXITCODE -ne 1) { throw "entry exit failed: $LASTEXITCODE" }
$answer = $out | ConvertFrom-Json
if ($answer.verdict -ne 'FAIL' -or @($answer.checks).Count -ne 2) { throw "entry json failed: $out" }
Write-Output 'store-url-preflight tests: PASS'
