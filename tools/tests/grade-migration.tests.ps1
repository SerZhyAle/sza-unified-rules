<#
.SYNOPSIS
    Tests tools/harness/portfolio/migrate-grade-scale.ps1 (CANONR-0573, TASK-FLOW 0.71 section 47 item F).

.DESCRIPTION
    Builds a throwaway registry and one throwaway repository under the temporary folder, and checks:
      1. -WhatIf lists every change and writes nothing.
      2. the run changes only the one-digit grade of open ticket files, keeps their bytes and write time otherwise,
         leaves closed, template, two-digit and word lines alone, and moves the registry to the 0-100 scale.
      3. a second run changes nothing.
      4. an invalid registry is refused with exit 2 and nothing is touched.
    -KeepScratch leaves the fixtures in place.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$script = Join-Path $repoRoot 'tools/harness/portfolio/migrate-grade-scale.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('grade-migration-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'alpha'
$tasks = Join-Path $repo 'tasks'
$registry = Join-Path $scratch 'repos.json'
$then = [DateTime]::new(2026, 1, 2, 3, 4, 5, [DateTimeKind]::Utc)
$utf8 = [Text.UTF8Encoding]::new($false)
$script:failed = 0

function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

function Invoke-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "PASS: $Name" -ForegroundColor Green }
    catch { Write-Host "FAIL: $Name - $($_.Exception.Message)" -ForegroundColor Red; $script:failed++ }
}

# In this process: four child shells would push the suite past the 5 s tier.
function Invoke-Migration([hashtable]$Arguments = @{}) {
    $out = & $script -RegistryPath $registry @Arguments 2>&1 | Out-String
    return [pscustomobject]@{ code = $LASTEXITCODE; output = $out }
}

function Get-Hex([string]$Path) { return [Convert]::ToHexString([IO.File]::ReadAllBytes($Path)) }

function ConvertTo-Hex([string]$Text, [switch]$Bom) {
    $bytes = $utf8.GetBytes($Text)
    if ($Bom) { $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $bytes }
    return [Convert]::ToHexString($bytes)
}

# name -> @(text before, text after or $null when the file must not change, byte-order mark)
$files = [ordered]@{
    'S0001_a.md'              = @("# a`n`n**Complexity:** 3 - reason`ntext 3`n", "# a`n`n**Complexity:** 35 - reason`ntext 3`n", $false)
    'S0002_b.md'              = @("**Complexity:** 9 pinned - why $([char]0xFC)`r`ntail`r`n", "**Complexity:** 95 pinned - why $([char]0xFC)`r`ntail`r`n", $true)
    'S0003_c.md'              = @("**Complexity:** 0", "**Complexity:** 05", $false)
    'S0004_d.md'              = @("**Complexity:** 55 - two digits`n", $null, $false)
    'S0005_e.md'              = @("**Complexity:** medium - a word`n", $null, $false)
    'AB2C-0010_j.md'          = @("**Complexity:** 6 - a prefix with a digit`n", "**Complexity:** 65 - a prefix with a digit`n", $false)
    'TICKET_TEMPLATE.md'      = @("**Complexity:** 3 - not a ticket`n", $null, $false)
    'S0006_f/INDEX.md'        = @("# f`n**Complexity:** 4 - plan`n", "# f`n**Complexity:** 45 - plan`n", $false)
    'archive/S0007_g.md'      = @("**Complexity:** 7 - closed`n", $null, $false)
    'archive/S0008_h/X.md'    = @("**Complexity:** 7 - closed folder`n", $null, $false)
    'S0009_i.md'              = @((("x`n" * 40) + "**Complexity:** 2 - below the header`n"), $null, $false)
}

try {
    foreach ($name in $files.Keys) {
        $path = Join-Path $tasks $name
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllBytes($path, [Convert]::FromHexString((ConvertTo-Hex $files[$name][0] -Bom:$files[$name][2])))
        [IO.File]::SetLastWriteTimeUtc($path, $then)
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), '{"paths":{"specsDir":"tasks","specArchiveDir":"tasks/archive"}}')
    $record = [ordered]@{
        schemaVersion = '1.0'
        escalateBy    = 2
        repos         = @([ordered]@{ key = 'alpha'; path = $repo; enabled = $true })
        agents        = @([ordered]@{
                name = 'claude'; command = 'claude'; argsTemplate = @('-p', '{prompt}'); headlessMatch = 'claude'
                promptForm = 'slash'; contractFile = 'CLAUDE.md'; identityVar = 'SZA_AGENT_ID'; halt = 'none'
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                routes = @([ordered]@{ max = 2; model = 'haiku' }, [ordered]@{ max = 5; model = 'sonnet' }, [ordered]@{ max = 9; model = 'opus' })
            })
        agentOrder    = @('claude')
    }
    [IO.File]::WriteAllText($registry, (ConvertTo-Json $record -Depth 8))
    $registryBefore = Get-Hex $registry

    Invoke-Case '-WhatIf lists every change and writes nothing' {
        $r = Invoke-Migration @{ WhatIf = $true }
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.output -match 'would change 5 specification file\(s\) and 5 registry value\(s\)') $r.output
        foreach ($name in $files.Keys) {
            $path = Join-Path $tasks $name
            Assert-That ((Get-Hex $path) -ceq (ConvertTo-Hex $files[$name][0] -Bom:$files[$name][2])) "$name was written"
            Assert-That ([IO.File]::GetLastWriteTimeUtc($path) -eq $then) "$name time moved"
        }
        Assert-That ((Get-Hex $registry) -ceq $registryBefore) 'the registry was written'
    }

    Invoke-Case 'the run replaces the digit only and moves the registry' {
        $r = Invoke-Migration
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.output -match 'changed 5 specification file\(s\) and 5 registry value\(s\)') $r.output
        foreach ($name in $files.Keys) {
            $path = Join-Path $tasks $name
            $want = if ($null -eq $files[$name][1]) { $files[$name][0] } else { $files[$name][1] }
            Assert-That ((Get-Hex $path) -ceq (ConvertTo-Hex $want -Bom:$files[$name][2])) "$name has other bytes"
            Assert-That ([IO.File]::GetLastWriteTimeUtc($path) -eq $then) "$name time moved"
        }
        $doc = [IO.File]::ReadAllText($registry) | ConvertFrom-Json
        Assert-That ($doc.gradeScale -eq 100) 'no gradeScale'
        Assert-That ($doc.escalateBy -eq 20) "escalateBy $($doc.escalateBy)"
        Assert-That ((@($doc.agents[0].routes.max) -join ',') -ceq '29,59,100') "max $(@($doc.agents[0].routes.max) -join ',')"
    }

    Invoke-Case 'a second run changes nothing' {
        $before = Get-Hex $registry
        $r = Invoke-Migration
        Assert-That ($r.code -eq 0) "exit $($r.code): $($r.output)"
        Assert-That ($r.output -match 'changed 0 specification file\(s\) and 0 registry value\(s\)') $r.output
        Assert-That ((Get-Hex $registry) -ceq $before) 'the registry was written'
    }

    Invoke-Case 'an invalid registry is refused and nothing is touched' {
        [IO.File]::WriteAllText($registry, '{ not json')
        $path = Join-Path $tasks 'S0001_a.md'
        [IO.File]::WriteAllText($path, "**Complexity:** 3 - reason`n")
        $r = Invoke-Migration
        Assert-That ($r.code -eq 2) "exit $($r.code): $($r.output)"
        Assert-That ([IO.File]::ReadAllText($path) -ceq "**Complexity:** 3 - reason`n") 'a specification file was written'
    }
}
finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failed -gt 0) { Write-Host "$($script:failed) case(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All grade-migration cases passed.' -ForegroundColor Green
exit 0
