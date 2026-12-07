#requires -Version 7.0
<#
.SYNOPSIS
  CANONR-0352: duplicate inbox packet recovery in processing/, status/problems reporting, and drain summary.
.DESCRIPTION
  Runs in-process against the shipped inbox-spool, inbox-ingest, inbox-drain and events libs on a throwaway
  scratch directory under temp/CANONR-0352/; never touches C:\GD\SZA\ticket-inbox or any real repository.

  Cases:
    identical-done-copy-dropped-with-one-event - identical processing/<id>/ + done/<id>/ is dropped with its
                                                 sidecars and writes one ingest.packet (deduped) event;
                                                 second pass writes zero events
    identical-failed-copy-dropped              - identical processing/<id>/ + failed/<id>/ is dropped with
                                                 its sidecars while failed/<id>/ stays intact
    stale-no-decision-identical-copy-dropped   - stale processing/<id>/ without result.json is dropped when
                                                 done/<id>/ matches ignoring result.json
    differing-copies-left-untouched            - differing payload, differing result.json, extra file, and
                                                 cross-stage pairs stay in processing/ and report both paths
    status-problems-and-drain-summary          - duplicate-only, unprocessed-only, and mixed spools separate
                                                 duplicates from unprocessed packets without blaming watcher
    live-claim-preserved-and-scripts-parse     - live claim without decision stays untouched; modified scripts
                                                 parse with zero syntax errors

  Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libDir = Join-Path $SourceRoot 'tools\harness\portfolio\lib'
. (Join-Path $libDir 'inbox-ingest.ps1')
. (Join-Path $libDir 'inbox-drain.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path $SourceRoot ('temp\CANONR-0352\test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolioScratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-dup-portfolio-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$null = [IO.Directory]::CreateDirectory($portfolioScratch)
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedInboxRoot = $env:SZA_INBOX_ROOT

function New-PacketFiles {
    param(
        [string]$Dir,
        [string]$PacketId,
        [string]$Text = 'Duplicate test payload',
        [byte[]]$ImageBytes = ([byte[]]@(1, 2, 3, 4)),
        [string]$DecisionFile = '',
        [string]$DecisionContent = ''
    )
    $null = [IO.Directory]::CreateDirectory($Dir)
    [IO.File]::WriteAllText((Join-Path $Dir 'manifest.json'), "{`"packetId`":`"$PacketId`",`"text`":`"$Text`"}`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $Dir 'text.md'), "$Text`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllBytes((Join-Path $Dir 'image.bin'), $ImageBytes)
    if ($DecisionFile) {
        [IO.File]::WriteAllText((Join-Path $Dir $DecisionFile), $DecisionContent, [Text.UTF8Encoding]::new($false))
    }
}

function Get-FileSha256Hex([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $fs = [IO.File]::OpenRead($Path)
    try { return ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace('-', '').ToLowerInvariant() }
    finally { $fs.Dispose(); $sha.Dispose() }
}

try {
    Run-Case 'identical-done-copy-dropped-with-one-event' {
        $caseRoot = Join-Path $scratch 'c1'
        $spool = Join-Path $caseRoot 'inbox'
        $portfolio = Join-Path $portfolioScratch 'c1'
        $null = Initialize-InboxSpool $spool
        $null = [IO.Directory]::CreateDirectory((Join-Path $portfolio 'log'))
        $env:SZA_PORTFOLIO_ROOT = $portfolio
        $env:SZA_INBOX_ROOT = $spool

        $id = 'pk-same-done'
        $procDir = Join-Path $spool "processing\$id"
        $doneDir = Join-Path $spool "done\$id"
        $resultJson = "{`"packetId`":`"$id`",`"tickets`":[`"fms-a:S5084`"]}`n"
        New-PacketFiles -Dir $procDir -PacketId $id -DecisionFile 'result.json' -DecisionContent $resultJson
        New-PacketFiles -Dir $doneDir -PacketId $id -DecisionFile 'result.json' -DecisionContent $resultJson

        $claimPath = Get-InboxClaimPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        $attemptsPath = Get-InboxAttemptsPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        Write-InboxClaimFile -Path $claimPath -Claim ([pscustomobject]@{ packetId = $id; pid = 999999; host = $env:COMPUTERNAME; startedAtEpochMs = 1; updatedAtEpochMs = 1; attempts = 1 })
        Write-InboxAttempts -Path $attemptsPath -Attempts ([pscustomobject]@{ attempts = 1; nextRetryAtEpochMs = 1; lastError = 'stale' })

        $beforeHashes = @{}
        foreach ($f in @('manifest.json', 'text.md', 'image.bin', 'result.json')) {
            $beforeHashes[$f] = Get-FileSha256Hex (Join-Path $doneDir $f)
        }

        $log = Open-PqLog -Writer imp
        try {
            $exit1 = Invoke-InboxIngestCli -All -InboxRoot $spool -Log $log 6>$null
            Assert-That ($exit1 -eq 3) "expected exit 3 with empty new/, got $exit1"
            Assert-That (-not [IO.Directory]::Exists($procDir)) 'identical processing/ folder was not deleted'
            Assert-That (-not [IO.File]::Exists($claimPath)) 'claim sidecar was not deleted'
            Assert-That (-not [IO.File]::Exists($attemptsPath)) 'attempts sidecar was not deleted'
            foreach ($f in @('manifest.json', 'text.md', 'image.bin', 'result.json')) {
                $after = Get-FileSha256Hex (Join-Path $doneDir $f)
                Assert-That ($after -ceq $beforeHashes[$f]) "done/$id/$f changed"
            }
            $exit2 = Invoke-InboxIngestCli -All -InboxRoot $spool -Log $log 6>$null
            Assert-That ($exit2 -eq 3) "second pass expected exit 3, got $exit2"
        }
        finally { $null = Close-PqLog -Log $log }

        $events = @()
        foreach ($ef in [IO.Directory]::GetFiles((Join-Path $portfolio 'log'), 'events-*.imp-*.jsonl')) {
            $readDay = Read-PqDay -Path $ef
            foreach ($evItem in @($readDay.events)) { $events += $evItem }
        }
        $dedupEvents = @($events | Where-Object { $_.ev -ceq 'ingest.packet' -and $_.d.packetId -ceq $id })
        Assert-That ($dedupEvents.Count -eq 1) "expected 1 ingest.packet event, got $($dedupEvents.Count)"
        Assert-That ($dedupEvents[0].d.outcome -ceq 'deduped') "expected outcome deduped, got $($dedupEvents[0].d.outcome)"
        Assert-That ($dedupEvents[0].d.reason -ceq 'DuplicateProcessingCopy') "expected reason DuplicateProcessingCopy, got $($dedupEvents[0].d.reason)"
        $envErr = @(Test-PqEnvelope -Line ($dedupEvents[0] | ConvertTo-Json -Depth 8 -Compress))
        Assert-That ($envErr.Count -eq 0) "event envelope validation failed: $($envErr -join ', ')"
    }

    Run-Case 'identical-failed-copy-dropped' {
        $spool = Join-Path $scratch 'c2\inbox'
        $null = Initialize-InboxSpool $spool
        $id = 'pk-same-failed'
        $procDir = Join-Path $spool "processing\$id"
        $failedDir = Join-Path $spool "failed\$id"
        $reasonJson = "{`"error`":`"TextInvalid`",`"detail`":`"empty`"}`n"
        New-PacketFiles -Dir $procDir -PacketId $id -DecisionFile 'reason.json' -DecisionContent $reasonJson
        New-PacketFiles -Dir $failedDir -PacketId $id -DecisionFile 'reason.json' -DecisionContent $reasonJson
        $claimPath = Get-InboxClaimPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        $attemptsPath = Get-InboxAttemptsPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        Write-InboxClaimFile -Path $claimPath -Claim ([pscustomobject]@{ packetId = $id; pid = 999999; host = $env:COMPUTERNAME; startedAtEpochMs = 1; updatedAtEpochMs = 1; attempts = 0 })
        Write-InboxAttempts -Path $attemptsPath -Attempts ([pscustomobject]@{ attempts = 1; nextRetryAtEpochMs = 1; lastError = 'x' })

        $rec = Invoke-InboxRecovery -Root $spool
        Assert-That (@($rec.deduped) -ccontains $id) 'failed duplicate was not in deduped'
        Assert-That ($rec.dedupedDetails.Count -eq 1 -and $rec.dedupedDetails[0].stage -ceq 'failed') 'dedupedDetails did not record failed stage'
        Assert-That (-not [IO.Directory]::Exists($procDir)) 'processing/ folder was not deleted'
        Assert-That (-not [IO.File]::Exists($claimPath)) 'claim sidecar remained'
        Assert-That (-not [IO.File]::Exists($attemptsPath)) 'attempts sidecar remained'
        Assert-That ([IO.File]::Exists((Join-Path $failedDir 'reason.json'))) 'failed/ copy was harmed'
    }

    Run-Case 'stale-no-decision-identical-copy-dropped' {
        $spool = Join-Path $scratch 'c3\inbox'
        $null = Initialize-InboxSpool $spool
        $id = 'pk-stale-nodecision'
        $procDir = Join-Path $spool "processing\$id"
        $doneDir = Join-Path $spool "done\$id"
        New-PacketFiles -Dir $procDir -PacketId $id
        New-PacketFiles -Dir $doneDir -PacketId $id -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$id`"}`n"
        $claimPath = Get-InboxClaimPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        Write-InboxClaimFile -Path $claimPath -Claim ([pscustomobject]@{ packetId = $id; pid = 999999; host = $env:COMPUTERNAME; startedAtEpochMs = 1; updatedAtEpochMs = 1; attempts = 0 })

        $rec = Invoke-InboxRecovery -Root $spool -StaleMinutes 45
        Assert-That (@($rec.deduped) -ccontains $id) 'stale no-decision duplicate was not deduped'
        Assert-That (-not [IO.Directory]::Exists($procDir)) 'processing/ folder was not deleted'
        Assert-That ([IO.Directory]::Exists($doneDir)) 'done/ folder was harmed'
        Assert-That (-not [IO.Directory]::Exists((Join-Path $spool "new\$id"))) 'duplicate was wrongly requeued to new/'
    }

    Run-Case 'differing-copies-left-untouched' {
        $spool = Join-Path $scratch 'c4\inbox'
        $null = Initialize-InboxSpool $spool

        # 1) payload byte differs
        $idByte = 'pk-diff-byte'
        New-PacketFiles -Dir (Join-Path $spool "processing\$idByte") -PacketId $idByte -ImageBytes ([byte[]]@(1, 2, 3, 9)) -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idByte`"}`n"
        New-PacketFiles -Dir (Join-Path $spool "done\$idByte") -PacketId $idByte -ImageBytes ([byte[]]@(1, 2, 3, 4)) -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idByte`"}`n"

        # 2) result.json differs
        $idRes = 'pk-diff-result'
        New-PacketFiles -Dir (Join-Path $spool "processing\$idRes") -PacketId $idRes -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idRes`",`"tickets`":[`"a:1`"]}`n"
        New-PacketFiles -Dir (Join-Path $spool "done\$idRes") -PacketId $idRes -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idRes`",`"tickets`":[`"a:2`"]}`n"

        # 3) extra file in processing/
        $idExtra = 'pk-diff-extra'
        New-PacketFiles -Dir (Join-Path $spool "processing\$idExtra") -PacketId $idExtra -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idExtra`"}`n"
        [IO.File]::WriteAllText((Join-Path $spool "processing\$idExtra\extra.txt"), "extra`n", [Text.UTF8Encoding]::new($false))
        New-PacketFiles -Dir (Join-Path $spool "done\$idExtra") -PacketId $idExtra -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idExtra`"}`n"

        # 4) cross-stage: result.json in processing/, copy in failed/
        $idCross = 'pk-diff-cross'
        New-PacketFiles -Dir (Join-Path $spool "processing\$idCross") -PacketId $idCross -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idCross`"}`n"
        New-PacketFiles -Dir (Join-Path $spool "failed\$idCross") -PacketId $idCross -DecisionFile 'reason.json' -DecisionContent "{`"error`":`"TextInvalid`"}`n"

        $rec = Invoke-InboxRecovery -Root $spool
        Assert-That (@($rec.deduped).Count -eq 0) "expected 0 deduped for differing copies, got $($rec.deduped -join ',')"
        foreach ($id in @($idByte, $idRes, $idExtra, $idCross)) {
            $procPath = Join-Path $spool "processing\$id"
            $finalPath = if ($id -ceq $idCross) { Join-Path $spool "failed\$id" } else { Join-Path $spool "done\$id" }
            Assert-That ([IO.Directory]::Exists($procPath)) "differing $id was deleted from processing/"
            Assert-That ([IO.Directory]::Exists($finalPath)) "differing $id was deleted from final stage"
            $hit = @($rec.left | Where-Object { $_ -like "$id (*" -and $_ -like "*$procPath*" -and $_ -like "*$finalPath*" })
            Assert-That ($hit.Count -eq 1) "left entry for $id did not name both paths: $($rec.left -join ' | ')"
        }
    }

    Run-Case 'status-problems-and-drain-summary' {
        # Duplicate-only spool backdated 3 days
        $spoolDup = Join-Path $scratch 'c5-dup\inbox'
        $null = Initialize-InboxSpool $spoolDup
        $idDup = 'pk-dup-old'
        $procDup = Join-Path $spoolDup "processing\$idDup"
        $doneDup = Join-Path $spoolDup "done\$idDup"
        New-PacketFiles -Dir $procDup -PacketId $idDup -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idDup`",`"tickets`":[`"a:1`"]}`n"
        New-PacketFiles -Dir $doneDup -PacketId $idDup -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idDup`",`"tickets`":[`"a:2`"]}`n"
        [IO.Directory]::SetLastWriteTime($procDup, [DateTime]::Now.AddDays(-3))

        $ageDup = Get-InboxSpoolAge -Root $spoolDup -ThresholdSeconds 900
        Assert-That ($ageDup.duplicates.Count -eq 1) "expected 1 duplicate, got $($ageDup.duplicates.Count)"
        Assert-That ($ageDup.unprocessedProcessing -eq 0 -and $ageDup.unprocessedStale -eq 0) 'duplicate was counted as unprocessed'
        $statusDup = @(Format-InboxSpoolStatusLines -Spool $ageDup -ThresholdSeconds 900)
        $probDup = @(Format-InboxSpoolProblemLines -Spool $ageDup -ThresholdSeconds 900)
        Assert-That ($statusDup.Count -eq 1 -and $probDup.Count -eq 1) "expected 1 line each for duplicate-only spool"
        foreach ($line in @($statusDup[0], $probDup[0])) {
            Assert-That ($line -match 'duplicate' -and $line -match [regex]::Escape($idDup)) "line missing duplicate id: $line"
            Assert-That ($line.Contains($procDup) -and $line.Contains($doneDup)) "line missing both paths: $line"
            Assert-That ($line -notmatch 'unprocessed' -and $line -notmatch 'watcher') "duplicate line blamed watcher/unprocessed: $line"
        }
        $drainDup = Get-InboxDrainSummary -Root $spoolDup
        Assert-That ($drainDup.new -eq 0) "drain summary counted duplicate as new ($($drainDup.new))"

        # Unprocessed-only stale spool backdated 1 hour
        $spoolUnproc = Join-Path $scratch 'c5-unproc\inbox'
        $null = Initialize-InboxSpool $spoolUnproc
        $idNew = 'pk-new-stale'
        $newPath = Join-Path $spoolUnproc "new\$idNew"
        New-PacketFiles -Dir $newPath -PacketId $idNew
        [IO.Directory]::SetLastWriteTime($newPath, [DateTime]::Now.AddHours(-1))

        $ageUnproc = Get-InboxSpoolAge -Root $spoolUnproc -ThresholdSeconds 900
        $statusUnproc = @(Format-InboxSpoolStatusLines -Spool $ageUnproc -ThresholdSeconds 900)
        $probUnproc = @(Format-InboxSpoolProblemLines -Spool $ageUnproc -ThresholdSeconds 900)
        Assert-That ($statusUnproc.Count -eq 1 -and $statusUnproc[0] -match 'unprocessed' -and $statusUnproc[0] -match 'watcher') "unprocessed status unexpected: $($statusUnproc -join ' | ')"
        Assert-That ($probUnproc.Count -eq 1 -and $probUnproc[0] -match 'unprocessed' -and $probUnproc[0] -match 'watch-inbox\.ps1') "unprocessed problems unexpected: $($probUnproc -join ' | ')"

        # Mixed spool: 1 stale new/ + 1 processing/ duplicate
        $spoolMixed = Join-Path $scratch 'c5-mix\inbox'
        $null = Initialize-InboxSpool $spoolMixed
        $mixNew = Join-Path $spoolMixed "new\$idNew"
        $mixProc = Join-Path $spoolMixed "processing\$idDup"
        $mixDone = Join-Path $spoolMixed "done\$idDup"
        New-PacketFiles -Dir $mixNew -PacketId $idNew
        New-PacketFiles -Dir $mixProc -PacketId $idDup -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idDup`",`"tickets`":[`"a:1`"]}`n"
        New-PacketFiles -Dir $mixDone -PacketId $idDup -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$idDup`",`"tickets`":[`"a:2`"]}`n"
        [IO.Directory]::SetLastWriteTime($mixNew, [DateTime]::Now.AddHours(-1))
        [IO.Directory]::SetLastWriteTime($mixProc, [DateTime]::Now.AddDays(-3))

        $ageMix = Get-InboxSpoolAge -Root $spoolMixed -ThresholdSeconds 900
        $statusMix = @(Format-InboxSpoolStatusLines -Spool $ageMix -ThresholdSeconds 900)
        $probMix = @(Format-InboxSpoolProblemLines -Spool $ageMix -ThresholdSeconds 900)
        Assert-That ($statusMix.Count -eq 2) "expected 2 status lines on mixed spool, got $($statusMix.Count)"
        Assert-That ($statusMix[0] -match 'new 1, processing 0') "mixed status did not separate counts: $($statusMix[0])"
        Assert-That ($statusMix[1] -match 'duplicate' -and $statusMix[1].Contains($mixProc) -and $statusMix[1].Contains($mixDone)) "mixed status duplicate line unexpected: $($statusMix[1])"
        Assert-That ($probMix.Count -eq 2) "expected 2 problem lines on mixed spool, got $($probMix.Count)"
        Assert-That ($probMix[0] -match [regex]::Escape($idNew) -and $probMix[0] -match 'watch-inbox\.ps1') "mixed problems unprocessed line unexpected: $($probMix[0])"
        Assert-That ($probMix[1] -match 'duplicate' -and $probMix[1].Contains($mixProc) -and $probMix[1].Contains($mixDone)) "mixed problems duplicate line unexpected: $($probMix[1])"
    }

    Run-Case 'live-claim-preserved-and-scripts-parse' {
        $spool = Join-Path $scratch 'c6\inbox'
        $null = Initialize-InboxSpool $spool
        $id = 'pk-live-dup'
        $procDir = Join-Path $spool "processing\$id"
        $doneDir = Join-Path $spool "done\$id"
        New-PacketFiles -Dir $procDir -PacketId $id
        New-PacketFiles -Dir $doneDir -PacketId $id -DecisionFile 'result.json' -DecisionContent "{`"packetId`":`"$id`"}`n"
        $claimPath = Get-InboxClaimPath -StageDir (Join-Path $spool 'processing') -PacketId $id
        $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        Write-InboxClaimFile -Path $claimPath -Claim ([pscustomobject]@{ packetId = $id; pid = $PID; host = $env:COMPUTERNAME; startedAtEpochMs = $nowMs; updatedAtEpochMs = $nowMs; attempts = 0 })

        $rec = Invoke-InboxRecovery -Root $spool -StaleMinutes 45
        Assert-That (@($rec.left) -ccontains "$id (claim live)") "live claim not preserved: $($rec.left -join ' | ')"
        Assert-That ([IO.Directory]::Exists($procDir)) 'live claim folder was deleted'

        $scripts = @(
            'tools\harness\portfolio\watch-inbox.ps1',
            'tools\harness\portfolio\pq.ps1',
            'tools\harness\portfolio\lib\inbox-spool.ps1',
            'tools\harness\portfolio\lib\inbox-ingest.ps1',
            'tools\harness\portfolio\lib\inbox-drain.ps1'
        )
        foreach ($rel in $scripts) {
            $full = Join-Path $SourceRoot $rel
            $tokens = $null; $parseErrors = $null
            $null = [Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$parseErrors)
            Assert-That (@($parseErrors).Count -eq 0) "parse errors in ${rel}: $(@($parseErrors | ForEach-Object { $_.Message }) -join '; ')"
        }
    }

    if ($failed) { throw "$failed of $run cases failed" }
    Write-Host "PASS: inbox duplicate processing - $run cases"
    exit 0
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    exit 1
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:SZA_INBOX_ROOT = $savedInboxRoot
    if (-not $KeepScratch) {
        if ([IO.Directory]::Exists($scratch)) {
            try { Remove-Item -LiteralPath $scratch -Recurse -Force } catch { }
        }
        if ([IO.Directory]::Exists($portfolioScratch)) {
            try { Remove-Item -LiteralPath $portfolioScratch -Recurse -Force } catch { }
        }
    }
}
