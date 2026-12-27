#requires -Version 7.0
<#
.SYNOPSIS
    Tests for CANONR-1224 (TASK-FLOW 0.89 section 64 item E): runner drift-requeue recognition,
    Resolve-RunOutcome precedence, post-pass diff audit with sibling attribution, and inertness when
    SZA_PASS_ALLOWED_DOMAINS is unset.
    Cases:
      1. Clean drift requeue: widened concrete domains, absent header -> Code.UI, none -> Code.UI,
         sharedExcluded (Code) widened to Code (not concrete list), marker moved into runDir once.
      2. Marker without widening (unchanged, reordered, partial widening, removed header) and
         marker older than launch (consumed, zero entries, null journal record).
      3. Non-zero exit, limit hit, provider error, timeout, ceiling-hit, idle-stall, self-yield,
         cross-audit, and closing/disallowed statuses in Test-DriftRequeueEligible and Resolve-RunOutcome.
      4. result.json drift (attributed even with exclusive sibling; in-scope/exempt clean; malformed ignored).
      5. Git drift with no sibling, with a disjoint sibling owning the domain (plus unowned third domain,
         other-repo sibling, and own worker), with an exclusive or domains-less sibling, and with an
         unseen runs.jsonl row in the window (plus out-of-window, own ticket, other repo, and seen sibling).
      6. Unset SZA_PASS_ALLOWED_DOMAINS leaves watch/record null and Add-RunRecord omits domainDrift;
         runner wiring checks (audit before Clear-PassBookkeeping, $processed exclusion, summary & warning lines).
    Touches only a throwaway scratch directory under %TEMP%. Exit 0 on success, 1 on any failure.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$runnerPath = Join-Path $harness 'batch/run-spec-queue.ps1'
$utf8 = [Text.UTF8Encoding]::new($false)

. (Join-Path $harness 'batch/_domain-drift.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Reason) { if (-not $Condition) { throw $Reason } }
function Assert-Eq($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected [$Expected], got [$Actual]" }
}
function Test-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message) ($($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-domain-drift-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedAllowed = $env:SZA_PASS_ALLOWED_DOMAINS
$savedPortfolio = $env:SZA_PORTFOLIO_ROOT
$savedProjectRoot = $env:SZA_PROJECT_ROOT

try {
    # Shared throwaway repo profile with 3 concrete Code domains.
    $fakeRepo = Join-Path $scratch 'repo'
    $fakeTemp = Join-Path $fakeRepo 'temp'
    $fakeRun = Join-Path $fakeTemp 'spec-queue'
    $fakeSpecs = Join-Path $fakeRepo 'specs'
    $null = [IO.Directory]::CreateDirectory((Join-Path $fakeRepo 'core'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $fakeRepo 'ui'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $fakeRepo 'net'))
    $null = [IO.Directory]::CreateDirectory($fakeRun)
    $null = [IO.Directory]::CreateDirectory($fakeSpecs)

    $profileJson = @'
{
  "version": "1",
  "projectName": "drift-demo",
  "paths": {
    "specsDir": "specs",
    "specArchiveDir": "specs/archive",
    "tempDir": "temp"
  },
  "locks": {
    "domains": [
      { "name": "Code.Core", "type": "Code", "rank": 10 },
      { "name": "Code.UI",   "type": "Code", "rank": 10 },
      { "name": "Code.Net",  "type": "Code", "rank": 10 }
    ],
    "pathRules": [
      { "pattern": "^core/", "domain": "Code.Core" },
      { "pattern": "^ui/",   "domain": "Code.UI" },
      { "pattern": "^net/",  "domain": "Code.Net" }
    ]
  }
}
'@
    [IO.File]::WriteAllText((Join-Path $fakeRepo '.sza-profile.json'), $profileJson, $utf8)

    function New-TestSpec([string]$Name, [string]$HeaderLine) {
        $path = Join-Path $fakeSpecs $Name
        $lines = @('# T0001')
        if ($HeaderLine) { $lines += $HeaderLine }
        $lines += @('', '## 0. Request', 'Body')
        [IO.File]::WriteAllText($path, ($lines -join "`n") + "`n", $utf8)
        return $path
    }

    function Write-DriftMarker([string]$TicketId, [object[]]$Entries) {
        $dir = Join-Path $fakeTemp $TicketId
        $null = [IO.Directory]::CreateDirectory($dir)
        $path = Join-Path $dir 'domain-drift.jsonl'
        $lines = @($Entries | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 })
        [IO.File]::WriteAllText($path, ($lines -join "`n") + "`n", $utf8)
        return $path
    }

    # Parse run-spec-queue.ps1 once for Resolve-RunOutcome and Add-RunRecord.
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$tokens, [ref]$errors)
    Assert-That ($errors.Count -eq 0) "run-spec-queue.ps1 parse errors: $($errors.Count)"
    foreach ($fnName in @('Resolve-RunOutcome', 'Add-RunRecord')) {
        $fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $false)
        Assert-That ($null -ne $fnAst) "missing function $fnName in run-spec-queue.ps1"
        . ([scriptblock]::Create($fnAst.Extent.Text))
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 1: Clean drift requeue + marker consumption
    # ---------------------------------------------------------------------------------------------
    Test-Case '1. clean drift requeue covers widening from concrete, absent, none, and sharedExcluded->Code' {
        $t0 = [datetime]::UtcNow
        $specBefore = New-TestSpec 'c1-before.md' '**Domains:** Code.Core'
        $specAfter = New-TestSpec 'c1-after.md' '**Domains:** Code.Core, Code.UI'
        $db = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath $specBefore
        $da = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath $specAfter
        $markerFile = Write-DriftMarker -TicketId 'T0001' -Entries @(
            @{ ticket = 'T0001'; at = $t0.AddSeconds(1).ToString('o'); path = 'ui/View.cs'; domains = @('Code.UI'); why = 'outOfDomain'; allowed = @('Code.Core') }
        )
        $marker = Read-DomainDriftMarker -Id 'T0001' -TempDir $fakeTemp -RunDir $fakeRun -Since $t0
        Assert-That (-not [IO.File]::Exists($markerFile)) 'marker file must be moved away after read'
        $consumed = @([IO.DirectoryInfo]::new($fakeRun).GetFiles('T0001-domain-drift-*.jsonl'))
        Assert-That ($consumed.Count -ge 1) 'consumed marker must be archived in runDir'
        Assert-Eq $marker.Entries.Count 1 'kept marker entry count'
        Assert-Eq ($marker.Domains -join ',') 'Code.UI' 'marker domains'
        Assert-That (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'In Progress' -DomainsBefore $db -DomainsAfter $da -Marker $marker) 'concrete widening -> In Progress must qualify'
        Assert-That (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $db -DomainsAfter $da -Marker $marker) 'concrete widening -> Partial must qualify'

        # Read again: marker already gone
        Assert-That ($null -eq (Read-DomainDriftMarker -Id 'T0001' -TempDir $fakeTemp -RunDir $fakeRun -Since $t0)) 'second read must return null'

        # Absent header -> Code.UI
        $dAbsent = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c1-absent.md' '')
        $dUi = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c1-ui.md' '**Domains:** Code.UI')
        Assert-That ($dAbsent.Readable -and -not $dAbsent.Present) 'absent header must be Readable and not Present'
        Assert-That (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dAbsent -DomainsAfter $dUi -Marker $marker) 'absent -> Code.UI must qualify'

        # none -> Code.UI
        $dNone = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c1-none.md' '**Domains:** none')
        Assert-That (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dNone -DomainsAfter $dUi -Marker $marker) 'none -> Code.UI must qualify'

        # sharedExcluded (marker domains = Code): widening to concrete list fails; widening to Code passes
        $mShared = [pscustomobject]@{ Entries = @(@{ path = 'package.json'; domains = @('Code') }); Paths = @('package.json'); Domains = @('Code'); AllowedDomains = @('Code.Core') }
        $dAllConcrete = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c1-allc.md' '**Domains:** Code.Core, Code.UI, Code.Net')
        $dCode = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c1-code.md' '**Domains:** Code')
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $db -DomainsAfter $dAllConcrete -Marker $mShared)) 'concrete list must not cover Code marker'
        Assert-That (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $db -DomainsAfter $dCode -Marker $mShared) 'widening to Code must cover Code marker'

        # Journal record for clean hookBlock requeue
        $auditEmpty = [pscustomobject]@{ OffendingPaths = [string[]]@(); TouchedDomains = [string[]]@(); Unattributed = 0 }
        $rec = New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.Core'); Marker = $marker; Audit = $auditEmpty }) -Requeued $true
        Assert-Eq $rec.mode 'hookBlock' 'record mode'
        Assert-That ($rec.requeued -eq $true) 'record requeued flag'
        Assert-Eq ($rec.touchedDomains -join ',') 'Code.UI' 'record touchedDomains'
        Assert-Eq ($rec.paths -join ',') 'ui/View.cs' 'record paths'
        Assert-Eq $rec.unattributed 0 'record unattributed'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 2: Marker without widening and marker older than launch
    # ---------------------------------------------------------------------------------------------
    Test-Case '2. marker without widening and stale marker older than launch do not requeue' {
        $t0 = [datetime]::UtcNow
        $dCore = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c2-core.md' '**Domains:** Code.Core')
        $dCoreUi = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c2-coreui.md' '**Domains:** Code.Core, Code.UI')
        $dUiCore = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c2-uicore.md' '**Domains:** Code.UI, Code.Core')
        $dAbsent = Get-TicketDeclaredDomainState -RepoRoot $fakeRepo -SpecPath (New-TestSpec 'c2-absent.md' '')
        $mUi = [pscustomobject]@{ Entries = @(@{ path = 'ui/A.cs'; domains = @('Code.UI') }); Paths = @('ui/A.cs'); Domains = @('Code.UI'); AllowedDomains = @('Code.Core') }
        $mTwo = [pscustomobject]@{ Entries = @(@{ path = 'ui/A.cs'; domains = @('Code.UI') }, @{ path = 'net/B.cs'; domains = @('Code.Net') }); Paths = @('ui/A.cs', 'net/B.cs'); Domains = @('Code.UI', 'Code.Net'); AllowedDomains = @('Code.Core') }

        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCore -Marker $mUi)) 'unchanged header must not requeue'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCoreUi -DomainsAfter $dUiCore -Marker $mUi)) 'reordered header must not requeue'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCoreUi -Marker $mTwo)) 'partial widening missing Code.Net must not requeue'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dAbsent -Marker $mUi)) 'removed header must not requeue'

        # Un-requeued hookBlock still records mode=hookBlock, requeued=false
        $auditEmpty = [pscustomobject]@{ OffendingPaths = [string[]]@(); TouchedDomains = [string[]]@(); Unattributed = 0 }
        $recNoWiden = New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.Core'); Marker = $mUi; Audit = $auditEmpty }) -Requeued $false
        Assert-Eq $recNoWiden.mode 'hookBlock' 'non-requeued hookBlock mode'
        Assert-That ($recNoWiden.requeued -eq $false) 'non-requeued hookBlock requeued=false'

        # Marker older than launch is consumed and ignored
        $oldFile = Write-DriftMarker -TicketId 'T0002' -Entries @(
            @{ ticket = 'T0002'; at = $t0.AddSeconds(-5).ToString('o'); path = 'ui/Old.cs'; domains = @('Code.UI'); why = 'outOfDomain'; allowed = @('Code.Core') }
        )
        $mOld = Read-DomainDriftMarker -Id 'T0002' -TempDir $fakeTemp -RunDir $fakeRun -Since $t0
        Assert-That (-not [IO.File]::Exists($oldFile)) 'stale marker must still be moved away'
        Assert-Eq @($mOld.Entries).Count 0 'stale marker yields zero entries'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCoreUi -Marker $mOld)) 'stale marker must not requeue'
        Assert-That ($null -eq (New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.Core'); Marker = $mOld; Audit = $auditEmpty }) -Requeued $false)) 'stale marker with no audit findings yields null record'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 3: Exit code, limit hit, precedence, and closing statuses
    # ---------------------------------------------------------------------------------------------
    Test-Case '3. non-zero exit, limit hit, higher outcomes, self-yield, cross-audit, and closing statuses block drift-requeue' {
        $dCore = [pscustomobject]@{ Readable = $true; Present = $true; Domains = @('Code.Core') }
        $dCode = [pscustomobject]@{ Readable = $true; Present = $true; Domains = @('Code') }
        $mUi = [pscustomobject]@{ Entries = @(@{ path = 'ui/A.cs'; domains = @('Code.UI') }); Paths = @('ui/A.cs'); Domains = @('Code.UI'); AllowedDomains = @('Code.Core') }

        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 1 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCode -Marker $mUi)) 'non-zero exit blocked'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode $null -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCode -Marker $mUi)) 'null exit blocked'
        Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter 'Partial' -DomainsBefore $dCore -DomainsAfter $dCode -Marker $mUi -CrossAudit)) 'cross-audit blocked'
        foreach ($badStatus in @('Draft', 'Approved', 'Implemented', 'Verified', 'Broken', 'BlockQuestions', 'BlockNeedUserTest', 'Archived', '')) {
            Assert-That (-not (Test-DriftRequeueEligible -ExitCode 0 -StatusAfter $badStatus -DomainsBefore $dCore -DomainsAfter $dCode -Marker $mUi)) "status '$badStatus' blocked in eligibility"
            $vBad = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter $badStatus -ElapsedSeconds 10 -DriftRequeue
            Assert-That ($vBad.Outcome -cne 'drift-requeue') "status '$badStatus' blocked in Resolve-RunOutcome"
        }

        # Clean drift-requeue before short no-progress guess
        $vFastIp = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'In Progress' -StatusAfter 'In Progress' -ElapsedSeconds 12 -DriftRequeue
        Assert-That ($vFastIp.Outcome -ceq 'drift-requeue' -and -not $vFastIp.Moved) 'fast In Progress -> In Progress becomes drift-requeue'
        $vMovedPartial = Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'In Progress' -StatusAfter 'Partial' -ElapsedSeconds 12 -DriftRequeue
        Assert-That ($vMovedPartial.Outcome -ceq 'drift-requeue' -and $vMovedPartial.Moved) 'In Progress -> Partial becomes drift-requeue'

        # Non-zero exit keeps child-failed
        $vNz = Resolve-RunOutcome -Outcome 'ok' -ExitCode 1 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 20 -DriftRequeue
        Assert-Eq $vNz.Outcome 'child-failed' 'non-zero exit beats -DriftRequeue'

        # Limit, provider error, timeout, ceiling-hit, idle-stall, self-yield, cross-audit keep their names
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 20 -LimitHit -DriftRequeue).Outcome 'limit-hit' 'limit-hit beats -DriftRequeue'
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 20 -ProviderErrorHit -DriftRequeue).Outcome 'provider-error' 'provider-error beats -DriftRequeue'
        foreach ($higher in @('timeout', 'ceiling-hit', 'idle-stall', 'claim-lost', 'context-handoff', 'status-drift', 'launch-failed')) {
            Assert-Eq (Resolve-RunOutcome -Outcome $higher -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 20 -DriftRequeue).Outcome $higher "$higher beats -DriftRequeue"
        }
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Partial' -StatusAfter 'Partial' -ElapsedSeconds 20 -SelfYield -DriftRequeue).Outcome 'self-yield' 'self-yield beats -DriftRequeue'
        Assert-Eq (Resolve-RunOutcome -Outcome 'ok' -ExitCode 0 -StatusBefore 'Implemented' -StatusAfter 'Implemented' -ElapsedSeconds 20 -CrossAudit -CrossAuditPass $true -DriftRequeue).Outcome 'cross-audit-pass' 'cross-audit beats -DriftRequeue'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 4: result.json drift
    # ---------------------------------------------------------------------------------------------
    Test-Case '4. result.json out-of-domain edits belong to this pass even with an exclusive sibling' {
        $pf = Join-Path $scratch 'pf-c4'
        $runDir = Join-Path $pf 'run'
        $null = [IO.Directory]::CreateDirectory($runDir)
        [IO.File]::WriteAllText((Join-Path $runDir 'worker-1.json'), '{"repository":"demo","ticket":"T0099","domainMode":"exclusive","domains":["Code"]}', $utf8)
        $resPath = Join-Path $scratch 'result-c4.json'
        [IO.File]::WriteAllText($resPath, '{"summary":"changed ui","files":["ui/Panel.cs","core/Ok.cs","specs/T0001.md"]}', $utf8)

        $wBefore = Get-DomainDriftWorkerSnapshot -PortfolioRoot $pf -RepoKey 'demo' -OwnTicketId 'T0001'
        $audit = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') -ResultPath $resPath `
            -GitDirtyBefore @() -GitDirtyAfter @('ui/Panel.cs', 'net/Sib.cs') `
            -WorkersBefore $wBefore -WorkersAfter $wBefore -PortfolioRoot $pf -RepoKey 'demo' -OwnTicketId 'T0001'
        Assert-Eq ($audit.OffendingPaths -join ',') 'ui/Panel.cs' 'only result.json ui/Panel.cs attributed (net/Sib.cs skipped due to exclusive sibling)'
        Assert-Eq ($audit.TouchedDomains -join ',') 'Code.UI' 'touched domains'
        Assert-Eq $audit.Unattributed 1 'net/Sib.cs counted as unattributed'

        $rec = New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.Core'); Marker = $null; Audit = $audit }) -Requeued $false
        Assert-Eq $rec.mode 'postPassAudit' 'audit record mode'
        Assert-That ($rec.requeued -eq $false) 'audit record requeued=false'
        Assert-Eq $rec.unattributed 1 'audit record unattributed'

        # Clean result.json (in-scope + exempt) produces null record
        $resClean = Join-Path $scratch 'result-c4-clean.json'
        [IO.File]::WriteAllText($resClean, '{"summary":"ok","files":["core/Ok.cs","specs/T0001.md"]}', $utf8)
        $auditClean = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') -ResultPath $resClean
        Assert-Eq $auditClean.OffendingPaths.Count 0 'clean result.json has zero offending paths'
        Assert-That ($null -eq (New-DomainDriftRecord -AuditResult ([pscustomobject]@{ AllowedDomains = @('Code.Core'); Marker = $null; Audit = $auditClean }) -Requeued $false)) 'clean audit yields null record'

        # Malformed result.json fails soft
        $resBad = Join-Path $scratch 'result-c4-bad.json'
        [IO.File]::WriteAllText($resBad, '{broken', $utf8)
        $auditBad = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') -ResultPath $resBad
        Assert-Eq $auditBad.OffendingPaths.Count 0 'malformed result.json does not throw or invent violations'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 5: Git drift attribution with siblings and runs.jsonl window
    # ---------------------------------------------------------------------------------------------
    Test-Case '5. git drift handles no sibling, domain-owning sibling, exclusive/legacy sibling, and unseen runs.jsonl row' {
        $tStart = [datetime]::new(2026, 12, 27, 10, 0, 0, [DateTimeKind]::Utc)
        $tEnd = $tStart.AddMinutes(5)
        $emptyPf = Join-Path $scratch 'pf-empty'
        $null = [IO.Directory]::CreateDirectory($emptyPf)

        # (a) No sibling: newly dirty out-of-domain and shared-excluded attributed; pre-existing and exempt ignored
        $aNone = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') `
            -GitDirtyBefore @('net/Old.cs') `
            -GitDirtyAfter @('net/Old.cs', 'ui/New.cs', 'core/Mine.cs', 'specs/T0001.md', 'package.json') `
            -PortfolioRoot $emptyPf -RepoKey 'demo' -OwnTicketId 'T0001' -StartedUtc $tStart -EndedUtc $tEnd
        Assert-Eq (($aNone.OffendingPaths | Sort-Object) -join ',') 'package.json,ui/New.cs' 'no-sibling attributes ui/New.cs and package.json'
        Assert-Eq (($aNone.TouchedDomains | Sort-Object) -join ',') 'Code,Code.UI' 'no-sibling touched domains'
        Assert-Eq $aNone.Unattributed 0 'no-sibling unattributed'

        # (b) Disjoint sibling owning Code.UI (+ own worker + exclusive worker in another repo)
        $pfDisj = Join-Path $scratch 'pf-disjoint'
        $runDisj = Join-Path $pfDisj 'run'
        $null = [IO.Directory]::CreateDirectory($runDisj)
        [IO.File]::WriteAllText((Join-Path $runDisj 'worker-1.json'), '{"repository":"demo","ticket":"T0001","domainMode":"disjoint","domains":["Code.Core"]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $runDisj 'worker-2.json'), '{"repository":"demo","ticket":"T0002","domainMode":"disjoint","domains":["Code.UI"]}', $utf8)
        [IO.File]::WriteAllText((Join-Path $runDisj 'worker-3.json'), '{"repository":"other","ticket":"O0001","domainMode":"exclusive","domains":["Code"]}', $utf8)
        $wDisj = Get-DomainDriftWorkerSnapshot -PortfolioRoot $pfDisj -RepoKey 'demo' -OwnTicketId 'T0001'
        Assert-That (-not $wDisj.HasExclusive) 'own worker and other-repo exclusive must not mark HasExclusive'
        Assert-That ($wDisj.SeenTickets.Contains('T0002') -and $wDisj.SiblingDomains.Contains('Code.UI')) 'sibling T0002 Code.UI recorded'

        # Also add a runs.jsonl row for T0002 (seen!), an out-of-window row, an own row, and another-repo row: none should block git
        $finIn = $tStart.AddSeconds(30).ToLocalTime().ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        $finOut = $tStart.AddSeconds(-30).ToLocalTime().ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        [IO.File]::WriteAllLines((Join-Path $pfDisj 'runs.jsonl'), @(
            "{`"repo`":`"demo`",`"id`":`"T0002`",`"finishedAt`":`"$finIn`"}"
            "{`"repo`":`"demo`",`"id`":`"T0088`",`"finishedAt`":`"$finOut`"}"
            "{`"repo`":`"demo`",`"id`":`"T0001`",`"finishedAt`":`"$finIn`"}"
            "{`"repo`":`"other`",`"id`":`"O0009`",`"finishedAt`":`"$finIn`"}"
        ), $utf8)
        $aDisj = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') `
            -GitDirtyBefore @() -GitDirtyAfter @('ui/Sib.cs', 'net/Other.cs') `
            -WorkersBefore $wDisj -WorkersAfter $wDisj -PortfolioRoot $pfDisj -RepoKey 'demo' -OwnTicketId 'T0001' `
            -StartedUtc $tStart -EndedUtc $tEnd
        Assert-Eq ($aDisj.OffendingPaths -join ',') 'net/Other.cs' 'unowned net/Other.cs attributed while sibling ui/Sib.cs skipped'
        Assert-Eq ($aDisj.TouchedDomains -join ',') 'Code.Net' 'only Code.Net touched'
        Assert-Eq $aDisj.Unattributed 1 'ui/Sib.cs counted as unattributed'

        # (c) Legacy sibling with no domains field -> exclusive -> attributes no git path
        $pfLegacy = Join-Path $scratch 'pf-legacy'
        $runLegacy = Join-Path $pfLegacy 'run'
        $null = [IO.Directory]::CreateDirectory($runLegacy)
        [IO.File]::WriteAllText((Join-Path $runLegacy 'worker-1.json'), '{"repository":"demo","ticket":"T0005"}', $utf8)
        $wLegacy = Get-DomainDriftWorkerSnapshot -PortfolioRoot $pfLegacy -RepoKey 'demo' -OwnTicketId 'T0001'
        Assert-That $wLegacy.HasExclusive 'sibling without domains must be treated as exclusive'
        $aLegacy = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') `
            -GitDirtyBefore @() -GitDirtyAfter @('ui/A.cs', 'net/B.cs') `
            -WorkersBefore $wLegacy -WorkersAfter $wLegacy -PortfolioRoot $pfLegacy -RepoKey 'demo' -OwnTicketId 'T0001' `
            -StartedUtc $tStart -EndedUtc $tEnd
        Assert-Eq $aLegacy.OffendingPaths.Count 0 'exclusive/domains-less sibling attributes no git path'
        Assert-Eq $aLegacy.Unattributed 2 'both skipped out-of-domain git paths counted as unattributed'

        # (d) Unseen sibling row in runs.jsonl during the window -> attributes no git path
        $pfUnseen = Join-Path $scratch 'pf-unseen'
        $null = [IO.Directory]::CreateDirectory($pfUnseen)
        $finMid = $tStart.AddSeconds(120).ToLocalTime().ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        [IO.File]::WriteAllText((Join-Path $pfUnseen 'runs.jsonl'), "{`"repo`":`"demo`",`"id`":`"T0077`",`"finishedAt`":`"$finMid`"}`n", $utf8)
        $aUnseen = Invoke-DomainDriftAudit -RepoRoot $fakeRepo -AllowedDomains @('Code.Core') `
            -GitDirtyBefore @() -GitDirtyAfter @('ui/A.cs', 'net/B.cs') `
            -WorkersBefore $null -WorkersAfter $null -PortfolioRoot $pfUnseen -RepoKey 'demo' -OwnTicketId 'T0001' `
            -StartedUtc $tStart -EndedUtc $tEnd
        Assert-That $aUnseen.HasUnseenSibling 'T0077 in window must flag HasUnseenSibling'
        Assert-Eq $aUnseen.OffendingPaths.Count 0 'unseen sibling row attributes no git path'
        Assert-Eq $aUnseen.Unattributed 2 'both skipped git paths counted as unattributed'
    }

    # ---------------------------------------------------------------------------------------------
    # CASE 6: Unset SZA_PASS_ALLOWED_DOMAINS leaves row unchanged + runner wiring
    # ---------------------------------------------------------------------------------------------
    Test-Case '6. unset SZA_PASS_ALLOWED_DOMAINS is completely inert and runner wiring holds' {
        $env:SZA_PASS_ALLOWED_DOMAINS = ''
        Assert-Eq @(Get-PassAllowedDomains).Count 0 'empty env returns empty allowed domains'
        $watch = Start-DomainDriftWatch -RepoRoot $fakeRepo -Id 'T0001' -SpecPath (New-TestSpec 'c6.md' '**Domains:** Code.Core')
        Assert-That ($null -eq $watch) 'Start-DomainDriftWatch must return null when env unset'
        Assert-That ($null -eq (Complete-DomainDriftAudit -State $null -Id 'T0001' -RepoRoot $fakeRepo -TempDir $fakeTemp -RunDir $fakeRun)) 'Complete-DomainDriftAudit on null state returns null'

        # Add-RunRecord omits domainDrift when null and includes it when set
        $script:ModelPolicy = 'fixed'
        $script:results = [Collections.Generic.List[object]]::new()
        $script:runDir = $fakeRun
        $script:journal = Join-Path $fakeRun 'runs-drift-test.jsonl'
        function Confirm-RunDir { if (-not [IO.Directory]::Exists($script:runDir)) { $null = [IO.Directory]::CreateDirectory($script:runDir) } }

        $rowPlain = Add-RunRecord -Id 'T0001' -ChildModel 'm' -StatusBefore 'Partial' -StatusAfter 'Partial' -Moved $false -Outcome 'no-progress' -ExitCode 0 -Minutes 1
        Assert-That ($null -eq $rowPlain.PSObject.Properties['domainDrift']) 'unset domainDrift must not add property to journal row'

        $dd = [pscustomobject][ordered]@{ mode = 'hookBlock'; allowedDomains = @('Code.Core'); touchedDomains = @('Code.UI'); paths = @('ui/A.cs'); requeued = $true; unattributed = 0 }
        $rowDrift = Add-RunRecord -Id 'T0001' -ChildModel 'm' -StatusBefore 'Partial' -StatusAfter 'Partial' -Moved $false -Outcome 'drift-requeue' -ExitCode 0 -Minutes 1 -DomainDrift $dd
        Assert-That ($null -ne $rowDrift.PSObject.Properties['domainDrift']) 'non-null domainDrift must be written'
        Assert-Eq $rowDrift.domainDrift.mode 'hookBlock' 'journal row domainDrift.mode'
        Assert-That ($rowDrift.domainDrift.requeued -eq $true) 'journal row domainDrift.requeued'

        $jLines = @([IO.File]::ReadAllLines($script:journal) | Where-Object { $_ })
        Assert-Eq $jLines.Count 2 'two journal rows written'
        $parsedPlain = $jLines[0] | ConvertFrom-Json
        $parsedDrift = $jLines[1] | ConvertFrom-Json
        Assert-That ($null -eq $parsedPlain.PSObject.Properties['domainDrift']) 'serialized plain JSON row omits domainDrift'
        Assert-Eq $parsedDrift.domainDrift.mode 'hookBlock' 'serialized drift JSON row keeps domainDrift'

        # Runner wiring checks
        $runnerText = [IO.File]::ReadAllText($runnerPath, $utf8)
        $auditIdx = $runnerText.IndexOf('Complete-DomainDriftAudit', [StringComparison]::Ordinal)
        $clearIdx = $runnerText.IndexOf('Clear-PassBookkeeping -Root', [StringComparison]::Ordinal)
        Assert-That ($auditIdx -gt 0 -and $clearIdx -gt 0 -and $auditIdx -lt $clearIdx) 'audit must run before Clear-PassBookkeeping'
        Assert-That ($runnerText.Contains(". (Join-Path `$PSScriptRoot '_domain-drift.ps1')")) 'runner dot-sources _domain-drift.ps1'
        Assert-That ($runnerText.Contains('if (@(Get-PassAllowedDomains).Count -gt 0)')) 'watch is gated on SZA_PASS_ALLOWED_DOMAINS'
        Assert-That ($runnerText.Contains('-DriftRequeue:$driftRequeue')) 'runner passes -DriftRequeue to Resolve-RunOutcome'
        Assert-That ($runnerText.Contains("if (`$outcome -ne 'self-yield' -and `$outcome -notin @('cross-audit-pass', 'cross-audit-bounce') -and `$outcome -ne 'drift-requeue'")) 'drift-requeue stays out of $processed (preserving self-yield and cross-audit test anchors)'
        Assert-That ($runnerText.Contains("elseif (`$outcome -eq 'drift-requeue')")) 'runner prints drift-requeue summary line'
        Assert-That ($runnerText.Contains("domainDriftRow.mode -ceq 'postPassAudit'")) 'runner prints warning line on postPassAudit'
    }
} finally {
    $env:SZA_PASS_ALLOWED_DOMAINS = $savedAllowed
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolio
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try { [IO.Directory]::Delete($scratch, $true) } catch { }
    }
}

Write-Host ''
Write-Host ("pq-domain-drift: {0} case(s), {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
