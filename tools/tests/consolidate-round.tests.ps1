#requires -Version 7.0
<# consolidate-prep.ps1 and consolidate-close.ps1 over isolated scratch catalogs and stubs (CANONR-0316, CANONR-0341).
   Cases: read-only prep inspects proposals, mirrors, budgets, function-parity and canon tickets without locking;
   prep -Acquire takes lock and opening git snapshot, and refuses exit 4 when held by another live owner;
   close refuses open proposals without -AllowOpen and -DryRun writes nothing;
   full closeout renders, verifies, drafts owed tickets (stub prints with Write-Host), writes LF CONSOLIDATION record
   with the drafted id, file and pq, commits, releases lock, and skips deploy;
   second round same day picks b suffix and invokes deploy.ps1 -Yes only when -Deploy is passed;
   close exits 1 when spec-draft prints no parseable drafted line and writes no record (CANONR-0341);
   invalid manifest exits 2 without side effects.
   Touches temp/consolidate-round/<guid> only, removed at the end unless -KeepScratch.
   Codes: 0 pass, 1 fail, 2 could not run. #>
[CmdletBinding()]
param(
    [string]$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$run = 0
$failed = 0

function Assert-That([bool]$Condition, [string]$Reason) {
    if (-not $Condition) { throw $Reason }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try {
        & $Body
        "PASS $Name"
    }
    catch {
        $script:failed++
        "FAIL $Name - $($_.Exception.Message)"
    }
}

function Set-TextLf([string]$Path, [string[]]$Lines) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, (($Lines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))
}

function Invoke-ScriptLocal([string]$ScriptPath, [hashtable]$Params) {
    $global:LASTEXITCODE = 0
    $out = @(& $ScriptPath @Params 2>&1)
    $code = $LASTEXITCODE
    [pscustomobject]@{
        code   = $code
        output = (($out | ForEach-Object { "$_" }) -join "`n").Trim()
    }
}

function New-ScratchCatalog([string]$Root, [switch]$WithGit) {
    New-Item -ItemType Directory -Force `
        (Join-Path $Root '_meta'), `
        (Join-Path $Root 'alpha'), `
        (Join-Path $Root 'function-parity'), `
        (Join-Path $Root 'task-flow') | Out-Null
    foreach ($name in 'RULES.md', 'VERSIONING.md', 'CONTRACT_TEMPLATE.md', 'PROJECT_PROMPT.md') {
        Set-TextLf (Join-Path $Root "_meta/$name") @("# $name", '', 'Fixture.')
    }
    Set-TextLf (Join-Path $Root '_meta/SIZE_BUDGET.md') @(
        '# Size budget',
        '',
        '| File | Limit | Date | Reason |',
        '| --- | --- | --- | --- |',
        '| `alpha/README.md` | 4096 | 2026-12-03 | Fixture |',
        '| `task-flow/README.md` | 4096 | 2026-12-03 | Fixture |'
    )
    Set-TextLf (Join-Path $Root 'alpha/README.md') @(
        '# Alpha - fixture domain',
        '',
        '```contract',
        'id: ALPHA',
        'version: 1.1',
        'status: active',
        'owner: canon',
        'since: 2026-12-03',
        'wire: none',
        'consumers: prod-a',
        'artifacts: none',
        '```',
        '',
        'Alpha contract text.'
    )
    Set-TextLf (Join-Path $Root 'alpha/ALPHA.md') @(
        '# ALPHA - sibling doc',
        '',
        'Sibling body.'
    )
    Set-TextLf (Join-Path $Root 'alpha/PROPOSAL-2026-12-03-demo.md') @(
        '# Proposal: ALPHA demo change',
        '',
        '**Status:** proposed',
        '',
        'Proposes updating ALPHA.'
    )
    Set-TextLf (Join-Path $Root 'function-parity/README.md') @(
        '# Function parity - fixture',
        '',
        '```contract',
        'id: FUNCTION-PARITY',
        'version: 0.1',
        'status: active',
        'owner: canon',
        'since: 2026-12-03',
        'wire: none',
        'consumers: prod-a',
        'artifacts: none',
        '```'
    )
    Set-TextLf (Join-Path $Root 'function-parity/family-a.md') @(
        '# Family A',
        '',
        '| Id | Feature | Surface | Contract |',
        '| --- | --- | --- | --- |',
        '| A01 | Demo | all | ALPHA |'
    )
    Set-TextLf (Join-Path $Root 'task-flow/README.md') @(
        '# Task flow - fixture',
        '',
        '```contract',
        'id: TASK-FLOW',
        'version: 0.1',
        'status: active',
        'owner: canon',
        'since: 2026-12-03',
        'wire: none',
        'consumers: prod-a',
        'artifacts: none',
        '```'
    )
    Set-TextLf (Join-Path $Root 'README.md') @(
        '# Fixture catalog',
        '',
        '## The catalog',
        '',
        '| Function | Folder | Id | What it decides | Who is bound |',
        '| --- | --- | --- | --- | --- |',
        '| **Alpha** | [`alpha/`](alpha/README.md) | `ALPHA` | fixture domain | prod-a |',
        '| **Function parity** | [`function-parity/`](function-parity/README.md) | `FUNCTION-PARITY` | parity fixture | prod-a |',
        '| **Task flow** | [`task-flow/`](task-flow/README.md) | `TASK-FLOW` | task flow fixture | prod-a |',
        '',
        '## Governance',
        '',
        'Prose.'
    )
    Set-TextLf (Join-Path $Root '_meta/REGISTRY.md') @(
        '# Registry',
        '',
        '## 1. Contracts',
        '',
        '| Id | Folder | Version | Status | Owner |',
        '| --- | --- | --- | --- | --- |',
        '| `ALPHA` | [`alpha/`](../alpha/README.md) | 1.1 | active | canon |',
        '| `FUNCTION-PARITY` | [`function-parity/`](../function-parity/README.md) | 0.1 | active | canon |',
        '| `TASK-FLOW` | [`task-flow/`](../task-flow/README.md) | 0.1 | active | canon |',
        '',
        '## 2. Adoption',
        '',
        '| Contract | Product | Role | Implements | Reads | Verified |',
        '| --- | --- | --- | --- | --- | --- |',
        '| `ALPHA` | prod-a | C | 1.1 | 1.1 | 2026-12-01 |'
    )

    if ($WithGit) {
        & git -C $Root init -q 2>&1 | Out-Null
        & git -C $Root config user.name 'SZA Test' 2>&1 | Out-Null
        & git -C $Root config user.email 'test@example.invalid' 2>&1 | Out-Null
        & git -C $Root add -A 2>&1 | Out-Null
        & git -C $Root commit -q -m 'Initial fixture' 2>&1 | Out-Null
    }
}

function New-ScratchCanon([string]$Root) {
    New-Item -ItemType Directory -Force (Join-Path $Root 'PLAN') | Out-Null
    Set-TextLf (Join-Path $Root 'PLAN/CANONR-9001_do.md') @('# DO ticket', '', '**Status:** BlockQuestions')
    Set-TextLf (Join-Path $Root 'PLAN/CANONR-9002_scope.md') @('# Scope ticket', '', 'Marked: no pass takes it by recommendation.')
    Set-TextLf (Join-Path $Root 'PLAN/CANONR-9003_review.md') @('# Review ticket', '', '**Status:** Draft')
    $rows = @(
        '{"id":"CANONR-9001","name":"do-item","status":"BlockQuestions","file":"PLAN/CANONR-9001_do.md","statusNote":"DO: desk step"}'
        '{"id":"CANONR-9002","name":"scope-item","status":"Draft","file":"PLAN/CANONR-9002_scope.md","statusNote":""}'
        '{"id":"CANONR-9003","name":"review-item","status":"Draft","file":"PLAN/CANONR-9003_review.md","statusNote":""}'
        '{"id":"CANONR-9004","name":"done-item","status":"Verified","file":"PLAN/DONE/CANONR-9004_done.md","statusNote":""}'
    )
    Set-TextLf (Join-Path $Root 'PLAN/spec-catalog.jsonl') $rows
}

$scratch = Join-Path $SourceRoot ('temp/consolidate-round/' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path $scratch | Out-Null
    $prepScript = Join-Path $SourceRoot 'tools/consolidate-prep.ps1'
    $closeScript = Join-Path $SourceRoot 'tools/consolidate-close.ps1'
    $checkContracts = Join-Path $SourceRoot 'tools/check-contracts.ps1'

    $cat = Join-Path $scratch 'catalog'
    $canon = Join-Path $scratch 'canon'
    $lockPath = Join-Path $scratch 'contracts-writer.lock'
    New-ScratchCatalog -Root $cat -WithGit
    New-ScratchCanon -Root $canon

    $stubCheckOpen = Join-Path $scratch 'stub-check-open.ps1'
    Set-TextLf $stubCheckOpen @(
        'param([string]$CatalogRoot, [switch]$Json, [switch]$Render)',
        'if ($Render) { Write-Output "render: 0 cell(s) rewritten"; exit 0 }',
        'if ($Json) { Write-Output ''[{"id":"CTR-PROP","severity":"warn","path":"_meta/RULES.md","line":0,"message":"1 open proposal(s) await a decision: alpha/PROPOSAL-2026-12-03-demo.md"}]''; exit 0 }',
        'Write-Output "result: 0 error(s), 1 warning(s)"; exit 0'
    )

    $stubCheckClean = Join-Path $scratch 'stub-check-clean.ps1'
    Set-TextLf $stubCheckClean @(
        'param([string]$CatalogRoot, [switch]$Json, [switch]$Render)',
        'if ($Render) { Write-Output "render: 0 cell(s) rewritten"; exit 0 }',
        'if ($Json) { Write-Output "[]"; exit 0 }',
        'Write-Output "result: 0 error(s), 0 warning(s)"; exit 0'
    )

    $stubDraftLog = Join-Path $scratch 'draft-calls.log'
    $stubDraft = Join-Path $scratch 'stub-spec-draft.ps1'
    Set-TextLf $stubDraft @(
        'param([string]$Project, [string]$Slug, [string]$TextFile)',
        "Add-Content -LiteralPath '$stubDraftLog' -Value (`"`$Project|`$Slug|`$TextFile`")",
        'Write-Host "drafted ${Project}:PRODA-0001 file=PLAN/PRODA-0001_${Slug}.md priority=50 pq=queued position=0/0"',
        'exit 0'
    )

    # CANONR-0341: a drafting child that prints no parseable drafted line must fail the close, not leave an empty entry.
    $stubDraftNoLine = Join-Path $scratch 'stub-spec-draft-no-line.ps1'
    Set-TextLf $stubDraftNoLine @(
        'param([string]$Project, [string]$Slug, [string]$TextFile)',
        "Add-Content -LiteralPath '$stubDraftLog' -Value (`"`$Project|`$Slug|`$TextFile`")",
        'Write-Host "spec-draft: captured ${Project}:PRODA-0002 (PLAN/PRODA-0002_${Slug}.md), Draft, priority 50"',
        'exit 0'
    )

    $stubDeployLog = Join-Path $scratch 'deploy-calls.log'
    $stubDeploy = Join-Path $scratch 'stub-deploy.ps1'
    Set-TextLf $stubDeploy @(
        'param([switch]$Yes)',
        "Add-Content -LiteralPath '$stubDeployLog' -Value (`"deploy Yes=`$([bool]`$Yes)`")",
        'Write-Output "stub deploy ok"',
        'exit 0'
    )

    $roundDate = '2026-12-03'

    Test-Case 'read-only prep inspects proposals, mirrors, budgets, function-parity and canon tickets without locking' {
        $r = Invoke-ScriptLocal $prepScript @{
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $checkContracts
            SkipDeployPreview    = $true
            Json                 = $true
        }
        Assert-That ($r.code -eq 0) "exit=$($r.code) out=$($r.output)"
        Assert-That (-not (Test-Path -LiteralPath $lockPath)) 'read-only prep must not create lock file'
        $obj = $r.output | ConvertFrom-Json
        Assert-That ($obj.lock -eq 'skipped' -and $obj.snapshot -eq 'skipped') "lock=$($obj.lock) snap=$($obj.snapshot)"
        Assert-That ($obj.openProposalCount -eq 1) "openProposalCount=$($obj.openProposalCount)"
        $prop = $obj.openProposals[0]
        Assert-That ($prop.path -eq 'alpha/PROPOSAL-2026-12-03-demo.md') "path=$($prop.path)"
        Assert-That ($prop.lineEnding -eq 'LF') "lineEnding=$($prop.lineEnding)"
        $c = $prop.contracts[0]
        Assert-That ($c.id -eq 'ALPHA' -and $c.version -eq '1.1') "contract=$($c.id) v$($c.version)"
        Assert-That ($c.siblingDoc -eq 'alpha/ALPHA.md') "siblingDoc=$($c.siblingDoc)"
        Assert-That ($c.sizeBudgets.'alpha/README.md' -eq 4096) 'missing size budget'
        Assert-That (@($c.functionParityFunctions) -contains 'A01') 'missing function-parity A01'
        Assert-That ($obj.canonTicketCount -eq 3) "canonTicketCount=$($obj.canonTicketCount)"
        $clsById = @{}
        foreach ($t in $obj.canonTickets) { $clsById[$t.id] = $t.classification }
        Assert-That ($clsById['CANONR-9001'] -eq 'attended_do') "9001=$($clsById['CANONR-9001'])"
        Assert-That ($clsById['CANONR-9002'] -eq 'campaign_or_scope') "9002=$($clsById['CANONR-9002'])"
        Assert-That ($clsById['CANONR-9003'] -eq 'review_candidate') "9003=$($clsById['CANONR-9003'])"
    }

    Test-Case 'prep -Acquire takes lock and opening git snapshot, and refuses exit 4 when busy' {
        $busyLock = Join-Path $scratch 'busy.lock'
        $busyJson = @{ owner = '00000000-0000-0000-0000-000000000099'; name = 'other-session'; ticket = 'CANONR-OTHER'; since = (Get-Date).ToString('o') } | ConvertTo-Json -Compress
        Set-TextLf $busyLock @($busyJson)
        $rBusy = Invoke-ScriptLocal $prepScript @{
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $busyLock
            CheckContractsScript = $stubCheckClean
            SkipDeployPreview    = $true
            Acquire              = $true
            Ticket               = 'CANONR-0316-test'
            Json                 = $true
        }
        Assert-That ($rBusy.code -eq 4) "expected exit 4, got $($rBusy.code): $($rBusy.output)"

        Set-TextLf (Join-Path $cat 'alpha/NOTE.md') @('# Note', '', 'Pre-round change.')
        $rAcq = Invoke-ScriptLocal $prepScript @{
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckOpen
            SkipDeployPreview    = $true
            Acquire              = $true
            Ticket               = 'CANONR-0316-test'
            Json                 = $true
        }
        Assert-That ($rAcq.code -eq 0) "exit=$($rAcq.code) out=$($rAcq.output)"
        Assert-That (Test-Path -LiteralPath $lockPath) 'lock file was not created'
        $obj = $rAcq.output | ConvertFrom-Json
        Assert-That ($obj.snapshot -eq 'committed') "snapshot=$($obj.snapshot)"
        $lastSubject = (& git -C $cat log -1 --pretty=%s 2>&1 | Out-String).Trim()
        Assert-That ($lastSubject -eq 'Before CANONR-0316-test: the catalog as found') "subject=$lastSubject"
    }

    $manifestPath = Join-Path $scratch 'round1.json'
    $manifestObj = [ordered]@{
        title     = 'Alpha demo consolidation'
        date      = $roundDate
        ticket    = 'CANONR-0316-test'
        decisions = @(
            [ordered]@{
                proposal    = 'alpha/PROPOSAL-2026-12-03-demo.md'
                applied     = 'Accepted by recommendation'
                alternative = 'Leave ALPHA at 1.1'
                produced    = 'ALPHA 1.2'
            }
        )
        owed      = @(
            [ordered]@{
                project = 'prod-a'
                slug    = 'adopt-alpha-1-2'
                text    = 'Catch up prod-a to ALPHA 1.2.'
                summary = 'Catch up prod-a to ALPHA 1.2.'
            }
        )
    }
    Set-TextLf $manifestPath @(($manifestObj | ConvertTo-Json -Depth 5))

    Test-Case 'close refuses open proposals without -AllowOpen and -DryRun writes nothing' {
        $rFail = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $manifestPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckOpen
            SpecDraftScript      = $stubDraft
            DeployScript         = $stubDeploy
            DryRun               = $true
        }
        Assert-That ($rFail.code -eq 1 -and $rFail.output -match 'open proposals remain') "expected exit 1, got $($rFail.code): $($rFail.output)"

        $rDry = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $manifestPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckOpen
            SpecDraftScript      = $stubDraft
            DeployScript         = $stubDeploy
            AllowOpen            = $true
            DryRun               = $true
            Json                 = $true
        }
        Assert-That ($rDry.code -eq 0) "dryRun exit=$($rDry.code) out=$($rDry.output)"
        $dObj = $rDry.output | ConvertFrom-Json
        Assert-That ($dObj.dryRun -eq $true -and $dObj.consolidationFile -eq "_meta/CONSOLIDATION-$roundDate.md") "dry=$($rDry.output)"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $cat "_meta/CONSOLIDATION-$roundDate.md"))) 'DryRun must not write consolidation file'
        Assert-That (Test-Path -LiteralPath $lockPath) 'DryRun must not release lock'
    }

    Test-Case 'full closeout renders, verifies, drafts owed tickets, writes LF record, commits, releases lock, skips deploy' {
        # Bump ALPHA block to 1.2 and accept proposal so real check-contracts -Render updates REGISTRY.md.
        Set-TextLf (Join-Path $cat 'alpha/README.md') @(
            '# Alpha - fixture domain',
            '',
            '```contract',
            'id: ALPHA',
            'version: 1.2',
            'status: active',
            'owner: canon',
            'since: 2026-12-03',
            'wire: none',
            'consumers: prod-a',
            'artifacts: none',
            '```',
            '',
            'Alpha contract text.'
        )
        Set-TextLf (Join-Path $cat 'alpha/PROPOSAL-2026-12-03-demo.md') @(
            '# Proposal: ALPHA demo change',
            '',
            "**Status:** accepted ($roundDate, applied by recommendation)",
            '',
            'Proposes updating ALPHA.'
        )
        $rClose = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $manifestPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $checkContracts
            SpecDraftScript      = $stubDraft
            DeployScript         = $stubDeploy
            Json                 = $true
        }
        Assert-That ($rClose.code -eq 0) "close exit=$($rClose.code) out=$($rClose.output)"
        $cObj = $rClose.output | ConvertFrom-Json
        Assert-That ($cObj.consolidationFile -eq "_meta/CONSOLIDATION-$roundDate.md") "file=$($cObj.consolidationFile)"
        Assert-That ($cObj.commit -eq 'committed') "commit=$($cObj.commit)"
        Assert-That ($cObj.drafted.Count -eq 1 -and $cObj.drafted[0].id -eq 'PRODA-0001') "drafted id: $($cObj.drafted[0].id)"
        Assert-That ($cObj.drafted[0].file -eq 'PLAN/PRODA-0001_adopt-alpha-1-2.md') "drafted file: $($cObj.drafted[0].file)"
        Assert-That ($cObj.drafted[0].pq -eq 'queued') "drafted pq: $($cObj.drafted[0].pq)"
        Assert-That (-not (Test-Path -LiteralPath $lockPath)) 'lock was not released'
        Assert-That (-not (Test-Path -LiteralPath $stubDeployLog)) 'deploy should not run without -Deploy'
        Assert-That (Test-Path -LiteralPath $stubDraftLog) 'spec-draft was not invoked'

        $consPath = Join-Path $cat "_meta/CONSOLIDATION-$roundDate.md"
        $consBytes = [System.IO.File]::ReadAllText($consPath, [System.Text.UTF8Encoding]::new($false))
        Assert-That (-not $consBytes.Contains("`r")) 'CONSOLIDATION record must be pure LF'
        Assert-That ($consBytes -match 'PRODA-0001') 'CONSOLIDATION record missing drafted ticket id'
        Assert-That ($consBytes -match 'PLAN/PRODA-0001_adopt-alpha-1-2\.md') 'CONSOLIDATION record missing drafted file'
        Assert-That ($consBytes -match 'pq=queued') 'CONSOLIDATION record missing drafted pq verdict'
        $regText = [System.IO.File]::ReadAllText((Join-Path $cat '_meta/REGISTRY.md'), [System.Text.UTF8Encoding]::new($false))
        Assert-That ($regText -match '\|\s*`ALPHA`\s*\|\s*\[`alpha/`\]\(\.\./alpha/README\.md\)\s*\|\s*1\.2\s*\|') 'registry was not rendered to 1.2'
    }

    Test-Case 'second round same day picks b suffix and invokes deploy.ps1 -Yes only when -Deploy is passed' {
        $rClose2 = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $manifestPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckClean
            SpecDraftScript      = $stubDraft
            DeployScript         = $stubDeploy
            Deploy               = $true
        }
        Assert-That ($rClose2.code -eq 0) "close2 exit=$($rClose2.code) out=$($rClose2.output)"
        Assert-That ($rClose2.output -match "_meta/CONSOLIDATION-${roundDate}b\.md") "b-suffix file missing from summary: $($rClose2.output)"
        Assert-That ($rClose2.output -match 'drafted prod-a:PRODA-0001 file=PLAN/PRODA-0001_adopt-alpha-1-2\.md pq=queued') "summary line missing the drafted id, file and pq: $($rClose2.output)"
        Assert-That ($rClose2.output -match 'deploy: exit 0') "deploy line missing: $($rClose2.output)"
        Assert-That (Test-Path -LiteralPath $stubDeployLog) 'stub deploy was not called'
        $depLine = (Get-Content -LiteralPath $stubDeployLog -Raw).Trim()
        Assert-That ($depLine -eq 'deploy Yes=True') "deploy log=$depLine"
    }

    Test-Case 'close exits 1 when spec-draft prints no parseable drafted line' {
        $rNoLine = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $manifestPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckClean
            SpecDraftScript      = $stubDraftNoLine
            DeployScript         = $stubDeploy
        }
        Assert-That ($rNoLine.code -eq 1) "expected exit 1, got $($rNoLine.code): $($rNoLine.output)"
        Assert-That ($rNoLine.output -match 'no drafted line for ''prod-a'' \(adopt-alpha-1-2\)') "refusal does not name project and slug: $($rNoLine.output)"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $cat "_meta/CONSOLIDATION-${roundDate}c.md"))) 'refused close must not write the consolidation record'
    }

    Test-Case 'invalid manifest exits 2 without side effects' {
        $badPath = Join-Path $scratch 'bad.json'
        Set-TextLf $badPath @('{"title":"","decisions":[]}')
        $rBad = Invoke-ScriptLocal $closeScript @{
            ManifestPath         = $badPath
            CatalogRoot          = $cat
            CanonRoot            = $canon
            LockPath             = $lockPath
            CheckContractsScript = $stubCheckClean
        }
        Assert-That ($rBad.code -eq 2) "expected exit 2, got $($rBad.code): $($rBad.output)"
    }

    "consolidate-round: $($run - $failed)/$run passed"
    if ($failed -gt 0) { exit 1 }
    exit 0
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
