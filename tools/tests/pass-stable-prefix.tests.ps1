#requires -Version 7.0
<#
    CANONR-1264: two managed Claude passes on tickets of different grade, launched by batch/run-spec-queue.ps1, carry
    the same --append-system-prompt value and the --exclude-dynamic-system-prompt-sections flag once; each
    preamble.txt names its grade and ceiling. The flag's help-text condition and the off switch are pure cases of
    self-escalation-lane.tests.ps1. Builds a throwaway repository and compiles a fake claude.exe with Windows
    PowerShell (a .cmd launcher would let cmd reparse the pipes of the prompts). Exit 0 on success, 1 on any failure.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$project = Join-Path ([IO.Path]::GetTempPath()) ('pass-stable-prefix-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($project)
$utf8 = [Text.UTF8Encoding]::new($false)
$saved = @{}
foreach ($name in 'SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PQ_STABLE_PREFIX', 'SZA_PQ_ROUTE_MAX', 'SZA_PQ_AGENT_CEILING', 'SZA_PQ_TICKET_GRADE', 'SZA_PQ_AGENT') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
$env:SZA_PROJECT_ROOT = $project
# One lane for both tickets, as pq names it; without it the runner derives the ceiling from each ticket's grade band.
$env:SZA_PQ_ROUTE_MAX = '100'
$flag = '--exclude-dynamic-system-prompt-sections'

$script:failed = 0
function Assert-True([bool]$Condition, [string]$Case) {
    if (-not $Condition) { $script:failed++; Write-Host "FAIL $Case" -ForegroundColor Red }
    else { Write-Host "PASS $Case" }
}

try {
    & pwsh -NoProfile -File (Join-Path $harness 'scaffold/init-task-flow.ps1') -Root $project | Out-Null
    [IO.File]::WriteAllText((Join-Path $project '.sza-canon.json'), '{"canon":{"version":"2026.11.11.1","coreDigest":"sha256:fixture","model":"reference"},"overlay":[],"ledgerShape":"none","role":"canon-home"}', $utf8)

    # children.log: one line per launch - the preamble text, then every argument, each base64 and space separated.
    $source = @"
using System; using System.IO; using System.Text;
class P { static int Main(string[] a) {
    if (a.Length > 0 && a[0] == "--help") { Console.WriteLine("--session-id --append-system-prompt $flag"); return 0; }
    var line = new StringBuilder(Convert.ToBase64String(File.ReadAllBytes(Environment.GetEnvironmentVariable("SZA_PASS_PREAMBLE"))));
    foreach (var s in a) line.Append(' ').Append(Convert.ToBase64String(Encoding.UTF8.GetBytes(s)));
    File.AppendAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "children.log"), line + "\n");
    return 0; } }
"@
    [IO.File]::WriteAllText((Join-Path $project 'fake.cs'), $source, $utf8)
    $exe = Join-Path $project 'claude.exe'
    & powershell.exe -NoProfile -Command "Add-Type -Path '$(Join-Path $project 'fake.cs')' -OutputAssembly '$exe' -OutputType ConsoleApplication"
    Assert-True (Test-Path -LiteralPath $exe) 'the fake claude.exe was compiled'

    $profilePath = Join-Path $project '.sza-profile.json'
    $doc = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json -AsHashtable
    $doc.runner = @{ command = $exe; argsTemplate = @('-p', '{prompt}'); promptTemplate = '/sza:spec-to-audit {id}'; headlessMatch = '\s-p\s' }
    $doc.locks = @{ agentProcessNames = @('pwsh.exe', 'pwsh') }
    [IO.File]::WriteAllText($profilePath, ($doc | ConvertTo-Json -Depth 8), $utf8)

    $ids = foreach ($grade in '20', '60') {
        & pwsh -NoProfile -File (Join-Path $harness 'spec_catalog/capture-draft.ps1') -Slug "task-$grade" -Text "words $grade" -Complexity "$grade - fixture" | Out-Null
        (Get-Content -LiteralPath (Join-Path $project 'PLAN/spec-catalog.jsonl') | Select-Object -Last 1 | ConvertFrom-Json).id
    }
    $runnerLog = & pwsh -NoProfile -File (Join-Path $harness 'batch/run-spec-queue.ps1') -RepoRoot $project -Ids ($ids -join ',') -MaxTickets 2 -TimeoutMinutes 2 -ClaimGraceSeconds 0 -ModelPolicy fixed -Model sonnet *>&1 | Out-String

    $childLog = Join-Path $project 'children.log'
    $children = @(if (Test-Path -LiteralPath $childLog) {
        foreach ($line in Get-Content -LiteralPath $childLog) {
            $preamble, $encoded = $line -split ' '
            @{ preamble = $utf8.GetString([Convert]::FromBase64String($preamble)); args = [string[]]@($encoded | ForEach-Object { $utf8.GetString([Convert]::FromBase64String($_)) }) }
        }
    })
    Assert-True ($children.Count -eq 2) "both managed passes launched (got $($children.Count))"
    if ($children.Count -eq 2) {
        $appended = @($children | ForEach-Object { $_.args[[array]::IndexOf($_.args, '--append-system-prompt') + 1] })
        Assert-True ($appended[0] -ceq $appended[1]) 'same --append-system-prompt value for both grades'
        Assert-True ($appended[0].Contains('grade: see preamble, ceiling 100')) 'the appended system prompt points at the preamble for the grade'
        foreach ($child in $children) { Assert-True (@($child.args -ceq $flag).Count -eq 1) 'the managed pass carries the flag once' }
        $texts = @($children | ForEach-Object { $_.preamble })
        Assert-True ($texts[0].Contains('lane: grade 20, ceiling 100') -and $texts[1].Contains('lane: grade 60, ceiling 100')) 'each preamble.txt carries its grade and ceiling'
    } else {
        Write-Host $runnerLog
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    Remove-Item -LiteralPath $project -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All cases passed'
exit 0
