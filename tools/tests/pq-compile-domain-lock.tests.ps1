#requires -Version 7.0
<# CANONR-1200: **Domains:** recognition in spec_catalog/_plan-contract.ps1, repo-wide compileCheck
detection and Build.<Name> / bare Build lock wrapping in batch/run-spec-queue.ps1 under
SZA_PASS_DOMAIN_MODE=disjoint, and lock skip when buildDomains is empty (Code.Scripts, Code.Canon).

Touches only a throwaway directory under the system temp folder (cleaned up unless -KeepScratch).
Lifts the three compile-lock helpers out of run-spec-queue.ps1 via the PowerShell parser without
running the full batch runner or any real compiler.

Cases:
  1  _plan-contract.ps1 recognizes **Domains:** header lines alongside **Files touched:** and plan sections
  2  _plan-contract.ps1 rejects empty **Domains:**, **Domains:** in ## Last Audit, and fenced **Domains:**
  3  Test-CompileCheckRepoWide classifies gradle/gradlew, dotnet build *.sln/.slnx, tsc vs scoped/non-compiler commands
  4  Get-CompileCheckBuildLockNames selects Build.<Name>, bare Build, or @() across disjoint/non-disjoint/empty buildDomains
  5  Invoke-PassCompileCheckWithLock acquires/releases locks via callbacks, releases on throw, refuses when busy, skips when empty
  6  Resolve-SzaTicketLockDomains integration: Code.Scripts/Code.Canon yield no build lock; Code.Phone yields Build.Phone
  7  Real agent-lock.ps1 round-trip in a scratch repo acquires and releases Build.Phone cleanly
  8  run-spec-queue.ps1 AST/wiring check: zero parse errors, SZA_PASS_COMPILE_LOCK export, existing prompt literals intact
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools\harness'
$runnerPath = Join-Path $harness 'batch\run-spec-queue.ps1'
$planContractPath = Join-Path $harness 'spec_catalog\_plan-contract.ps1'
$ticketDomainsPath = Join-Path $harness 'locks\ticket-domains.ps1'
$agentLockPath = Join-Path $harness 'locks\agent-lock.ps1'

. $planContractPath
. $ticketDomainsPath

# Lift pure/lock helpers from run-spec-queue.ps1 via AST so the runner's top-level loop never runs.
$tokens = $null
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) {
    throw "run-spec-queue.ps1 parse errors: $($errors | ForEach-Object { $_.Message } | Join-String -Separator '; ')"
}
foreach ($fnName in @('Test-CompileCheckRepoWide', 'Get-CompileCheckBuildLockNames', 'Invoke-PassCompileCheckWithLock')) {
    $fnAst = $ast.Find({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName
    }, $true)
    if ($null -eq $fnAst) { throw "Missing function '$fnName' in run-spec-queue.ps1" }
    . ([scriptblock]::Create($fnAst.Extent.Text))
}

$script:Passed = 0
$script:Failed = 0

function Assert-True([bool]$Cond, [string]$Message) {
    if (-not $Cond) { throw $Message }
}

function Assert-Eq($Actual, $Expected, [string]$Message) {
    if ("$Actual" -cne "$Expected") { throw "$Message - expected '$Expected', got '$Actual'" }
}

function Invoke-Case([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        $script:Passed++
        Write-Host "PASS $Name"
    } catch {
        $script:Failed++
        Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-compile-domain-lock-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
$origProjectRoot = $env:SZA_PROJECT_ROOT
$origDomainMode = $env:SZA_PASS_DOMAIN_MODE

try {
    Invoke-Case '1. _plan-contract recognizes **Domains:** alongside **Files touched:** and plan sections' {
        $single = Test-SpecPlanContract -Lines @('# T', '**Complexity:** 45', '**Domains:** Code.Harness')
        Assert-True $single.Found 'single domain header must satisfy plan contract'
        Assert-True ($single.Reason -match 'Domains') "expected Domains reason, got '$($single.Reason)'"

        $multi = Test-SpecPlanContract -Lines @('# T', '**Domains:** Code.Phone, Code.Wear')
        Assert-True $multi.Found 'multi-domain header must satisfy plan contract'

        $none = Test-SpecPlanContract -Lines @('# T', '**Domains:** none')
        Assert-True $none.Found 'explicit none domain header must satisfy plan contract'

        $bullet = Test-SpecPlanContract -Lines @('# T', '- **Domains:** Code.Scripts')
        Assert-True $bullet.Found 'bulleted **Domains:** line must satisfy plan contract'

        $filesTouched = Test-SpecPlanContract -Lines @('# T', '**Files touched:**', '- tools/a.ps1')
        Assert-True $filesTouched.Found '**Files touched:** block must still pass'

        $planSec = Test-SpecPlanContract -Lines @('# T', '## Plan', '- Edit tools/a.ps1')
        Assert-True $planSec.Found '## Plan section must still pass'
    }

    Invoke-Case '2. _plan-contract rejects empty, audit-only, and fenced **Domains:**' {
        $empty = Test-SpecPlanContract -Lines @('# T', '**Domains:**   ', '## 1. Problem', 'Text only.')
        Assert-True (-not $empty.Found) 'whitespace-only **Domains:** must fail'

        $inAudit = Test-SpecPlanContract -Lines @('# T', '## 1. Problem', 'No plan.', '## Last Audit', '**Domains:** Code.Harness')
        Assert-True (-not $inAudit.Found) '**Domains:** inside ## Last Audit must fail'

        $inFence = Test-SpecPlanContract -Lines @('# T', '```markdown', '**Domains:** Code.Harness', '```')
        Assert-True (-not $inFence.Found) '**Domains:** inside fenced block must fail'
    }

    Invoke-Case '3. Test-CompileCheckRepoWide classifies compiler/daemon commands accurately' {
        Assert-True (Test-CompileCheckRepoWide '.\gradlew :app:compileDebugKotlin') 'gradlew must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide './gradlew compileDebugKotlin') 'posix gradlew must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'gradlew.bat assembleDebug') 'gradlew.bat must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'gradle check') 'gradle must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'dotnet build App.sln --no-restore') 'dotnet build *.sln must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'dotnet build App.slnx') 'dotnet build *.slnx must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'npx tsc --noEmit') 'npx tsc must be repo-wide'
        Assert-True (Test-CompileCheckRepoWide 'node_modules/.bin/tsc -p tsconfig.json') 'path tsc must be repo-wide'

        Assert-True (-not (Test-CompileCheckRepoWide 'dotnet build src/ModuleA/ModuleA.csproj')) 'single csproj must not be repo-wide'
        Assert-True (-not (Test-CompileCheckRepoWide 'pwsh -NoProfile -File tools/check-rules.ps1')) 'check-rules must not be repo-wide'
        Assert-True (-not (Test-CompileCheckRepoWide 'go vet ./...')) 'go vet must not be repo-wide'
        Assert-True (-not (Test-CompileCheckRepoWide '')) 'empty command must not be repo-wide'
    }

    Invoke-Case '4. Get-CompileCheckBuildLockNames picks Build.<Name>, bare Build, or skips' {
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew :app:compileDebugKotlin' -DomainMode 'disjoint' -BuildDomains @('Build.Phone')) -join ',') 'Build.Phone' 'single gradle domain'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command 'npx tsc --noEmit' -DomainMode 'disjoint' -BuildDomains @('Build.Web')) -join ',') 'Build.Web' 'single tsc domain'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command 'dotnet build App.sln --no-restore' -DomainMode 'disjoint' -BuildDomains @('Build.Phone')) -join ',') 'Build' 'dotnet sln escalates to bare Build'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @('Build.Phone', 'Build.Wear')) -join ',') 'Build' 'multi buildDomains escalates to bare Build'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @('Build.Phone') -RepoWide) -join ',') 'Build' '-RepoWide escalates to bare Build'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @()) -join ',') '' 'empty buildDomains skips lock'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'exclusive' -BuildDomains @('Build.Phone')) -join ',') '' 'non-disjoint skips lock'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode '' -BuildDomains @('Build.Phone')) -join ',') '' 'empty mode skips lock'
        Assert-Eq ((Get-CompileCheckBuildLockNames -Command 'pwsh -NoProfile -File tools/check-rules.ps1' -DomainMode 'disjoint' -BuildDomains @('Build.Phone')) -join ',') '' 'non-compiler skips lock'
    }

    Invoke-Case '5. Invoke-PassCompileCheckWithLock acquires/releases safely and skips when unlocked' {
        $events = [Collections.Generic.List[string]]::new()
        $acq = { param($name, $reason, $timeout) $events.Add("acquire:$name"); return [pscustomobject]@{ Acquired = $true } }
        $rel = { param($name, $code) $events.Add("release:${name}:$code") }
        $run = { param($cmd) $events.Add("run:$cmd"); return 0 }

        $r1 = Invoke-PassCompileCheckWithLock -Command '.\gradlew :app:compileDebugKotlin' -DomainMode 'disjoint' -BuildDomains @('Build.Phone') -InvokeScript $run -LockAcquire $acq -LockRelease $rel
        Assert-True ($r1.Ran -and $r1.Locked) 'disjoint Build.Phone must lock and run'
        Assert-Eq $r1.LockName 'Build.Phone' 'lock name must be Build.Phone'
        Assert-Eq ($events -join '|') 'acquire:Build.Phone|run:.\gradlew :app:compileDebugKotlin|release:Build.Phone:0' 'acquire-run-release order'

        $events.Clear()
        $rSln = Invoke-PassCompileCheckWithLock -Command 'dotnet build App.sln' -DomainMode 'disjoint' -BuildDomains @('Build.Phone') -InvokeScript $run -LockAcquire $acq -LockRelease $rel
        Assert-True ($rSln.Ran -and $rSln.Locked) 'dotnet sln must lock and run'
        Assert-Eq $rSln.LockName 'Build' 'dotnet sln must take bare Build'
        Assert-Eq ($events -join '|') 'acquire:Build|run:dotnet build App.sln|release:Build:0' 'bare Build order'

        $events.Clear()
        $rSkip = Invoke-PassCompileCheckWithLock -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @() -InvokeScript $run -LockAcquire $acq -LockRelease $rel
        Assert-True ($rSkip.Ran -and -not $rSkip.Locked) 'empty buildDomains must skip lock'
        Assert-Eq ($events -join '|') 'run:.\gradlew check' 'no acquire/release on empty buildDomains'

        $events.Clear()
        $threw = $false
        try {
            $null = Invoke-PassCompileCheckWithLock -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @('Build.Phone') -InvokeScript { throw 'boom' } -LockAcquire $acq -LockRelease $rel
        } catch { $threw = $true }
        Assert-True $threw 'exception must propagate'
        Assert-Eq ($events -join '|') 'acquire:Build.Phone|release:Build.Phone:1' 'lock must release with exit 1 on throw'

        $events.Clear()
        $rRefused = Invoke-PassCompileCheckWithLock -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains @('Build.Phone') -InvokeScript $run -LockAcquire { return [pscustomobject]@{ Acquired = $false } } -LockRelease $rel
        Assert-True (-not $rRefused.Ran -and -not $rRefused.Locked -and $rRefused.Reason -eq 'lock-refused') 'refused lock must not run command'
        Assert-Eq $events.Count 0 'command must not execute when lock refused'
    }

    Invoke-Case '6. Resolve-SzaTicketLockDomains skips build lock for Code.Scripts/Code.Canon and pairs Code.Phone' {
        $demoRepo = Join-Path $scratch 'demo-domains'
        $null = [IO.Directory]::CreateDirectory((Join-Path $demoRepo 'PLAN'))
        $profile = [ordered]@{
            locks = [ordered]@{
                domains = @(
                    [ordered]@{ name = 'Build.Phone'; type = 'Build'; rank = 1 }
                    [ordered]@{ name = 'Build.Scripts'; type = 'Build'; rank = 2 }
                    [ordered]@{ name = 'Build.Canon'; type = 'Build'; rank = 3 }
                    [ordered]@{ name = 'Code.Phone'; type = 'Code'; rank = 4 }
                    [ordered]@{ name = 'Code.Scripts'; type = 'Code'; rank = 5 }
                    [ordered]@{ name = 'Code.Canon'; type = 'Code'; rank = 6 }
                )
                pathRules = @(
                    [ordered]@{ pattern = '^phone/'; domain = 'Code.Phone' }
                    [ordered]@{ pattern = '^tools/'; domain = 'Code.Scripts' }
                    [ordered]@{ pattern = '^docs/'; domain = 'Code.Canon' }
                )
            }
            paths = [ordered]@{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE'; locksDir = 'temp' }
        }
        [IO.File]::WriteAllText((Join-Path $demoRepo '.sza-profile.json'), ($profile | ConvertTo-Json -Depth 6), $utf8)

        $scriptsSpec = Join-Path $demoRepo 'PLAN\T1.md'
        [IO.File]::WriteAllText($scriptsSpec, "**Domains:** Code.Scripts, Code.Canon`n", $utf8)
        $scriptsClaim = Resolve-SzaTicketLockDomains -RepoPath $demoRepo -SpecPath $scriptsSpec
        Assert-Eq $scriptsClaim.buildDomains.Count 0 'Code.Scripts and Code.Canon must produce empty buildDomains'
        $scriptsLocks = @(Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains $scriptsClaim.buildDomains)
        Assert-Eq $scriptsLocks.Count 0 'no build lock for Code.Scripts/Code.Canon'

        $phoneSpec = Join-Path $demoRepo 'PLAN\T2.md'
        [IO.File]::WriteAllText($phoneSpec, "**Domains:** Code.Phone`n", $utf8)
        $phoneClaim = Resolve-SzaTicketLockDomains -RepoPath $demoRepo -SpecPath $phoneSpec
        Assert-Eq ($phoneClaim.buildDomains -join ',') 'Build.Phone' 'Code.Phone must pair with Build.Phone'
        $phoneLocks = @(Get-CompileCheckBuildLockNames -Command '.\gradlew :phone:compileDebugKotlin' -DomainMode 'disjoint' -BuildDomains $phoneClaim.buildDomains)
        Assert-Eq ($phoneLocks -join ',') 'Build.Phone' 'paired lock must be Build.Phone'
    }

    Invoke-Case '7. Real agent-lock.ps1 round-trip acquires and releases Build.Phone cleanly' {
        $lockRepo = Join-Path $scratch 'lock-repo'
        $null = [IO.Directory]::CreateDirectory((Join-Path $lockRepo 'temp'))
        $lockProfile = [ordered]@{
            locks = [ordered]@{
                domains = @(
                    [ordered]@{ name = 'Build.Phone'; type = 'Build'; rank = 1 }
                    [ordered]@{ name = 'Code.Phone'; type = 'Code'; rank = 2 }
                )
                pathRules = @([ordered]@{ pattern = '^phone/'; domain = 'Code.Phone' })
            }
            paths = [ordered]@{ locksDir = 'temp'; tempDir = 'temp' }
        }
        [IO.File]::WriteAllText((Join-Path $lockRepo '.sza-profile.json'), ($lockProfile | ConvertTo-Json -Depth 6), $utf8)

        $env:SZA_PROJECT_ROOT = $lockRepo
        $env:SZA_PASS_DOMAIN_MODE = 'disjoint'
        $state = @{ heldDuringRun = $false; lockFiles = @() }
        $res = Invoke-PassCompileCheckWithLock -Command '.\gradlew :phone:compileDebugKotlin' -BuildDomains @('Build.Phone') `
            -Reason 'CANONR-1200-test' -WaitTimeoutSeconds 5 -AgentLockScript $agentLockPath -InvokeScript {
                $locks = @(Get-ChildItem -LiteralPath (Join-Path $lockRepo 'temp') -Filter '*.LOCK' -File -ErrorAction SilentlyContinue)
                $state.lockFiles = @($locks | ForEach-Object { $_.Name })
                $state.heldDuringRun = ($locks.Count -gt 0)
                return 0
            }
        Assert-True ($res.Ran -and $res.Locked -and $res.ExitCode -eq 0) 'real agent-lock round-trip must succeed'
        Assert-Eq $res.LockName 'Build.Phone' 'real lock name must be Build.Phone'
        Assert-True $state.heldDuringRun "Build.Phone lock file must exist while compileCheck executes (saw: $($state.lockFiles -join ','))"
        $afterLocks = @(Get-ChildItem -LiteralPath (Join-Path $lockRepo 'temp') -Filter '*.LOCK' -File -ErrorAction SilentlyContinue)
        Assert-Eq $afterLocks.Count 0 "Build.Phone lock file must be released after compileCheck finishes (left: $(($afterLocks | ForEach-Object Name) -join ','))"
    }

    Invoke-Case '8. run-spec-queue.ps1 wires SZA_PASS_COMPILE_LOCK and preserves existing prompt literals' {
        $text = [IO.File]::ReadAllText($runnerPath)
        Assert-True ($text.Contains("SZA_PASS_COMPILE_LOCK")) 'runner must export/clear SZA_PASS_COMPILE_LOCK'
        Assert-True ($text.Contains('Get-CompileCheckBuildLockNames')) 'runner must call Get-CompileCheckBuildLockNames'
        Assert-True ($text.Contains('Test-CompileCheckRepoWide')) 'runner must call Test-CompileCheckRepoWide'
        Assert-True ($text.Contains('@($gradeAsk, $splitAsk, $laneAsk, $finalAsk)')) 'runner must keep existing tailAsk literal'
    }
} finally {
    $env:SZA_PROJECT_ROOT = $origProjectRoot
    $env:SZA_PASS_DOMAIN_MODE = $origDomainMode
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        [IO.Directory]::Delete($scratch, $true)
    }
}

Write-Host "Summary: $script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
