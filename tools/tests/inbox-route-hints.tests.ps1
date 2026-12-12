#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0388 (DEVICE-EXCHANGE item HM, TASK-FLOW 0.63): a TICKET packet that names no project is filed into the
    one project its words or attachment names hint, and into the triage project otherwise.

.DESCRIPTION
    Runs against tools/harness/portfolio/lib/inbox-ingest.ps1 using a throwaway scratch spool, a throwaway portfolio
    registry with throwaway repository folders and a stub spec-draft.ps1; never touches the real inbox, the real
    registry or any registered repository.

    Cases:
      github-slug                     - `owner/name` of the origin remote, any letter case
      repository-folder-name          - the leaf of the registry path
      key-with-separators-folded      - `Fms_a` is the key `fms-a`, whole token
      attachment-alias                - an alias at the end of a screenshot's file name
      attachment-alias-prefix         - an alias as a file-name prefix ending at `-`
      two-projects-stay-in-triage     - two hinted projects are ambiguous
      voice-note-only-stays-in-triage - no hint
      disabled-project-is-no-hint     - a packet naming only a disabled project
      explicit-project-wins           - `project` / `projects` are never overridden by a hint
      part-of-a-longer-word-is-no-hint- a name inside a longer identifier; the triage project's own names
      ingest-records-the-hint         - the ticket's tail line and `hint` of ingest.packet; none when canon-routed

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

$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('inbox-hints-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$spoolRoot = Join-Path $scratch 'inbox'
$portfolio = Join-Path $scratch 'portfolio'
$stubLog = Join-Path $scratch 'stub-calls.jsonl'
$stubPath = Join-Path $scratch 'spec-draft.ps1'
$null = [IO.Directory]::CreateDirectory((Join-Path $portfolio 'log'))

function New-FixtureRepo {
    param([string]$Key, [string]$Folder, [string]$Origin = '', [string[]]$Aliases = @(), [bool]$Enabled = $true, [string]$Role = 'product')
    $dir = Join-Path $scratch $Folder
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'PLAN'))
    if ($Origin) {
        $null = [IO.Directory]::CreateDirectory((Join-Path $dir '.git'))
        [IO.File]::WriteAllText((Join-Path (Join-Path $dir '.git') 'config'),
            "[core]`n`tbare = false`n[remote `"origin`"]`n`turl = $Origin`n`tfetch = +refs/heads/*:refs/remotes/origin/*`n", $utf8)
    }
    $record = [ordered]@{ key = $Key; path = $dir; enabled = $Enabled; maxWorkers = 1; concurrent = $false; role = $Role }
    if ($Aliases.Count -gt 0) { $record['aliases'] = $Aliases }
    return $record
}

$repos = @(
    New-FixtureRepo -Key 'canon' -Folder 'sza-unified-rules' -Role 'canon-home' -Origin 'https://github.com/SerZhyAle/sza-unified-rules.git'
    New-FixtureRepo -Key 'fms-a' -Folder 'FastMediaSorter_mob_v2' -Origin 'https://github.com/SerZhyAle/FastMediaSorter_mob_v2.git' `
        -Aliases @('Fast Media Sorter & Organizer', 'FastMediaSorter-logs')
    New-FixtureRepo -Key 'knc' -Folder 'knights' -Origin 'git@github.com:SerZhyAle/knc.git'
    New-FixtureRepo -Key 'streams-mob' -Folder 'StreamsPlayer_mob' -Aliases @('streamsplayer')
    New-FixtureRepo -Key 'streams-win' -Folder 'Streams_Player' -Aliases @('StreamsPlayer')
    New-FixtureRepo -Key 'travel' -Folder 'Tourist_mob'
    New-FixtureRepo -Key 'retired' -Folder 'retired_app' -Enabled $false
)
[IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'),
    (ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = '1.0'; permissionMode = 'bypassPermissions'; repos = $repos }) -Depth 5), $utf8)

[IO.File]::WriteAllText($stubPath, @'
param([string]$Project, [string]$TextFile, [string]$Attach, [string]$DedupQuery)
$ErrorActionPreference = 'Stop'
[ordered]@{ project = $Project; dedup = $DedupQuery; text = [IO.File]::ReadAllText($TextFile, [Text.Encoding]::UTF8) } |
    ConvertTo-Json -Depth 4 -Compress | Add-Content -LiteralPath $env:SZA_HINT_STUB_LOG
Write-Host "drafted ${Project}:S0001 file=PLAN/S0001_hint.md priority=50 pq=dispatchable position=1/1"
exit 0
'@, $utf8)

$saved = @{}
foreach ($n in @('SZA_PORTFOLIO_ROOT', 'SZA_INBOX_ROOT', 'SZA_SPEC_DRAFT', 'SZA_HINT_STUB_LOG')) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_INBOX_ROOT = $spoolRoot
$env:SZA_SPEC_DRAFT = $stubPath
$env:SZA_HINT_STUB_LOG = $stubLog

$read = Read-PqRegistry -Path (Join-Path $portfolio 'repos.json')
$registry = $read.registry

function Get-Route([string]$Words = '', [string[]]$FileNames = @(), [hashtable]$Manifest = @{ project = $null }) {
    return Get-InboxIngestTargets -Manifest $Manifest -Registry $registry -Words $Words -FileNames $FileNames
}
function Assert-Hinted($Route, [string]$Key, [string]$Kind, [string]$Source = '') {
    $got = @($Route.targets) -join ','
    Assert-That ($got -ceq $Key) "routed to '$got', expected '$Key'"
    Assert-That ($null -ne $Route.hint -and $Route.hint.kind -ceq $Kind) "hint kind was '$(if ($Route.hint) { $Route.hint.kind })', expected '$Kind'"
    if ($Source) {
        $gotSrc = [string]$Route.hint.source
        Assert-That ($gotSrc -ceq $Source) "hint source was '$gotSrc', expected '$Source'"
    }
}
function Assert-Triage($Route) {
    $got = @($Route.targets) -join ','
    Assert-That ($got -ceq 'canon' -and $null -eq $Route.hint) "routed to '$got' (hint: $(if ($Route.hint) { $Route.hint.text })), expected canon with no hint"
}

function Write-PacketFixture {
    param([Parameter(Mandatory)][string]$PacketId, [string]$Text = '', [string]$VoiceName = '')
    $dir = Join-Path (Join-Path (Initialize-InboxSpool $spoolRoot) 'new') $PacketId
    $null = [IO.Directory]::CreateDirectory($dir)
    $entries = @(); $names = @(); $total = [long]0
    if ($VoiceName) {
        $bytes = $utf8.GetBytes('fake aac')
        [IO.File]::WriteAllBytes((Join-Path $dir $VoiceName), $bytes)
        $entries = @([ordered]@{ name = $VoiceName; size = [long]$bytes.Length; mimeType = 'audio/mp4'; role = 'voice'
                sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() })
        $names = @($VoiceName); $total = [long]$bytes.Length
    }
    $manifest = [ordered]@{
        schemaVersion = 2; payloadKind = 'TICKET'; packetId = $PacketId
        createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); senderDeviceName = 'Pixel 8 (test)'
        fileNames = $names; totalSizeBytes = $total; ttlSeconds = 604800; files = $entries; project = $null
    }
    if ($Text) { $manifest['text'] = $Text }
    $null = Write-InboxPacketManifest -Manifest $manifest -Path (Join-Path $dir 'manifest.json')
}

try {
    Assert-That ([bool]$read.ok) "the fixture registry is invalid: $(@($read.errors | ForEach-Object { $_.message }) -join '; ')"

    Run-Case 'github-slug' {
        Assert-Hinted (Get-Route 'GitHub (SerZhyAle/KnC): 6 failed runs on main') 'knc' 'slug' 'text'
        Assert-Hinted (Get-Route 'see https://github.com/serzhyale/KNC/actions') 'knc' 'slug' 'text'
    }
    Run-Case 'repository-folder-name' {
        Assert-Hinted (Get-Route 'GitHub CI (FastMediaSorter_mob_v2, main 868af80): 5 runs failed') 'fms-a' 'folder' 'text'
        Assert-Hinted (Get-Route 'Tourist mob. Установил из магазина') 'travel' 'folder' 'text'
    }
    Run-Case 'key-with-separators-folded' {
        Assert-Hinted (Get-Route 'Fms_a циферблат. Когда я назначаю на область показывать дату') 'fms-a' 'key' 'text'
        Assert-Hinted (Get-Route 'перепубликация каналов (FMS-A)') 'fms-a' 'key' 'text'
    }
    Run-Case 'attachment-alias' {
        Assert-Hinted (Get-Route 'Аудо' @('Screenshot_20261205_223734_Fast Media Sorter & Organizer.png')) 'fms-a' 'alias' 'fileName'
    }
    Run-Case 'attachment-alias-prefix' {
        Assert-Hinted (Get-Route 'Ошибки в логах' @('FastMediaSorter-logs-2.61.2090.843-NoLegal-DEBUG-20261210-101928.zip')) 'fms-a' 'alias' 'fileName'
        Assert-Hinted (Get-Route 'See fms-a details' @('FastMediaSorter-logs-2.61.2090.843.zip')) 'fms-a' 'key' 'text'
    }
    Run-Case 'two-projects-stay-in-triage' {
        $words = 'Для всех проектов streamsplayer. ещё при запуске можешь спрашивать предпочтения'
        $hinted = @(Find-InboxProjectHints -Registry $registry -Words $words)
        Assert-That ($hinted.Count -eq 2) "expected 2 hinted projects, got $($hinted.Count)"
        Assert-Triage (Get-Route $words)
        Assert-Triage (Get-Route 'Fms_a и knc')
    }
    Run-Case 'voice-note-only-stays-in-triage' {
        Assert-Triage (Get-Route '' @('voice-note-1796767452957.m4a'))
        Assert-Triage (Get-Route)
    }
    Run-Case 'disabled-project-is-no-hint' {
        Assert-Triage (Get-Route 'retired_app (retired) падает при запуске')
    }
    Run-Case 'explicit-project-wins' {
        $one = Get-Route 'Fms_a циферблат' @() @{ project = 'knc' }
        Assert-That ((@($one.targets) -join ',') -ceq 'knc' -and $null -eq $one.hint) "project: routed to $(@($one.targets) -join ',')"
        $many = Get-Route 'Fms_a циферблат' @() @{ projects = @('knc', 'streams-win') }
        Assert-That ((@($many.targets) -join ',') -ceq 'knc,streams-win' -and $null -eq $many.hint) "projects: routed to $(@($many.targets) -join ',')"
        $unknown = Get-Route 'Fms_a циферблат' @() @{ project = 'no-such-app' }
        Assert-That ((@($unknown.targets) -join ',') -ceq 'canon' -and $null -eq $unknown.hint) 'an unknown explicit key must stay in triage'
    }
    Run-Case 'part-of-a-longer-word-is-no-hint' {
        Assert-Triage (Get-Route 'fms-a-tools, xfms_a, knca and SerZhyAle/knc_old')
        Assert-Triage (Get-Route 'canon, sza-unified-rules и SerZhyAle/sza-unified-rules')
        Assert-Hinted (Get-Route 'canon: Fms_a циферблат') 'fms-a' 'key'
    }
    Run-Case 'ingest-records-the-hint' {
        Write-PacketFixture -PacketId 'pk-hinted' -Text 'Fms_a циферблат. Пусть дата будет 5/12'
        Write-PacketFixture -PacketId 'pk-triage' -VoiceName 'voice-note-1.m4a'
        $pkFile = Join-Path (Join-Path $spoolRoot 'new') 'pk-filename'
        $null = [IO.Directory]::CreateDirectory($pkFile)
        $imgBytes = $utf8.GetBytes('fake png')
        $imgName = 'FastMediaSorter_mob_v2_capture.png'
        [IO.File]::WriteAllBytes((Join-Path $pkFile $imgName), $imgBytes)
        $mFile = [ordered]@{
            schemaVersion = 2; payloadKind = 'TICKET'; packetId = 'pk-filename'
            createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); senderDeviceName = 'Pixel 8 (test)'
            fileNames = @($imgName); totalSizeBytes = [long]$imgBytes.Length; ttlSeconds = 604800
            files = @([ordered]@{ name = $imgName; size = [long]$imgBytes.Length; mimeType = 'image/png'; role = 'screenshot'
                    sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($imgBytes)).ToLowerInvariant() })
            project = $null; text = 'Please check the attached screenshot.'
        }
        $null = Write-InboxPacketManifest -Manifest $mFile -Path (Join-Path $pkFile 'manifest.json')
        $log = Open-PqLog -Writer imp
        try {
            foreach ($id in @('pk-hinted', 'pk-triage', 'pk-filename')) {
                $claim = Claim-InboxPacket -Root $spoolRoot -PacketId $id
                $r = Invoke-InboxIngestPacket -Root $spoolRoot -PacketPath $claim.path -Log $log
                Assert-That ($r.outcome -ceq 'processed') "$id was $($r.outcome)/$($r.reason): $($r.detail)"
            }
        }
        finally { $null = Close-PqLog -Log $log }
        $calls = @([IO.File]::ReadAllLines($stubLog) | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable })
        $hinted = @($calls | Where-Object { $_.dedup -cmatch 'pk-hinted' })[0]
        $triage = @($calls | Where-Object { $_.dedup -cmatch 'pk-triage' })[0]
        $byFile = @($calls | Where-Object { $_.dedup -cmatch 'pk-filename' })[0]
        Assert-That ($hinted.project -ceq 'fms-a') "the hinted packet was captured in $($hinted.project)"
        Assert-That ("$($hinted.text)".Contains("`nrouted to fms-a by hint: key `"fms-a`"")) 'the ticket tail does not name the hint'
        Assert-That ($triage.project -ceq 'canon') "the voice packet was captured in $($triage.project)"
        Assert-That (-not "$($triage.text)".Contains('by hint')) 'a canon-routed ticket names a hint'
        Assert-That ($byFile.project -ceq 'fms-a') "the file-name hinted packet was captured in $($byFile.project)"
        Assert-That ("$($byFile.text)".Contains("`nrouted to fms-a by hint: file name (folder `"FastMediaSorter_mob_v2`")")) 'the ticket tail does not state file name hint'
        $events = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'log') -Filter 'events-*.jsonl' |
                ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ } |
                ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable } |
                Where-Object { $_.ev -ceq 'ingest.packet' -and $_.d.outcome -ceq 'processed' })
        $h = @($events | Where-Object { $_.d.packetId -ceq 'pk-hinted' })
        $t = @($events | Where-Object { $_.d.packetId -ceq 'pk-triage' })
        $fn = @($events | Where-Object { $_.d.packetId -ceq 'pk-filename' })
        Assert-That ($h.Count -eq 1 -and $h[0].d.ContainsKey('hint') -and $h[0].d.hint.kind -ceq 'key' -and $h[0].d.hint.text -ceq 'fms-a') 'ingest.packet of the hinted packet carries no matching hint'
        Assert-That ($t.Count -eq 1 -and -not $t[0].d.ContainsKey('hint')) 'ingest.packet of the canon-routed packet carries a hint'
        Assert-That ($fn.Count -eq 1 -and $fn[0].d.ContainsKey('hint') -and $fn[0].d.hint.kind -ceq 'folder' -and $fn[0].d.hint.text -ceq 'FastMediaSorter_mob_v2' -and $fn[0].d.hint.Keys.Count -eq 2) 'ingest.packet hint for file-name match must keep strictly {kind, text}'
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch) { try { Remove-Item -Recurse -Force $scratch } catch { } }
}

Write-Host "inbox-route-hints: run=$run passed=$passed failed=$failed"
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
