#requires -Version 7.0
<#
.SYNOPSIS
    Fast in-process tests for AGENT-MESSAGES 0.2 hook core (CANONR-1446, CANONR-1451).

.DESCRIPTION
    Exercises hooks/lib/agent-messages.ps1, hooks/guard-agent-messages.ps1, and
    hooks/on-stop-agent-messages.ps1 in-process against a throwaway store and repo:
      1. stop refuses Edit/Write/Bash (naming sender, msgId, reason, non-authority notice)
         and writes an atomic schema-1 delivered ack.
      2. stop allows clean-stop actions (filedo agents read|confirm, mcp__filedo__agents
         read|confirm, lock/lease release, spec_catalog/update.ps1, plan-tick.ps1, active
         ticket spec edit) while refusing Claim, -Acquire, enter-code-lock.ps1, mcp send,
         chained commands, and edits to other files/specs.
      3. stop clears once a confirmed ack exists for the receiver.
      4. pause blocks ordinary actions while active, expires automatically at expiresAt,
         and clears on confirmed ack or additive lifted ack.
      5. AGENT-MESSAGES 0.1 validation rejects pause without expiresAt, pause > 24h,
         authority != agent, empty target value, unknown kind, schema != 1, and underscore
         in msgId; unknown ack states are ignored cleanly.
      6. info and attention are shown once per receiver with sender and non-authority notice;
         two distinct receivers on a project message get independent ack files.
      7. Other-project / other-agent / other-ticket isolation reads zero JSON bodies
         (including an exclusively locked file and a corrupt JSON file).
      8. Config resolution: cli-settings.json (FILEDO_STATE_DIR) with idEnv/projectEnv/ticketEnv,
         SZA_AGENT_MESSAGES_DIR override, and missing config fail-open.
      9. Fail-open on missing store, unreadable store (regular file path), corrupt JSON message,
         and malformed stdin JSON.
     10. Stop hook (on-stop-agent-messages.ps1) blocks once with unread JSON, stays silent on
         repeat (no bounce loop), always exits 0, and fails open on errors.
     11. Escape hatches SZA_HOOKS_OFF=1 and SZA_NO_AGENT_MESSAGES_HOOK=1 silence both hooks.
     12. Antigravity (toolCall) and Muse (edit_file/powershell) payload shapes.
     13. Exact case-sensitive agent matching vs case-insensitive project/ticket matching.
     14. AGENT-MESSAGES 0.2: via="hook" emission on delivered acks (omitted on confirmed),
         Via exposed by Get-SzaAgentMessageAckState (incl. absent & unknown via),
         zero duplicate delivery/refusal when via="session-host" ack exists (info, attention,
         stop, pause), unchanged external-session enforcement, mixed hosted+external project
         receivers, and reserved <messagesDir>/exchanges/ ignored.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libPath = Join-Path $repoRoot 'hooks\lib\agent-messages.ps1'
$guardHook = Join-Path $repoRoot 'hooks\guard-agent-messages.ps1'
$stopHook = Join-Path $repoRoot 'hooks\on-stop-agent-messages.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('agent-messages-hook-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

. $libPath

$script:run = 0
$script:failed = 0

function Assert-True([string]$Name, [bool]$Condition, [string]$Detail = '') {
    $script:run++
    if ($Condition) {
        Write-Host "PASS  $Name"
    }
    else {
        $script:failed++
        Write-Host "FAIL  $Name$(if ($Detail) { ' - ' + $Detail })"
    }
}

function Invoke-HookInProcess([string]$HookPath, [string]$InputText) {
    Set-StrictMode -Off
    $oldIn = [Console]::In
    $oldOut = [Console]::Out
    $oldErr = [Console]::Error
    $stdout = [IO.StringWriter]::new()
    $stderr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetOut($stdout)
        [Console]::SetError($stderr)
        $global:LASTEXITCODE = 0
        $returned = @(& $HookPath)
        $code = [int]$global:LASTEXITCODE
        $outText = $stdout.ToString()
        if (-not $outText -and $returned.Count -gt 0) {
            $outText = ($returned -join "`n")
        }
    }
    finally {
        [Console]::SetIn($oldIn)
        [Console]::SetOut($oldOut)
        [Console]::SetError($oldErr)
        Set-StrictMode -Version Latest
    }
    return [pscustomobject]@{
        Code = $code
        Out  = $outText.Trim()
        Err  = $stderr.ToString().Trim()
    }
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        [void][IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function New-MsgStore([string]$Name) {
    $root = Join-Path $scratch "store-$Name"
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'messages'))
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'acks'))
    return $root
}

function Add-MsgFile {
    param(
        [string]$StoreRoot,
        [string]$FileName,
        [hashtable]$Body
    )
    $path = Join-Path (Join-Path $StoreRoot 'messages') $FileName
    $json = $Body | ConvertTo-Json -Depth 6 -Compress
    Write-Utf8NoBom -Path $path -Text $json
    return $path
}

function Add-AckFile {
    param(
        [string]$StoreRoot,
        [string]$MsgId,
        [string]$ReceiverId,
        [string]$State,
        [string]$FileReceiverKey = '',
        [string]$Via = ''
    )
    $rKey = if ($FileReceiverKey) { $FileReceiverKey } else { ConvertTo-SzaAgentMessageKey $ReceiverId }
    $path = Join-Path (Join-Path $StoreRoot 'acks') "${MsgId}_${rKey}_${State}.json"
    $body = [ordered]@{
        schema     = 1
        msgId      = $MsgId
        receiverId = $ReceiverId
        state      = $State
        at         = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    if (-not [string]::IsNullOrWhiteSpace($Via)) { $body['via'] = $Via }
    Write-Utf8NoBom -Path $path -Text ($body | ConvertTo-Json -Compress)
    return $path
}

function New-MsgBody {
    param(
        [string]$Id,
        [string]$Kind,
        [string]$TargetType,
        [string]$TargetValue,
        [string]$Text = 'Coordinate change before editing.',
        [string]$SenderId = 'agent-alpha',
        [string]$SenderName = 'amber-falcon',
        [string]$Authority = 'agent',
        [int]$Schema = 1,
        [string]$At = '',
        [string]$ExpiresAt = ''
    )
    if (-not $At) {
        $At = [DateTime]::UtcNow.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
    }
    $obj = [ordered]@{
        schema    = $Schema
        id        = $Id
        at        = $At
        kind      = $Kind
        target    = [ordered]@{
            type  = $TargetType
            value = $TargetValue
        }
        sender    = [ordered]@{
            id      = $SenderId
            name    = $SenderName
            program = 'claude-code'
            project = 'sample-a'
            ticket  = 'DEMO-0001'
        }
        authority = $Authority
        text      = $Text
    }
    if ($ExpiresAt) { $obj['expiresAt'] = $ExpiresAt }
    return $obj
}

function StampUtc([DateTime]$Dt) {
    return $Dt.ToUniversalTime().ToString('yyyyMMddTHHmmssfff', [Globalization.CultureInfo]::InvariantCulture) + 'Z'
}

function IsoUtc([DateTime]$Dt) {
    return $Dt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
}

function Claude-Payload([string]$ToolName, [hashtable]$ToolInput, [string]$Cwd) {
    return (@{
        tool_name  = $ToolName
        tool_input = $ToolInput
        cwd        = $Cwd
    } | ConvertTo-Json -Depth 6 -Compress)
}

$envNames = @(
    'SZA_AGENT_ID', 'SZA_AGENT_NAME', 'SZA_PROJECT_KEY', 'SZA_PROJECT_NAME',
    'SZA_PASS_TICKET', 'SZA_TICKET_ID', 'SZA_AGENT_MESSAGES_DIR', 'FILEDO_STATE_DIR',
    'SZA_HOOKS_OFF', 'SZA_NO_AGENT_MESSAGES_HOOK', 'SZA_PROJECT_ROOT',
    'CLAUDE_CODE_SESSION_ID', 'CUSTOM_TEST_ID', 'CUSTOM_TEST_PROJ', 'CUSTOM_TEST_TICKET'
)
$savedEnv = @{}
foreach ($n in $envNames) {
    $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n)
    [Environment]::SetEnvironmentVariable($n, $null)
}

function Set-CallerEnv([string]$AgentId, [string]$Project, [string]$Ticket, [string]$StoreDir) {
    $env:SZA_AGENT_ID = $AgentId
    $env:SZA_AGENT_NAME = "nick-$AgentId"
    $env:SZA_PROJECT_KEY = $Project
    $env:SZA_PASS_TICKET = $Ticket
    $env:SZA_AGENT_MESSAGES_DIR = $StoreDir
    $env:SZA_HOOKS_OFF = $null
    $env:SZA_NO_AGENT_MESSAGES_HOOK = $null
    $env:FILEDO_STATE_DIR = $null
}

try {
    # Set up throwaway repo with .sza-profile.json
    $fakeRepo = Join-Path $scratch 'repo'
    [void][IO.Directory]::CreateDirectory((Join-Path $fakeRepo 'PLAN'))
    [void][IO.Directory]::CreateDirectory((Join-Path $fakeRepo 'src'))
    Write-Utf8NoBom -Path (Join-Path $fakeRepo '.sza-profile.json') (@{
        version     = '1'
        projectName = 'demo-proj'
        envPrefix   = 'SZA'
        paths       = @{ specsDir = 'PLAN' }
    } | ConvertTo-Json -Depth 4)
    Write-Utf8NoBom -Path (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo.md') '# DEMO-0001'
    Write-Utf8NoBom -Path (Join-Path $fakeRepo 'PLAN\DEMO-9999_other.md') '# DEMO-9999'

    $now = [DateTime]::UtcNow

    # 1. stop blocks ordinary actions & writes delivered ack
    $stopStore = New-MsgStore 'stop'
    $stopId = 'msg-stop-001'
    $stopFile = "$(StampUtc $now)_stop_agent_agent-beta_$stopId.json"
    Add-MsgFile -StoreRoot $stopStore -FileName $stopFile -Body (New-MsgBody -Id $stopId -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Stop edits to shared file.') | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $stopStore

    $rEdit = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'stop refuses Edit with exit 2' ($rEdit.Code -eq 2) "actual code=$($rEdit.Code)"
    Assert-True 'stop stderr names sender, id, text, non-authority' (
        $rEdit.Err -match 'amber-falcon' -and
        $rEdit.Err -match 'agent-alpha' -and
        $rEdit.Err -match $stopId -and
        $rEdit.Err -match 'Stop edits to shared file' -and
        $rEdit.Err -match 'info only' -and
        $rEdit.Err -match 'owner'
    ) "err=$($rEdit.Err)"

    $delivAckPath = Join-Path (Join-Path $stopStore 'acks') "${stopId}_agent-beta_delivered.json"
    Assert-True 'stop creates delivered ack file' ([IO.File]::Exists($delivAckPath))
    $ackBytes = [IO.File]::ReadAllBytes($delivAckPath)
    Assert-True 'delivered ack is UTF-8 no BOM' (-not ($ackBytes.Length -ge 3 -and $ackBytes[0] -eq 0xEF -and $ackBytes[1] -eq 0xBB -and $ackBytes[2] -eq 0xBF))
    $ackObj = [IO.File]::ReadAllText($delivAckPath) | ConvertFrom-Json
    Assert-True 'delivered ack schema 1 fields' ($ackObj.schema -eq 1 -and $ackObj.msgId -eq $stopId -and $ackObj.receiverId -eq 'agent-beta' -and $ackObj.state -eq 'delivered')
    Assert-True 'delivered ack emits via="hook"' ($ackObj.via -ceq 'hook') "actual via=$($ackObj.via)"

    $rWrite = Invoke-HookInProcess $guardHook (Claude-Payload 'Write' @{ file_path = (Join-Path $fakeRepo 'src\new.ps1'); content = 'x' } $fakeRepo)
    Assert-True 'stop refuses Write' ($rWrite.Code -eq 2)
    $rBash = Invoke-HookInProcess $guardHook (Claude-Payload 'Bash' @{ command = 'git push origin main' } $fakeRepo)
    Assert-True 'stop refuses ordinary Bash' ($rBash.Code -eq 2)

    # 2. Clean-stop allowlist during active stop
    $cleanCases = @(
        @{ name = 'filedo agents read'; json = Claude-Payload 'Bash' @{ command = 'filedo agents read --json' } $fakeRepo }
        @{ name = 'filedo agents confirm'; json = Claude-Payload 'Bash' @{ command = "filedo agents confirm --id $stopId --note `"stopped; ok`"" } $fakeRepo }
        @{ name = 'mcp__filedo__agents read'; json = Claude-Payload 'mcp__filedo__agents' @{ action = 'read' } $fakeRepo }
        @{ name = 'mcp__filedo__agents confirm'; json = Claude-Payload 'mcp__filedo__agents' @{ action = 'confirm'; msgId = $stopId } $fakeRepo }
        @{ name = 'ticket-lease Release'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Release -Id DEMO-0001' } $fakeRepo }
        @{ name = 'device-lease Release'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/devices/device-lease.ps1 -Verb Release -Id node:W25' } $fakeRepo }
        @{ name = 'code-lock Release'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/code-lock.ps1 -Release' } $fakeRepo }
        @{ name = 'contracts-writer-lock Release'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/contracts-writer-lock.ps1 -Release' } $fakeRepo }
        @{ name = 'pass-lease Release'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/pass-lease.ps1 -Release' } $fakeRepo }
        @{ name = 'exit-code-lock'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/exit-code-lock.ps1' } $fakeRepo }
        @{ name = 'spec_catalog update'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/spec_catalog/update.ps1 -Id DEMO-0001 -Status Partial' } $fakeRepo }
        @{ name = 'plan-tick'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/spec_catalog/plan-tick.ps1 -Id DEMO-0001 -Step 1 -State Done' } $fakeRepo }
        @{ name = 'Edit active ticket spec'; json = Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo.md'); old_string = 'a'; new_string = 'b' } $fakeRepo }
        @{ name = 'Write active ticket evidence md'; json = Claude-Payload 'Write' @{ file_path = (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo\evidence\log.md'); content = 'x' } $fakeRepo }
    )
    foreach ($c in $cleanCases) {
        $res = Invoke-HookInProcess $guardHook $c.json
        Assert-True "stop allows clean-stop: $($c.name)" ($res.Code -eq 0 -and -not $res.Err) "code=$($res.Code) err=$($res.Err)"
    }

    $denyCases = @(
        @{ name = 'ticket-lease Claim'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Claim -Id DEMO-0001' } $fakeRepo }
        @{ name = 'contracts-writer-lock Acquire'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/contracts-writer-lock.ps1 -Acquire -Ticket DEMO-0001' } $fakeRepo }
        @{ name = 'enter-code-lock'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/enter-code-lock.ps1' } $fakeRepo }
        @{ name = 'chained Release + git push'; json = Claude-Payload 'Bash' @{ command = 'pwsh -NoProfile -File tools/harness/locks/ticket-lease.ps1 -Verb Release -Id DEMO-0001; git push' } $fakeRepo }
        @{ name = 'mcp__filedo__agents send'; json = Claude-Payload 'mcp__filedo__agents' @{ action = 'send'; text = 'hi' } $fakeRepo }
        @{ name = 'Edit other ticket spec'; json = Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'PLAN\DEMO-9999_other.md'); old_string = 'a'; new_string = 'b' } $fakeRepo }
        @{ name = 'Edit spec path traversal'; json = Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'PLAN\DEMO-0001_demo\..\..\src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo }
        @{ name = 'piped clean-stop command'; json = Claude-Payload 'Bash' @{ command = 'filedo agents read --json | Out-File x.txt' } $fakeRepo }
    )
    foreach ($c in $denyCases) {
        $res = Invoke-HookInProcess $guardHook $c.json
        Assert-True "stop denies unsafe: $($c.name)" ($res.Code -eq 2) "code=$($res.Code)"
    }

    # 3. stop clears on confirmed ack
    Add-AckFile -StoreRoot $stopStore -MsgId $stopId -ReceiverId 'agent-beta' -State 'confirmed' | Out-Null
    $rAfterConfirm = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'stop clears on confirmed ack' ($rAfterConfirm.Code -eq 0 -and -not $rAfterConfirm.Out -and -not $rAfterConfirm.Err)

    # 4. pause active -> refuse; expired -> allow; confirmed -> allow; lifted -> allow
    $pauseStore = New-MsgStore 'pause'
    $pauseId = 'msg-pause-001'
    Add-MsgFile -StoreRoot $pauseStore -FileName "$(StampUtc $now)_pause_project_demo-proj_$pauseId.json" -Body (
        New-MsgBody -Id $pauseId -Kind 'pause' -TargetType 'project' -TargetValue 'DEMO-PROJ' -Text 'Pause builds.' -At (IsoUtc $now.AddMinutes(-5)) -ExpiresAt (IsoUtc $now.AddMinutes(30))
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $pauseStore
    $rPauseAct = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'active pause refuses Edit' ($rPauseAct.Code -eq 2 -and $rPauseAct.Err -match $pauseId)
    $rPauseClean = Invoke-HookInProcess $guardHook (Claude-Payload 'Bash' @{ command = 'filedo agents read --json' } $fakeRepo)
    Assert-True 'active pause allows clean-stop' ($rPauseClean.Code -eq 0)

    # lifted ack clears pause
    Add-AckFile -StoreRoot $pauseStore -MsgId $pauseId -ReceiverId 'agent-alpha' -State 'lifted' | Out-Null
    $rPauseLift = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'lifted ack clears pause' ($rPauseLift.Code -eq 0 -and -not $rPauseLift.Out)

    # expired pause auto-expires
    $expStore = New-MsgStore 'pause-exp'
    $expId = 'msg-pause-exp'
    Add-MsgFile -StoreRoot $expStore -FileName "$(StampUtc $now.AddHours(-2))_pause_agent_agent-beta_$expId.json" -Body (
        New-MsgBody -Id $expId -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -At (IsoUtc $now.AddHours(-2)) -ExpiresAt (IsoUtc $now.AddMinutes(-1))
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $expStore
    $rExp = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'expired pause auto-expires' ($rExp.Code -eq 0 -and -not $rExp.Out)

    # pause confirmed clears
    $pconfStore = New-MsgStore 'pause-conf'
    $pconfId = 'msg-pause-conf'
    Add-MsgFile -StoreRoot $pconfStore -FileName "$(StampUtc $now)_pause_agent_agent-beta_$pconfId.json" -Body (
        New-MsgBody -Id $pconfId -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -At (IsoUtc $now.AddMinutes(-1)) -ExpiresAt (IsoUtc $now.AddMinutes(10))
    ) | Out-Null
    Add-AckFile -StoreRoot $pconfStore -MsgId $pconfId -ReceiverId 'agent-beta' -State 'confirmed' | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $pconfStore
    $rPConf = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'pause clears on confirmed ack' ($rPConf.Code -eq 0 -and -not $rPConf.Out)

    # 5. AGENT-MESSAGES 0.1 invalid messages & unknown ack states
    $invStore = New-MsgStore 'invalid'
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_pause_agent_agent-beta_bad-noexp.json" -Body (
        New-MsgBody -Id 'bad-noexp' -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -At (IsoUtc $now.AddMinutes(-1))
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_pause_agent_agent-beta_bad-over24.json" -Body (
        New-MsgBody -Id 'bad-over24' -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -At (IsoUtc $now.AddMinutes(-1)) -ExpiresAt (IsoUtc $now.AddHours(25))
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_bad-auth.json" -Body (
        New-MsgBody -Id 'bad-auth' -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Authority 'owner'
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_info_agent_agent-beta_bad-emptytgt.json" -Body (
        New-MsgBody -Id 'bad-emptytgt' -Kind 'info' -TargetType 'agent' -TargetValue ''
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_broadcast_agent_agent-beta_bad-kind.json" -Body (
        New-MsgBody -Id 'bad-kind' -Kind 'broadcast' -TargetType 'agent' -TargetValue 'agent-beta'
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_bad-schema.json" -Body (
        New-MsgBody -Id 'bad-schema' -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Schema 99
    ) | Out-Null
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_bad_id_us.json" -Body (
        New-MsgBody -Id 'bad_id_us' -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta'
    ) | Out-Null
    # Valid stop with an unknown additive ack state must remain active (unknown state ignored)
    $unkAckId = 'msg-unk-ack'
    Add-MsgFile -StoreRoot $invStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_$unkAckId.json" -Body (
        New-MsgBody -Id $unkAckId -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta'
    ) | Out-Null
    Add-AckFile -StoreRoot $invStore -MsgId $unkAckId -ReceiverId 'agent-beta' -State 'futurestate' | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $invStore
    $cfgInv = Get-SzaAgentMessagesConfig
    $callerInv = Get-SzaAgentMessagesCallerContext -Payload $null -Config $cfgInv
    $actInv = Get-SzaAgentActiveMessages -Caller $callerInv -Config $cfgInv -NowUtc $now
    Assert-True 'invalid messages skipped; unknown ack state ignored cleanly' ($actInv.Messages.Count -eq 1 -and $actInv.Messages[0].Id -eq $unkAckId) "count=$($actInv.Messages.Count)"

    # 6. info / attention delivered once per receiver; two receivers independent
    $infoStore = New-MsgStore 'info'
    $infoId = 'msg-info-001'
    $attnId = 'msg-attn-001'
    Add-MsgFile -StoreRoot $infoStore -FileName "$(StampUtc $now)_info_project_demo-proj_$infoId.json" -Body (
        New-MsgBody -Id $infoId -Kind 'info' -TargetType 'project' -TargetValue 'demo-proj' -Text 'Fixture updated.'
    ) | Out-Null
    Add-MsgFile -StoreRoot $infoStore -FileName "$(StampUtc $now)_attention_ticket_DEMO-0001_$attnId.json" -Body (
        New-MsgBody -Id $attnId -Kind 'attention' -TargetType 'ticket' -TargetValue 'demo-0001' -Text 'Re-read draft.'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $infoStore
    $rInfo1 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $parsedInfo = if ($rInfo1.Out) { $rInfo1.Out | ConvertFrom-Json } else { $null }
    Assert-True 'info+attention shown once with additionalContext and non-authority' (
        $rInfo1.Code -eq 0 -and $null -ne $parsedInfo -and
        $parsedInfo.hookSpecificOutput.additionalContext -match $infoId -and
        $parsedInfo.hookSpecificOutput.additionalContext -match $attnId -and
        $parsedInfo.hookSpecificOutput.additionalContext -match 'amber-falcon' -and
        $parsedInfo.hookSpecificOutput.additionalContext -match 'info only'
    ) "out=$($rInfo1.Out)"
    $rInfo2 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'info+attention not shown second time' ($rInfo2.Code -eq 0 -and -not $rInfo2.Out)
    # Second receiver sees project message independently
    Set-CallerEnv -AgentId 'agent-gamma' -Project 'demo-proj' -Ticket 'DEMO-0099' -StoreDir $infoStore
    $rInfoGamma = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'second receiver gets project info independently' ($rInfoGamma.Code -eq 0 -and $rInfoGamma.Out -match $infoId -and $rInfoGamma.Out -notmatch $attnId)
    Assert-True 'independent ack files created per receiver' (
        [IO.File]::Exists((Join-Path (Join-Path $infoStore 'acks') "${infoId}_agent-beta_delivered.json")) -and
        [IO.File]::Exists((Join-Path (Join-Path $infoStore 'acks') "${infoId}_agent-gamma_delivered.json"))
    )

    # 7. Other-project / other-agent / other-ticket isolation with ZERO JSON body reads
    $isoStore = New-MsgStore 'iso'
    $lockedPath = Add-MsgFile -StoreRoot $isoStore -FileName "$(StampUtc $now)_stop_project_other-proj_msg-other-p.json" -Body (
        New-MsgBody -Id 'msg-other-p' -Kind 'stop' -TargetType 'project' -TargetValue 'other-proj'
    )
    Write-Utf8NoBom -Path (Join-Path (Join-Path $isoStore 'messages') "$(StampUtc $now)_stop_agent_agent-other_msg-corrupt-other.json") '{not-json'
    Add-MsgFile -StoreRoot $isoStore -FileName "$(StampUtc $now)_stop_ticket_DEMO-7777_msg-other-t.json" -Body (
        New-MsgBody -Id 'msg-other-t' -Kind 'stop' -TargetType 'ticket' -TargetValue 'DEMO-7777'
    ) | Out-Null
    $lockFs = [IO.FileStream]::new($lockedPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $isoStore
        $cfgIso = Get-SzaAgentMessagesConfig
        $callerIso = Get-SzaAgentMessagesCallerContext -Payload $null -Config $cfgIso
        $actIso = Get-SzaAgentActiveMessages -Caller $callerIso -Config $cfgIso -NowUtc $now
        Assert-True 'other-project isolation has zero body reads' ($actIso.Status -eq 'ok' -and $actIso.BodyReads -eq 0 -and $actIso.Messages.Count -eq 0) "reads=$($actIso.BodyReads)"
        $rIso = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
        Assert-True 'other-project guard silent exit 0' ($rIso.Code -eq 0 -and -not $rIso.Out -and -not $rIso.Err)
    }
    finally {
        $lockFs.Dispose()
    }

    # Exact case-sensitive agent matching
    $caseStore = New-MsgStore 'case'
    Add-MsgFile -StoreRoot $caseStore -FileName "$(StampUtc $now)_stop_agent_Agent-Beta_msg-case-a.json" -Body (
        New-MsgBody -Id 'msg-case-a' -Kind 'stop' -TargetType 'agent' -TargetValue 'Agent-Beta'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $caseStore
    $rCase = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'agent target matching is case-sensitive' ($rCase.Code -eq 0 -and -not $rCase.Out -and -not $rCase.Err)

    # 8. Config resolution via FILEDO_STATE_DIR cli-settings.json and override
    $fdState = Join-Path $scratch 'fd-state'
    $cfgStore = New-MsgStore 'cli-cfg'
    Add-MsgFile -StoreRoot $cfgStore -FileName "$(StampUtc $now)_info_project_custom-proj_msg-cfg-01.json" -Body (
        New-MsgBody -Id 'msg-cfg-01' -Kind 'info' -TargetType 'project' -TargetValue 'custom-proj' -Text 'From cli-settings.'
    ) | Out-Null
    Write-Utf8NoBom -Path (Join-Path $fdState 'cli-settings.json') (@{
        agents = @{
            messagesDir = $cfgStore
            idEnv       = 'CUSTOM_TEST_ID'
            projectEnv  = 'CUSTOM_TEST_PROJ'
            ticketEnv   = 'CUSTOM_TEST_TICKET'
        }
    } | ConvertTo-Json -Depth 4)
    $env:SZA_AGENT_MESSAGES_DIR = $null
    $env:SZA_AGENT_ID = $null
    $env:SZA_PROJECT_KEY = $null
    $env:SZA_PASS_TICKET = $null
    $env:FILEDO_STATE_DIR = $fdState
    $env:CUSTOM_TEST_ID = 'custom-recv'
    $env:CUSTOM_TEST_PROJ = 'custom-proj'
    $env:CUSTOM_TEST_TICKET = 'CUST-0001'
    $rCliCfg = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'cli-settings.json resolves messagesDir and *Env' ($rCliCfg.Code -eq 0 -and $rCliCfg.Out -match 'msg-cfg-01') "out=$($rCliCfg.Out)"

    # A project message names the registry key, which differs from the profile name (CANONR-1505)
    $regStore = New-MsgStore 'registry'
    $regState = Join-Path $scratch 'fd-state-reg'
    $regFile = Join-Path $scratch 'repos.json'
    Add-MsgFile -StoreRoot $regStore -FileName "$(StampUtc $now)_stop_project_reg-key_msg-reg-01.json" -Body (
        New-MsgBody -Id 'msg-reg-01' -Kind 'stop' -TargetType 'project' -TargetValue 'reg-key' -Text 'By registry key.'
    ) | Out-Null
    Write-Utf8NoBom -Path $regFile (@{ repos = @(@{ key = 'other'; path = 'Z:\none' }, @{ key = 'reg-key'; path = $fakeRepo.ToUpperInvariant() }) } | ConvertTo-Json -Depth 4)
    Write-Utf8NoBom -Path (Join-Path $regState 'cli-settings.json') (@{
        agents = @{ messagesDir = $regStore; idEnv = @('CUSTOM_TEST_ID'); activityRegistry = @{ path = $regFile; subDir = 'temp/AGENT-CHAT' } }
    } | ConvertTo-Json -Depth 5)
    $env:FILEDO_STATE_DIR = $regState
    $rReg = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'project message matches the registry key of the repository' ($rReg.Code -eq 2 -and $rReg.Err -match 'msg-reg-01') "code=$($rReg.Code) err=$($rReg.Err)"
    $env:FILEDO_STATE_DIR = $fdState

    # SZA_AGENT_MESSAGES_DIR overrides cli-settings.json
    $emptyOverride = New-MsgStore 'override-empty'
    $env:SZA_AGENT_MESSAGES_DIR = $emptyOverride
    $env:CUSTOM_TEST_ID = 'custom-recv-2'
    $rOverride = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'SZA_AGENT_MESSAGES_DIR overrides cli-settings.json' ($rOverride.Code -eq 0 -and -not $rOverride.Out)

    # Missing config fails open
    $env:SZA_AGENT_MESSAGES_DIR = $null
    $env:FILEDO_STATE_DIR = Join-Path $scratch 'no-such-state'
    $rNoCfg = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'missing config fails open silently' ($rNoCfg.Code -eq 0 -and -not $rNoCfg.Out -and -not $rNoCfg.Err)

    # 9. Fail-open on missing store, unreadable store (file path), corrupt addressed JSON, malformed stdin
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir (Join-Path $scratch 'missing-store')
    $rMiss = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'missing store fails open' ($rMiss.Code -eq 0 -and -not $rMiss.Out -and -not $rMiss.Err)

    $fileAsStore = Join-Path $scratch 'not-a-dir.txt'
    Write-Utf8NoBom -Path $fileAsStore -Text 'file'
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $fileAsStore
    $rFileStore = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'unreadable store (file) fails open' ($rFileStore.Code -eq 0 -and -not $rFileStore.Out -and -not $rFileStore.Err)

    $corruptStore = New-MsgStore 'corrupt'
    Write-Utf8NoBom -Path (Join-Path (Join-Path $corruptStore 'messages') "$(StampUtc $now)_stop_agent_agent-beta_msg-corrupt-1.json") '{broken'
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $corruptStore
    $rCorrupt = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True 'corrupt addressed JSON fails open' ($rCorrupt.Code -eq 0 -and -not $rCorrupt.Out -and -not $rCorrupt.Err)

    $rBadIn = Invoke-HookInProcess $guardHook 'not-json'
    Assert-True 'malformed stdin fails open' ($rBadIn.Code -eq 0 -and -not $rBadIn.Out -and -not $rBadIn.Err)

    # 10. Stop hook: delivers unread once with decision=block, silent second time, always exit 0
    $stopEvtStore = New-MsgStore 'stop-event'
    $unreadId = 'msg-unread-001'
    Add-MsgFile -StoreRoot $stopEvtStore -FileName "$(StampUtc $now)_attention_agent_agent-beta_$unreadId.json" -Body (
        New-MsgBody -Id $unreadId -Kind 'attention' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Check before finishing.'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $stopEvtStore
    $rStop1 = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    $parsedStop = if ($rStop1.Out) { $rStop1.Out | ConvertFrom-Json } else { $null }
    Assert-True 'Stop hook blocks once on unread with exit 0' (
        $rStop1.Code -eq 0 -and $null -ne $parsedStop -and
        $parsedStop.decision -eq 'block' -and
        $parsedStop.reason -match $unreadId -and
        $parsedStop.reason -match 'amber-falcon' -and
        $parsedStop.reason -match 'info only'
    ) "code=$($rStop1.Code) out=$($rStop1.Out)"
    $rStop2 = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    Assert-True 'Stop hook silent on repeat (no bounce loop)' ($rStop2.Code -eq 0 -and -not $rStop2.Out)

    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $fileAsStore
    $rStopErr = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    Assert-True 'Stop hook fails open silently on unreadable store' ($rStopErr.Code -eq 0 -and -not $rStopErr.Out)

    # 11. Escape hatches
    $env:SZA_AGENT_MESSAGES_DIR = $invStore
    $env:SZA_HOOKS_OFF = '1'
    $rOff1 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $rOff2 = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    Assert-True 'SZA_HOOKS_OFF=1 silences guard and Stop' ($rOff1.Code -eq 0 -and -not $rOff1.Out -and -not $rOff1.Err -and $rOff2.Code -eq 0 -and -not $rOff2.Out)
    $env:SZA_HOOKS_OFF = $null
    $env:SZA_NO_AGENT_MESSAGES_HOOK = '1'
    $rNo1 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $rNo2 = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    Assert-True 'SZA_NO_AGENT_MESSAGES_HOOK=1 silences guard and Stop' ($rNo1.Code -eq 0 -and -not $rNo1.Out -and -not $rNo1.Err -and $rNo2.Code -eq 0 -and -not $rNo2.Out)
    $env:SZA_NO_AGENT_MESSAGES_HOOK = $null

    # 12. Antigravity & Muse payload shapes
    $agyStore = New-MsgStore 'agy'
    Add-MsgFile -StoreRoot $agyStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_msg-agy-01.json" -Body (
        New-MsgBody -Id 'msg-agy-01' -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Stop agy.'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $agyStore
    $agyDenyJson = (@{ toolCall = @{ name = 'edit_file'; args = @{ Path = (Join-Path $fakeRepo 'src\app.ps1') } }; cwd = $fakeRepo } | ConvertTo-Json -Depth 6 -Compress)
    $rAgyDeny = Invoke-HookInProcess $guardHook $agyDenyJson
    $pAgyDeny = if ($rAgyDeny.Out) { $rAgyDeny.Out | ConvertFrom-Json } else { $null }
    Assert-True 'Antigravity edit_file returns decision=deny JSON' ($rAgyDeny.Code -eq 0 -and $null -ne $pAgyDeny -and $pAgyDeny.decision -eq 'deny' -and $pAgyDeny.reason -match 'msg-agy-01')

    $agyAllowJson = (@{ toolCall = @{ name = 'call_mcp_tool'; args = @{ ServerName = 'filedo'; ToolName = 'agents'; Arguments = @{ action = 'read' } } }; cwd = $fakeRepo } | ConvertTo-Json -Depth 6 -Compress)
    $rAgyAllow = Invoke-HookInProcess $guardHook $agyAllowJson
    $pAgyAllow = if ($rAgyAllow.Out) { $rAgyAllow.Out | ConvertFrom-Json } else { $null }
    Assert-True 'Antigravity filedo agents read returns decision=allow JSON' ($rAgyAllow.Code -eq 0 -and $null -ne $pAgyAllow -and $pAgyAllow.decision -eq 'allow')

    $museDenyJson = (@{ tool_name = 'edit_file'; tool_input = @{ path = (Join-Path $fakeRepo 'src\app.ps1'); find = 'a'; replace = 'b' }; cwd = $fakeRepo } | ConvertTo-Json -Depth 6 -Compress)
    $rMuseDeny = Invoke-HookInProcess $guardHook $museDenyJson
    Assert-True 'Muse edit_file refused with exit 2' ($rMuseDeny.Code -eq 2 -and $rMuseDeny.Err -match 'msg-agy-01')
    $museCleanJson = (@{ tool_name = 'powershell'; tool_input = @{ command = 'filedo agents confirm --id msg-agy-01' }; cwd = $fakeRepo } | ConvertTo-Json -Depth 6 -Compress)
    $rMuseClean = Invoke-HookInProcess $guardHook $museCleanJson
    Assert-True 'Muse powershell clean-stop allowed' ($rMuseClean.Code -eq 0 -and -not $rMuseClean.Err)

    # 14. AGENT-MESSAGES 0.2: via field, session-host dedup, external enforcement, exchanges/ ignored
    # 14a. via="hook" emission on info guard & Stop hook; confirmed omits via by default
    $viaEmitStore = New-MsgStore 'via-emit'
    $veInfoId = 'msg-ve-info'
    $veStopId = 'msg-ve-stop'
    Add-MsgFile -StoreRoot $viaEmitStore -FileName "$(StampUtc $now)_info_agent_agent-beta_$veInfoId.json" -Body (
        New-MsgBody -Id $veInfoId -Kind 'info' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Info via test.'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $viaEmitStore
    $rVeInfo = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $veInfoAck = [IO.File]::ReadAllText((Join-Path (Join-Path $viaEmitStore 'acks') "${veInfoId}_agent-beta_delivered.json")) | ConvertFrom-Json
    Assert-True '14a: guard info delivery emits via="hook"' ($rVeInfo.Code -eq 0 -and $veInfoAck.via -ceq 'hook') "via=$($veInfoAck.via)"

    Add-MsgFile -StoreRoot $viaEmitStore -FileName "$(StampUtc $now)_attention_agent_agent-beta_$veStopId.json" -Body (
        New-MsgBody -Id $veStopId -Kind 'attention' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Stop hook via test.'
    ) | Out-Null
    $rVeStop = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    $veStopAck = [IO.File]::ReadAllText((Join-Path (Join-Path $viaEmitStore 'acks') "${veStopId}_agent-beta_delivered.json")) | ConvertFrom-Json
    Assert-True '14a: Stop hook delivery emits via="hook"' ($rVeStop.Code -eq 0 -and $veStopAck.via -ceq 'hook') "via=$($veStopAck.via)"

    [void](Write-SzaAgentMessageAck -AcksDir (Join-Path $viaEmitStore 'acks') -MsgId $veInfoId -ReceiverId 'agent-beta' -State 'confirmed')
    $veConfAck = [IO.File]::ReadAllText((Join-Path (Join-Path $viaEmitStore 'acks') "${veInfoId}_agent-beta_confirmed.json")) | ConvertFrom-Json
    Assert-True '14a: confirmed ack omits via by default' ($null -eq $veConfAck.PSObject.Properties['via'])

    # 14b. Get-SzaAgentMessageAckState exposes Via (session-host, hook, absent 0.1, unknown)
    $viaStateStore = New-MsgStore 'via-state'
    $vsAcks = Join-Path $viaStateStore 'acks'
    Add-AckFile -StoreRoot $viaStateStore -MsgId 'vs-host' -ReceiverId 'agent-beta' -State 'delivered' -Via 'session-host' | Out-Null
    Add-AckFile -StoreRoot $viaStateStore -MsgId 'vs-hook' -ReceiverId 'agent-beta' -State 'delivered' -Via 'hook' | Out-Null
    Add-AckFile -StoreRoot $viaStateStore -MsgId 'vs-none' -ReceiverId 'agent-beta' -State 'delivered' | Out-Null
    Add-AckFile -StoreRoot $viaStateStore -MsgId 'vs-unk' -ReceiverId 'agent-beta' -State 'delivered' -Via 'custom-future-channel' | Out-Null
    $stHost = Get-SzaAgentMessageAckState -AcksDir $vsAcks -MsgId 'vs-host' -ReceiverId 'agent-beta'
    $stHook = Get-SzaAgentMessageAckState -AcksDir $vsAcks -MsgId 'vs-hook' -ReceiverId 'agent-beta'
    $stNone = Get-SzaAgentMessageAckState -AcksDir $vsAcks -MsgId 'vs-none' -ReceiverId 'agent-beta'
    $stUnk = Get-SzaAgentMessageAckState -AcksDir $vsAcks -MsgId 'vs-unk' -ReceiverId 'agent-beta'
    Assert-True '14b: Get-SzaAgentMessageAckState exposes Via values' (
        $stHost.Delivered -and $stHost.Via -ceq 'session-host' -and
        $stHook.Delivered -and $stHook.Via -ceq 'hook' -and
        $stNone.Delivered -and $stNone.Via -ceq '' -and
        $stUnk.Delivered -and $stUnk.Via -ceq 'custom-future-channel'
    ) "host=$($stHost.Via) hook=$($stHook.Via) none=$($stNone.Via) unk=$($stUnk.Via)"

    # 14c. Zero duplicate delivery/refusal when via="session-host" ack exists (info, attention, stop, pause)
    $shStore = New-MsgStore 'session-host-dedup'
    $shOrigAt = @{}
    foreach ($shKind in @('info', 'attention', 'stop', 'pause')) {
        $shId = "msg-sh-$shKind"
        $shBody = if ($shKind -ceq 'pause') {
            New-MsgBody -Id $shId -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -Text "Hosted $shKind." -At (IsoUtc $now.AddMinutes(-1)) -ExpiresAt (IsoUtc $now.AddMinutes(30))
        }
        else {
            New-MsgBody -Id $shId -Kind $shKind -TargetType 'agent' -TargetValue 'agent-beta' -Text "Hosted $shKind."
        }
        Add-MsgFile -StoreRoot $shStore -FileName "$(StampUtc $now)_${shKind}_agent_agent-beta_$shId.json" -Body $shBody | Out-Null
        $shAckPath = Add-AckFile -StoreRoot $shStore -MsgId $shId -ReceiverId 'agent-beta' -State 'delivered' -Via 'session-host'
        $shOrigAt[$shId] = ([IO.File]::ReadAllText($shAckPath) | ConvertFrom-Json).at
    }
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $shStore
    $rShGuard = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $rShStop = Invoke-HookInProcess $stopHook (@{ cwd = $fakeRepo } | ConvertTo-Json -Compress)
    Assert-True '14c: session-host ack suppresses guard delivery/refusal for all 4 kinds' ($rShGuard.Code -eq 0 -and -not $rShGuard.Out -and -not $rShGuard.Err) "code=$($rShGuard.Code) out=$($rShGuard.Out) err=$($rShGuard.Err)"
    Assert-True '14c: session-host ack suppresses Stop hook for all 4 kinds' ($rShStop.Code -eq 0 -and -not $rShStop.Out) "out=$($rShStop.Out)"
    $shAcksIntact = $true
    foreach ($shKind in @('info', 'attention', 'stop', 'pause')) {
        $shId = "msg-sh-$shKind"
        $p = Join-Path (Join-Path $shStore 'acks') "${shId}_agent-beta_delivered.json"
        $o = [IO.File]::ReadAllText($p) | ConvertFrom-Json
        if ($o.via -cne 'session-host' -or $o.at -cne $shOrigAt[$shId]) { $shAcksIntact = $false }
    }
    Assert-True '14c: existing session-host acks retain via and original timestamp' $shAcksIntact

    # 14d. External session enforcement unchanged (absent, hook, mcp-note, read, unknown; mixed project receivers)
    $extStopStore = New-MsgStore 'ext-stop'
    $extStopId = 'msg-ext-stop'
    Add-MsgFile -StoreRoot $extStopStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_$extStopId.json" -Body (
        New-MsgBody -Id $extStopId -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Stop external.'
    ) | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $extStopStore
    $rExt1 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $rExt2 = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $extAckObj = [IO.File]::ReadAllText((Join-Path (Join-Path $extStopStore 'acks') "${extStopId}_agent-beta_delivered.json")) | ConvertFrom-Json
    Assert-True '14d: external stop refuses both before and after via="hook" ack' ($rExt1.Code -eq 2 -and $rExt2.Code -eq 2 -and $extAckObj.via -ceq 'hook')

    foreach ($v in @('mcp-note', 'read', '', 'future-chan')) {
        $vLabel = if ($v) { $v } else { 'absent' }
        $vStore = New-MsgStore "ext-via-$vLabel"
        $vId = "msg-ev-$vLabel"
        Add-MsgFile -StoreRoot $vStore -FileName "$(StampUtc $now)_stop_agent_agent-beta_$vId.json" -Body (
            New-MsgBody -Id $vId -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' -Text "Stop with via=$vLabel."
        ) | Out-Null
        Add-AckFile -StoreRoot $vStore -MsgId $vId -ReceiverId 'agent-beta' -State 'delivered' -Via $v | Out-Null
        Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $vStore
        $rV = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
        Assert-True "14d: stop with via=$vLabel still refuses" ($rV.Code -eq 2) "code=$($rV.Code)"
    }

    $extPauseStore = New-MsgStore 'ext-pause'
    $extPauseId = 'msg-ext-pause'
    Add-MsgFile -StoreRoot $extPauseStore -FileName "$(StampUtc $now)_pause_agent_agent-beta_$extPauseId.json" -Body (
        New-MsgBody -Id $extPauseId -Kind 'pause' -TargetType 'agent' -TargetValue 'agent-beta' -Text 'Pause ext.' -At (IsoUtc $now.AddMinutes(-1)) -ExpiresAt (IsoUtc $now.AddMinutes(30))
    ) | Out-Null
    Add-AckFile -StoreRoot $extPauseStore -MsgId $extPauseId -ReceiverId 'agent-beta' -State 'delivered' -Via 'hook' | Out-Null
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $extPauseStore
    $rExtPause = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True '14d: active pause with via="hook" still refuses' ($rExtPause.Code -eq 2) "code=$($rExtPause.Code)"

    $mixStore = New-MsgStore 'mix-proj'
    $mixId = 'msg-mix-stop'
    Add-MsgFile -StoreRoot $mixStore -FileName "$(StampUtc $now)_stop_project_demo-proj_$mixId.json" -Body (
        New-MsgBody -Id $mixId -Kind 'stop' -TargetType 'project' -TargetValue 'demo-proj' -Text 'Project stop.'
    ) | Out-Null
    Add-AckFile -StoreRoot $mixStore -MsgId $mixId -ReceiverId 'agent-hosted' -State 'delivered' -Via 'session-host' | Out-Null
    Set-CallerEnv -AgentId 'agent-hosted' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $mixStore
    $rMixHosted = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Set-CallerEnv -AgentId 'agent-ext' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $mixStore
    $rMixExt = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    $mixExtAck = [IO.File]::ReadAllText((Join-Path (Join-Path $mixStore 'acks') "${mixId}_agent-ext_delivered.json")) | ConvertFrom-Json
    Assert-True '14d: mixed project stop skips hosted and refuses external with via="hook"' (
        $rMixHosted.Code -eq 0 -and -not $rMixHosted.Out -and -not $rMixHosted.Err -and
        $rMixExt.Code -eq 2 -and $mixExtAck.via -ceq 'hook'
    ) "hosted=$($rMixHosted.Code) ext=$($rMixExt.Code) via=$($mixExtAck.via)"

    # 14e. Reserved <messagesDir>/exchanges/ directory is ignored
    $exchStore = New-MsgStore 'exchanges'
    $exchDir = Join-Path $exchStore 'exchanges'
    [void][IO.Directory]::CreateDirectory($exchDir)
    Write-Utf8NoBom -Path (Join-Path $exchDir "$(StampUtc $now)_stop_agent_agent-beta_msg-exch-01.json") (
        New-MsgBody -Id 'msg-exch-01' -Kind 'stop' -TargetType 'agent' -TargetValue 'agent-beta' | ConvertTo-Json -Depth 6 -Compress
    )
    Write-Utf8NoBom -Path (Join-Path $exchDir 'corrupt-exchange.json') '{not-json'
    Set-CallerEnv -AgentId 'agent-beta' -Project 'demo-proj' -Ticket 'DEMO-0001' -StoreDir $exchStore
    $cfgExch = Get-SzaAgentMessagesConfig
    $callerExch = Get-SzaAgentMessagesCallerContext -Payload $null -Config $cfgExch
    $actExch = Get-SzaAgentActiveMessages -Caller $callerExch -Config $cfgExch -NowUtc $now
    $rExch = Invoke-HookInProcess $guardHook (Claude-Payload 'Edit' @{ file_path = (Join-Path $fakeRepo 'src\app.ps1'); old_string = 'a'; new_string = 'b' } $fakeRepo)
    Assert-True '14e: reserved exchanges/ directory ignored' ($actExch.Status -eq 'ok' -and $actExch.BodyReads -eq 0 -and $actExch.Messages.Count -eq 0 -and $rExch.Code -eq 0 -and -not $rExch.Out -and -not $rExch.Err)
}
finally {
    foreach ($n in $envNames) {
        [Environment]::SetEnvironmentVariable($n, $savedEnv[$n])
    }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "agent-messages-hook: $($script:run - $script:failed)/$($script:run) passed"
exit ($(if ($script:failed -gt 0) { 1 } else { 0 }))
