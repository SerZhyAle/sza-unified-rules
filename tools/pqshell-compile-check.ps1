#Requires -Version 7.0
<#
.SYNOPSIS
    Compile-only check of the PQShell apps (CANONR-1177, commands.compileCheck of this repository).
.DESCRIPTION
    Calls Roslyn (csc.dll / vbc.dll of the installed SDK) directly against the reference packs and the
    packages already on disk. No restore, no network, nothing written into bin/ or obj/; all output goes
    to temp/pqshell-compile-check/. An app whose inputs (sources, project file, references, this script)
    are unchanged since its last green run is skipped. -Force compiles anyway.
    Exit 0: every checked app compiles. Otherwise the compiler errors name file and line.
#>
[CmdletBinding()]
param(
    [ValidateSet('all', 'modern', 'legacy', 'tickets')][string]$App = 'all',
    [switch]$Force
)
$ErrorActionPreference = 'Stop'

$repo = $PSScriptRoot
while (-not (Test-Path -LiteralPath (Join-Path $repo '.sza-profile.json'))) {
    $repo = Split-Path -Parent $repo
    if (-not $repo) { throw 'no .sza-profile.json above the script' }
}
$gui = Join-Path $repo 'tools/harness/portfolio/gui'
$work = Join-Path $repo 'temp/pqshell-compile-check'
$nugetRoot = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { Join-Path $HOME '.nuget/packages' }

function Get-RefDir([string]$Pack, [int]$Major) {
    $roots = @("$env:ProgramFiles/dotnet/packs/$Pack", "$nugetRoot/$($Pack.ToLowerInvariant())")
    $hit = $roots | Where-Object { Test-Path -LiteralPath $_ } |
        ForEach-Object { Get-ChildItem -LiteralPath $_ -Directory -Filter "$Major.*" } |
        Sort-Object { [version]($_.Name -replace '-.*') } -Descending | Select-Object -First 1
    if (-not $hit) { throw "no $Pack $Major.x reference pack" }
    Join-Path $hit.FullName "ref/net$Major.0"
}

function Get-PackageDll([string]$Id, [string]$Version, [int]$Major) {
    $dir = "$nugetRoot/$($Id.ToLowerInvariant())/$Version/lib"
    if (-not (Test-Path -LiteralPath $dir)) { throw "package $Id $Version is not in $nugetRoot (build once to restore it)" }
    $tfm = Get-ChildItem -LiteralPath $dir -Directory |
        Where-Object { $_.Name -match '^net(\d+)\.' -and [int]$Matches[1] -le $Major } |
        Sort-Object { [int]($_.Name -replace '^net(\d+)\..*', '$1') } -Descending | Select-Object -First 1
    if (-not $tfm) { throw "no lib folder for $Id $Version in $nugetRoot" }
    (Get-ChildItem -LiteralPath $tfm.FullName -Filter *.dll).FullName
}

function Get-InputStamp([string[]]$Files, [string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $all = [System.Text.StringBuilder]::new($Text)
    foreach ($f in $Files) {
        [void]$all.Append("`n$f ").Append([Convert]::ToHexString($sha.ComputeHash([IO.File]::ReadAllBytes($f))))
    }
    [Convert]::ToHexString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($all.ToString())))
}

function Invoke-AppCheck([string]$Name) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    if ($Name -eq 'modern') { $major = 10; $root = Join-Path $gui 'modern'; $proj = Join-Path $root 'PQShell.Modern.csproj'; $ext = '*.cs' }
    elseif ($Name -eq 'tickets') { $major = 10; $root = Join-Path $gui 'tickets'; $proj = Join-Path $root 'PQShell.Tickets.csproj'; $ext = '*.cs' }
    else { $major = 8; $root = Join-Path $gui 'src'; $proj = Join-Path $root 'PQShell.vbproj'; $ext = '*.vb' }
    $projXml = [xml](Get-Content -LiteralPath $proj -Raw)

    # The desktop pack overrides a few assemblies of the base pack; keep the last copy of each name.
    $byName = [ordered]@{}
    # The console app is built against the base pack only.
    $packs = @('Microsoft.NETCore.App.Ref')
    if ($Name -ne 'tickets') { $packs += 'Microsoft.WindowsDesktop.App.Ref' }
    foreach ($pack in $packs) {
        foreach ($r in Get-ChildItem -LiteralPath (Get-RefDir $pack $major) -Filter *.dll) { $byName[$r.Name] = $r.FullName }
    }
    foreach ($p in $projXml.SelectNodes('//PackageReference')) {
        foreach ($d in Get-PackageDll $p.Include $p.Version $major) { $byName[(Split-Path -Leaf $d)] = $d }
    }

    $sources = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter $ext |
        Where-Object { $_.FullName.Substring($root.Length) -notmatch '^[\\/](bin|obj|tmp|packages)[\\/]' } |
        ForEach-Object FullName | Sort-Object)

    $sdk = (Get-ChildItem "$env:ProgramFiles/dotnet/sdk" -Directory |
        Sort-Object { [version]($_.Name -replace '-.*') } -Descending | Select-Object -First 1).FullName

    $stampFile = Join-Path $work "$Name.stamp"
    $stamp = Get-InputStamp -Files (@($proj, $PSCommandPath) + $sources) -Text "$sdk`n$($byName.Values -join "`n")"
    if (-not $Force -and (Test-Path -LiteralPath $stampFile) -and (Get-Content -LiteralPath $stampFile -Raw).Trim() -eq $stamp) {
        Write-Host "compile-check $Name`: unchanged since the last green run, skipped"
        return 0
    }

    # Per process, so that concurrent passes do not write the same files.
    $out = Join-Path $work "$Name-$PID"
    New-Item -ItemType Directory -Force $out | Out-Null
    try {
        $rsp = [System.Collections.Generic.List[string]]::new()
        foreach ($a in '/nologo', '/noconfig', '/nostdlib+', $(if ($Name -eq 'tickets') { '/target:exe' } else { '/target:winexe' }), "/out:`"$out/check.dll`"") { $rsp.Add($a) }
        foreach ($r in $byName.Values) { $rsp.Add("/reference:`"$r`"") }
        if ($Name -eq 'modern') {
            $rsp.Add('/nullable:enable'); $rsp.Add('/langversion:latest'); $rsp.Add('/main:PQShell.Modern.Program')
            $rsp.Add('/warnaserror+:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998')
            $rsp.Add('/nowarn:1701,1702')
            $rsp.Add('/define:TRACE;RELEASE;NET;NET10_0;NET10_0_OR_GREATER;NETCOREAPP;WINDOWS')
            $compiler = "$sdk/Roslyn/bincore/csc.dll"
        }
        elseif ($Name -eq 'tickets') {
            $rsp.Add('/nullable:enable'); $rsp.Add('/langversion:latest')
            $rsp.Add('/warnaserror+:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998')
            $rsp.Add('/nowarn:1701,1702')
            $rsp.Add('/define:TRACE;RELEASE;NET;NET10_0;NET10_0_OR_GREATER;NETCOREAPP;WINDOWS')
            $compiler = "$sdk/Roslyn/bincore/csc.dll"
        }
        else {
            $rsp.Add('/optionexplicit+'); $rsp.Add('/optionstrict+'); $rsp.Add('/optioninfer+'); $rsp.Add('/rootnamespace:PQShell')
            $rsp.Add('/define:_MYTYPE=\"WindowsFormsWithCustomSubMain\",CONFIG=\"Release\",PLATFORM=\"AnyCPU\",TRACE=-1,NET=-1,NET8_0=-1,WINDOWS=-1')
            foreach ($i in $projXml.SelectNodes('//Import')) { $rsp.Add("/imports:$($i.Include)") }
            foreach ($i in 'Microsoft.VisualBasic', 'System.Collections', 'System.Data', 'System.Diagnostics', 'System.Linq', 'System.Xml.Linq') { $rsp.Add("/imports:$i") }
            $rsp.Add("/vbruntime:`"$($byName['Microsoft.VisualBasic.dll'])`"")
            $compiler = "$sdk/Roslyn/bincore/vbc.dll"
        }
        foreach ($s in $sources) { $rsp.Add("`"$s`"") }
        $rspFile = Join-Path $out 'compile.rsp'
        Set-Content -LiteralPath $rspFile -Value $rsp

        $log = & dotnet $compiler "@$rspFile" 2>&1
        $code = $LASTEXITCODE
        $errors = @($log | Where-Object { "$_" -match '(?<![\w])error [A-Z]{2}\d+' })
        $warnings = @($log | Where-Object { "$_" -match '(?<![\w])warning [A-Z]{2}\d+' })
        $errors | Select-Object -First 30 | ForEach-Object { Write-Host "$_" }
        if ($code -ne 0 -and -not $errors) { $log | Select-Object -First 30 | ForEach-Object { Write-Host "$_" } }
        Write-Host "compile-check $Name`: $($sources.Count) files, $($errors.Count) error(s), $($warnings.Count) warning(s), exit $code, $([math]::Round($sw.Elapsed.TotalSeconds, 2)) s"
        if ($code -eq 0) { Set-Content -LiteralPath $stampFile -Value $stamp }
        else { Remove-Item -LiteralPath $stampFile -ErrorAction SilentlyContinue }
        return $code
    }
    finally {
        Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$apps = if ($App -eq 'all') { 'modern', 'legacy', 'tickets' } else { $App }
$failed = 0
foreach ($name in $apps) {
    if ((Invoke-AppCheck $name) -ne 0) { $failed = 1 }
}
exit $failed
