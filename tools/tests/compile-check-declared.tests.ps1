#requires -Version 7.0
# CANONR-0688, HARNESS-PROFILE rule 22. Cases: the source test (compiled, vendored, script-only), the declared
# test (command, reason, neither), and SZA-PROF01 end to end on a throwaway repository under temp/.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $root 'tools/lib/compiled-sources.ps1')
$script:failed = 0
function Assert-Case([string]$Name, [bool]$Ok) {
    if ($Ok) { "PASS $Name" } else { "FAIL $Name"; $script:failed++ }
}

Assert-Case 'compiled source found' ((Get-SzaCompiledSource -Files @('a.md', 'src/main.go')) -ceq 'src/main.go')
Assert-Case 'vendored and script-only ignored' ($null -eq (Get-SzaCompiledSource -Files @('vendor/x.go', 'a/obj/y.cs', 'tools/z.ps1', 'w.ts')))
Assert-Case 'command declared' (Test-SzaCompileCheckDeclared ('{"commands":{"compileCheck":"x"}}' | ConvertFrom-Json))
Assert-Case 'reason declared' (Test-SzaCompileCheckDeclared ('{"commands":{"compileCheckSkipReason":"slow"}}' | ConvertFrom-Json))
Assert-Case 'neither declared' (-not (Test-SzaCompileCheckDeclared ('{"commands":{"compileCheck":" "}}' | ConvertFrom-Json)))
Assert-Case 'missing commands object' (-not (Test-SzaCompileCheckDeclared ('{}' | ConvertFrom-Json)))
Assert-Case 'null profile' (-not (Test-SzaCompileCheckDeclared $null))

$repo = Join-Path $root "temp/compile-check-declared-$PID"
try {
    $null = New-Item -ItemType Directory -Force $repo
    & git -C $repo init -q
    Set-Content -LiteralPath (Join-Path $repo 'main.go') -Value 'package main'
    $gate = Join-Path $root 'tools/check-compliance.ps1'
    foreach ($case in @(
        @{ name = 'gate warns with neither key'; json = '{}'; expect = 1 },
        @{ name = 'gate silent with a reason'; json = '{"commands":{"compileCheckSkipReason":"slow"}}'; expect = 0 }
    )) {
        Set-Content -LiteralPath (Join-Path $repo '.sza-profile.json') -Value $case.json
        $out = & pwsh -NoProfile -File $gate -RepoRoot $repo -IncludeUntracked -Only SZA-PROF01 -Json | Out-String | ConvertFrom-Json
        Assert-Case $case.name (@($out.findings).Count -eq $case.expect)
    }
}
finally { if (Test-Path -LiteralPath $repo) { Remove-Item -LiteralPath $repo -Recurse -Force } }
if ($script:failed) { exit 1 }
exit 0
