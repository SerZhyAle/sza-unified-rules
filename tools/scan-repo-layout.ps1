#requires -Version 7.0
<#
.SYNOPSIS
    Scan registered portfolio repositories against REPO-LAYOUT 0.13 (SZA-LAY07, SZA-LAY08, temp/, secrets).

.DESCRIPTION
    Reads portfolio repos.json (or a single -RepoRoot) offline, runs tools/check-compliance.ps1
    -Only SZA-LAY07,SZA-LAY08 -Json against each repository, counts top-level temp/ entries, checks
    repo-local .secrets/ vs $HOME/.sza/secrets/<key>, and outputs a conformance scan report for
    owner review before per-repository migration tickets are filed (CANONR-0452).

    Exit codes:
      0 - scan completed
      2 - registry or compliance script not found
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [string]$RegistryPath = '',
    [switch]$Markdown,
    [switch]$Json,
    [switch]$IncludeSandboxes
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$complianceScript = Join-Path $PSScriptRoot 'check-compliance.ps1'
if (-not (Test-SzaFileDoPath -Path $complianceScript -PathType Leaf)) {
    Write-Error "scan-repo-layout: missing $complianceScript" -ErrorAction Continue
    exit 2
}

$secretsRoot = if ($env:SZA_SECRETS_ROOT) { $env:SZA_SECRETS_ROOT } else { Join-Path $HOME '.sza/secrets' }
$targets = [System.Collections.Generic.List[object]]::new()

if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
    $resolved = (Resolve-SzaFileDoRealPath -Path $RepoRoot)
    $targets.Add([pscustomobject]@{
        key  = (Split-Path -Leaf $resolved)
        path = $resolved
        role = 'product'
    })
} else {
    if ([string]::IsNullOrWhiteSpace($RegistryPath)) {
        $portfolioRoot = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $HOME '.sza/portfolio' }
        $RegistryPath = Join-Path $portfolioRoot 'repos.json'
    }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf)) {
        Write-Error "scan-repo-layout: portfolio registry not found at $RegistryPath" -ErrorAction Continue
        exit 2
    }
    $reg = Get-SzaFileDoText -Path $RegistryPath -PreserveEol | ConvertFrom-Json
    foreach ($r in @($reg.repos)) {
        if (-not $IncludeSandboxes -and ([string]$r.key -like 'pq-sandbox*')) { continue }
        $targets.Add([pscustomobject]@{
            key  = [string]$r.key
            path = [string]$r.path
            role = if ($r.PSObject.Properties['role']) { [string]$r.role } else { 'product' }
        })
    }
}

$rows = [System.Collections.Generic.List[object]]::new()
$targetList = @($targets)
$dirAnswers = @(Test-SzaFileDoPaths -Path @(foreach ($t in $targetList) {
            $t.path
            Join-Path $t.path 'temp'
            Join-Path $t.path '.secrets'
            Join-Path $secretsRoot $t.key
        }) -PathType Container)
for ($ti = 0; $ti -lt $targetList.Count; $ti++) {
    $t = $targetList[$ti]
    if (-not $dirAnswers[4 * $ti]) {
        $rows.Add([ordered]@{
            key             = $t.key
            path            = $t.path
            role            = $t.role
            exists          = $false
            lay07Count      = 0
            lay07Buckets    = @()
            lay08Count      = 0
            lay08Paths      = @()
            tempItems       = 0
            hasLocalSecrets = $false
            hasVaultSecrets = $false
            exemptionNote   = 'missing directory'
        })
        continue
    }

    $rawJson = (& $complianceScript -RepoRoot $t.path -Only SZA-LAY07,SZA-LAY08 -Json | Out-String)
    if ($LASTEXITCODE -eq 2) {
        throw "scan-repo-layout: check-compliance failed (exit 2) on $($t.key) ($($t.path)): $rawJson"
    }
    $rep = if ($rawJson) { $rawJson | ConvertFrom-Json } else { $null }
    $findings = if ($rep -and $rep.findings) { @($rep.findings) } else { @() }
    $lay07 = @($findings | Where-Object { $_.id -eq 'SZA-LAY07' })
    $lay08 = @($findings | Where-Object { $_.id -eq 'SZA-LAY08' })

    $tempPath = Join-Path $t.path 'temp'
    $tempCount = if ($dirAnswers[4 * $ti + 1]) {
        @(Get-SzaFileDoChildItems -Path $tempPath -IncludeHidden).Count
    } else { 0 }

    $hasLocalSecrets = $dirAnswers[4 * $ti + 2]
    $hasVaultSecrets = $dirAnswers[4 * $ti + 3]

    $exNote = switch ($t.key) {
        'canon'       { 'canon-home role exempt for tools/, docs/contracts/, docs/releases/, docs/DOCUMENT_REGISTRY.jsonl' }
        'hub'         { 'candidate rare SZA-LAY08 exemption: pure-site hub serves at root' }
        'uak'         { 'kit/ stays tracked as product deliverable' }
        'internal-ip' { 'private/internal repo check (currently stamped role=product)' }
        default       { if ($t.role -eq 'internal') { 'internal role exempt' } else { '-' } }
    }

    $rows.Add([ordered]@{
        key             = $t.key
        path            = $t.path
        role            = $t.role
        exists          = $true
        lay07Count      = $lay07.Count
        lay07Buckets    = @($lay07 | ForEach-Object { [string]$_.path })
        lay08Count      = $lay08.Count
        lay08Paths      = @($lay08 | ForEach-Object { [string]$_.path })
        tempItems       = $tempCount
        hasLocalSecrets = $hasLocalSecrets
        hasVaultSecrets = $hasVaultSecrets
        exemptionNote   = $exNote
    })
}

if ($Json) {
    [ordered]@{
        generatedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
        secretsRoot = $secretsRoot
        repoCount   = $rows.Count
        repos       = @($rows)
    } | ConvertTo-Json -Depth 6
    exit 0
}

if ($Markdown) {
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Portfolio REPO-LAYOUT 0.13 Scan Report')
    $lines.Add('')
    $lines.Add("**Generated:** $((Get-Date).ToString('yyyy-MM-dd HH:mm')) | **Repos scanned:** $($rows.Count) | **Secrets vault root:** ``$secretsRoot``")
    $lines.Add('')
    $lines.Add('| Repo | Role | LAY07 (tracked local) | LAY08 (legacy structure) | temp/ root items | Secrets | Exemption / note |')
    $lines.Add('| --- | --- | --- | --- | --- | --- | --- |')
    foreach ($r in $rows) {
        $l7 = if ($r.lay07Count -gt 0) { "**$($r.lay07Count)**: " + (($r.lay07Buckets | ForEach-Object { "``$_``" }) -join ', ') } else { '0' }
        $l8 = if ($r.lay08Count -gt 0) { "**$($r.lay08Count)**: " + (($r.lay08Paths | ForEach-Object { "``$_``" }) -join ', ') } else { '0' }
        $sec = if ($r.hasLocalSecrets -and $r.hasVaultSecrets) { 'local + vault' } elseif ($r.hasLocalSecrets) { 'local `.secrets/`' } elseif ($r.hasVaultSecrets) { 'vault' } else { 'none' }
        $lines.Add("| ``$($r.key)`` | $($r.role) | $l7 | $l8 | $($r.tempItems) | $sec | $($r.exemptionNote) |")
    }
    $lines -join "`n"
    exit 0
}

foreach ($r in $rows) {
    Write-Host ("{0,-15} LAY07={1,-2} LAY08={2,-2} temp={3,-4} secrets={4}  {5}" -f $r.key, $r.lay07Count, $r.lay08Count, $r.tempItems, ($(if ($r.hasLocalSecrets) { 'local' } else { 'ok' })), ($r.lay08Paths -join ', '))
}
exit 0
