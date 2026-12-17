$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Winget-Preflight.ps1"
$root = Join-Path ([System.IO.Path]::GetTempPath()) ("winget-preflight-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$script:codes = @{}
$script:buildType = 'workflow'
function Get-UrlStatus([string]$Url, [int]$Timeout) { if ($script:codes.ContainsKey($Url)) { return $script:codes[$Url] }; return 200 }
function Get-PagesBuildType([string]$Repo) { return $script:buildType }
function Check([string]$Name, [int]$ExpectedFailures, [string]$Repo = '') {
    $checks = Invoke-WingetPreflight $root $Repo 'workflow' 5
    $failed = @($checks | Where-Object { -not $_.ok })
    if ($failed.Count -ne $ExpectedFailures) { throw "$Name failed: expected $ExpectedFailures failures, got $($failed.Count): $($failed.detail -join '; ')" }
}
try {
    Set-Content -LiteralPath (Join-Path $root 'Pkg.locale.en-US.yaml') -Value @(
        'PackageIdentifier: Pub.Pkg', 'PublisherUrl: https://example.test/', 'PrivacyUrl: https://example.test/privacy.html',
        'LicenseUrl: "https://example.test/license"', 'ReleaseNotesUrl: https://example.test/notes')
    Set-Content -LiteralPath (Join-Path $root 'Pkg.installer.yaml') -Value @('Installers:', '- Architecture: x64', '  InstallerUrl: https://example.test/a.zip')
    Set-Content -LiteralPath (Join-Path $root 'README.md') -Value 'PrivacyUrl: not-a-manifest'
    Check 'all 200' 0
    if ((Invoke-WingetPreflight $root '' 'workflow' 5).Count -ne 5) { throw 'url count failed' }
    $script:codes['https://example.test/privacy.html'] = 404
    Check 'privacy 404' 1
    $script:codes['https://example.test/a.zip'] = 0
    Check 'installer unreachable' 2
    $script:codes = @{}
    Add-Content -LiteralPath (Join-Path $root 'Pkg.locale.en-US.yaml') -Value 'PackageUrl: __URL__'
    Check 'unsubstituted token' 1
    Set-Content -LiteralPath (Join-Path $root 'Pkg.locale.en-US.yaml') -Value 'PrivacyUrl: https://example.test/privacy.html'
    Check 'pages workflow' 0 'Pub/Site'
    $script:buildType = 'legacy'
    Check 'pages legacy' 1 'Pub/Site'
    $script:buildType = $null
    Check 'pages unreadable' 1 'Pub/Site'
    $empty = Join-Path $root 'empty'; New-Item -ItemType Directory -Path $empty | Out-Null
    if (@(Invoke-WingetPreflight $empty '' 'workflow' 5 | Where-Object { -not $_.ok }).Count -ne 1) { throw 'no-url folder failed' }
    if (@(Invoke-WingetPreflight (Join-Path $root 'missing') '' 'workflow' 5 | Where-Object { -not $_.ok }).Count -ne 1) { throw 'missing folder failed' }
    Write-Output 'winget-preflight tests: PASS'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
