#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-0396 (exchange lab F11 readiness): end-to-end watch-inbox.ps1 -Once verification over phone-shaped
    TICKET packets with and without explicit project selection, attachment alias hints, and repeat suppression.

.DESCRIPTION
    Runs against the real tools/harness/portfolio/watch-inbox.ps1 -Once using a throwaway scratch spool, a
    throwaway portfolio registry (canon, lab-a with alias LabApp-logs, lab-b, and disabled lab-retired), and a
    stub spec-draft.ps1. Never touches the real inbox, registry, or any registered repository.

    Cases:
      f11-04-single-hint-via-watch-once       - project:null, projects:[], words name lab-a -> lab-a + hint recorded
      f11-04-no-hint-via-watch-once           - project omitted, generic words -> canon, no hint
      f11-04-two-hints-via-watch-once         - project:null, words name lab-a and lab-b -> canon, no hint
      f11-04-explicit-wins-via-watch-once     - project:"lab-b", words name lab-a -> lab-b, no hint
      f11-04-attachment-alias-via-watch-once  - project:null, attachment LabApp-logs -> lab-a (alias hint)
      f11-04-retired-project-via-watch-once  - project:null, words name disabled lab-retired -> canon, no hint
      f11-01-05-repeat-packet-suppressed      - re-dropped packetId removes duplicate claim, keeps original result

    Exit 0 when every case passes, 1 on any failure.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libDir = Join-Path $SourceRoot 'tools\harness\portfolio\lib'
. (Join-Path $libDir 'inbox-ingest.ps1')
$watchScript = Join-Path $SourceRoot 'tools\harness\portfolio\watch-inbox.ps1'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

$clock = [Diagnostics.Stopwatch]::StartNew()
$utf8 = [Text.UTF8Encoding]::new($false)
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('inbox-f11-lab-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$spoolRoot = Join-Path $scratch 'inbox'
$portfolio = Join-Path $scratch 'portfolio'
$stubLog = Join-Path $scratch 'stub-calls.jsonl'
$stubCounter = Join-Path $scratch 'stub-counter.json'
$stubPath = Join-Path $scratch 'spec-draft.ps1'
$null = [IO.Directory]::CreateDirectory((Join-Path $portfolio 'log'))

$saved = @{}
foreach ($n in @('SZA_PORTFOLIO_ROOT', 'SZA_INBOX_ROOT', 'SZA_SPEC_DRAFT', 'SZA_F11_STUB_LOG', 'SZA_F11_COUNTER')) {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n)
}

function New-FixtureRepo {
    param([string]$Key, [string]$Folder, [string[]]$Aliases = @(), [bool]$Enabled = $true, [string]$Role = 'product')
    $dir = Join-Path $scratch $Folder
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'PLAN'))
    $record = [ordered]@{ key = $Key; path = $dir; enabled = $Enabled; maxWorkers = 1; concurrent = $false; role = $Role }
    if ($Aliases.Count -gt 0) { $record['aliases'] = $Aliases }
    return $record
}

function Publish-PhonePacket {
    param(
        [Parameter(Mandatory)][string]$PacketId,
        [Parameter(Mandatory)][string]$Text,
        [ValidateSet('omit', 'null', 'string')][string]$ProjectMode = 'null',
        [string]$ProjectValue = '',
        [switch]$IncludeEmptyProjects,
        [string]$AttachmentName = ''
    )
    $dir = Join-Path (Join-Path (Initialize-InboxSpool $spoolRoot) 'new') $PacketId
    $null = [IO.Directory]::CreateDirectory($dir)
    $entries = @()
    $names = @()
    $total = [long]0
    if ($AttachmentName) {
        $bytes = $utf8.GetBytes('fake png bytes')
        [IO.File]::WriteAllBytes((Join-Path $dir $AttachmentName), $bytes)
        $entries = @([ordered]@{
                name     = $AttachmentName
                size     = [long]$bytes.Length
                sha256   = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
                mimeType = 'image/png'
                role     = 'screenshot'
            })
        $names = @($AttachmentName)
        $total = [long]$bytes.Length
    }
    $manifest = [ordered]@{
        schemaVersion    = 2
        payloadKind      = 'TICKET'
        packetId         = $PacketId
        createdAtEpochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        senderDeviceName = 'Pixel 9 (lab)'
        senderDeviceId   = 'dev-lab-phone'
        targetDeviceName = 'MARK (lab)'
        status           = 'PENDING'
        fileNames        = $names
        totalSizeBytes   = $total
        ttlSeconds       = 604800
        files            = $entries
        text             = $Text
    }
    if ($ProjectMode -ceq 'null') { $manifest['project'] = $null }
    elseif ($ProjectMode -ceq 'string') { $manifest['project'] = $ProjectValue }
    if ($IncludeEmptyProjects) { $manifest['projects'] = @() }
    $null = Write-InboxPacketManifest -Manifest $manifest -Path (Join-Path $dir 'manifest.json')
}

function Invoke-WatchOnce {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($watchScript)
    $psi.ArgumentList.Add('-Once')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        $out = $proc.StandardOutput.ReadToEndAsync()
        $err = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(30000)) {
            try { $proc.Kill($true) } catch { }
            throw 'watch-inbox.ps1 -Once timed out'
        }
        return @{ code = $proc.ExitCode; out = $out.Result; err = $err.Result }
    }
    finally { $proc.Dispose() }
}

try {
    $repos = @(
        New-FixtureRepo -Key 'canon' -Folder 'sza-unified-rules' -Role 'canon-home'
        New-FixtureRepo -Key 'lab-a' -Folder 'LabAlphaApp' -Aliases @('LabApp-logs')
        New-FixtureRepo -Key 'lab-b' -Folder 'LabBetaApp'
        New-FixtureRepo -Key 'lab-retired' -Folder 'LabRetiredApp' -Enabled $false
    )
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'),
        (ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = '1.0'; permissionMode = 'bypassPermissions'; repos = $repos }) -Depth 5), $utf8)

    [IO.File]::WriteAllText($stubPath, @'
param([string]$Project, [string]$TextFile, [string]$Attach, [string]$DedupQuery)
$ErrorActionPreference = 'Stop'
$state = @{}
if (Test-Path -LiteralPath $env:SZA_F11_COUNTER) {
    $state = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($env:SZA_F11_COUNTER)) -AsHashtable
}
$n = 1
if ($state.ContainsKey($Project)) { $n = [int]$state[$Project] + 1 }
$state[$Project] = $n
[IO.File]::WriteAllText($env:SZA_F11_COUNTER, (ConvertTo-Json -InputObject $state -Compress))
$text = [IO.File]::ReadAllText($TextFile, [Text.Encoding]::UTF8)
[ordered]@{ project = $Project; dedup = $DedupQuery; attach = $Attach; text = $text } |
    ConvertTo-Json -Depth 4 -Compress | Add-Content -LiteralPath $env:SZA_F11_STUB_LOG
$id = 'S{0:d4}' -f $n
Write-Host "drafted ${Project}:$id file=PLAN/${id}_stub.md priority=50 pq=dispatchable position=1/1"
exit 0
'@, $utf8)

    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_INBOX_ROOT = $spoolRoot
    $env:SZA_SPEC_DRAFT = $stubPath
    $env:SZA_F11_STUB_LOG = $stubLog
    $env:SZA_F11_COUNTER = $stubCounter

    # Drop all six F11-04 packets into new/ before one real watch-inbox.ps1 -Once drain.
    Publish-PhonePacket -PacketId 'f11-single' -Text 'The lab-a viewer flickers on rotate.' -ProjectMode 'null' -IncludeEmptyProjects
    Publish-PhonePacket -PacketId 'f11-none' -Text 'Remember to check battery usage after idle.' -ProjectMode 'omit'
    Publish-PhonePacket -PacketId 'f11-two' -Text 'Compare lab-a and lab-b sharing dialogs.' -ProjectMode 'null'
    Publish-PhonePacket -PacketId 'f11-explicit' -Text 'Use the lab-a layout for settings.' -ProjectMode 'string' -ProjectValue 'lab-b'
    Publish-PhonePacket -PacketId 'f11-alias' -Text 'Attached diagnostic capture from device.' -ProjectMode 'null' -AttachmentName 'LabApp-logs-20261211-01.png'
    Publish-PhonePacket -PacketId 'f11-retired' -Text 'Note about lab-retired old behavior.' -ProjectMode 'null'

    $firstRun = Invoke-WatchOnce
    Assert-That ($firstRun.code -eq 0) "watch-inbox.ps1 -Once #1 exited $($firstRun.code): $($firstRun.err)"

    $calls = @([IO.File]::ReadAllLines($stubLog) | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable })
    $events = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'log') -Filter 'events-*.jsonl' |
            ForEach-Object { [IO.File]::ReadAllLines($_.FullName) } | Where-Object { $_ } |
            ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable } |
            Where-Object { $_.ev -ceq 'ingest.packet' -and $_.d.outcome -ceq 'processed' })

    function Get-DoneResult([string]$PacketId) {
        $p = Join-Path (Join-Path (Join-Path $spoolRoot 'done') $PacketId) 'result.json'
        Assert-That ([IO.File]::Exists($p)) "missing done/$PacketId/result.json"
        return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($p, $utf8)) -AsHashtable)
    }

    Run-Case 'f11-04-single-hint-via-watch-once' {
        $res = Get-DoneResult 'f11-single'
        Assert-That (@($res['tickets']).Count -eq 1 -and @($res['tickets'])[0] -cmatch '^lab-a:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $call = @($calls | Where-Object { $_.dedup -cmatch '\bf11-single\b' })
        Assert-That ($call.Count -eq 1 -and [string]$call[0].project -ceq 'lab-a') 'expected one capture in lab-a'
        Assert-That ("$($call[0].text)".Contains('routed to lab-a by hint:')) 'ticket tail missing hint line'
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-single' })
        Assert-That ($ev.Count -eq 1 -and $ev[0].d.ContainsKey('hint') -and $ev[0].d.hint.kind -ceq 'key' -and $ev[0].d.hint.text -ceq 'lab-a') 'ingest.packet missing hint'
    }
    Run-Case 'f11-04-no-hint-via-watch-once' {
        $res = Get-DoneResult 'f11-none'
        Assert-That (@($res['tickets'])[0] -cmatch '^canon:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-none' })
        Assert-That ($ev.Count -eq 1 -and -not $ev[0].d.ContainsKey('hint')) 'no-hint packet must carry no hint'
    }
    Run-Case 'f11-04-two-hints-via-watch-once' {
        $res = Get-DoneResult 'f11-two'
        Assert-That (@($res['tickets'])[0] -cmatch '^canon:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-two' })
        Assert-That ($ev.Count -eq 1 -and -not $ev[0].d.ContainsKey('hint')) 'ambiguous packet must carry no hint'
    }
    Run-Case 'f11-04-explicit-wins-via-watch-once' {
        $res = Get-DoneResult 'f11-explicit'
        Assert-That (@($res['tickets'])[0] -cmatch '^lab-b:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-explicit' })
        Assert-That ($ev.Count -eq 1 -and -not $ev[0].d.ContainsKey('hint')) 'explicit project must carry no hint'
    }
    Run-Case 'f11-04-attachment-alias-via-watch-once' {
        $res = Get-DoneResult 'f11-alias'
        Assert-That (@($res['tickets'])[0] -cmatch '^lab-a:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $call = @($calls | Where-Object { $_.dedup -cmatch '\bf11-alias\b' })
        Assert-That ($call.Count -eq 1 -and "$($call[0].text)".Contains('routed to lab-a by hint: file name (alias "LabApp-logs")')) 'ticket tail missing file name alias hint'
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-alias' })
        Assert-That ($ev.Count -eq 1 -and $ev[0].d.ContainsKey('hint') -and $ev[0].d.hint.kind -ceq 'alias' -and $ev[0].d.hint.text -ceq 'LabApp-logs') 'attachment alias hint missing'
    }
    Run-Case 'f11-04-retired-project-via-watch-once' {
        $res = Get-DoneResult 'f11-retired'
        Assert-That (@($res['tickets'])[0] -cmatch '^canon:S\d{4}$') "tickets: $(@($res['tickets']) -join ',')"
        $ev = @($events | Where-Object { $_.d.packetId -ceq 'f11-retired' })
        Assert-That ($ev.Count -eq 1 -and -not $ev[0].d.ContainsKey('hint')) 'disabled project must carry no hint'
    }

    Run-Case 'f11-01-05-repeat-packet-suppressed' {
        $origPath = Join-Path (Join-Path (Join-Path $spoolRoot 'done') 'f11-single') 'result.json'
        $origBytes = [IO.File]::ReadAllText($origPath, $utf8)
        $beforeCalls = @($calls | Where-Object { $_.dedup -cmatch '\bf11-single\b' }).Count
        # Re-drop the same packetId into new/ and drain again.
        Publish-PhonePacket -PacketId 'f11-single' -Text 'The lab-a viewer flickers on rotate.' -ProjectMode 'null' -IncludeEmptyProjects
        $secondRun = Invoke-WatchOnce
        Assert-That ($secondRun.code -eq 0) "watch-inbox.ps1 -Once #2 exited $($secondRun.code): $($secondRun.err)"
        $afterCalls = @([IO.File]::ReadAllLines($stubLog) | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable } | Where-Object { $_.dedup -cmatch '\bf11-single\b' }).Count
        Assert-That ($afterCalls -eq $beforeCalls) 'repeat packetId must not invoke capture again'
        Assert-That (-not [IO.Directory]::Exists((Join-Path (Join-Path $spoolRoot 'processing') 'f11-single'))) 'duplicate claim must be removed from processing/'
        Assert-That ([IO.File]::ReadAllText($origPath, $utf8) -ceq $origBytes) 'original done/f11-single/result.json must remain intact'
    }
}
finally {
    foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch) { try { Remove-Item -Recurse -Force $scratch } catch { } }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("{0} cases, {1} passed, {2} failed, {3:N1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0 -or $run -eq 0) { exit 1 }
exit 0
