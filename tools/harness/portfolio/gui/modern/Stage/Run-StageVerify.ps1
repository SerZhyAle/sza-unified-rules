#requires -Version 7.0
<#
.SYNOPSIS
    Runs PQShellModern.exe --stage-verify Phase 1 and Phase 2 against a synthetic portfolio root.
.DESCRIPTION
    Prepares an isolated synthetic portfolio directory (registry.json, PORTFOLIO_QUEUE.md,
    worker-1.json, runs.jsonl, providers.json, ui-state.json) inside the working directory,
    launches Phase 1 (theme/module/dialog/F1 audit + column persistence mutation), then launches
    Phase 2 (fresh process restart verifying persisted column resize/reorder/hide).
    Exits non-zero if either phase fails.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ExePath,

    [ValidateSet(100, 125, 150, 175, 200)]
    [int]$Scale = 100,

    [string]$OutDir = '.\out'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$filedoCliLib = Join-Path $PSScriptRoot '..\..\..\..\lib\filedo-cli.ps1'
# native-guard: runs before the library is loaded (and standalone on stage VM)
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib }

function Test-SvPath {
    param([Parameter(Mandatory)][string]$Path, [string]$PathType = 'Any')
    if (Test-Path -LiteralPath 'Function:\Test-SzaFileDoPath') {
        return (Test-SzaFileDoPath -Path $Path -PathType $PathType)
    }
    return (Test-Path -LiteralPath $Path -PathType $PathType) # native-guard: standalone stage VM fallback without the library
}
function New-SvDir {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath 'Function:\New-SzaFileDoDirectory') {
        New-SzaFileDoDirectory -Path $Path -Permanent
        return
    }
    $null = [IO.Directory]::CreateDirectory($Path) # native-guard: standalone stage VM fallback without the library
}
function Remove-SvDir {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath 'Function:\Remove-SzaFileDoItem') {
        Remove-SzaFileDoItem -Path $Path -Permanent -NoUndo -IgnoreErrors
        return
    }
    Remove-Item -LiteralPath $Path -Recurse -Force # native-guard: standalone stage VM fallback without the library
}
function Write-SvText {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Content)
    if (Test-Path -LiteralPath 'Function:\Set-SzaFileDoText') {
        Set-SzaFileDoText -Path $Path -Content $Content -Replace
        return
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false)) # native-guard: standalone stage VM fallback without the library
}
function Read-SvText {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText') {
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return (Get-Content -LiteralPath $Path -Raw) # native-guard: standalone stage VM fallback without the library
}

$baseDir = (Get-Location).Path
$exeFull = if ([IO.Path]::IsPathRooted($ExePath)) { [IO.Path]::GetFullPath($ExePath) } else { [IO.Path]::GetFullPath((Join-Path $baseDir $ExePath)) }
if (-not (Test-SvPath -Path $exeFull -PathType Leaf)) {
    throw "Executable not found: $exeFull"
}

$outFull = if ([IO.Path]::IsPathRooted($OutDir)) { [IO.Path]::GetFullPath($OutDir) } else { [IO.Path]::GetFullPath((Join-Path $baseDir $OutDir)) }
New-SvDir -Path $outFull

$portfolioRoot = Join-Path $outFull 'stage-portfolio'
if (Test-SvPath -Path $portfolioRoot) {
    Remove-SvDir -Path $portfolioRoot
}
New-SvDir -Path $portfolioRoot

$registry = @'
{
  "queueOrder": "rank",
  "permissionMode": "default",
  "agentOrder": ["claude", "codex", "gemini"],
  "repos": [
    {
      "key": "alpha-app",
      "path": "C:\\SzaStage\\repos\\alpha-app",
      "enabled": true,
      "role": "product",
      "permissionMode": "default",
      "maxWorkers": 1,
      "concurrent": false,
      "hold": false,
      "rank": 10
    },
    {
      "key": "beta-tool",
      "path": "C:\\SzaStage\\repos\\beta-tool",
      "enabled": true,
      "role": "tool",
      "permissionMode": "default",
      "maxWorkers": 1,
      "concurrent": false,
      "hold": false,
      "rank": 20
    },
    {
      "key": "gamma-web",
      "path": "C:\\SzaStage\\repos\\gamma-web",
      "enabled": true,
      "role": "site",
      "permissionMode": "default",
      "maxWorkers": 1,
      "concurrent": false,
      "hold": true,
      "rank": 30
    }
  ],
  "agents": [
    {
      "name": "claude",
      "provider": "anthropic",
      "enabled": true,
      "maxParallel": 2,
      "ceiling": 100
    },
    {
      "name": "codex",
      "provider": "openai",
      "enabled": true,
      "maxParallel": 1,
      "ceiling": 60
    },
    {
      "name": "gemini",
      "provider": "google",
      "enabled": true,
      "maxParallel": 1,
      "ceiling": 100
    }
  ]
}
'@
Write-SvText -Path (Join-Path $portfolioRoot 'registry.json') -Content $registry

$queueMd = @'
1
alpha-app:ALP-0001 # pin
alpha-app:ALP-0002
beta-tool:BET-0010

hold
gamma-web:GAM-0005
'@
Write-SvText -Path (Join-Path $portfolioRoot 'PORTFOLIO_QUEUE.md') -Content $queueMd

$nowUtc = [DateTimeOffset]::UtcNow.AddMinutes(-4).ToString('O')
$workerJson = @"
{
  "pid": $PID,
  "startedAt": "$nowUtc",
  "repository": "alpha-app",
  "ticket": "ALP-0001",
  "title": "Sample stage verification worker",
  "agent": "claude",
  "model": "sonnet",
  "since": "$nowUtc",
  "seen": "$nowUtc"
}
"@
Write-SvText -Path (Join-Path $portfolioRoot 'worker-1.json') -Content $workerJson

$runsJsonl = @(
    '{"run":"r1","pass":"p1","repo":"alpha-app","id":"ALP-0000","agent":"claude","model":"sonnet","complexity":"30","statusBefore":"Draft","statusAfter":"Verified","moved":true,"outcome":"ok","finishedAt":"2026-12-25T10:00:00Z"}',
    '{"run":"r1","pass":"p2","repo":"beta-tool","id":"BET-0009","agent":"codex","model":"terra","complexity":"35","statusBefore":"In Progress","statusAfter":"Partial","moved":true,"outcome":"ceiling-hit","finishedAt":"2026-12-25T10:20:00Z"}',
    '{"run":"r1","pass":"p3","repo":"gamma-web","id":"GAM-0004","agent":"gemini","model":"neon","complexity":"25","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"limit-hit","finishedAt":"2026-12-25T10:40:00Z"}'
) -join "`n"
Write-SvText -Path (Join-Path $portfolioRoot 'runs.jsonl') -Content $runsJsonl

$providersJson = @'
{
  "providers": [
    { "name": "claude", "enabled": true, "ceiling": 100 },
    { "name": "codex", "enabled": true, "ceiling": 60 },
    { "name": "gemini", "enabled": true, "ceiling": 100 }
  ],
  "gradeScale": 100
}
'@
Write-SvText -Path (Join-Path $portfolioRoot 'providers.json') -Content $providersJson

$legacyUiState = @'
{
  "Theme": "Light",
  "AutoRefresh": true,
  "ConsoleHeight": 160,
  "ConsoleCollapsed": false,
  "WindowX": 100,
  "WindowY": 80,
  "WindowWidth": 1200,
  "WindowHeight": 760,
  "WindowMaximized": false
}
'@
Write-SvText -Path (Join-Path $portfolioRoot 'ui-state.json') -Content $legacyUiState

$savedRoot = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolioRoot

try {
    Write-Host "Running stage-verify Phase 1 (Scale=$Scale%)..." -ForegroundColor Cyan
    $p1 = Start-Process -FilePath $exeFull `
        -ArgumentList @('--stage-verify', $outFull, '--phase', '1', '--scale-tag', "$Scale") `
        -Wait -PassThru -NoNewWindow
    $p1Code = $p1.ExitCode
    Write-Host "Phase 1 exited with code $p1Code" -ForegroundColor $(if ($p1Code -eq 0) { 'Green' } else { 'Red' })

    $p1ReportPath = Join-Path $outFull "verify-phase1-s$Scale.json"
    if (Test-SvPath -Path $p1ReportPath) {
        $p1Obj = (Read-SvText -Path $p1ReportPath) | ConvertFrom-Json
        Write-Host ("Phase 1 summary: dpi={0}% passed={1} checks={2} layoutIssues={3} failures={4} unhandled={5} shots={6}" -f `
            $p1Obj.ActualDpiScaleX, $p1Obj.Passed, $p1Obj.Checks.Count, $p1Obj.LayoutIssues.Count, $p1Obj.Failures.Count, $p1Obj.UnhandledExceptions.Count, $p1Obj.Screenshots.Count)
    }

    Write-Host "Running stage-verify Phase 2 (restart, Scale=$Scale%)..." -ForegroundColor Cyan
    $p2 = Start-Process -FilePath $exeFull `
        -ArgumentList @('--stage-verify', $outFull, '--phase', '2', '--scale-tag', "$Scale") `
        -Wait -PassThru -NoNewWindow
    $p2Code = $p2.ExitCode
    Write-Host "Phase 2 exited with code $p2Code" -ForegroundColor $(if ($p2Code -eq 0) { 'Green' } else { 'Red' })

    $p2ReportPath = Join-Path $outFull "verify-phase2-s$Scale.json"
    if (Test-SvPath -Path $p2ReportPath) {
        $p2Obj = (Read-SvText -Path $p2ReportPath) | ConvertFrom-Json
        Write-Host ("Phase 2 summary: dpi={0}% passed={1} checks={2} failures={3} unhandled={4}" -f `
            $p2Obj.ActualDpiScaleX, $p2Obj.Passed, $p2Obj.Checks.Count, $p2Obj.Failures.Count, $p2Obj.UnhandledExceptions.Count)
    }

    if ($p1Code -ne 0 -or $p2Code -ne 0) {
        exit 1
    }
    exit 0
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
}
