#requires -Version 7.0
<#
.SYNOPSIS
    The panel's one ledger source over fixture ledgers, with and without the ticket program (CANONR-1541).
.DESCRIPTION
    Static part: only TicketLedgerSource and the named writers open a ticket ledger in gui/modern.
    Live part: compiles the source and its pipe client in-process, serves a scratch portfolio with pqtickets and
    checks that the rows are the file's rows, that a stopped program changes nothing and that a restarted one is
    picked up. The pipe name comes from the scratch root, so a live program is not touched.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modern = Join-Path $repo 'tools/harness/portfolio/gui/modern'
$app = Join-Path $repo 'tools/harness/portfolio/gui/tickets'
$build = Join-Path $repo 'temp/pqtickets-suite'
$work = Join-Path $build "source-$PID"
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

# --- static: who opens a ledger ------------------------------------------------------------------------------------
# A file that names a ledger may read it only through the source. The writer reads before update.ps1 changes the row.
$writers = @('Data/IPortfolioDataService.cs', 'InboxQuiz/InboxQuizDecisionService.cs')
$direct = '(?:File\.(?:Open\w*|ReadAll\w+|ReadLines)|new FileStream|new StreamReader|ReadShared\w*|ReadAllTextShared)\s*\(\s*(?:ledgerPath|journalPath|catalogPath|archivePath|resolvedJournal|journal|ledger)\b'
$offenders = foreach ($file in [IO.Directory]::GetFiles($modern, '*.cs', [IO.SearchOption]::AllDirectories)) {
    $relative = [IO.Path]::GetRelativePath($modern, $file).Replace('\', '/')
    if ($relative -match '^(bin|obj)/' -or $relative -in $writers) { continue }
    $number = 0
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        $number++
        if ($line -cmatch $direct -and $line -notmatch 'TicketLedgerSource\.|ReadShared(Text|Lines)OrEmpty') { "${relative}:$number" }
    }
}
Assert-That (@($offenders).Count -eq 0) "no direct ledger read: $($offenders -join ', ')"
foreach ($wrapper in 'FlowBoard/TicketFlowTimestampResolver.cs', 'InboxQuiz/InboxQuizScanner.cs') {
    $text = [IO.File]::ReadAllText((Join-Path $modern $wrapper))
    Assert-That ($text -match '(?s)static string ReadSharedTextOrEmpty\(string path\).{0,300}?TicketLedgerSource\.ReadText\(path\)') "$wrapper reads through the source"
}
Assert-That (-not (Get-ChildItem $modern -Recurse -Filter *.cs | Select-String -SimpleMatch '"specFile"')) 'the wrong key specFile is gone'

# --- live ----------------------------------------------------------------------------------------------------------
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

function Write-Text([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Start-Serve {
    $info = [Diagnostics.ProcessStartInfo]::new('dotnet')
    foreach ($a in $script:dll, 'serve') { $info.ArgumentList.Add($a) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    return [Diagnostics.Process]::Start($info)
}

function Stop-Serve { if ($script:server -and -not $script:server.HasExited) { $script:server.Kill(); [void]$script:server.WaitForExit(3000) } }

# What every reader does with the text: split into lines, trim, skip the empty ones.
function Get-Rows([string]$Text) { @($Text.TrimStart([char]0xFEFF) -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join "`n" }

function Read-Source { [PQShell.Modern.Data.TicketLedgerSource]::ReadText($journal) }

# True once the line about the program says it runs; the client waits some seconds after a failed try.
function Wait-Running {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 15) {
        if ([PQShell.Modern.Data.TicketLedgerSource]::DescribeProgram() -match '^Ticket program: running') { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

$savedRoot = $env:SZA_PORTFOLIO_ROOT
$savedEngine = $env:SZA_TICKET_ENGINE
$server = $null
try {
    $script:dll = Build-App
    $portfolio = Join-Path $work 'portfolio'
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_TICKET_ENGINE = $null
    $alpha = Join-Path $work 'alpha'
    Write-Text "$portfolio/repos.json" (@{ repos = @(@{ key = 'alpha'; path = $alpha }) } | ConvertTo-Json -Depth 4)
    $journal = Join-Path $alpha 'PLAN/spec-catalog.jsonl'
    $first = '{"id":"S0001","name":"first","title":"Ünïcode title","status":"Draft","file":"PLAN/S0001_first.md"}'
    Write-Text $journal "$first`r`n`r`n{`"id`":`"S0002`",`"name`":`"second`",`"status`":`"Approved`",`"extra`":[1,2]}`r`n"
    Write-Text "$alpha/PLAN/S0001_first.md" "# S0001`n"

    Add-Type -Path @('Data/IPortfolioDataService.cs', 'Data/PortfolioModels.cs', 'Data/TicketEngineClient.cs' | ForEach-Object { Join-Path $modern $_ }) -IgnoreWarnings -WarningAction SilentlyContinue
    $client = [PQShell.Modern.Data.TicketLedgerSource].Assembly.GetType('PQShell.Modern.Data.TicketEngineClient')
    $client.GetField('RetryAfter', [Reflection.BindingFlags]'NonPublic,Static').SetValue($null, [TimeSpan]::FromMilliseconds(100))
    [Runtime.CompilerServices.RuntimeHelpers]::RunModuleConstructor([PQShell.Modern.Data.TicketLedgerSource].Module.ModuleHandle)

    $without = Read-Source
    Assert-That ($without -ceq [IO.File]::ReadAllText($journal)) 'without the program the file is read as it is'

    $script:server = Start-Serve
    Assert-That (Wait-Running) 'the program answers'
    $with = Read-Source
    Assert-That ($with -cne $without -and $with -notmatch "`r") 'the rows came from the program'
    Assert-That ((Get-Rows $with) -ceq (Get-Rows $without)) 'the rows are the same with and without the program'

    Write-Text $journal "$first`n"
    Assert-That ((Get-Rows (Read-Source)) -ceq $first) 'a changed file is read again'

    Stop-Serve
    Write-Text $journal "$first`n$first`n"
    Assert-That ((Read-Source) -ceq "$first`n$first`n") 'a stopped program leaves the file read'
    Assert-That ([PQShell.Modern.Data.TicketLedgerSource]::DescribeProgram() -match 'not running') 'the line says the program is not running'

    $script:server = Start-Serve
    Assert-That (Wait-Running) 'a restarted program is picked up without a restart of the panel'
}
finally {
    Stop-Serve
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
    $env:SZA_TICKET_ENGINE = $savedEngine
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "pqshell-ticket-source: $($script:cases - $script:failed)/$($script:cases) passed"
exit ([int]($script:failed -gt 0))
