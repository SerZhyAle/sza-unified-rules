# CANONR-0838 (TASK-FLOW 0.86 section 61): 'Wait until: implemented|published' of a waiting ticket.
$ErrorActionPreference = 'Stop'
$harness = Join-Path $PSScriptRoot '..\harness'
$lib = Join-Path $harness 'portfolio\lib'
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'xrepo.ps1')

$box = Join-Path ([IO.Path]::GetTempPath()) ('wait-until-' + [guid]::NewGuid().ToString('N'))
$fails = 0
function Assert-That([bool]$Ok, [string]$Name) {
    if ($Ok) { Write-Host "PASS $Name" } else { Write-Host "FAIL $Name"; $script:fails++ }
}
function Write-Repo([string]$Key, [hashtable]$Row, [string]$Spec) {
    $root = Join-Path $box $Key
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'PLAN')
    [IO.File]::WriteAllText((Join-Path $root '.sza-profile.json'), '{}')
    $Row.file = "PLAN/$($Row.id)_x.md"
    [IO.File]::WriteAllText((Join-Path $root $Row.file), $Spec)
    $paths = Get-PqRepoPaths -RepoPath $root
    $null = New-Item -ItemType Directory -Force (Split-Path $paths.Ledger)
    [IO.File]::WriteAllText($paths.Ledger, (($Row | ConvertTo-Json -Compress -Depth 5) + "`n"))
    return [pscustomobject]@{ key = $Key; path = $root }
}
function Get-Held([string]$Line, [string]$Status, [object[]]$Shipments = @()) {
    Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue
    $wait = Write-Repo 'a' @{ id = 'S0001'; status = 'BlockByOtherTask' } "# w`n`nBlocker: b:S0002`n$Line`n"
    $row = @{ id = 'S0002'; status = $Status }
    if ($Shipments.Count) { $row.shipments = $Shipments }
    $block = Write-Repo 'b' $row "# b`n"
    $reg = [pscustomobject]@{ repos = @($wait, $block) }
    return $null -ne (Get-PqXrepoBlock -Registry $reg -RepoKey 'a' -TicketId 'S0001')
}

try {
    $shipped = @(@{ release = 1; version = '2612241200' })
    Assert-That (-not (Get-Held '' 'BlockNeedUserTest')) 'no line: BlockNeedUserTest releases'
    Assert-That (Get-Held '**Wait until:** implemented' 'BlockNeedUserTest') 'implemented: BlockNeedUserTest holds'
    Assert-That (-not (Get-Held '**Wait until:** implemented' 'Implemented')) 'implemented: Implemented releases'
    Assert-That (Get-Held 'Wait until: published' 'Verified') 'published: Verified without shipment holds'
    Assert-That (-not (Get-Held 'Wait until: published' 'BlockNeedUserTest' $shipped)) 'published: a shipment releases'
    Assert-That (-not (Get-Held 'Wait until: published' 'Archived')) 'published: Archived releases'
}
finally { Remove-Item $box -Recurse -Force -ErrorAction SilentlyContinue }
if ($fails) { exit 1 }
exit 0
