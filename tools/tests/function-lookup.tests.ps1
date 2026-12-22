#requires -Version 7.0
# CANONR-0674: the harness asks "is this function loaded" with Test-SzaFunction, never with Get-Command, which
# searches every installed module folder on a miss. Get-Command stays for applications, cmdlets and script files.
# Exit 0: no old form and the negative fixtures are refused. Exit 1: otherwise.
$ErrorActionPreference = 'Stop'
$harness = Join-Path $PSScriptRoot '..\harness'

function Get-Ast([string] $Text) { [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null) }

function Find-OldLookup($Ast, $Functions) {
    $calls = $Ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in @('Get-Command', 'gcm') }, $true)
    foreach ($c in $calls) {
        $words = @($c.CommandElements | Select-Object -Skip 1 | ForEach-Object {
                if ($_ -is [Management.Automation.Language.StringConstantExpressionAst]) { $_.Value }
            })
        if ($words -contains 'Function' -or @($words | Where-Object { $Functions.Contains($_) }).Count) {
            "$($c.Extent.StartLineNumber): $($c.Extent.Text)"
        }
    }
}

$files = @(Get-ChildItem $harness -Recurse -Filter *.ps1 -File)
$functions = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$asts = @{}
foreach ($f in $files) {
    $asts[$f.FullName] = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
    foreach ($d in $asts[$f.FullName].FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        [void]$functions.Add(($d.Name -replace '^(global|script):', ''))
    }
}

$failed = 0
foreach ($f in $files) {
    foreach ($hit in Find-OldLookup $asts[$f.FullName] $functions) {
        Write-Host "FAIL $([IO.Path]::GetRelativePath($harness, $f.FullName)):$hit - use Test-SzaFunction (lib/function-check.ps1)"
        $failed++
    }
}

foreach ($bad in 'if (Get-Command Get-PqPath -ErrorAction Ignore) { }', 'Get-Command -Name $n -CommandType Function') {
    if (-not @(Find-OldLookup (Get-Ast $bad) $functions).Count) { Write-Host "FAIL fixture not refused: $bad"; $failed++ }
}
foreach ($good in 'Get-Command git -CommandType Application', 'Get-Command ConvertFrom-Json') {
    if (@(Find-OldLookup (Get-Ast $good) $functions).Count) { Write-Host "FAIL fixture refused: $good"; $failed++ }
}

. (Join-Path $harness 'lib\function-check.ps1')
function Test-FixtureLoaded { }
if (-not (Test-SzaFunction Test-FixtureLoaded) -or (Test-SzaFunction Test-FixtureMissing) -or (Test-SzaFunction 'C:\x\adb.exe')) {
    Write-Host 'FAIL Test-SzaFunction answers wrong'; $failed++
}

if ($failed) { Write-Host "function-lookup: $failed failed"; exit 1 }
Write-Host "function-lookup: PASS over $($files.Count) scripts"
exit 0
