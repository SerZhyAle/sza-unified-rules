#requires -Version 7.0
<#
.SYNOPSIS
    The ticket store of pqtickets over small fixture ledgers (CANONR-1536).
.DESCRIPTION
    Compiles the app with Roslyn into temp/pqtickets-suite (kept while the sources are unchanged), then runs it
    against a scratch portfolio. Nothing outside temp/ is written.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "run-$PID"
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function Build-App {
    $sources = @([IO.Directory]::GetFiles($app, '*.cs')) + @([IO.Directory]::GetFiles("$app/data", '*.json')) | Sort-Object
    $text = ($sources | ForEach-Object { "$_ " + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_))) }) -join "`n"
    $stamp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 16)
    $out = Join-Path $build $stamp
    $dll = Join-Path $out 'pqtickets.dll'
    if ([IO.File]::Exists($dll)) { return $dll }
    [void][IO.Directory]::CreateDirectory($out)
    $dotnet = "$env:ProgramFiles/dotnet"
    $newest = { param($dir, $filter) [IO.Directory]::GetDirectories($dir, $filter) | Sort-Object { [version]((Split-Path -Leaf $_) -replace '-.*') } | Select-Object -Last 1 }
    $sdk = & $newest "$dotnet/sdk" '*'
    $refs = & $newest "$dotnet/packs/Microsoft.NETCore.App.Ref" '10.*'
    $rsp = @('/nologo', '/noconfig', '/nostdlib+', '/target:exe', '/nullable:enable', '/langversion:latest', '/nowarn:1701,1702', "/out:`"$out/part.dll`"")
    $rsp += [IO.Directory]::GetFiles("$refs/ref/net10.0", '*.dll') | ForEach-Object { "/reference:`"$_`"" }
    $rsp += $sources | ForEach-Object { if ($_.EndsWith('.json')) { "/resource:`"$_`",$(Split-Path -Leaf $_)" } else { "`"$_`"" } }
    [IO.File]::WriteAllLines("$out/compile.rsp", [string[]]$rsp)
    $log = & dotnet "$sdk/Roslyn/bincore/csc.dll" "@$out/compile.rsp" 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Select-Object -First 20 | Out-Host; throw 'compile failed' }
    [IO.File]::WriteAllText("$out/pqtickets.runtimeconfig.json", '{"runtimeOptions":{"tfm":"net10.0","framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}')
    [IO.File]::Move("$out/part.dll", $dll, $true)
    return $dll
}

function Invoke-Tickets {
    $script:out = (& dotnet $script:dll @args 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $script:code = $LASTEXITCODE
}

function Write-Text([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Get-Tree([string]$Root) {
    ([IO.Directory]::GetFiles($Root, '*', 'AllDirectories') | Sort-Object | ForEach-Object {
        $_ + ' ' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_)))
    }) -join "`n"
}

$saved = $env:SZA_PORTFOLIO_ROOT
try {
    $script:dll = Build-App
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $alpha = Join-Path $work 'alpha'
    $beta = Join-Path $work 'beta'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }, @{ key = 'beta'; path = $beta }) } | ConvertTo-Json -Depth 4)
    Write-Text "$alpha/.sza-profile.json" '{"grammar":{"ticketIdPattern":"^ALPHAX-\\d{4}$"}}'
    Write-Text "$beta/.sza-profile.json" '{"paths":{"specsDir":"work"}}'
    $first = '{"id":"ALPHAX-0001","name":"first","status":"Draft","priority":50,"file":"PLAN/ALPHAX-0001_first.md","formerIds":["S0007"],"oddField":{"a":[1,null]},"title":"Quote \" and \u0027 and ё"}'
    $second = '{"id":"ALPHAX-0002","name":"gone","status":"Approved","priority":"high","file":"PLAN/ALPHAX-0002_gone.md","updated":null}'
    $journal = "$alpha/PLAN/spec-catalog.jsonl"
    [void][IO.Directory]::CreateDirectory("$alpha/PLAN")
    [IO.File]::WriteAllText($journal, "$first`r`n`r`n$second`r`n", [Text.UTF8Encoding]::new($true))
    Write-Text "$alpha/PLAN/spec-catalog-burned-ids.jsonl" "{`"id`":`"S0009`",`"reason`":`"dropped`"}`n"
    Write-Text "$alpha/PLAN/ALPHAX-0001_first.md" "# first`n`n**Status:** Draft`n**Complexity:** 35 - small`n**Depends on:** ALPHAX-0002`n"
    Write-Text "$beta/work/spec-catalog.jsonl" "{`"id`":`"S0001`",`"name`":`"b`",`"status`":`"Draft`"}"
    $before = (Get-Tree $alpha) + (Get-Tree $beta)
    # A folder the registry took in stays in extra.json under its old key: it is loaded once, under the registry key (CANONR-1525).
    [void][IO.Directory]::CreateDirectory("$work/gamma")
    Write-Text "$portfolio/tickets/extra.json" (ConvertTo-Json @(@{ key = 'x-alpha'; path = $alpha.ToUpperInvariant().Replace('\', '/') + '/' }, @{ key = 'x-gamma'; path = "$work/gamma" }))

    Invoke-Tickets load
    Assert-That ($out -notmatch 'x-alpha' -and $out -match 'x-gamma: loaded, 0 rows') "a registered folder has one key: $out"
    Assert-That ($code -eq 0 -and $out -match 'alpha: loaded, 3 rows, 1 body lost' -and $out -match 'beta: loaded, 1 rows') "load: $out"
    Assert-That ($out -match 'unknown ledger fields kept \(1, reported once\): oddField') "unknown field reported: $out"
    Invoke-Tickets compare
    Assert-That ($code -eq 0 -and $out -match '0 differences') "compare: $out"
    Invoke-Tickets export --to "$work/export"
    foreach ($relative in 'PLAN/spec-catalog.jsonl', 'PLAN/spec-catalog-burned-ids.jsonl') {
        Assert-That ([Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes("$alpha/$relative"), [IO.File]::ReadAllBytes("$work/export/alpha/$relative"))) "export is byte-identical: $relative"
    }
    Invoke-Tickets export --to "$alpha/out"
    Assert-That ($code -eq 2) 'export into a project is refused'

    Invoke-Tickets find --project alpha --id S0007
    $hit = $out | ConvertFrom-Json
    Assert-That ($code -eq 0 -and $hit.alias -eq 'former' -and $hit.id -eq 'ALPHAX-0001' -and $hit.grade -eq 35) "former id: $out"
    Assert-That ($hit.attributes.oddField -eq '{"a":[1,null]}') 'unknown field kept'
    Assert-That (@($hit.links | Where-Object { $_.type -eq 'depends-on' -and $_.to -eq 'alpha:ALPHAX-0002' }).Count -eq 1) "link: $out"
    Invoke-Tickets find --project alpha --id S0009
    Assert-That ($code -eq 0 -and ($out | ConvertFrom-Json).alias -eq 'spent') "spent id: $out"
    Invoke-Tickets find --project alpha --id ALPHAX-0002
    Assert-That (($out | ConvertFrom-Json).bodyLost) "missing body marked: $out"
    Assert-That ($before -ceq ((Get-Tree $alpha) + (Get-Tree $beta))) 'the source files are unchanged'

    Invoke-Tickets load
    Assert-That ($out -match '0 changed' -and $out -notmatch 'unknown') "unchanged load does nothing: $out"

    # Same size and time: the load cannot see it, the comparison reads the content and names the ticket.
    $stamp = [IO.File]::GetLastWriteTimeUtc($journal)
    $bytes = [IO.File]::ReadAllBytes($journal)
    [IO.File]::WriteAllText($journal, "$($first.Replace('Draft', 'Drafx'))`r`n`r`n$second`r`n", [Text.UTF8Encoding]::new($true))
    [IO.File]::SetLastWriteTimeUtc($journal, $stamp)
    Invoke-Tickets compare
    Assert-That ($code -eq 1 -and $out -match 'alpha:ALPHAX-0001 row differs in value') "difference named: $out"
    # A file copied over another one: the old write time, a new creation time (CANONR-1550).
    [IO.File]::SetCreationTimeUtc($journal, [DateTime]::UtcNow.AddSeconds(2))
    Invoke-Tickets load
    Assert-That ($out -match 'alpha: loaded') "replaced file with the old write time is read again: $out"
    [IO.File]::WriteAllBytes($journal, $bytes)

    [IO.File]::WriteAllText($journal, "$($first.Replace('Draft', 'Approved'))`r`n`r`n$second`r`n", [Text.UTF8Encoding]::new($true))
    Invoke-Tickets load
    Assert-That ($out -match 'alpha: loaded' -and $out -match 'beta: unchanged') "changed file read again: $out"
    Invoke-Tickets find --project alpha --id ALPHAX-0001
    Assert-That (($out | ConvertFrom-Json).status -eq 'Approved') "new status: $out"

    $store = "$portfolio/tickets/store.db"
    [IO.File]::WriteAllText($store, ('not a database ' * 500))
    Invoke-Tickets load
    Assert-That ($code -eq 0 -and $out -match 'building again' -and $out -match 'alpha: loaded') "damaged store rebuilt: $out"
    Invoke-Tickets compare
    Assert-That ($code -eq 0) "compare after rebuild: $out"
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $saved
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}

if ($script:failed) { Write-Host "pqtickets-store: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-store: $($script:cases) cases passed" -ForegroundColor Green
exit 0
