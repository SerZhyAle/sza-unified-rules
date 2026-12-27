#requires -Version 7.0
<# CANONR-1201, TASK-FLOW 0.89 section 64: one end-to-end chain over the domain-partitioned concurrency lifecycle -
resolve a claim, admit a worker, pair the build lock, refuse an out-of-domain edit, requeue on a widened header and
report the drift. The detail of each step stays with its own suite (pq-ticket-domains, pq-domain-admission,
domain-scope-guard, pq-compile-domain-lock, pq-domain-drift, pq-domain-drift-loop).

Touches only a throwaway directory under the system temp folder (SZA_PORTFOLIO_ROOT points there; -KeepScratch
leaves it). No agent CLI, model or compiler is launched; the two hook cases start one pwsh and one node child.
Exit 0 on success, 1 on any failed case. #>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$lib = Join-Path $harness 'portfolio/lib'
$scratch = [IO.Directory]::CreateTempSubdirectory('pq-domain-concurrency-').FullName
$envNames = 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_PASS_ALLOWED_DOMAINS', 'SZA_PASS_TICKET', 'SZA_HOOKS_OFF'
$saved = @{}
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
$env:SZA_HOOKS_OFF = $null
$run = [IO.Directory]::CreateDirectory((Join-Path $env:SZA_PORTFOLIO_ROOT 'run')).FullName
$repo = [IO.Directory]::CreateDirectory((Join-Path $scratch 'demo')).FullName
$plan = [IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN')).FullName
$utf8 = [Text.UTF8Encoding]::new($false)

foreach ($f in @('paths', 'events', 'registry', 'rank', 'loop', 'agents', 'occupancy', 'resources')) { . (Join-Path $lib "$f.ps1") }
. (Join-Path $harness 'batch/_domain-drift.ps1')
. (Join-Path $harness 'batch/_idle-runs.ps1')
# The compile-lock name helpers live inside the batch runner: lift them without running its loop.
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $harness 'batch/run-spec-queue.ps1'), [ref]$null, [ref]$null)
foreach ($fnName in 'Test-CompileCheckRepoWide', 'Get-CompileCheckBuildLockNames') {
    $fn = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName }, $true)
    . ([scriptblock]::Create($fn.Extent.Text))
}

$script:failed = 0
$script:passed = 0
function Assert-Eq($Actual, $Expected, [string]$What) { if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Set-Spec([string]$Id, [string]$Body) {
    $path = Join-Path $plan "$Id.md"
    [IO.File]::WriteAllText($path, "# $Id`n`n$Body`n", $utf8)
    return $path
}
function Format-Claim($Claim) { return "$($Claim.exclusive)|$(@($Claim.domains) -join ',')|$(@($Claim.buildDomains) -join ',')" }

$selfProc = Get-SzaFileDoProcessStart -ProcessId $PID
$selfStart = $selfProc.Utc.ToString('o')
# Every live worker of this suite is this process: asked once.
function Get-SzaFileDoProcessStart { param([int]$ProcessId) return $selfProc }
function Set-Worker([int]$Slot, [string]$Ticket, [hashtable]$Fields = @{}) {
    $s = [ordered]@{ pid = $PID; startedAt = $selfStart; repository = 'demo'; ticket = $Ticket; agent = 'other' }
    foreach ($k in $Fields.Keys) { $s[$k] = $Fields[$k] }
    [IO.File]::WriteAllText((Join-Path $run "worker-$Slot.json"), ($s | ConvertTo-Json -Compress))
}
$claimA = @{ domainMode = 'disjoint'; domains = @('Code.A'); buildDomains = @('Build.A') }
function New-Repo([string]$Mode) {
    return [pscustomobject]@{ key = 'demo'; path = $repo; enabled = $true; maxWorkers = 3; concurrent = $true; concurrencyMode = $Mode }
}
function Request-Slot1($Record, [string]$Ticket, [switch]$NoHook) {
    Set-Worker 1 '' @{ repository = $null; ticket = $null }
    $claim = Get-PqTicketDomainClaim -Repo $Record -TicketId $Ticket -SpecPath (Join-Path $plan "$Ticket.md")
    $ok = Request-PqWorkerAssignment -Slot 1 -Repo $Record -Ticket $Ticket -Title '' -Agent 'claude' -AgentMax 9 -Claim $claim -HookEnforced:(-not $NoHook)
    $reason = if ($null -ne $script:PqAssignmentConflict) { $script:PqAssignmentConflict.reason } else { '' }
    return "$ok/$reason"
}
function Start-Hook([string]$Exe, [string[]]$Arguments, [string]$Payload) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.Environment['SZA_PROJECT_ROOT'] = $repo
    $psi.Environment['SZA_PASS_ALLOWED_DOMAINS'] = 'Code.A'
    $psi.Environment['SZA_PASS_TICKET'] = 'T1'
    $proc = [Diagnostics.Process]::Start($psi)
    $proc.StandardInput.Write($Payload)
    $proc.StandardInput.Close()
    return $proc
}

try {
    $rank = 0
    $names = foreach ($n in 'Build.A', 'Build.B', 'Code.A', 'Code.B') { @{ name = $n; type = $n.Split('.')[0]; rank = ++$rank } }
    $profileJson = @{ locks = @{ domains = @($names); pathRules = @(@{ pattern = '^a/'; domain = 'Code.A' }, @{ pattern = '^b/'; domain = 'Code.B' }) } } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), $profileJson, $utf8)
    $null = Set-Spec 'T1' '**Domains:** Code.A'
    $null = Set-Spec 'T2' '**Domains:** Code.B'

    # The pre-filtered hook children run beside the in-process cases; case 7 collects them.
    $editB = Join-Path $repo 'b/out.cs'
    $claudeHook = Start-Hook 'pwsh' @('-NoProfile', '-File', (Join-Path $repoRoot 'hooks/guard-domain-scope.ps1')) (@{ tool_name = 'Edit'; tool_input = @{ file_path = $editB } } | ConvertTo-Json -Compress)
    $hookStarted = [datetime]::UtcNow.AddSeconds(-1)

    Test-Case '1 extraction: **Domains:**, tactical folder, inline plan; ## 0 and ## Last Audit excluded' {
        $inline = Set-Spec 'X1' "## 0. Owner request`n`nb/asked.cs`n`n## Plan`n`n- a/one.cs`n`n## Last Audit`n`n- b/audit.cs"
        Assert-Eq (Format-Claim (Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath $inline)) 'False|Code.A|Build.A' 'inline plan'
        $phased = Set-Spec 'X2' 'No inline plan.'
        $null = [IO.Directory]::CreateDirectory((Join-Path $plan 'X2'))
        [IO.File]::WriteAllText((Join-Path $plan 'X2/PHASE_01.md'), "- b/two.cs`n", $utf8)
        Assert-Eq (Format-Claim (Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath $phased)) 'False|Code.B|Build.B' 'tactical folder'
        Assert-Eq (Format-Claim (Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath (Join-Path $plan 'T1.md'))) 'False|Code.A|Build.A' 'declared header'
    }

    Test-Case '2 shared files fail closed; PLAN/ is exempt' {
        $shared = Set-Spec 'X3' "## Plan`n`n- a/package.json"
        Assert-Eq (Format-Claim (Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath $shared)) 'True|Code|' 'shared file in a plan'
        $v = @(Get-SzaPathScopeVerdict -RepoPath $repo -Path @('a/package.json', 'PLAN/T1.md') -AllowedDomains @('Code.A'))
        Assert-Eq (@($v | ForEach-Object { "$($_.why):$($_.allowed)" }) -join ' ') 'sharedExcluded:False exempt:True' 'path verdicts'
    }

    Test-Case '3 admission: domain mode refuses an overlap, log-only notes it, disjoint runs in both' {
        Set-Worker 2 'Y1' $claimA
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T2') 'True/' 'domain, disjoint'
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T1') 'False/codeOverlap' 'domain, overlap'
        Assert-Eq (Request-Slot1 (New-Repo 'log-only') 'T1') 'True/codeOverlap' 'log-only, overlap'
    }

    Test-Case '4 a runtime without hooks runs solo only' {
        Set-Worker 2 'Y1' $claimA
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T2' -NoHook) 'False/candidateExclusive' 'beside another pass'
        [IO.File]::Delete((Join-Path $run 'worker-2.json'))
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T2' -NoHook) 'True/' 'alone'
    }

    Test-Case '5 a live worker record without domains is exclusive' {
        Set-Worker 2 'Y1'
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T2') 'False/activeExclusive' 'legacy record'
    }

    Test-Case '6 Build.<Name> pairs with Code.<Name>: admission and compile lock' {
        Set-Worker 2 'Y1' @{ domainMode = 'disjoint'; domains = @('Code.A'); buildDomains = @('Build.B') }
        Assert-Eq (Request-Slot1 (New-Repo 'domain') 'T2') 'False/buildOverlap' 'code under an active build'
        $claim = Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath (Join-Path $plan 'T2.md')
        Assert-Eq (@(Get-CompileCheckBuildLockNames -Command '.\gradlew check' -DomainMode 'disjoint' -BuildDomains $claim.buildDomains) -join ',') 'Build.B' 'compile lock'
    }

    Test-Case '7 Claude and Antigravity guards deny; a widened header requeues neutrally' {
        $editAgy = Join-Path $repo 'b/agy.cs'
        $agyHook = Start-Hook 'node' @((Join-Path $repoRoot 'hooks/agy-hook.cjs'), 'pretool') (@{ toolCall = @{ name = 'write_file'; args = @{ Path = $editAgy; Content = 'x' } } } | ConvertTo-Json -Compress -Depth 5)
        $claudeErr = $claudeHook.StandardError.ReadToEnd()
        $claudeHook.WaitForExit()
        Assert-Eq "$($claudeHook.ExitCode)/$($claudeErr -match 'sza domain scope')" '2/True' 'Claude deny'
        $agyOut = $agyHook.StandardOutput.ReadToEnd()
        $agyHook.WaitForExit()
        Assert-Eq (ConvertFrom-Json $agyOut).decision 'deny' 'Antigravity deny'
        Assert-Eq ((Get-Content -Raw -LiteralPath (Join-Path $repoRoot 'hooks/hooks.json')) -match 'guard-domain-scope\.ps1') 'True' 'Claude registration'

        $spec = Join-Path $plan 'T1.md'
        $before = Get-TicketDeclaredDomainState -RepoRoot $repo -SpecPath $spec
        $null = Set-Spec 'T1' '**Domains:** Code.A, Code.B'
        $after = Get-TicketDeclaredDomainState -RepoRoot $repo -SpecPath $spec
        $script:marker = Read-DomainDriftMarker -Id 'T1' -TempDir (Join-Path $repo 'temp') -RunDir (Join-Path $scratch 'consumed') -Since $hookStarted
        Assert-Eq (@($script:marker.Paths | Sort-Object) -join ',') 'b/agy.cs,b/out.cs' 'both refusals left a marker'
        Assert-Eq (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'In Progress' -DomainsBefore $before -DomainsAfter $after -Marker $script:marker) 'True' 'eligible'
        foreach ($list in $script:IdleRunNeutralOutcomes, $script:PqNotAnOffer, $script:PqRaterNeutralOutcomes) {
            Assert-Eq ($list -ccontains 'drift-requeue') 'True' 'drift-requeue is neutral'
        }
    }

    Test-Case '8 the post-pass diff audit emits domain.drift' {
        $audit = Invoke-DomainDriftAudit -RepoRoot $repo -AllowedDomains @('Code.A') -ResultFiles @('a/in.cs', 'b/leak.cs') -PortfolioRoot $env:SZA_PORTFOLIO_ROOT -RepoKey 'demo' -OwnTicketId 'T1'
        $record = New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.A'); Marker = $null; Audit = $audit })
        $data = Get-PqDomainDriftEventData -RepoKey 'demo' -TicketId 'T1' -DomainDrift $record
        $log = Open-PqLog -Writer 'cli' -Strict
        Assert-Eq (Write-PqEvent -Log $log -Ev 'domain.drift' -Repo 'demo' -Id 'T1' -D $data) 'True' 'written'
        $log.Stream.Dispose()
        $line = @([IO.File]::ReadAllLines($log.Path) | Where-Object { $_ -match '"ev":"domain\.drift"' })
        Assert-Eq $line.Count 1 'one event'
        $d = (ConvertFrom-Json $line[0]).d
        Assert-Eq "$($d.mode)|$($d.paths -join ',')|$($d.touchedDomains -join ',')" 'postPassAudit|b/leak.cs|Code.B' 'event data'
    }
}
finally {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
Write-Host "pq-domain-concurrency: $($script:passed) passed, $($script:failed) failed"
exit ([int]($script:failed -gt 0))
