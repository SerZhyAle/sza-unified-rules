[CmdletBinding()]
param(
    [string]$ManifestDir,
    [string]$PagesRepo,
    [string]$PagesBuildType = 'workflow',
    [int]$TimeoutSec = 20,
    [switch]$Json
)

# Read-only winget pre-submission preflight (CANONR-0526).
#
# Every `*Url:` value in the flat manifest folder (PublisherUrl, PackageUrl, LicenseUrl, PrivacyUrl,
# PublisherSupportUrl, ReleaseNotesUrl, InstallerUrl, ...) must answer HTTP 200 after redirects; the
# winget-pkgs URL validation rejects a submission for any dead one. A value still holding a template token
# (`__X__`, `REPLACE_`) fails as unsubstituted. With -PagesRepo <owner/name>, the GitHub Pages source of
# that repository must have the expected build_type (default `workflow`, for a site published by an
# Actions workflow): a legacy branch build next to a green workflow leaves the landing 404 unnoticed.
# Exit codes: 0 every check passed; 1 at least one check failed or could not be read. Nothing is written
# anywhere; requests are HEAD, falling back to GET only when the server refuses HEAD.

$filedoCliLib = Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1'
# native-guard: runs before the library is loaded
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib }
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any')
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
}

function Get-ManifestUrls([string]$Dir) {
    $rows = [System.Collections.Generic.List[object]]::new()
    $allFiles = if (Test-Path -LiteralPath 'function:Get-SzaFileDoChildFiles') {
        @(Get-SzaFileDoChildFiles -Path $Dir)
    } else {
        @(Get-ChildItem -LiteralPath $Dir -File)
    }
    foreach ($file in $allFiles | Where-Object { $_.Extension -in '.yaml', '.yml' }) {
        $lines = if (Test-Path -LiteralPath 'function:Get-SzaFileDoTextLines') { Get-SzaFileDoTextLines -Path $file.FullName } else { Get-Content -LiteralPath $file.FullName }
        foreach ($line in $lines) {
            if ($line -match '^\s*-?\s*([A-Za-z]*Url)\s*:\s*(\S.*?)\s*$') {
                $value = $Matches[2].Trim('"', "'")
                $rows.Add([pscustomobject]@{ file = $file.Name; field = $Matches[1]; url = $value })
            }
        }
    }
    return $rows
}

function Get-UrlStatus([string]$Url, [int]$Timeout) {
    if (Test-Path -LiteralPath 'function:Get-SzaFileDoUrlStatus') {
        return (Get-SzaFileDoUrlStatus -Url $Url -TimeoutSec $Timeout -MaxRedirects 10)
    }
    foreach ($method in 'Head', 'Get') {
        try {
            $response = Invoke-WebRequest -Uri $Url -Method $method -MaximumRedirection 10 -TimeoutSec $Timeout `
                -SkipHttpErrorCheck -ErrorAction Stop
            $code = [int]$response.StatusCode
            if ($method -eq 'Head' -and $code -in 403, 405, 501) { continue }
            return $code
        } catch {
            return 0
        }
    }
    return 0
}

function Get-PagesBuildType([string]$Repo) {
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return $null }
    $answer = & gh api "repos/$Repo/pages" --jq .build_type 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return ("$answer").Trim()
}

function Invoke-WingetPreflight {
    param([string]$Dir, [string]$Repo, [string]$BuildType, [int]$Timeout)
    $checks = [System.Collections.Generic.List[object]]::new()
    if (-not $Dir -or -not (Test-SzaFileDoPath -Path $Dir -PathType Container)) {
        $checks.Add([pscustomobject]@{ check = 'manifest'; target = "$Dir"; ok = $false; detail = 'manifest folder not found' })
    } else {
        $urls = @(Get-ManifestUrls $Dir)
        if ($urls.Count -eq 0) {
            $checks.Add([pscustomobject]@{ check = 'manifest'; target = $Dir; ok = $false; detail = 'no *Url field found' })
        }
        $seen = @{}
        foreach ($row in $urls) {
            $target = "$($row.file) $($row.field)"
            if ($row.url -match '__[A-Z0-9_]+__|REPLACE_' -or $row.url -notmatch '^https?://') {
                $checks.Add([pscustomobject]@{ check = 'url'; target = $target; ok = $false; detail = "unsubstituted or not http(s): $($row.url)" })
                continue
            }
            if (-not $seen.ContainsKey($row.url)) { $seen[$row.url] = Get-UrlStatus $row.url $Timeout }
            $code = $seen[$row.url]
            $checks.Add([pscustomobject]@{ check = 'url'; target = $target; ok = ($code -eq 200); detail = "HTTP $code $($row.url)" })
        }
    }
    if ($Repo) {
        $actual = Get-PagesBuildType $Repo
        $detail = if ($null -eq $actual) { 'Pages source unreadable (gh missing, no Pages site, or no access)' } else { "build_type $actual, expected $BuildType" }
        $checks.Add([pscustomobject]@{ check = 'pages'; target = $Repo; ok = ($actual -ceq $BuildType); detail = $detail })
    }
    return , $checks
}

if ($MyInvocation.InvocationName -ne '.') {
    $result = Invoke-WingetPreflight $ManifestDir $PagesRepo $PagesBuildType $TimeoutSec
    $failed = @($result | Where-Object { -not $_.ok })
    $verdict = if ($failed.Count -eq 0) { 'PASS' } else { 'FAIL' }
    if ($Json) {
        ConvertTo-Json ([ordered]@{ verdict = $verdict; checks = @($result) }) -Depth 4 -Compress | Write-Output
    } else {
        foreach ($c in $result) { Write-Output ("{0} {1} {2}: {3}" -f ($(if ($c.ok) { 'ok  ' } else { 'FAIL' })), $c.check, $c.target, $c.detail) }
        Write-Output "winget preflight: $verdict ($($failed.Count) failed of $($result.Count))"
    }
    exit ($(if ($failed.Count -eq 0) { 0 } else { 1 }))
}
