#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0375 (DEVICE-EXCHANGE 1.32 item HL): voice-only TICKET packets without text are accepted and filed with
    their audio attachment(s), while packets with neither words nor audio are still refused with TextInvalid.

.DESCRIPTION
    Runs against tools/harness/portfolio/lib/inbox-ingest.ps1 using a throwaway scratch spool, throwaway portfolio
    registry and stub spec-draft.ps1; never touches the real inbox or any registered repository.

    Cases:
      source-selection-precedence              - text > member > .md/.txt > voice/audio/* > none; StrictMode safe
      voice-stub-unique-tags-and-no-intent     - distinct packet tags avoid DuplicateActiveRecord; zero false intent
      ingest-accepts-voice-and-audio-mime      - role: voice (+ sibling attachment) and audio/* mimeType file via -Attach
      ingest-refuses-neither-text-nor-audio    - screenshot-only, log-only and empty packets fail with TextInvalid

    Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
. (Join-Path $SourceRoot 'tools\harness\portfolio\lib\inbox-ingest.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('inbox-voice-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$spoolRoot = Join-Path $scratch 'inbox'
$portfolio = Join-Path $scratch 'portfolio'
$projectDir = Join-Path $scratch 'proj-canon'
$stubLog = Join-Path $scratch 'stub-calls.jsonl'
$stubPath = Join-Path $scratch 'spec-draft.ps1'

foreach ($d in @($portfolio, (Join-Path $portfolio 'log'), (Join-Path $projectDir 'PLAN'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}

[IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'),
    (ConvertTo-Json -InputObject ([ordered]@{
        schemaVersion = '1.0'
        repos         = @([ordered]@{
            key            = 'canon'
            path           = $projectDir
            enabled        = $true
            maxWorkers     = 1
            concurrent     = $false
            role           = 'canon-home'
            permissionMode = 'bypassPermissions'
            rank           = 10
        })
    }) -Depth 5), [Text.UTF8Encoding]::new($false))

[IO.File]::WriteAllText($stubPath, @'
param([string]$Project, [string]$TextFile, [string]$Attach, [string]$DedupQuery)
$ErrorActionPreference = 'Stop'
$text = if (Test-Path -LiteralPath $TextFile) { [IO.File]::ReadAllText($TextFile, [Text.Encoding]::UTF8) } else { '' }
$attachList = @()
if ($Attach) { $attachList = @($Attach -split ';') }
[ordered]@{ project = $Project; attach = $attachList; dedup = $DedupQuery; text = $text } |
    ConvertTo-Json -Depth 4 -Compress | Add-Content -LiteralPath $env:SZA_VOICE_STUB_LOG
Write-Host "drafted ${Project}:S0001 file=PLAN/S0001_voice.md priority=50 pq=dispatchable position=1/1"
exit 0
'@, [Text.UTF8Encoding]::new($false))

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedInboxRoot = $env:SZA_INBOX_ROOT
$savedSpecDraft = $env:SZA_SPEC_DRAFT
$savedVoiceLog = $env:SZA_VOICE_STUB_LOG

$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_INBOX_ROOT = $spoolRoot
$env:SZA_SPEC_DRAFT = $stubPath
$env:SZA_VOICE_STUB_LOG = $stubLog

function Write-PacketFixture {
    param(
        [Parameter(Mandatory)][string]$PacketId,
        [hashtable[]]$FileSpecs = @()
    )
    $newDir = Join-Path (Initialize-InboxSpool $spoolRoot) 'new'
    $dir = Join-Path $newDir $PacketId
    $null = [IO.Directory]::CreateDirectory($dir)
    $entries = [Collections.Generic.List[object]]::new()
    $names = [Collections.Generic.List[string]]::new()
    $total = [long]0
    foreach ($spec in @($FileSpecs)) {
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes([string]$spec.content)
        [IO.File]::WriteAllBytes((Join-Path $dir ([string]$spec.name)), $bytes)
        $sha = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $entry = [ordered]@{
            name     = [string]$spec.name
            size     = [long]$bytes.Length
            sha256   = $sha
            mimeType = [string]$spec.mimeType
        }
        if ($spec.ContainsKey('role')) { $entry['role'] = $spec.role }
        $entries.Add($entry)
        $names.Add([string]$spec.name)
        $total += [long]$bytes.Length
    }
    $manifest = [ordered]@{
        schemaVersion    = 2
        payloadKind      = 'TICKET'
        packetId         = $PacketId
        createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        senderDeviceName = 'Pixel 8 (test)'
        fileNames        = @($names.ToArray())
        totalSizeBytes   = $total
        ttlSeconds       = 604800
        files            = @($entries.ToArray())
        project          = $null
    }
    $null = Write-InboxPacketManifest -Manifest $manifest -Path (Join-Path $dir 'manifest.json')
    return $dir
}

function Get-VoiceStubCalls {
    if (-not [IO.File]::Exists($stubLog)) { return @() }
    $calls = @()
    foreach ($line in [IO.File]::ReadAllLines($stubLog)) {
        if (-not $line) { continue }
        $calls += (ConvertFrom-Json -InputObject $line -DateKind String -AsHashtable)
    }
    return $calls
}

try {
    Run-Case 'source-selection-precedence' {
        $mText = @{ text = 'inline words' }
        $mEmpty = @{ text = $null }

        $s1 = Get-InboxTextSource -Manifest $mText -PacketPath $scratch -Files @(
            @{ name = 'text.md'; role = 'text'; mimeType = 'text/markdown' },
            @{ name = 'voice.m4a'; role = 'voice'; mimeType = 'audio/mp4' }
        )
        Assert-That ($s1.kind -ceq 'payload' -and $s1.name -ceq 'text.md') 'role:text must beat inline text and voice'

        $s2 = Get-InboxTextSource -Manifest $mText -PacketPath $scratch -Files @(
            @{ name = 'voice.m4a'; role = 'voice'; mimeType = 'audio/mp4' }
        )
        Assert-That ($s2.kind -ceq 'member' -and $s2.text -ceq 'inline words') 'inline text must beat voice fallback'

        $s3 = Get-InboxTextSource -Manifest $mEmpty -PacketPath $scratch -Files @(
            @{ name = 'voice.bin'; role = 'voice'; mimeType = 'application/octet-stream' }
        )
        Assert-That ($s3.kind -ceq 'voice' -and @($s3.files).Count -eq 1 -and $s3.files[0] -ceq 'voice.bin') 'role:voice must be accepted regardless of mimeType'

        $s4 = Get-InboxTextSource -Manifest $mEmpty -PacketPath $scratch -Files @(
            @{ name = 'clip.mp3'; role = 'other'; mimeType = 'audio/mpeg' },
            @{ name = 'memo.wav'; role = $null; mimeType = 'AUDIO/WAV' },
            @{ name = 'shot.png'; role = 'screenshot'; mimeType = 'image/png' }
        )
        Assert-That ($s4.kind -ceq 'voice' -and @($s4.files).Count -eq 2 -and $s4.files[0] -ceq 'clip.mp3' -and $s4.files[1] -ceq 'memo.wav') 'audio/* mimeType must be accepted case-insensitively'

        $s5 = Get-InboxTextSource -Manifest $mEmpty -PacketPath $scratch -Files @([pscustomobject]@{ name = 'app.txt'; role = 'log' })
        Assert-That ($s5.kind -ceq 'none') 'log-only PSCustomObject without mimeType must return none cleanly under StrictMode'

        $s6 = Get-InboxTextSource -Manifest $mEmpty -PacketPath $scratch -Files @(@{ name = 'bad.bin'; role = 'other'; mimeType = 'audio/' })
        Assert-That ($s6.kind -ceq 'none') 'incomplete audio/ mimeType without subtype must not match'

        $s7 = Get-InboxTextSource -Manifest $mEmpty -PacketPath $scratch -Files @()
        Assert-That ($s7.kind -ceq 'none') 'empty files with no text must return none'
    }

    Run-Case 'voice-stub-unique-tags-and-no-intent' {
        $src = @{ kind = 'voice'; name = $null; path = $null; text = $null; files = @('publish-ms-store-build.m4a') }
        $intentText = Get-InboxIntentText $src
        Assert-That ($intentText -ceq '') "Get-InboxIntentText on voice must be empty, got '$intentText'"
        Assert-That ($null -eq (Get-InboxPublishIntent $intentText)) 'voice source must not trigger publishIntent'
        Assert-That (-not (Test-InboxBuildIntent $intentText)) 'voice source must not trigger buildIntent'

        $t1 = New-InboxTicketText -Source $src -PacketId 'e626340d2d3540fa959963891d34460f' -SenderName 'Pixel 8'
        $t2 = New-InboxTicketText -Source $src -PacketId 'f1111111222222223333333344444444' -SenderName 'Pixel 8'
        $t3 = New-InboxTicketText -Source $src -PacketId 'pk-voice-1' -SenderName 'Pixel 8'
        $t4 = New-InboxTicketText -Source $src -PacketId 'pk-voice-2' -SenderName 'Pixel 8'
        try {
            $b1 = [IO.File]::ReadAllText($t1.path, [Text.Encoding]::UTF8)
            $b2 = [IO.File]::ReadAllText($t2.path, [Text.Encoding]::UTF8)
            $b3 = [IO.File]::ReadAllText($t3.path, [Text.Encoding]::UTF8)
            $b4 = [IO.File]::ReadAllText($t4.path, [Text.Encoding]::UTF8)
            Assert-That ($b1 -cne $b2) 'two 32-char voice packets with the same filename produced identical stub text'
            Assert-That ($b3 -cne $b4) 'two short voice packets with the same filename produced identical stub text'
            Assert-That ($b1.Contains('publish-ms-store-build.m4a')) 'stub text did not name the audio file'
            Assert-That ($b1.Contains("`n----`nFiled from phone packet e626340d2d3540fa959963891d34460f, sent from Pixel 8 by the PC inbox watcher (S0046).")) 'provenance footer missing'
        }
        finally {
            foreach ($tf in @($t1.path, $t2.path, $t3.path, $t4.path)) { if ([IO.File]::Exists($tf)) { [IO.File]::Delete($tf) } }
        }
    }

    Run-Case 'ingest-accepts-voice-and-audio-mime' {
        $null = Write-PacketFixture -PacketId 'pk-v-role' -FileSpecs @(
            @{ name = 'voice.m4a'; content = 'fake aac'; mimeType = 'audio/mp4'; role = 'voice' },
            @{ name = 'shot.png'; content = 'fake png'; mimeType = 'image/png'; role = 'screenshot' }
        )
        $claim1 = Claim-InboxPacket -Root $spoolRoot -PacketId 'pk-v-role'
        $r1 = Invoke-InboxIngestPacket -Root $spoolRoot -PacketPath $claim1.path
        Assert-That ($r1.outcome -ceq 'processed') "role:voice packet was $($r1.outcome)/$($r1.reason): $($r1.detail)"
        $done1 = Join-Path (Join-Path $spoolRoot 'done') 'pk-v-role'
        $res1 = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $done1 'result.json'))) -AsHashtable
        Assert-That (-not $res1.ContainsKey('publishIntent') -and -not $res1.ContainsKey('buildIntent')) 'voice packet wrote unexpected intent keys'
        $calls1 = @(Get-VoiceStubCalls | Where-Object { $_.dedup -cmatch 'pk-v-role' })
        Assert-That ($calls1.Count -eq 1) 'expected 1 capture call for pk-v-role'
        Assert-That (@($calls1[0].attach | Where-Object { $_ -like '*voice.m4a' }).Count -eq 1) 'voice.m4a missing from -Attach'
        Assert-That (@($calls1[0].attach | Where-Object { $_ -like '*shot.png' }).Count -eq 1) 'sibling shot.png missing from -Attach'
        Assert-That ("$($calls1[0].text)".Contains('voice.m4a')) 'stub text did not mention voice.m4a'

        $null = Write-PacketFixture -PacketId 'pk-v-mime' -FileSpecs @(
            @{ name = 'clip.ogg'; content = 'fake ogg'; mimeType = 'audio/ogg'; role = 'other' }
        )
        $claim2 = Claim-InboxPacket -Root $spoolRoot -PacketId 'pk-v-mime'
        $r2 = Invoke-InboxIngestPacket -Root $spoolRoot -PacketPath $claim2.path
        Assert-That ($r2.outcome -ceq 'processed') "audio/* mimeType packet was $($r2.outcome)/$($r2.reason): $($r2.detail)"
        $calls2 = @(Get-VoiceStubCalls | Where-Object { $_.dedup -cmatch 'pk-v-mime' })
        Assert-That ($calls2.Count -eq 1 -and @($calls2[0].attach | Where-Object { $_ -like '*clip.ogg' }).Count -eq 1) 'clip.ogg missing from -Attach'
    }

    Run-Case 'ingest-refuses-neither-text-nor-audio' {
        foreach ($fx in @(
            @{ id = 'pk-shot-only'; files = @(@{ name = 'shot.png'; content = 'png'; mimeType = 'image/png'; role = 'screenshot' }) },
            @{ id = 'pk-log-only'; files = @(@{ name = 'app.txt'; content = 'log line'; mimeType = 'text/plain'; role = 'log' }) },
            @{ id = 'pk-empty'; files = @() }
        )) {
            $null = Write-PacketFixture -PacketId $fx.id -FileSpecs $fx.files
            $claim = Claim-InboxPacket -Root $spoolRoot -PacketId $fx.id
            $r = Invoke-InboxIngestPacket -Root $spoolRoot -PacketPath $claim.path
            Assert-That ($r.outcome -ceq 'failed' -and $r.reason -ceq 'TextInvalid') "$($fx.id) was $($r.outcome)/$($r.reason), expected failed/TextInvalid"
            $reason = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path (Join-Path (Join-Path $spoolRoot 'failed') $fx.id) 'reason.json'))) -AsHashtable
            Assert-That ([string]$reason['error'] -ceq 'TextInvalid') "$($fx.id) reason.json error was $($reason['error'])"
            Assert-That (@(Get-VoiceStubCalls | Where-Object { $_.dedup -cmatch [regex]::Escape($fx.id) }).Count -eq 0) "$($fx.id) reached capture despite refusal"
        }
    }

    if ($failed -gt 0) { throw "$failed of $run cases failed" }
    Write-Host "PASS: inbox voice-only - $run cases (precedence, unique stub/no false intent, role:voice + audio/* ingest, TextInvalid refusal)"
    exit 0
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    exit 1
}
finally {
    if (-not $KeepScratch) { try { Remove-Item -Recurse -Force $scratch } catch { } }
    if ($null -ne $savedPortfolioRoot) { $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot } else { Remove-Item Env:SZA_PORTFOLIO_ROOT -ErrorAction SilentlyContinue }
    if ($null -ne $savedInboxRoot) { $env:SZA_INBOX_ROOT = $savedInboxRoot } else { Remove-Item Env:SZA_INBOX_ROOT -ErrorAction SilentlyContinue }
    if ($null -ne $savedSpecDraft) { $env:SZA_SPEC_DRAFT = $savedSpecDraft } else { Remove-Item Env:SZA_SPEC_DRAFT -ErrorAction SilentlyContinue }
    if ($null -ne $savedVoiceLog) { $env:SZA_VOICE_STUB_LOG = $savedVoiceLog } else { Remove-Item Env:SZA_VOICE_STUB_LOG -ErrorAction SilentlyContinue }
}
