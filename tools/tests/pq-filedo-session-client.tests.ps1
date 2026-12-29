#requires -Version 7.0
<#
.SYNOPSIS
    Fast direct-call suite for TASK-FLOW 0.97 sessionHost registry validation, pass-arg forwarding,
    pass.message event registration, and the portable FileDO session client helper.

.DESCRIPTION
    Uses a throwaway scratch folder and a fake .ps1 filedo stub (no real filedo host, no network,
    no real registry). Cases:

      1. Test-PqRegistry and Read-PqRegistry accept valid sessionHost (minimal with graceSeconds
         default 60 in loaded copy while leaving raw document unmutated; full with graceSeconds
         and filedoPath), halt: 'sessionInterrupt', and legacy agent records without sessionHost.
      2. Test-PqRegistry refuses invalid sessionHost values with AgentSessionHostInvalid and
         invalid halt values with AgentHaltInvalid.
      3. Get-PqAgentPassArgs and Get-PqClaudePassArgs pass optional sessionHost through -AgentJson
         while preserving exact legacy output when absent.
      4. Get-PqEventNames includes pass.message, unique and ordinally sorted, and Test-PqEventName
         returns true for pass.message.
      5. Test-SzaFileDoSessionHostReady returns expected { ok, exe, reason } for exe-missing,
         disabled (FILEDO_CLI_DISABLE=1), too-old, host-disabled (settings & stub refusal),
         unknown-profile, host-refused, and ready.
      6. All 7 client wrappers (Start, List, Status, Output, Message, Interrupt, Stop) and
         slot-full handling pass exact CLI arguments and parse JSON responses against a stateful
         fake filedo stub.
      7. Start-SzaFileDoSession redacts -Env secret values and sk-... tokens from error/reason.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$harness = Join-Path (Split-Path $PSScriptRoot -Parent) 'harness'
$pqLib = Join-Path $harness 'portfolio/lib'

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-filedo-session-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)

$savedDisable = $env:FILEDO_CLI_DISABLE
$savedExe = $env:FILEDO_CLI_EXE
$savedStateDir = $env:FILEDO_STATE_DIR
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$env:SZA_PORTFOLIO_ROOT = $scratch

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

function Write-FakeFileDoStub {
    param([Parameter(Mandatory)][string]$Path, [string]$StateFile)
    $code = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$mode = if ($env:FAKE_FILEDO_MODE) { $env:FAKE_FILEDO_MODE } else { 'ready' }
$statePath = $env:FAKE_FILEDO_STATE
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 10)
    exit $code
}
if ($statePath) {
    $line = (@{ args = @($Rest) } | ConvertTo-Json -Compress -Depth 5) + "`n"
    [IO.File]::AppendAllText($statePath, $line, [Text.UTF8Encoding]::new($false))
}
if ($Rest.Count -ge 1 -and $Rest[0] -ceq 'commands') {
    if ($mode -ceq 'too-old') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'core'; operations = @([ordered]@{ name = 'list'; options = @('--json') }) }) }) 0
    }
    if ($mode -ceq 'probe-fail') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 2; error = 'boom' }) 2
    }
    Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session start'; options = @('--profile', '--json') }, [ordered]@{ name = 'session list'; options = @('--json') }) }) }) 0
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'list') {
        if ($mode -ceq 'host-disabled') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = 'disabled'; message = 'session host disabled' }) 10
        }
        if ($mode -ceq 'host-refused') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 12; reason = 'permission'; message = 'pipe denied' }) 12
        }
        if ($mode -ceq 'list-disabled-data') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ enabled = $false; hostRunning = $false; sessions = @() } }) 0
        }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ hostRunning = $true; hostPid = 4242; sessions = @([ordered]@{ id = 'sess-1'; state = 'working'; profile = 'codex-pq' }) } }) 0
    }
    if ($sub -ceq 'start') {
        if ($mode -ceq 'slot-full') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; summary = 'slot codex is full'; data = [ordered]@{ status = 'slot-full'; slotFull = [ordered]@{ fullSlots = @([ordered]@{ name = 'codex'; limit = 1; used = 1 }) } } }) 0
        }
        if ($mode -ceq 'secret-error') {
            $leaked = ''
            for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
                if ($Rest[$i] -ceq '--env') { $leaked = ($Rest[$i + 1] -split '=', 2)[1]; break }
            }
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; verdict = 'Refused'; exitCode = 10; reason = "bad-$leaked"; message = "failed with $leaked and sk-abc1234567890" }) 10
        }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ status = 'started'; session = [ordered]@{ id = 'sess-9'; state = 'working'; profile = 'codex-pq'; logPath = 'C:\logs\sess-9.log' } } }) 0
    }
    if ($sub -ceq 'status') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $Rest[2]; state = 'waiting_input' }; providerSessionId = 'thr-77'; messages = @([ordered]@{ text = 'hello' }) } }) 0
    }
    if ($sub -ceq 'output') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $Rest[2]; data = "chunk`n"; offset = 12; nextOffset = 18; totalSize = 18; eof = $true; done = $false; state = 'working'; logPath = 'C:\logs\sess-9.log' } }) 0
    }
    if ($sub -ceq 'message') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $Rest[2]; state = 'working'; record = [ordered]@{ deliveryMode = 'steer'; sender = 'owner'; senderRole = 'owner' } } }) 0
    }
    if ($sub -ceq 'interrupt') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ id = $Rest[2]; supported = $true; state = 'waiting_input' } }) 0
    }
    if ($sub -ceq 'stop') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ session = [ordered]@{ id = $Rest[2]; state = 'ended'; exitCode = 0 } } }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected args: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, [Text.UTF8Encoding]::new($false))
}

$savedMode = $env:FAKE_FILEDO_MODE
$savedState = $env:FAKE_FILEDO_STATE

try {
    Case 'registry accepts valid sessionHost (minimal with graceSeconds default, full), sessionInterrupt, and legacy records'
    $regPath = Join-Path $scratch 'repos.json'
    $regDoc = [ordered]@{
        schemaVersion = '1.0'
        repos         = @()
        agents        = @(
            [ordered]@{
                name        = 'codex'
                command     = 'codex'
                model       = 'gpt-6.2-sol'
                effort      = 'high'
                halt        = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $true; profile = 'codex-pq' }
            }
            [ordered]@{
                name        = 'gemini'
                command     = 'agy'
                model       = 'gemini-4-neon-high'
                effort      = 'high'
                halt        = 'none'
                sessionHost = [ordered]@{ enabled = $false; profile = 'gemini-pq'; graceSeconds = 120; filedoPath = 'C:\tools\filedo.exe' }
            }
            [ordered]@{
                name              = 'claude'
                command           = 'claude'
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                halt              = 'none'
            }
        )
        agentOrder    = @('codex', 'gemini', 'claude')
    }
    [IO.File]::WriteAllText($regPath, ($regDoc | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    $loaded = Read-PqRegistry -Path $regPath
    Check $loaded.ok "registry failed validation: $(@($loaded.errors | ForEach-Object { $_.name + '@' + $_.where + ':' + $_.message }) -join '; ')"
    $codexLoaded = @($loaded.registry.agents | Where-Object { $_.name -ceq 'codex' })[0]
    $codexRaw = @($loaded.document.agents | Where-Object { $_.name -ceq 'codex' })[0]
    Check ($codexLoaded.sessionHost.graceSeconds -eq 60) "expected default graceSeconds 60 in loaded copy, got $($codexLoaded.sessionHost.graceSeconds)"
    Check (-not (Test-PqHasKey $codexRaw.sessionHost 'graceSeconds')) 'Read-PqRegistry mutated raw document sessionHost'
    $geminiLoaded = @($loaded.registry.agents | Where-Object { $_.name -ceq 'gemini' })[0]
    Check ($geminiLoaded.sessionHost.graceSeconds -eq 120 -and $geminiLoaded.sessionHost.filedoPath -ceq 'C:\tools\filedo.exe') 'explicit sessionHost fields changed'
    $claudeLoaded = @($loaded.registry.agents | Where-Object { $_.name -ceq 'claude' })[0]
    Check (-not (Test-PqHasKey $claudeLoaded 'sessionHost')) 'legacy claude record gained sessionHost'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'registry refuses invalid sessionHost and invalid halt values'
    $badCases = @(
        @{ label = 'non-object'; sh = 'yes'; where = 'agents[0].sessionHost' }
        @{ label = 'missing enabled'; sh = [ordered]@{ profile = 'p' }; where = 'agents[0].sessionHost.enabled' }
        @{ label = 'non-bool enabled'; sh = [ordered]@{ enabled = 'true'; profile = 'p' }; where = 'agents[0].sessionHost.enabled' }
        @{ label = 'missing profile'; sh = [ordered]@{ enabled = $true }; where = 'agents[0].sessionHost.profile' }
        @{ label = 'empty profile'; sh = [ordered]@{ enabled = $true; profile = '   ' }; where = 'agents[0].sessionHost.profile' }
        @{ label = 'grace 4'; sh = [ordered]@{ enabled = $true; profile = 'p'; graceSeconds = 4 }; where = 'agents[0].sessionHost.graceSeconds' }
        @{ label = 'grace 301'; sh = [ordered]@{ enabled = $true; profile = 'p'; graceSeconds = 301 }; where = 'agents[0].sessionHost.graceSeconds' }
        @{ label = 'grace string'; sh = [ordered]@{ enabled = $true; profile = 'p'; graceSeconds = '60' }; where = 'agents[0].sessionHost.graceSeconds' }
        @{ label = 'grace bool'; sh = [ordered]@{ enabled = $true; profile = 'p'; graceSeconds = $true }; where = 'agents[0].sessionHost.graceSeconds' }
        @{ label = 'empty filedoPath'; sh = [ordered]@{ enabled = $true; profile = 'p'; filedoPath = '' }; where = 'agents[0].sessionHost.filedoPath' }
        @{ label = 'non-string filedoPath'; sh = [ordered]@{ enabled = $true; profile = 'p'; filedoPath = 123 }; where = 'agents[0].sessionHost.filedoPath' }
    )
    foreach ($bc in $badCases) {
        $doc = [pscustomobject][ordered]@{
            schemaVersion = '1.0'
            repos         = @()
            agents        = @([pscustomobject][ordered]@{
                name        = 'codex'
                command     = 'codex'
                model       = 'gpt-6.2-sol'
                effort      = 'high'
                sessionHost = $bc.sh
            })
        }
        $chk = Test-PqRegistry -Registry $doc
        $hit = @($chk.errors | Where-Object { $_.name -ceq 'AgentSessionHostInvalid' -and $_.where -ceq $bc.where })
        Check (-not $chk.ok -and $hit.Count -eq 1) "bad case '$($bc.label)' expected AgentSessionHostInvalid@$($bc.where), got: $(@($chk.errors | ForEach-Object { $_.name + '@' + $_.where }) -join ',')"
    }
    $badHalt = [pscustomobject][ordered]@{
        schemaVersion = '1.0'
        repos         = @()
        agents        = @([pscustomobject][ordered]@{ name = 'codex'; command = 'codex'; model = 'gpt-6.2-sol'; effort = 'high'; halt = 'sigterm' })
    }
    $chkHalt = Test-PqRegistry -Registry $badHalt
    Check (-not $chkHalt.ok -and (@($chkHalt.errors | Where-Object { $_.name -ceq 'AgentHaltInvalid' }).Count -eq 1)) 'invalid halt must emit AgentHaltInvalid'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqAgentPassArgs and Get-PqClaudePassArgs forward sessionHost while keeping legacy outputs unchanged'
    $codexBase = [pscustomobject][ordered]@{ name = 'codex'; command = 'codex'; argsTemplate = @('exec', '{prompt}'); model = 'gpt-6.2-sol'; effort = 'high' }
    $pickNoSh = @{ agent = 'codex'; record = $codexBase; route = $null; score = 50; template = $null }
    $argsNoSh = @(Get-PqAgentPassArgs $pickNoSh 'Approved')
    $jsonNoSh = ConvertFrom-Json -InputObject $argsNoSh[$argsNoSh.IndexOf('-AgentJson') + 1]
    Check (-not (Test-PqHasKey $jsonNoSh 'sessionHost')) 'legacy non-Claude -AgentJson unexpectedly contained sessionHost'

    $shObj = [pscustomobject][ordered]@{ enabled = $true; profile = 'codex-pq'; graceSeconds = 45 }
    $codexSh = [pscustomobject][ordered]@{ name = 'codex'; command = 'codex'; argsTemplate = @('exec', '{prompt}'); model = 'gpt-6.2-sol'; effort = 'high'; sessionHost = $shObj }
    $pickSh = @{ agent = 'codex'; record = $codexSh; route = $null; score = 50; template = $null }
    $argsSh = @(Get-PqAgentPassArgs $pickSh 'Approved')
    $jsonSh = ConvertFrom-Json -InputObject $argsSh[$argsSh.IndexOf('-AgentJson') + 1]
    Check ($jsonSh.sessionHost.enabled -eq $true -and $jsonSh.sessionHost.profile -ceq 'codex-pq' -and $jsonSh.sessionHost.graceSeconds -eq 45) 'non-Claude -AgentJson missing sessionHost fields'

    $claudeNoSh = [pscustomobject][ordered]@{ name = 'claude'; command = 'claude'; modelByComplexity = [pscustomobject][ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' } }
    $cPickBare = @{ agent = 'claude'; record = $claudeNoSh; route = $null; score = 50; template = $null }
    Check (@(Get-PqClaudePassArgs $cPickBare).Count -eq 0) 'legacy claude bare pick must stay empty'
    $cPickRoute = @{ agent = 'claude'; record = $claudeNoSh; route = @{ ok = $true; max = 100; model = 'opus'; effort = 'high'; parallel = '' }; score = 90; template = $null }
    Check (@(Get-PqClaudePassArgs $cPickRoute 'Implemented').Count -eq 0) 'legacy claude Implemented audit must stay empty'

    $claudeSh = [pscustomobject][ordered]@{ name = 'claude'; command = 'claude'; modelByComplexity = [pscustomobject][ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }; sessionHost = $shObj }
    $cPickShBare = @{ agent = 'claude'; record = $claudeSh; route = $null; score = 50; template = $null }
    $cArgsBare = @(Get-PqClaudePassArgs $cPickShBare)
    Check ($cArgsBare -contains '-AgentJson') 'claude bare pick with sessionHost must emit -AgentJson'
    $cJsonBare = ConvertFrom-Json -InputObject $cArgsBare[$cArgsBare.IndexOf('-AgentJson') + 1]
    Check ($cJsonBare.sessionHost.profile -ceq 'codex-pq') 'claude bare -AgentJson missing sessionHost'

    $cPickShAudit = @{ agent = 'claude'; record = $claudeSh; route = @{ ok = $true; max = 100; model = 'opus'; effort = 'high'; parallel = '' }; score = 90; template = $null }
    $cArgsAudit = @(Get-PqClaudePassArgs $cPickShAudit 'Implemented')
    Check ($cArgsAudit -contains '-AgentJson' -and $cArgsAudit -notcontains '-Model') 'claude audit with sessionHost must emit -AgentJson without overriding shape model'

    $cArgsRoute = @(Get-PqClaudePassArgs $cPickShAudit 'Approved')
    $cJsonRoute = ConvertFrom-Json -InputObject $cArgsRoute[$cArgsRoute.IndexOf('-AgentJson') + 1]
    Check ($cJsonRoute.effort -ceq 'high' -and $cJsonRoute.sessionHost.enabled -eq $true -and $cArgsRoute -contains 'opus') 'claude routed pick with sessionHost lost effort/model/sessionHost'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Get-PqEventNames includes pass.message, unique and ordinally sorted'
    $evNames = @(Get-PqEventNames)
    $distinct = @($evNames | Sort-Object -Unique -CaseSensitive)
    $sorted = [string[]]$evNames.Clone()
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    Check ($evNames -ccontains 'pass.message') 'pass.message missing from Get-PqEventNames'
    Check ($distinct.Count -eq $evNames.Count) 'Get-PqEventNames has duplicates'
    Check (($sorted -join ',') -ceq ($evNames -join ',')) 'Get-PqEventNames is not ordinally sorted'
    Check (Test-PqEventName 'pass.message') 'Test-PqEventName pass.message returned false'
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Test-SzaFileDoSessionHostReady reports expected fallback reasons and ready state'
    $stub = Join-Path $scratch 'fake-filedo.ps1'
    $callsFile = Join-Path $scratch 'calls.jsonl'
    Write-FakeFileDoStub -Path $stub -StateFile $callsFile
    $env:FILEDO_STATE_DIR = Join-Path $scratch 'empty-state'
    $env:FILEDO_CLI_DISABLE = ''
    $env:FILEDO_CLI_EXE = ''

    $missing = Test-SzaFileDoSessionHostReady -FileDoPath (Join-Path $scratch 'nope.exe')
    Check (-not $missing.ok -and $missing.reason -ceq 'exe-missing') "expected exe-missing, got $($missing | ConvertTo-Json -Compress)"

    $env:FILEDO_CLI_DISABLE = '1'
    $disabled = Test-SzaFileDoSessionHostReady
    Check (-not $disabled.ok -and $disabled.reason -ceq 'disabled') "expected disabled, got $($disabled | ConvertTo-Json -Compress)"
    $env:FILEDO_CLI_DISABLE = ''

    $env:FAKE_FILEDO_MODE = 'too-old'
    $tooOld = Test-SzaFileDoSessionHostReady -FileDoPath $stub
    Check (-not $tooOld.ok -and $tooOld.reason -ceq 'too-old') "expected too-old, got $($tooOld | ConvertTo-Json -Compress)"

    $env:FAKE_FILEDO_MODE = 'ready'
    $stateDir = Join-Path $scratch 'state-cfg'
    $null = [IO.Directory]::CreateDirectory($stateDir)
    $cfgPath = Join-Path $stateDir 'cli-settings.json'
    [IO.File]::WriteAllText($cfgPath, '{"sessions":{"enabled":false,"profiles":{"codex-pq":{}}}}', [Text.UTF8Encoding]::new($false))
    $cfgOff = Test-SzaFileDoSessionHostReady -FileDoPath $stub -SettingsPath $cfgPath
    Check (-not $cfgOff.ok -and $cfgOff.reason -ceq 'host-disabled') "expected host-disabled from settings, got $($cfgOff | ConvertTo-Json -Compress)"

    [IO.File]::WriteAllText($cfgPath, '{"sessions":{"enabled":true,"profiles":{"other":{}}}}', [Text.UTF8Encoding]::new($false))
    $unknownProf = Test-SzaFileDoSessionHostReady -FileDoPath $stub -Profile 'codex-pq' -SettingsPath $cfgPath
    Check (-not $unknownProf.ok -and $unknownProf.reason -ceq 'unknown-profile') "expected unknown-profile, got $($unknownProf | ConvertTo-Json -Compress)"

    [IO.File]::WriteAllText($cfgPath, '{"sessions":{"enabled":true,"profiles":{"codex-pq":{}}}}', [Text.UTF8Encoding]::new($false))
    $env:FAKE_FILEDO_MODE = 'host-disabled'
    $stubOff = Test-SzaFileDoSessionHostReady -FileDoPath $stub -Profile 'codex-pq' -SettingsPath $cfgPath
    Check (-not $stubOff.ok -and $stubOff.reason -ceq 'host-disabled') "expected host-disabled from stub, got $($stubOff | ConvertTo-Json -Compress)"

    $env:FAKE_FILEDO_MODE = 'host-refused'
    $refused = Test-SzaFileDoSessionHostReady -FileDoPath $stub -Profile 'codex-pq' -SettingsPath $cfgPath
    Check (-not $refused.ok -and $refused.reason -ceq 'permission') "expected permission refusal, got $($refused | ConvertTo-Json -Compress)"

    $env:FAKE_FILEDO_MODE = 'ready'
    $ready = Test-SzaFileDoSessionHostReady -FileDoPath $stub -Profile 'codex-pq' -SettingsPath $cfgPath
    Check ($ready.ok -and $ready.hostRunning -and $ready.reason -ceq '') "expected ready ok=true, got $($ready | ConvertTo-Json -Compress)"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'all 7 session client wrappers and slot-full invoke expected CLI args and parse responses'
    if (Test-Path -LiteralPath $callsFile) { Remove-Item -LiteralPath $callsFile -Force }
    $env:FAKE_FILEDO_STATE = $callsFile
    $env:FAKE_FILEDO_MODE = 'ready'

    $sStart = Start-SzaFileDoSession -Profile 'codex-pq' -Cwd $scratch -Prompt 'do work' -Title 'CANONR-1441 test' -Model 'gpt-6.2-sol' -Env ([ordered]@{ MY_KEY = 'val1' }) -Slots @('codex') -Wait '5s' -Sender 'pq-w1' -FileDoPath $stub
    Check ($sStart.ok -and $sStart.status -ceq 'started' -and $sStart.session.id -ceq 'sess-9') "Start failed: $($sStart | ConvertTo-Json -Compress)"

    $sList = Get-SzaFileDoSessions -All -FileDoPath $stub
    Check ($sList.ok -and $sList.hostRunning -and $sList.sessions.Count -eq 1 -and $sList.sessions[0].id -ceq 'sess-1') "List failed: $($sList | ConvertTo-Json -Compress)"

    $sStat = Get-SzaFileDoSessionStatus -SessionId 'sess-9' -FileDoPath $stub
    Check ($sStat.ok -and $sStat.session.state -ceq 'waiting_input' -and $sStat.providerSessionId -ceq 'thr-77') "Status failed: $($sStat | ConvertTo-Json -Compress)"

    $sOut = Get-SzaFileDoSessionOutput -SessionId 'sess-9' -Offset 12 -MaxBytes 4096 -Follow '2s' -FileDoPath $stub
    Check ($sOut.ok -and $sOut.text -ceq "chunk`n" -and $sOut.nextOffset -eq 18 -and $sOut.eof) "Output failed: $($sOut | ConvertTo-Json -Compress)"

    $sMsg = Send-SzaFileDoSessionMessage -SessionId 'sess-9' -Text 'wrap up' -Sender 'owner' -FileDoPath $stub
    Check ($sMsg.ok -and $sMsg.record.deliveryMode -ceq 'steer') "Message failed: $($sMsg | ConvertTo-Json -Compress)"

    $sInt = Invoke-SzaFileDoSessionInterrupt -SessionId 'sess-9' -FileDoPath $stub
    Check ($sInt.ok -and $sInt.supported -and $sInt.state -ceq 'waiting_input') "Interrupt failed: $($sInt | ConvertTo-Json -Compress)"

    $sStop = Stop-SzaFileDoSession -SessionId 'sess-9' -Grace '5s' -FileDoPath $stub
    Check ($sStop.ok -and $sStop.session.state -ceq 'ended' -and $sStop.session.exitCode -eq 0) "Stop failed: $($sStop | ConvertTo-Json -Compress)"

    $env:FAKE_FILEDO_MODE = 'slot-full'
    $sFull = Start-SzaFileDoSession -Profile 'codex-pq' -FileDoPath $stub
    Check (-not $sFull.ok -and $sFull.status -ceq 'slot-full' -and $sFull.reason -ceq 'slot-full' -and $null -ne $sFull.slotFull) "slot-full failed: $($sFull | ConvertTo-Json -Compress)"

    $recorded = @(Get-Content -LiteralPath $callsFile | ForEach-Object { ConvertFrom-Json -InputObject $_ })
    Check ($recorded.Count -eq 8) "expected 8 stub calls, got $($recorded.Count)"
    $startArgs = @($recorded[0].args)
    Check (($startArgs -join '|') -ceq "session|start|--profile|codex-pq|--cwd|$scratch|--prompt|do work|--title|CANONR-1441 test|--model|gpt-6.2-sol|--env|MY_KEY=val1|--slot|codex|--wait|5s|--sender|pq-w1|--json") "unexpected start args: $($startArgs -join '|')"
    Check ((@($recorded[1].args) -join '|') -ceq 'session|list|--all|--json') "unexpected list args"
    Check ((@($recorded[2].args) -join '|') -ceq 'session|status|sess-9|--json') "unexpected status args"
    Check ((@($recorded[3].args) -join '|') -ceq 'session|output|sess-9|--offset|12|--max-bytes|4096|--follow|2s|--json') "unexpected output args"
    Check ((@($recorded[4].args) -join '|') -ceq 'session|message|sess-9|--text|wrap up|--sender|owner|--json') "unexpected message args"
    Check ((@($recorded[5].args) -join '|') -ceq 'session|interrupt|sess-9|--json') "unexpected interrupt args"
    Check ((@($recorded[6].args) -join '|') -ceq 'session|stop|sess-9|--grace|5s|--json') "unexpected stop args"
    Write-Host ' PASS' -ForegroundColor Green

    Case 'Start-SzaFileDoSession redacts secret env values and sk- tokens from error and reason'
    $env:FAKE_FILEDO_MODE = 'secret-error'
    $secretVal = 'my-super-secret-value-999'
    $secRes = Start-SzaFileDoSession -Profile 'codex-pq' -Env ([ordered]@{ API_KEY = $secretVal }) -FileDoPath $stub
    Check (-not $secRes.ok) 'secret-error must return ok=false'
    Check ($secRes.error -notmatch [regex]::Escape($secretVal)) "secret env value leaked in error: $($secRes.error)"
    Check ($secRes.reason -notmatch [regex]::Escape($secretVal)) "secret env value leaked in reason: $($secRes.reason)"
    Check ($secRes.error -notmatch 'sk-abc1234567890') "sk token leaked in error: $($secRes.error)"
    Check ($secRes.error -match '\*\*\*' -and $secRes.reason -match '\*\*\*') "expected redaction markers in error/reason: $($secRes.error) / $($secRes.reason)"
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:FILEDO_CLI_DISABLE = $savedDisable
    $env:FILEDO_CLI_EXE = $savedExe
    $env:FILEDO_STATE_DIR = $savedStateDir
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:FAKE_FILEDO_MODE = $savedMode
    $env:FAKE_FILEDO_STATE = $savedState
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
