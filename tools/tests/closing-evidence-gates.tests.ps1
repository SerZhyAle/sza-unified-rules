#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0615, TASK-FLOW 0.72 section 48 items A and B: unit tests for the audit-evidence parser and classifier
  in tools/harness/spec_catalog/_audit-evidence.ps1. Pure in-process checks; touches no files.
.DESCRIPTION
  Cases:
    bare-existence  - single, chained, and pwsh-wrapped existence/listing probes are ignored; semantic pipes and
                      real commands are kept
    borrowed-ticket - attribution phrases, leading labels, and trailing citations to another ticket are ignored;
                      own ticket id, formerIds, backtick-only ids, and non-attributing mentions are kept
    no-check-reason - valid `No [fast] check applies:` lines are parsed; placeholders, short text, and 5-second
                      excuses under -HasCompileCheck are rejected
    get-evidence    - Executed, RawExecuted, IgnoredBareExistence, IgnoredBorrowed, PassCount, Unrun, NoCheckReason,
                      and TargetStatus (Verified, Implemented, BlockNeedUserTest) refusal and exemption rules
  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$Catalog = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\spec_catalog'))
. (Join-Path $Catalog '_audit-evidence.ps1')
. (Join-Path $Catalog '_plan-contract.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-Equal($Actual, $Expected, [string] $What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

Run-Case 'bare-existence: single, chained, and wrapped probes return true; real checks return false' {
    $bare = @(
        'Test-Path foo.txt'
        'Get-Item src/app.ps1'
        'gi src/app.ps1'
        'Get-ChildItem src'
        'gci src'
        'ls -la src'
        'dir /b src'
        'stat src/app.ps1'
        'test -f src/app.ps1'
        '[ -e src/app.ps1 ]'
        'if exist src\app.ps1 echo ok'
        'Test-Path a.txt; Test-Path b.txt'
        'test -f a.txt && test -d b'
        'ls a || dir b'
        'pwsh -NoProfile -Command "Test-Path foo.txt"'
        "powershell -NoProfile -c 'Get-Item a; Test-Path b'"
        'Get-ChildItem src | Out-Null'
    )
    foreach ($cmd in $bare) {
        Assert-Equal (Test-AuditBareExistenceCommand -Command $cmd) $true "bare: $cmd"
    }

    $real = @(
        'pwsh -NoProfile -File tools/check-rules.ps1'
        'Test-Path a.txt; Select-String -Path a.txt -Pattern foo'
        'Get-ChildItem src | Select-String -Pattern foo'
        'Get-Item config.json | ConvertFrom-Json'
        'gci src | Measure-Object'
        'gci src | Where-Object { $_.Length -gt 0 }'
        'gci src | ForEach-Object { $_.Name }'
        'pwsh -NoProfile -Command "Get-Content a.txt | ConvertFrom-Json"'
        'pytest tests/test_parser.py'
    )
    foreach ($cmd in $real) {
        Assert-Equal (Test-AuditBareExistenceCommand -Command $cmd) $false "real: $cmd"
    }
}

Run-Case 'borrowed-ticket: attribution phrases, leading labels, and trailing citations are caught' {
    $borrowed = @(
        '- `pwsh -File gate.ps1` - exit 0 (from PROJ-0002)'
        '- `pwsh -File gate.ps1` - exit 0, verified in PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, ran in PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, already passed in PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, covered by PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, same as PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, carried from PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, borrowed from PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, reused from PROJ-0002'
        '- `pwsh -File gate.ps1` - exit 0, see PROJ-0002'
        '- PROJ-0002: `pwsh -File gate.ps1` - exit 0'
        '- [PROJ-0002] `pwsh -File gate.ps1` - exit 0'
        '- (PROJ-0002) `pwsh -File gate.ps1` - exit 0'
        '- `pwsh -File gate.ps1` - exit 0 (PROJ-0002)'
        '- `pwsh -File gate.ps1` - exit 0 [PROJ-0002].'
    )
    foreach ($line in $borrowed) {
        Assert-Equal (Test-AuditBorrowedTicketLine -Line $line -TicketId 'PROJ-0001') $true "borrowed: $line"
    }

    $legit = @(
        '- `pwsh -File gate.ps1` - exit 0 (from PROJ-0001)'
        '- `pwsh -File gate.ps1` - exit 0 (from S0123)'
        '- `pwsh -File gate.ps1 -Id PROJ-0002` - exit 0'
        '- `pwsh -File gate.ps1` - exit 0; regression test for PROJ-0002 parser'
        '- `pwsh -File gate.ps1` - exit 0'
    )
    foreach ($line in $legit) {
        Assert-Equal (Test-AuditBorrowedTicketLine -Line $line -TicketId 'PROJ-0001' -FormerIds @('S0123')) $false "legit: $line"
    }
}

Run-Case 'no-check-reason: valid lines parsed; placeholders, short text, and 5s excuses under compileCheck rejected' {
    Assert-Equal (Get-AuditNoCheckReason -Lines @('No fast check applies: pure static markdown copy update')) 'pure static markdown copy update' 'plain'
    Assert-Equal (Get-AuditNoCheckReason -Lines @('- **No check applies:** visual-only layout tweak on hardware')) 'visual-only layout tweak on hardware' 'bold list'
    Assert-Equal (Get-AuditNoCheckReason -Lines @('- No fast check applies: build exceeds 5 seconds between releases')) 'build exceeds 5 seconds between releases' '5s allowed without compileCheck'

    $rejected = @(
        'No fast check applies: [...]'
        'No fast check applies: TODO'
        'No fast check applies: TBD'
        'No fast check applies: N/A'
        'No fast check applies: none'
        'No fast check applies: -'
        'No fast check applies: short'
    )
    foreach ($line in $rejected) {
        Assert-Equal ([string](Get-AuditNoCheckReason -Lines @($line))) '' "rejected: $line"
    }

    Assert-Equal ([string](Get-AuditNoCheckReason -Lines @('No fast check applies: build exceeds 5 seconds between releases') -HasCompileCheck)) '' '5s rejected with compileCheck'
    Assert-Equal (Get-AuditNoCheckReason -Lines @('No fast check applies: binary image asset replacement only') -HasCompileCheck) 'binary image asset replacement only' 'concrete non-5s allowed with compileCheck'
}

Run-Case 'get-evidence: counts, PASS 0, bare/borrowed refusals, and TargetStatus exemptions' {
    # Bare-only refusal names bare existence
    $bareOnly = Get-AuditEvidence -Lines @('**Counts:** PASS 1 | FAIL 0 | RELEASE 0', '- `Test-Path foo.txt` - exit 0') -TicketId 'PROJ-0001'
    Assert-Equal $bareOnly.RawExecuted 1 'bare RawExecuted'
    Assert-Equal $bareOnly.Executed 0 'bare Executed'
    Assert-Equal $bareOnly.IgnoredBareExistence 1 'bare IgnoredBareExistence'
    Assert-Equal ($bareOnly.Missing -join '; ' -match 'bare existence') $true 'bare refusal text'

    # Borrowed-only refusal names borrowed
    $borrowedOnly = Get-AuditEvidence -Lines @('**Counts:** PASS 1 | FAIL 0 | RELEASE 0', '- `pwsh -File gate.ps1` - exit 0 (from PROJ-0002)') -TicketId 'PROJ-0001'
    Assert-Equal $borrowedOnly.RawExecuted 1 'borrowed RawExecuted'
    Assert-Equal $borrowedOnly.Executed 0 'borrowed Executed'
    Assert-Equal $borrowedOnly.IgnoredBorrowed 1 'borrowed IgnoredBorrowed'
    Assert-Equal ($borrowedOnly.Missing -join '; ' -match 'borrowed') $true 'borrowed refusal text'

    # PASS 0 refused for Implemented without exemption
    $passZero = Get-AuditEvidence -Lines @('**Counts:** PASS 0 | FAIL 0 | RELEASE 1', '- `pwsh -File gate.ps1` - exit 0') -TicketId 'PROJ-0001' -TargetStatus 'Implemented'
    Assert-Equal $passZero.PassCount 0 'PassCount 0'
    Assert-Equal ($passZero.Missing -join '; ' -match 'PASS 0') $true 'PASS 0 refused'
    Assert-Equal ($passZero.Missing -join '; ' -match 'RELEASE') $false 'RELEASE allowed for Implemented'

    # No fast check applies exempts Implemented and BlockNeedUserTest, never Verified
    $exemptLines = @('**Counts:** PASS 0 | FAIL 0 | RELEASE 1', '- No fast check applies: pure static asset replacement only')
    $implExempt = Get-AuditEvidence -Lines $exemptLines -TicketId 'PROJ-0001' -TargetStatus 'Implemented'
    Assert-Equal $implExempt.Missing.Count 0 'Implemented exempt'
    $userTestExempt = Get-AuditEvidence -Lines $exemptLines -TicketId 'PROJ-0001' -TargetStatus 'BlockNeedUserTest'
    Assert-Equal $userTestExempt.Missing.Count 0 'BlockNeedUserTest exempt'
    $verifiedNotExempt = Get-AuditEvidence -Lines $exemptLines -TicketId 'PROJ-0001' -TargetStatus 'Verified'
    Assert-Equal ($verifiedNotExempt.Missing.Count -gt 0) $true 'Verified never exempt'
}

# End-to-end tests against a throwaway repository for update.ps1, close.ps1, and bulk-update.ps1.
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('tf-closing-gates-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$saved = @{
    SZA_PORTFOLIO_ROOT   = $env:SZA_PORTFOLIO_ROOT
    SZA_PROJECT_ROOT     = $env:SZA_PROJECT_ROOT
    SZA_PQ_IN_SYNC       = $env:SZA_PQ_IN_SYNC
    SZA_PQ_NO_PROJECTION = $env:SZA_PQ_NO_PROJECTION
    SZA_BLOCK_LINKS      = $env:SZA_BLOCK_LINKS
}

function Write-Utf8([string] $Path, [string] $Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

try {
    $repo = Join-Path $scratch 'repo'
    Write-Utf8 (Join-Path $repo '.sza-profile.json') '{"probes":{"enabled":false},"commands":{"compileCheck":"dotnet build --no-restore"}}'

    $e2eSpecs = @(
        @{ id = 'S0101'; status = 'In Progress'; audit = '' },
        @{ id = 'S0102'; status = 'In Progress'; audit = "**Counts:** PASS 0 | FAIL 0 | RELEASE 1`n- ``pwsh -File gate.ps1`` - exit 0" },
        @{ id = 'S0103'; status = 'In Progress'; audit = "**Counts:** PASS 0 | FAIL 0 | RELEASE 1`n- No fast check applies: TODO" },
        @{ id = 'S0104'; status = 'In Progress'; audit = "**Counts:** PASS 0 | FAIL 0 | RELEASE 1`n- No fast check applies: build exceeds 5 seconds between releases" },
        @{ id = 'S0105'; status = 'In Progress'; audit = "**Counts:** PASS 0 | FAIL 0 | RELEASE 1`n- No fast check applies: pure static image asset replacement only" },
        @{ id = 'S0106'; status = 'In Progress'; audit = "**Counts:** PASS 1 | FAIL 0 | RELEASE 0`n- ``Test-Path foo.txt`` - exit 0" },
        @{ id = 'S0107'; status = 'In Progress'; audit = "**Counts:** PASS 1 | FAIL 0 | RELEASE 0`n- ``pwsh -File gate.ps1`` - exit 0 (from S0199)" },
        @{ id = 'S0108'; status = 'In Progress'; audit = "**Counts:** PASS 1 | FAIL 0 | RELEASE 0`n- ``pwsh -File gate.ps1`` - exit 0" },
        @{ id = 'S0109'; status = 'In Progress'; audit = "**Counts:** PASS 1 | FAIL 0 | RELEASE 0`n- ``pwsh -File gate.ps1`` - exit 0" }
    )
    $rows = foreach ($s in $e2eSpecs) {
        $file = "PLAN/$($s.id)_t.md"
        Write-Utf8 (Join-Path $repo $file) "# $($s.id)_t`n`n**Status:** $($s.status)`n`n**Device check:** Visual check on device.`n`n## Last Audit`n`n$($s.audit)`n"
        [ordered]@{ id = $s.id; name = 't'; status = $s.status; priority = 50; file = $file; created = '2026-12-21'; updated = '2026-12-21 00:00' } | ConvertTo-Json -Compress
    }
    $ledger = Join-Path $repo 'PLAN\spec-catalog.jsonl'
    Write-Utf8 $ledger (($rows -join "`n") + "`n")

    $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'portfolio'
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PQ_IN_SYNC = '1'
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:SZA_BLOCK_LINKS = '0'

    function Get-E2ERowStatus([string] $Id) {
        return [string](Get-Content -LiteralPath $ledger -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.id -eq $Id }).status
    }
    function Invoke-Cat([string] $Script, [hashtable] $Params) {
        $global:LASTEXITCODE = 0
        $said = [System.Collections.Generic.List[string]]::new()
        try { & (Join-Path $Catalog $Script) @Params *>&1 | ForEach-Object { $said.Add([string]$_) } }
        catch { $said.Add($_.Exception.Message); if ($global:LASTEXITCODE -eq 0) { $global:LASTEXITCODE = 1 } }
        return @{ code = $global:LASTEXITCODE; out = ($said -join "`n") }
    }

    Run-Case 'e2e-gate1-implemented: update.ps1 refuses empty, PASS 0, placeholder, and 5s-excuse with compileCheck; admits valid exemption' {
        $r1 = Invoke-Cat 'update.ps1' @{ Id = 'S0101'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0101') 'In Progress' "S0101 empty refused: $($r1.out)"
        Assert-Equal ($r1.out -match 'dotnet build --no-restore') $true "S0101 names compileCheck: $($r1.out)"

        $r2 = Invoke-Cat 'update.ps1' @{ Id = 'S0102'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0102') 'In Progress' "S0102 PASS 0 refused: $($r2.out)"
        Assert-Equal ($r2.out -match 'PASS 0') $true "S0102 mentions PASS 0: $($r2.out)"

        $r3 = Invoke-Cat 'update.ps1' @{ Id = 'S0103'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0103') 'In Progress' "S0103 placeholder refused: $($r3.out)"

        $r4 = Invoke-Cat 'update.ps1' @{ Id = 'S0104'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0104') 'In Progress' "S0104 5s excuse refused with compileCheck: $($r4.out)"
        Assert-Equal ($r4.out -match 'dotnet build --no-restore') $true "S0104 names compileCheck: $($r4.out)"

        $r5 = Invoke-Cat 'update.ps1' @{ Id = 'S0105'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0105') 'Implemented' "S0105 valid exemption admitted: $($r5.out)"
    }

    Run-Case 'e2e-gate1-usertest-and-bulk: BlockNeedUserTest and bulk-update.ps1 enforce Gate 1' {
        $r1 = Invoke-Cat 'update.ps1' @{ Id = 'S0103'; Status = 'BlockNeedUserTest'; StatusNote = 'device check' }
        Assert-Equal (Get-E2ERowStatus 'S0103') 'In Progress' "S0103 BlockNeedUserTest placeholder refused: $($r1.out)"

        $r2 = Invoke-Cat 'bulk-update.ps1' @{ Id = @('S0101'); Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0101') 'In Progress' "bulk-update empty refused: $($r2.out)"

        $r3 = Invoke-Cat 'bulk-update.ps1' @{ Id = @('S0108'); Status = 'BlockNeedUserTest'; StatusNote = 'device check' }
        Assert-Equal (Get-E2ERowStatus 'S0108') 'BlockNeedUserTest' "bulk-update proven BlockNeedUserTest admitted: $($r3.out)"
    }

    Run-Case 'e2e-gate2-verified: update.ps1 and close.ps1 refuse bare Test-Path and borrowed-ticket, admit fresh check' {
        $r1 = Invoke-Cat 'update.ps1' @{ Id = 'S0106'; Status = 'Verified' }
        Assert-Equal (Get-E2ERowStatus 'S0106') 'In Progress' "S0106 bare Test-Path refused: $($r1.out)"
        Assert-Equal ($r1.out -match 'ignored \(bare existence\):.*Test-Path foo\.txt') $true "S0106 names ignored bare line: $($r1.out)"

        $r2 = Invoke-Cat 'close.ps1' @{ Id = 'S0107'; Status = 'Verified' }
        Assert-Equal (Get-E2ERowStatus 'S0107') 'In Progress' "S0107 borrowed-ticket refused: $($r2.out)"
        Assert-Equal ($r2.out -match 'ignored \(borrowed ticket\):.*S0199') $true "S0107 names ignored borrowed line: $($r2.out)"

        $r3 = Invoke-Cat 'close.ps1' @{ Id = 'S0109'; Status = 'Verified' }
        Assert-Equal (Get-E2ERowStatus 'S0109') 'Verified' "S0109 fresh check admitted by close.ps1: $($r3.out)"
    }

    # Gate 3 (CANONR-0617, TASK-FLOW 0.72 section 48 item C): unit matrix in-process + focused E2E wiring.
    Run-Case 'gate3-parser: grade threshold, tactical folder, inline sections, markers, and decoys' {
        $gradeCases = @(
            @{ text = '**Complexity:** 40 - boundary'; grade = 40; rec = $true },
            @{ text = '**Complexity:** 60 - complex'; grade = 60; rec = $true },
            @{ text = '**Complexity:** medium - word'; grade = 50; rec = $true },
            @{ text = ''; grade = 50; rec = $false },
            @{ text = '**Complexity:** TBD'; grade = 50; rec = $false },
            @{ text = '**Complexity:** 39 - below line'; grade = 39; rec = $true },
            @{ text = '**Complexity:** light - word'; grade = 15; rec = $true }
        )
        foreach ($gc in $gradeCases) {
            $lines = @('# S0200_t', '', '**Status:** Draft') + $(if ($gc.text) { @($gc.text) } else { @() })
            $g = Get-SzaPlanContractGrade -Lines $lines
            Assert-Equal $g.Grade $gc.grade "grade for '$($gc.text)'"
            Assert-Equal $g.Recognised $gc.rec "recognised for '$($gc.text)'"
        }

        $folderBase = Join-Path $scratch 'g3-folders'
        Write-Utf8 (Join-Path $folderBase 'empty-idx\INDEX.md') "   `n  "
        Write-Utf8 (Join-Path $folderBase 'good-idx\INDEX.md') "**Phases:** 1 / 1 done`n"
        Write-Utf8 (Join-Path $folderBase 'good-phase\PHASE_01__a.md') "# Phase 01`n`nStep 1`n"
        Assert-Equal (Test-PlanFolderContract -Folders @((Join-Path $folderBase 'empty-idx'))).Found $false 'whitespace INDEX refused'
        Assert-Equal (Test-PlanFolderContract -Folders @((Join-Path $folderBase 'good-idx'))).Found $true 'non-empty INDEX admitted'
        Assert-Equal (Test-PlanFolderContract -Folders @((Join-Path $folderBase 'good-phase'))).Found $true 'non-empty PHASE_*.md admitted'

        $noMatch = @(
            @('no plan', @('# S0200_t', '## 1. Problem', 'Text')),
            @('decoy inside Last Audit', @('# S0200_t', '## Last Audit', '### Plan', '- decoy', '**Check:** `x`')),
            @('empty Plan with hr', @('# S0200_t', '## Plan', '---', '## Notes', 'plain text')),
            @('code fence decoy Check', @('# S0200_t', '```md', '**Check:** `pwsh -File g.ps1`', '```')),
            @('dangling Files touched', @('# S0200_t', '**Files touched:**', '', '## Notes', 'text'))
        )
        foreach ($nm in $noMatch) {
            Assert-Equal (Test-SpecPlanContract -Lines $nm[1]).Found $false "refused: $($nm[0])"
        }

        $yesMatch = @(
            @('inline Plan', @('# S0200_t', '## Plan', '- edit file A')),
            @('inline Files Touched', @('# S0200_t', '## Files Touched', '- src/a.ps1')),
            @('compact Phase 01', @('# S0200_t', '# Phase 01', 'step body')),
            @('Verification Contract fenced', @('# S0200_t', '## Verification Contract', '```text', 'a.ps1', '```')),
            @('Check line', @('# S0200_t', '**Check:** `pwsh -NoProfile -File tools/check-rules.ps1`')),
            @('step status marker', @('# S0200_t', '**Status:** `[x]`')),
            @('Files touched line', @('# S0200_t', '**Files touched:** src/a.ps1')),
            @('Files touched block', @('# S0200_t', '**Files touched:**', '- src/a.ps1'))
        )
        foreach ($ym in $yesMatch) {
            Assert-Equal (Test-SpecPlanContract -Lines $ym[1]).Found $true "admitted: $($ym[0])"
        }
    }

    $provenAudit = "## Last Audit`n`n**Counts:** PASS 1 | FAIL 0 | RELEASE 0`n- ``pwsh -File gate.ps1`` - exit 0`n"
    $g3Specs = @(
        @{ id = 'S0201'; status = 'Draft'; complexity = '**Complexity:** 60 - complex'; body = ''; extra = $provenAudit },
        @{ id = 'S0202'; status = 'Draft'; complexity = ''; body = ''; extra = $provenAudit },
        @{ id = 'S0203'; status = 'Draft'; complexity = '**Complexity:** 39 - below line'; body = ''; extra = $provenAudit },
        @{ id = 'S0204'; status = 'Draft'; complexity = '**Complexity:** 60 - folder plan'; body = ''; extra = $provenAudit; folderFile = 'PHASE_01__a.md'; folderText = "# Phase 01`n`nStep 1`n" },
        @{ id = 'S0205'; status = 'In Progress'; complexity = '**Complexity:** 60 - non-draft'; body = ''; extra = $provenAudit }
    )
    $g3Rows = foreach ($s in $g3Specs) {
        $file = "PLAN/$($s.id)_t.md"
        $compLine = if ($s.complexity) { "$($s.complexity)`n" } else { '' }
        Write-Utf8 (Join-Path $repo $file) "# $($s.id)_t`n`n**Status:** $($s.status)`n$compLine`n$($s.body)`n$($s.extra)`n"
        if ($s.ContainsKey('folderFile')) {
            Write-Utf8 (Join-Path $repo "PLAN\$($s.id)_t\$($s.folderFile)") $s.folderText
        }
        [ordered]@{ id = $s.id; name = 't'; status = $s.status; priority = 50; file = $file; created = '2026-12-21'; updated = '2026-12-21 00:00' } | ConvertTo-Json -Compress
    }
    $existingLedger = [IO.File]::ReadAllText($ledger, [Text.Encoding]::UTF8)
    Write-Utf8 $ledger ($existingLedger + ($g3Rows -join "`n") + "`n")

    Run-Case 'e2e-gate3-wiring: update.ps1 refuses high/missing Draft leaps, admits grade 39, planned 60, and non-Draft 60; exit 2 on bad id' {
        $r1 = Invoke-Cat 'update.ps1' @{ Id = 'S0201'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0201') 'Draft' "S0201 Draft -> Implemented refused: $($r1.out)"
        Assert-Equal ($r1.out -match 'S0201' -and $r1.out -match '60' -and $r1.out -match 'Draft -> Implemented' -and $r1.out -match 'Approved -> Tactical -> In Progress') $true "S0201 refusal text: $($r1.out)"

        $r2 = Invoke-Cat 'update.ps1' @{ Id = 'S0202'; Status = 'Verified' }
        Assert-Equal (Get-E2ERowStatus 'S0202') 'Draft' "S0202 missing complexity Draft -> Verified refused: $($r2.out)"
        Assert-Equal ($r2.out -match 'S0202' -and $r2.out -match '50' -and $r2.out -match 'Draft -> Verified') $true "S0202 refusal text: $($r2.out)"

        $r3 = Invoke-Cat 'update.ps1' @{ Id = 'S0203'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0203') 'Implemented' "S0203 grade 39 Draft -> Implemented admitted: $($r3.out)"

        $r4 = Invoke-Cat 'update.ps1' @{ Id = 'S0204'; Status = 'Verified' }
        Assert-Equal (Get-E2ERowStatus 'S0204') 'Verified' "S0204 planned grade 60 Draft -> Verified admitted: $($r4.out)"

        $r5 = Invoke-Cat 'update.ps1' @{ Id = 'S0205'; Status = 'Implemented' }
        Assert-Equal (Get-E2ERowStatus 'S0205') 'Implemented' "S0205 In Progress grade 60 unaffected: $($r5.out)"

        $bad = Invoke-Cat 'check-plan-contract.ps1' @{ Id = 'BADID' }
        Assert-Equal $bad.code 2 "check-plan-contract invalid id exits 2: $($bad.out)"
        $miss = Invoke-Cat 'check-plan-contract.ps1' @{ Id = 'S9999' }
        Assert-Equal $miss.code 2 "check-plan-contract missing record exits 2: $($miss.out)"
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "run=$run passed=$passed failed=$failed"
if ($failed -gt 0) { exit 1 }
exit 0
