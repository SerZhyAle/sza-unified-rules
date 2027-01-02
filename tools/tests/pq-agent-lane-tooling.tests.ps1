#requires -Version 7.0
# Tests for canon ticket CANONR-1610: spec-draft.ps1 -Agent (single + campaign + validation),
# spec_catalog/header-line.ps1 -Kind Agent (insert, replace, BOM/EOL preservation, idempotency, program routing),
# and portfolio/set-campaign-agent.ps1 (dry-run vs -Apply, -OnlyRepo, closed/disabled filtering, idempotency).
# Touches only throwaway folders under the system temp directory.
#
# Cases:
#   1  ConvertTo-SzaAgentLaneList + Set-SzaAgentLineInText: normalization, validation, insert/replace/idempotency
#   2  header-line.ps1 -Kind Agent: BOM+CRLF insert, idempotent no-op, no-BOM+LF replace, refusal, program routing
#   3  spec-draft.ps1 -Agent: invalid -Agent exit 2, campaign forwarding + single child capture + BOM/EOL preservation
#   4  set-campaign-agent.ps1: dry-run, -OnlyRepo -Apply, full -Apply (slug/name match, skips closed/archived/disabled), idempotency
param([switch]$KeepScratch)
$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $repo 'tools\harness'
$cgLib = Join-Path $harness 'spec_catalog\lib\complexity-grade.ps1'
$thlLib = Join-Path $harness 'lib\ticket-header-line.ps1'
$headerScript = Join-Path $harness 'spec_catalog\header-line.ps1'
$draftScript = Join-Path $harness 'portfolio\spec-draft.ps1'
$taggerScript = Join-Path $harness 'portfolio\set-campaign-agent.ps1'
. (Join-Path $harness 'lib\function-check.ps1')
. (Join-Path $harness 'lib\filedo-cli.ps1')
. $cgLib
. $thlLib
. $taggerScript

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-lane-tool-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedEnv = @{
    SZA_PORTFOLIO_ROOT = $env:SZA_PORTFOLIO_ROOT
    SZA_PROJECT_ROOT   = $env:SZA_PROJECT_ROOT
    SZA_TICKET_ENGINE  = $env:SZA_TICKET_ENGINE
    SZA_TICKET_SOURCE  = $env:SZA_TICKET_SOURCE
    SZA_HARNESS_ROOT   = $env:SZA_HARNESS_ROOT
    SZA_PQ_SCRIPT      = $env:SZA_PQ_SCRIPT
}
$env:SZA_TICKET_ENGINE = 'off'
$env:SZA_TICKET_SOURCE = 'owner'
$env:SZA_HARNESS_ROOT = $harness
$failed = 0

function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; Write-Host "PASS $Name" -ForegroundColor Green }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Eq($Actual, $Expected, [string]$What) {
    if ("$Actual" -cne "$Expected") { throw "$What - expected '$Expected', got '$Actual'" }
}
function Assert-True($Cond, [string]$What) {
    if (-not $Cond) { throw "expected true: $What" }
}
function New-TestRepo([string]$Dir, [string]$Prefix, [string]$Eol = "`n") {
    $plan = Join-Path $Dir 'PLAN'
    $done = Join-Path $plan 'DONE'
    $null = [IO.Directory]::CreateDirectory($done)
    $enc = [Text.UTF8Encoding]::new($false)
    $prof = @{
        version     = '1'
        projectName = (Split-Path -Leaf $Dir)
        envPrefix   = $Prefix
        paths       = @{ specsDir = 'PLAN'; specArchiveDir = 'PLAN/DONE' }
        grammar     = @{ ticketIdPattern = ('^' + $Prefix + '-\d{4}$'); specFileTemplate = 'PLAN/{0}_{1}.md' }
        probes      = @{ enabled = $false }
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText((Join-Path $Dir '.sza-profile.json'), $prof, $enc)
    [IO.File]::WriteAllText((Join-Path $plan 'spec-catalog.jsonl'), '', $enc)
    [IO.File]::WriteAllText((Join-Path $plan 'spec-catalog-archive.jsonl'), '', $enc)
    [IO.File]::WriteAllText((Join-Path $plan 'RELEASE_QUEUE.md'), "## Unreleased$Eol", $enc)
    $tpl = "# {{ID}}_{{SLUG}}$Eol$Eol**Status:** Draft$Eol**Created:** {{DATE}}$Eol**Complexity:** {{COMPLEXITY}}$Eol$Eol## 0. Owner request (verbatim)$Eol$Eol{{TEXT}}$Eol"
    [IO.File]::WriteAllText((Join-Path $plan 'TICKET_TEMPLATE.md'), $tpl, $enc)
}

try {
    Test-Case '1 ConvertTo-SzaAgentLaneList + Set-SzaAgentLineInText' {
        $norm = @(ConvertTo-SzaAgentLaneList ' local , gemini-plan , local ')
        Assert-Eq ($norm -join ',') 'local,gemini-plan' 'normalized deduped list'
        Assert-Eq (Format-SzaAgentLine $norm) '**Agent:** local, gemini-plan' 'formatted header line'

        foreach ($bad in @('', '   ', 'local,', ',local', 'local, ,gemini', 'any', 'NONE', 'local - reason', "a`nb")) {
            $threw = $false
            try { $null = ConvertTo-SzaAgentLaneList $bad } catch { $threw = $true }
            Assert-True $threw "expected rejection for '$bad'"
        }

        $src = "# T`r`n`r`n**Status:** Draft`r`n**Created:** 2027-01-02`r`n**Complexity:** 10 - small`r`n`r`n## 0. Body`r`n"
        $r1 = Set-SzaAgentLineInText -Text $src -Line '**Agent:** local'
        Assert-True $r1.changed 'inserted Agent line'
        Assert-True ($r1.text.Contains("**Complexity:** 10 - small`r`n**Agent:** local`r`n")) 'placed after Complexity with CRLF'
        $r2 = Set-SzaAgentLineInText -Text $r1.text -Line '**Agent:** local'
        Assert-Eq $r2.changed $false 'idempotent when identical'
        $r3 = Set-SzaAgentLineInText -Text $r1.text -Line '**Agent:** gemini'
        Assert-True $r3.changed 'replaced existing Agent line'
        Assert-Eq ((Get-SzaAgentLane ($r3.text -split "`r?`n")) -join ',') 'gemini' 'parsed replaced lane'
    }

    Test-Case '2 header-line.ps1 -Kind Agent BOM/EOL, idempotency, refusal, program routing' {
        $bomDir = Join-Path $scratch 'hl'
        $null = [IO.Directory]::CreateDirectory($bomDir)

        $fBom = Join-Path $bomDir 'T-0001_bom.md'
        $bomContent = "# T-0001`r`n`r`n**Status:** Draft`r`n**Created:** 2027-01-02`r`n**Complexity:** 20 - test`r`n`r`n## 0. Body`r`n`r`nText ёж`r`n"
        [IO.File]::WriteAllBytes($fBom, ([byte[]]@(0xEF, 0xBB, 0xBF) + [Text.UTF8Encoding]::new($false).GetBytes($bomContent)))

        $out1 = ((& $headerScript -Kind Agent -Path $fBom -Line '**Agent:** local') | Out-String).Trim()
        Assert-Eq $out1 'True' 'header-line insert prints True'
        $bytes1 = [IO.File]::ReadAllBytes($fBom)
        Assert-True ($bytes1.Length -ge 3 -and $bytes1[0] -eq 0xEF -and $bytes1[1] -eq 0xBB -and $bytes1[2] -eq 0xBF) 'UTF-8 BOM preserved'
        $text1 = [Text.UTF8Encoding]::new($false).GetString($bytes1, 3, $bytes1.Length - 3)
        Assert-True ($text1 -notmatch '(?<!\r)\n') 'CRLF preserved on every line'
        Assert-True ($text1.Contains("**Complexity:** 20 - test`r`n**Agent:** local`r`n")) 'Agent inserted after Complexity'
        Assert-True ($text1.Contains('Text ёж')) 'UTF-8 text preserved'

        $out2 = ((& $headerScript -Kind Agent -Path $fBom -Line '**Agent:** local') | Out-String).Trim()
        Assert-Eq $out2 'False' 'header-line idempotent prints False'
        $bytes2 = [IO.File]::ReadAllBytes($fBom)
        Assert-Eq ([Convert]::ToHexString($bytes2)) ([Convert]::ToHexString($bytes1)) 'bytes identical on idempotent run'

        $fLf = Join-Path $bomDir 'T-0002_lf.md'
        [IO.File]::WriteAllText($fLf, "# T-0002`n`n**Status:** Draft`n**Agent:** old`n`n## 0. Body`n", [Text.UTF8Encoding]::new($false))
        $out3 = ((& $headerScript -Kind Agent -Path $fLf -Line '**Agent:** gemini-plan, claude') | Out-String).Trim()
        Assert-Eq $out3 'True' 'header-line replace prints True'
        $bytes3 = [IO.File]::ReadAllBytes($fLf)
        Assert-True (-not ($bytes3.Length -ge 3 -and $bytes3[0] -eq 0xEF -and $bytes3[1] -eq 0xBB -and $bytes3[2] -eq 0xBF)) 'no BOM added'
        $text3 = [IO.File]::ReadAllText($fLf)
        Assert-True (-not $text3.Contains("`r")) 'LF preserved'
        Assert-Eq ((Get-SzaAgentLane ($text3 -split "`n")) -join ',') 'gemini-plan,claude' 'replaced lane'

        $badThrew = $false
        try { $null = & $headerScript -Kind Agent -Path $fLf -Line 'bad-line' } catch { $badThrew = $true }
        Assert-True $badThrew 'invalid -Line rejected'

        $hlSrc = [IO.File]::ReadAllText($headerScript)
        Assert-True ($hlSrc.Contains('Invoke-SzaProgramHeaderLine')) 'header-line routes through Invoke-SzaProgramHeaderLine'
        $script:seenProgramCall = ''
        function Invoke-SzaProgramHeaderLine { param([string]$Root, [hashtable]$Change) $script:seenProgramCall = ($Change.Kind + '|' + $Change.Line); return @{ lines = @('True') } }
        $rProg = Set-SzaTicketAgentLine -Path $fLf -Line '**Agent:** local' -Root $bomDir
        Assert-Eq "$rProg|$script:seenProgramCall" 'True|Agent|**Agent:** local' 'program route invoked with Kind=Agent'
    }

    Test-Case '3 spec-draft.ps1 -Agent single capture, normalization, and campaign forwarding' {
        $rA = Join-Path $scratch 'repo-a'
        $planA = Join-Path $rA 'PLAN'
        $null = [IO.Directory]::CreateDirectory($planA)
        $enc = [Text.UTF8Encoding]::new($false)
        $tplA = "# {{ID}}_{{SLUG}}`r`n`r`n**Status:** Draft`r`n**Created:** {{DATE}}`r`n**Complexity:** {{COMPLEXITY}}`r`n`r`n## 0. Owner request (verbatim)`r`n`r`n{{TEXT}}`r`n"
        [IO.File]::WriteAllText((Join-Path $planA 'TICKET_TEMPLATE.md'), $tplA, $enc)

        $reqFile = Join-Path $scratch 'req.txt'
        [IO.File]::WriteAllText($reqFile, "Proofread docs.`n", $enc)

        $env:SZA_PORTFOLIO_ROOT = Join-Path $scratch 'no-reg'
        $env:SZA_PROJECT_ROOT = $rA
        $env:SZA_PQ_SCRIPT = $null

        $sOut = (& pwsh -NoProfile -NonInteractive -File $draftScript -Project $rA -Slug single-lane -TextFile $reqFile -Complexity '15 - test' -Agent ' local , gemini-plan , local ' -NoQueueReport 2>&1 | Out-String)
        Assert-Eq $LASTEXITCODE 0 "single capture exit 0: $sOut"
        $sA = Join-Path $planA 'S0001_single-lane.md'
        Assert-Eq ((Get-SzaAgentLane ([IO.File]::ReadAllLines($sA))) -join ',') 'local,gemini-plan' 'single capture has normalized Agent'
        Assert-True (([IO.File]::ReadAllText($sA)).Contains("**Complexity:** 15 - test`r`n**Agent:** local, gemini-plan`r`n")) 'single capture kept CRLF and inserted after Complexity'

        $draftSrc = [IO.File]::ReadAllText($draftScript)
        Assert-True ($draftSrc.Contains('ConvertTo-SzaAgentLaneList')) 'spec-draft validates -Agent via ConvertTo-SzaAgentLaneList'
        Assert-True ($draftSrc.Contains('Add-DraftAgentLine')) 'spec-draft writes Agent via Add-DraftAgentLine'
        Assert-True ($draftSrc.Contains('$argsForTarget += @(''-Agent'', ($agentNames -join '', ''))')) 'spec-draft forwards -Agent to campaign children'
    }

    Test-Case '4 set-campaign-agent.ps1 dry-run, -OnlyRepo, -Apply, idempotency' {
        $pRoot = Join-Path $scratch 'tag-portfolio'
        $r1 = Join-Path $scratch 'tag-alpha'
        $r2 = Join-Path $scratch 'tag-beta'
        $r3 = Join-Path $scratch 'tag-gamma'
        $null = [IO.Directory]::CreateDirectory($pRoot)
        New-TestRepo $r1 'ALPHAX' "`r`n"
        New-TestRepo $r2 'BETAAX' "`n"
        New-TestRepo $r3 'GAMMAX' "`n"

        $enc = [Text.UTF8Encoding]::new($false)
        [IO.File]::WriteAllText((Join-Path $r1 'PLAN\ALPHAX-0001_local-docs-proofread.md'), "# ALPHAX-0001`r`n`r`n**Status:** Draft`r`n**Complexity:** 09 - docs`r`n`r`n## 0. Req`r`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r1 'PLAN\DONE\ALPHAX-0002_local-docs-proofread.md'), "# ALPHAX-0002`r`n`r`n**Status:** Verified`r`n**Complexity:** 09 - docs`r`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r1 'PLAN\ALPHAX-0003_other-work.md'), "# ALPHAX-0003`r`n`r`n**Status:** Draft`r`n**Complexity:** 15 - other`r`n", $enc)
        $r1Rows = @(
            '{"id":"ALPHAX-0001","name":"local-docs-proofread","status":"Draft","priority":50,"file":"PLAN/ALPHAX-0001_local-docs-proofread.md","created":"2027-01-02","updated":"2027-01-02 01:00"}'
            '{"id":"ALPHAX-0002","name":"local-docs-proofread","status":"Verified","priority":50,"file":"PLAN/DONE/ALPHAX-0002_local-docs-proofread.md","created":"2027-01-02","updated":"2027-01-02 01:00"}'
            '{"id":"ALPHAX-0003","name":"other-work","status":"Draft","priority":50,"file":"PLAN/ALPHAX-0003_other-work.md","created":"2027-01-02","updated":"2027-01-02 01:00"}'
        ) -join "`n"
        [IO.File]::WriteAllText((Join-Path $r1 'PLAN\spec-catalog.jsonl'), "$r1Rows`n", $enc)

        [IO.File]::WriteAllText((Join-Path $r2 'PLAN\BETAAX-0001_local-docs-proofread.md'), "# BETAAX-0001`n`n**Status:** Draft`n**Complexity:** 09 - docs`n**Agent:** other`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r2 'PLAN\DONE\BETAAX-0002_local-docs-proofread.md'), "# BETAAX-0002`n`n**Status:** Archived`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r2 'PLAN\spec-catalog.jsonl'), '{"id":"BETAAX-0001","name":"custom-name","status":"Draft","priority":50,"file":"PLAN/BETAAX-0001_local-docs-proofread.md","created":"2027-01-02","updated":"2027-01-02 01:00"}' + "`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r2 'PLAN\spec-catalog-archive.jsonl'), '{"id":"BETAAX-0002","name":"local-docs-proofread","status":"Archived","priority":50,"file":"PLAN/DONE/BETAAX-0002_local-docs-proofread.md","created":"2027-01-02","updated":"2027-01-02 01:00"}' + "`n", $enc)

        [IO.File]::WriteAllText((Join-Path $r3 'PLAN\GAMMAX-0001_local-docs-proofread.md'), "# GAMMAX-0001`n`n**Status:** Draft`n", $enc)
        [IO.File]::WriteAllText((Join-Path $r3 'PLAN\spec-catalog.jsonl'), '{"id":"GAMMAX-0001","name":"local-docs-proofread","status":"Draft","priority":50,"file":"PLAN/GAMMAX-0001_local-docs-proofread.md","created":"2027-01-02","updated":"2027-01-02 01:00"}' + "`n", $enc)

        $regPath = Join-Path $pRoot 'repos.json'
        $regJson = @{
            schemaVersion = '1.0'
            gradeScale = 100
            repos = @(
                @{ key = 'alpha'; path = $r1; enabled = $true; role = 'product' }
                @{ key = 'beta'; path = $r2; enabled = $true; role = 'product' }
                @{ key = 'gamma'; path = $r3; enabled = $false; role = 'product' }
            )
            agents = @(@{ name = 'local'; command = 'claude'; model = 'qwen4'; effort = 'low'; maxParallel = 1; routes = @(@{ max = 20 }) })
        } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText($regPath, $regJson, $enc)
        $env:SZA_PORTFOLIO_ROOT = $pRoot

        $dryRes = @(Invoke-SetCampaignAgent -Slug local-docs-proofread -Agent local -RegistryPath $regPath)
        Assert-Eq $dryRes[-1] 0 'dry-run returns 0'
        $dry = ($dryRes[0..($dryRes.Count - 2)] -join "`n")
        Assert-True ($dry -match 'would update 2 ticket\(s\) \(0 unchanged, 2 matched across 2 repo\(s\)\)') "dry-run summary: $dry"
        Assert-Eq @(Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r1 'PLAN\ALPHAX-0001_local-docs-proofread.md')))).Count 0 'dry-run did not modify alpha'
        Assert-Eq ((Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r2 'PLAN\BETAAX-0001_local-docs-proofread.md')))) -join ',') 'other' 'dry-run did not modify beta'

        $onlyRes = @(Invoke-SetCampaignAgent -Slug local-docs-proofread -Agent local -OnlyRepo alpha -Apply -RegistryPath $regPath)
        Assert-Eq $onlyRes[-1] 0 'OnlyRepo returns 0'
        Assert-Eq ((Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r1 'PLAN\ALPHAX-0001_local-docs-proofread.md')))) -join ',') 'local' 'alpha updated'
        Assert-Eq ((Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r2 'PLAN\BETAAX-0001_local-docs-proofread.md')))) -join ',') 'other' 'beta untouched by -OnlyRepo alpha'

        $allRes = @(Invoke-SetCampaignAgent -Slug local-docs-proofread -Agent local -Apply -RegistryPath $regPath)
        Assert-Eq $allRes[-1] 0 'full apply returns 0'
        $all = ($allRes[0..($allRes.Count - 2)] -join "`n")
        Assert-True ($all -match 'updated 1 ticket\(s\) \(1 unchanged, 2 matched across 2 repo\(s\)\)') "full apply summary: $all"
        Assert-Eq ((Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r2 'PLAN\BETAAX-0001_local-docs-proofread.md')))) -join ',') 'local' 'beta updated'
        Assert-True (-not ([IO.File]::ReadAllText((Join-Path $r2 'PLAN\BETAAX-0001_local-docs-proofread.md'))).Contains("`r")) 'beta kept LF'
        Assert-Eq @(Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r1 'PLAN\DONE\ALPHAX-0002_local-docs-proofread.md')))).Count 0 'closed ticket untouched'
        Assert-Eq @(Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r1 'PLAN\ALPHAX-0003_other-work.md')))).Count 0 'non-matching slug untouched'
        Assert-Eq @(Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r2 'PLAN\DONE\BETAAX-0002_local-docs-proofread.md')))).Count 0 'archived ticket untouched'
        Assert-Eq @(Get-SzaAgentLane ([IO.File]::ReadAllLines((Join-Path $r3 'PLAN\GAMMAX-0001_local-docs-proofread.md')))).Count 0 'disabled repo untouched'

    }
}
finally {
    foreach ($k in $savedEnv.Keys) {
        if ($null -eq $savedEnv[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
        else { Set-Item "Env:$k" $savedEnv[$k] }
    }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($failed -gt 0) { exit 1 }
exit 0
