#requires -Version 7.0
<#
.SYNOPSIS
    Fast direct-call suite for CANONR-1452 (TASK-FLOW 0.98 section 73, EVENTS.md section 34):
    sessionHost.reason and resources.minFreeMemoryMb registry validation, FileDO resources client,
    memory-floor refusal handling, and fail-closed worker memory-floor wait gate.

.DESCRIPTION
    Uses a throwaway scratch folder and a fake .ps1 filedo stub (no real filedo host, no network,
    no real registry). Cases:

      1. Test-PqRegistry and Read-PqRegistry validate sessionHost.reason (direct-only without profile,
         profile+reason, required profile when enabled:true or reason absent, invalid reason/profile)
         and resources.minFreeMemoryMb (default 0 in loaded copy without mutating raw document, valid
         0 and positive ints, invalid values -> ResourceCapInvalid).
      2. Test-SzaFileDoSessionResourcesSupported (supported, too-old, disabled, exe-missing) and
         Get-SzaFileDoSessionResources (MB/Mb parsing, CPU/slots/devices/leases, unreadable unknown,
         missing/malformed memory failing closed to unknown, command failure failing closed).
      3. Start-SzaFileDoSession and Start-SzaSessionHostPass handle memory-floor refusals for both
         below-floor numbers and unknown memory, preserving numbers/unknown and redacting secrets.
      4. Get-PqMemoryFloorHold, Format-PqMemoryFloorHold, and Send-PqMemoryFloorWait (effective floor
         max(registry, snapshot), boundary availableMb == floor, fail-closed on unknown, unsupported
         FileDO no-op, deduplication across jittered MB vs status/floor change vs recovery).
      5. Start-PqLoop integration with stubbed FileDO resources probes proving 0 pass launches under
         both low-memory and unknown-memory floor waits, deduplicated dispatch.skip (memoryFloor) +
         resource.wait (memory), and clean idle worker state.
#>
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$harness = Join-Path $repoRoot 'tools/harness'
$pqLib = Join-Path $harness 'portfolio/lib'
$batchDir = Join-Path $harness 'batch'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-filedo-res-' + [guid]::NewGuid().ToString('N'))
$portfolio = Join-Path $scratch 'portfolio'
$demoRepo = Join-Path $scratch 'demo-repo'
foreach ($d in @($portfolio, (Join-Path $portfolio 'run'), (Join-Path $portfolio 'log'), (Join-Path $demoRepo 'PLAN'), (Join-Path $demoRepo 'temp/spec-queue'))) {
    $null = [IO.Directory]::CreateDirectory($d)
}

$utf8 = [Text.UTF8Encoding]::new($false)
$savedDisable = $env:FILEDO_CLI_DISABLE
$savedExe = $env:FILEDO_CLI_EXE
$savedStateDir = $env:FILEDO_STATE_DIR
$savedMode = $env:FAKE_FILEDO_MODE
$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedProjectRoot = $env:SZA_PROJECT_ROOT
$env:SZA_PORTFOLIO_ROOT = $portfolio
$env:SZA_PROJECT_ROOT = $demoRepo

. (Join-Path $pqLib 'paths.ps1')
. (Join-Path $pqLib 'events.ps1')
. (Join-Path $pqLib 'registry.ps1')
. (Join-Path $pqLib 'queue-file.ps1')
. (Join-Path $pqLib 'picker.ps1')
. (Join-Path $pqLib 'rank.ps1')
. (Join-Path $pqLib 'ledger-watch.ps1')
. (Join-Path $pqLib 'xrepo.ps1')
. (Join-Path $pqLib 'loop.ps1')
. (Join-Path $pqLib 'agents.ps1')
. (Join-Path $pqLib 'stop.ps1')
. (Join-Path $pqLib 'occupancy.ps1')
. (Join-Path $pqLib 'resources.ps1')
. (Join-Path $pqLib 'waiting.ps1')
. (Join-Path $pqLib 'releases.ps1')
. (Join-Path $harness 'lib/filedo-session.ps1')
. (Join-Path $batchDir '_session-host-pass.ps1')

$script:case = 0
function Check([bool]$Cond, [string]$What) { if (-not $Cond) { throw "case $($script:case): $What" } }
function Case([string]$Name) { $script:case++; Write-Host "Case $($script:case): $Name..." -NoNewline }

function Write-FakeFileDoResourcesStub {
    param([Parameter(Mandatory)][string]$Path)
    $code = @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$mode = if ($env:FAKE_FILEDO_MODE) { $env:FAKE_FILEDO_MODE } else { 'res-ok' }
function Emit($obj, [int]$code = 0) {
    Write-Output ($obj | ConvertTo-Json -Compress -Depth 12)
    exit $code
}
if ($Rest.Count -ge 1 -and $Rest[0] -ceq 'commands') {
    if ($mode -ceq 'too-old') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session start'; options = @('--json') }, [ordered]@{ name = 'session list'; options = @('--json') }) }) }) 0
    }
    Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; families = @([ordered]@{ name = 'session'; operations = @([ordered]@{ name = 'session start'; options = @('--json') }, [ordered]@{ name = 'session list'; options = @('--json') }, [ordered]@{ name = 'session resources'; options = @('--json') }) }) }) 0
}
if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'session') {
    $sub = $Rest[1]
    if ($sub -ceq 'list') {
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ hostRunning = $true; hostPid = 4242; sessions = @() } }) 0
    }
    if ($sub -ceq 'resources') {
        if ($mode -ceq 'res-ok') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'done'; exitCode = 0
                data = [ordered]@{
                    hostRunning = $true; hostStatus = 'running'; hostPid = 4242
                    memory = [ordered]@{ status = 'ok'; availableMB = 8192; totalMB = 32768; minFreeMemoryMB = 2048 }
                    cpu = [ordered]@{ status = 'ok'; percent = 24.5; sampleMs = 250 }
                    slotsStatus = 'ok'
                    slots = @([ordered]@{ name = 'build'; limit = 3; used = 1; free = 2; holders = @() })
                    devicesStatus = 'ok'; leasesStatus = 'ok'; adbStatus = 'ok'
                    devices = @([ordered]@{ id = 'emulator-5554'; connected = $true; use = 'in-use' })
                }
            }) 0
        }
        if ($mode -ceq 'res-mem-unknown') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'done'; exitCode = 0
                data = [ordered]@{
                    hostRunning = $false; hostStatus = 'stopped'
                    memory = [ordered]@{ status = 'unknown'; minFreeMemoryMB = 4096; error = 'GlobalMemoryStatusEx failed' }
                    cpu = [ordered]@{ status = 'unknown'; error = 'pdh failed' }
                    slotsStatus = 'ok'; slots = @()
                    devicesStatus = 'unknown'; devicesError = 'adb missing'; leasesStatus = 'unknown'; adbStatus = 'unknown'; devices = @()
                }
            }) 0
        }
        if ($mode -ceq 'res-mem-missing') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'done'; exitCode = 0
                data = [ordered]@{
                    hostRunning = $true; hostStatus = 'running'
                    slotsStatus = 'ok'; slots = @()
                    devicesStatus = 'ok'; devices = @()
                }
            }) 0
        }
        if ($mode -ceq 'res-mem-bad-numbers') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'done'; exitCode = 0
                data = [ordered]@{
                    hostRunning = $true; hostStatus = 'running'
                    memory = [ordered]@{ status = 'ok'; availableMB = 50000; totalMB = 16000; minFreeMemoryMB = 1024 }
                    cpu = [ordered]@{ status = 'ok'; percent = 150.0 }
                    slotsStatus = 'ok'; slots = @()
                    devicesStatus = 'ok'; devices = @()
                }
            }) 0
        }
        if ($mode -ceq 'res-cmd-error') {
            Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 12; reason = 'ipc-error'; message = 'pipe broken' }) 12
        }
    }
    if ($sub -ceq 'start') {
        $secVal = ''
        for ($i = 0; $i -lt $Rest.Count - 1; $i++) {
            if ($Rest[$i] -ceq '--env' -and $Rest[$i + 1] -like 'API_KEY=*') { $secVal = ($Rest[$i + 1] -split '=', 2)[1] }
        }
        if ($mode -ceq 'start-mem-floor') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'refused'; verdict = 'Refused'; exitCode = 10; reason = 'memory-floor'
                message = "available physical memory 1024 MB of 16384 MB is below floor 4096 MB $secVal"
                data = [ordered]@{
                    memoryFloor = [ordered]@{
                        status = 'below-floor'; availableMB = 1024; totalMB = 16384; minFreeMemoryMB = 4096
                        reason = "available physical memory 1024 MB of 16384 MB is below floor 4096 MB $secVal"
                    }
                }
            }) 10
        }
        if ($mode -ceq 'start-mem-unknown') {
            Emit ([ordered]@{
                schemaVersion = 1; status = 'refused'; verdict = 'Refused'; exitCode = 10; reason = 'memory-floor'
                message = "cannot verify free memory floor (4096 MB): unreadable $secVal"
                data = [ordered]@{
                    memoryFloor = [ordered]@{
                        status = 'unknown'; minFreeMemoryMB = 4096
                        reason = "cannot verify free memory floor (4096 MB): unreadable $secVal"
                    }
                }
            }) 10
        }
        Emit ([ordered]@{ schemaVersion = 1; status = 'done'; exitCode = 0; data = [ordered]@{ status = 'started'; session = [ordered]@{ id = 'sess-1'; state = 'working'; profile = 'codex-pq' } } }) 0
    }
}
Emit ([ordered]@{ schemaVersion = 1; status = 'error'; exitCode = 10; message = "unexpected args: $($Rest -join ' ')" }) 10
'@
    [IO.File]::WriteAllText($Path, $code, $utf8)
}

try {
    # -----------------------------------------------------------------------------------------
    # Case 1: Registry validation & defaults for sessionHost.reason & resources.minFreeMemoryMb
    # -----------------------------------------------------------------------------------------
    Case 'registry validates sessionHost.reason and resources.minFreeMemoryMb without mutating raw document'
    $regPath = Join-Path $scratch 'repos.json'
    $regDoc = [ordered]@{
        schemaVersion = '1.0'
        resources     = [ordered]@{ build = 2; emulator = 1 }
        repos         = @()
        agents        = @(
            [ordered]@{
                name        = 'muse'
                command     = 'muse'
                model       = 'm1'
                effort      = 'high'
                sessionHost = [ordered]@{ enabled = $false; reason = 'wrapper script only; no structured adapter' }
            }
            [ordered]@{
                name        = 'gemini'
                command     = 'agy'
                model       = 'g1'
                effort      = 'high'
                sessionHost = [ordered]@{ enabled = $false; profile = 'gemini-pq'; reason = 'rolled back temporarily' }
            }
        )
    }
    [IO.File]::WriteAllText($regPath, ($regDoc | ConvertTo-Json -Depth 10), $utf8)
    $loaded = Read-PqRegistry -Path $regPath
    Check $loaded.ok "valid registry failed: $(@($loaded.errors | ForEach-Object { $_.name + '@' + $_.where + ':' + $_.message }) -join '; ')"
    Check ($loaded.registry.resources.minFreeMemoryMb -eq 0) "expected default minFreeMemoryMb 0, got $($loaded.registry.resources.minFreeMemoryMb)"
    Check (-not (Test-PqHasKey $loaded.document.resources 'minFreeMemoryMb')) 'Read-PqRegistry mutated raw document resources'

    # Absent resources block also defaults minFreeMemoryMb to 0
    $regNoRes = [pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @() }
    $regNoResLoaded = Get-PqRegistryWithDefaults $regNoRes
    Check ($regNoResLoaded.resources.minFreeMemoryMb -eq 0 -and -not (Test-PqHasKey $regNoRes 'resources')) 'absent resources default mismatch'

    # Explicit 0 and positive integer accepted
    $regPos = [pscustomobject][ordered]@{ schemaVersion = '1.0'; resources = [pscustomobject][ordered]@{ minFreeMemoryMb = 2048 }; repos = @() }
    Check (Test-PqRegistry -Registry $regPos).ok 'positive minFreeMemoryMb must pass'
    $regZero = [pscustomobject][ordered]@{ schemaVersion = '1.0'; resources = [pscustomobject][ordered]@{ minFreeMemoryMb = 0 }; repos = @() }
    Check (Test-PqRegistry -Registry $regZero).ok 'zero minFreeMemoryMb must pass'

    # Invalid resources.minFreeMemoryMb
    foreach ($badMem in @(-1, '1024', $true, 12.5)) {
        $d = [pscustomobject][ordered]@{ schemaVersion = '1.0'; resources = [pscustomobject][ordered]@{ minFreeMemoryMb = $badMem }; repos = @() }
        $chk = Test-PqRegistry -Registry $d
        $hit = @($chk.errors | Where-Object { $_.name -ceq 'ResourceCapInvalid' -and $_.where -ceq 'resources.minFreeMemoryMb' })
        Check (-not $chk.ok -and $hit.Count -eq 1) "bad minFreeMemoryMb '$badMem' expected ResourceCapInvalid"
    }

    # Invalid sessionHost reason/profile combinations
    $badShCases = @(
        @{ label = 'enabled true no profile with reason'; sh = [ordered]@{ enabled = $true; reason = 'why' }; where = 'agents[0].sessionHost.profile' }
        @{ label = 'enabled false no profile no reason'; sh = [ordered]@{ enabled = $false }; where = 'agents[0].sessionHost.profile' }
        @{ label = 'blank reason'; sh = [ordered]@{ enabled = $false; reason = '   ' }; where = 'agents[0].sessionHost.reason' }
        @{ label = 'non-string reason'; sh = [ordered]@{ enabled = $false; reason = 42 }; where = 'agents[0].sessionHost.reason' }
        @{ label = 'explicit empty profile with reason'; sh = [ordered]@{ enabled = $false; profile = ''; reason = 'direct only' }; where = 'agents[0].sessionHost.profile' }
    )
    foreach ($bc in $badShCases) {
        $d = [pscustomobject][ordered]@{
            schemaVersion = '1.0'; repos = @()
            agents = @([pscustomobject][ordered]@{ name = 'muse'; command = 'muse'; model = 'm1'; effort = 'high'; sessionHost = $bc.sh })
        }
        $chk = Test-PqRegistry -Registry $d
        $hit = @($chk.errors | Where-Object { $_.name -ceq 'AgentSessionHostInvalid' -and $_.where -ceq $bc.where })
        Check (-not $chk.ok -and $hit.Count -eq 1) "bad sessionHost '$($bc.label)' expected AgentSessionHostInvalid@$($bc.where)"
    }
    $museCfg = Get-SzaSessionHostConfig -AgentRecord $loaded.registry.agents[0]
    Check (-not $museCfg.Enabled -and $museCfg.Reason -ceq 'wrapper script only; no structured adapter') 'Get-SzaSessionHostConfig did not preserve Reason'
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 2: Test-SzaFileDoSessionResourcesSupported and Get-SzaFileDoSessionResources
    # -----------------------------------------------------------------------------------------
    Case 'resources probe and Get-SzaFileDoSessionResources parse metrics and fail closed on unknown'
    $stub = Join-Path $scratch 'fake-filedo.ps1'
    Write-FakeFileDoResourcesStub -Path $stub
    $env:FILEDO_STATE_DIR = Join-Path $scratch 'empty-state'
    $env:FILEDO_CLI_DISABLE = ''
    $env:FILEDO_CLI_EXE = ''

    $env:FAKE_FILEDO_MODE = 'res-ok'
    $sup = Test-SzaFileDoSessionResourcesSupported -FileDoPath $stub
    Check ($sup.ok -and $sup.supported -and $sup.reason -ceq '') "expected supported=true, got $($sup | ConvertTo-Json -Compress)"

    $env:FAKE_FILEDO_MODE = 'too-old'
    $old = Test-SzaFileDoSessionResourcesSupported -FileDoPath $stub
    Check (-not $old.ok -and -not $old.supported -and $old.reason -ceq 'too-old') 'expected too-old'

    $miss = Test-SzaFileDoSessionResourcesSupported -FileDoPath (Join-Path $scratch 'missing-filedo.exe')
    Check (-not $miss.ok -and -not $miss.supported -and $miss.reason -ceq 'exe-missing') 'expected exe-missing'

    $env:FILEDO_CLI_DISABLE = '1'
    $dis = Test-SzaFileDoSessionResourcesSupported
    Check (-not $dis.ok -and -not $dis.supported -and $dis.reason -ceq 'disabled') 'expected disabled'
    $env:FILEDO_CLI_DISABLE = ''

    $env:FAKE_FILEDO_MODE = 'res-ok'
    $okSnap = Get-SzaFileDoSessionResources -FileDoPath $stub
    Check ($okSnap.ok -and $okSnap.hostRunning -and $okSnap.hostStatus -ceq 'running' -and $okSnap.hostPid -eq 4242) 'ok snapshot host fields mismatch'
    Check ($okSnap.memory.status -ceq 'ok' -and $okSnap.memory.availableMb -eq 8192 -and $okSnap.memory.totalMb -eq 32768 -and $okSnap.memory.minFreeMemoryMb -eq 2048) 'ok snapshot memory fields mismatch'
    Check ($okSnap.cpu.status -ceq 'ok' -and $okSnap.cpu.percent -eq 24.5 -and $okSnap.cpu.sampleMs -eq 250) 'ok snapshot cpu fields mismatch'
    Check ($okSnap.slotsStatus -ceq 'ok' -and $okSnap.slots.Count -eq 1 -and $okSnap.devicesStatus -ceq 'ok' -and $okSnap.leasesStatus -ceq 'ok' -and $okSnap.devices.Count -eq 1) 'ok snapshot slots/devices mismatch'

    foreach ($failMode in @('res-mem-unknown', 'res-mem-missing', 'res-mem-bad-numbers', 'res-cmd-error')) {
        $env:FAKE_FILEDO_MODE = $failMode
        $badSnap = Get-SzaFileDoSessionResources -FileDoPath $stub
        Check ($badSnap.memory.status -ceq 'unknown' -and $null -eq $badSnap.memory.availableMb -and $null -eq $badSnap.memory.totalMb) "$failMode must fail closed to memory.status=unknown with null numbers"
    }
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 3: Start-SzaFileDoSession & Start-SzaSessionHostPass memory-floor refusal + redaction
    # -----------------------------------------------------------------------------------------
    Case 'Start-SzaFileDoSession and Start-SzaSessionHostPass preserve memory-floor details and redact secrets'
    $secret = 'super-secret-mem-token-1452'
    $cfg = Get-SzaSessionHostConfig -AgentRecord ([pscustomobject]@{ sessionHost = [pscustomobject]@{ enabled = $true; profile = 'codex-pq'; filedoPath = $stub } })

    $env:FAKE_FILEDO_MODE = 'start-mem-floor'
    $mfRes = Start-SzaFileDoSession -Profile 'codex-pq' -Env ([ordered]@{ API_KEY = $secret }) -FileDoPath $stub
    Check (-not $mfRes.ok -and $mfRes.status -ceq 'memory-floor' -and $mfRes.reason -ceq 'memory-floor') 'expected memory-floor status/reason'
    Check ($mfRes.memoryFloor.status -ceq 'below-floor' -and $mfRes.memoryFloor.availableMb -eq 1024 -and $mfRes.memoryFloor.totalMb -eq 16384 -and $mfRes.memoryFloor.minFreeMemoryMb -eq 4096) 'below-floor numbers lost'
    Check ($mfRes.error -notmatch [regex]::Escape($secret) -and $mfRes.error -match '1024' -and $mfRes.error -match '16384' -and $mfRes.error -match '4096') "unexpected error: $($mfRes.error)"

    $hpLow = Start-SzaSessionHostPass -SessionHostConfig $cfg -RepoRoot $demoRepo -Prompt 'p' -TicketId 'DEMO-0001' -Env ([ordered]@{ API_KEY = $secret }) -SecretValues @($secret)
    Check (-not $hpLow.ok -and $hpLow.fallbackReason -ceq 'memory-floor' -and $hpLow.memoryFloor.availableMb -eq 1024 -and $hpLow.error -notmatch [regex]::Escape($secret)) 'Start-SzaSessionHostPass below-floor mismatch'

    $env:FAKE_FILEDO_MODE = 'start-mem-unknown'
    $hpUnk = Start-SzaSessionHostPass -SessionHostConfig $cfg -RepoRoot $demoRepo -Prompt 'p' -TicketId 'DEMO-0001' -Env ([ordered]@{ API_KEY = $secret }) -SecretValues @($secret)
    Check (-not $hpUnk.ok -and $hpUnk.fallbackReason -ceq 'memory-floor' -and $hpUnk.memoryFloor.status -ceq 'unknown' -and $null -eq $hpUnk.memoryFloor.availableMb -and $hpUnk.error -match '4096' -and $hpUnk.error -notmatch [regex]::Escape($secret)) 'Start-SzaSessionHostPass unknown mismatch'
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 4: Get-PqMemoryFloorHold, Format-PqMemoryFloorHold, Send-PqMemoryFloorWait
    # -----------------------------------------------------------------------------------------
    Case 'memory-floor hold uses max(registry, snapshot), fails closed on unknown, and deduplicates events'
    $reg4096 = [pscustomobject]@{ resources = [pscustomobject]@{ minFreeMemoryMb = 4096 } }
    $reg0 = [pscustomobject]@{ resources = [pscustomobject]@{ minFreeMemoryMb = 0 } }
    $snapOk2048 = [pscustomobject]@{ memory = [pscustomobject]@{ status = 'ok'; availableMb = 3000; totalMb = 16384; minFreeMemoryMb = 2048; error = '' } }
    $holdReg = Get-PqMemoryFloorHold -Registry $reg4096 -Snapshot $snapOk2048
    Check ($null -ne $holdReg -and $holdReg.blocked -and $holdReg.floorMb -eq 4096 -and $holdReg.availableMb -eq 3000 -and $holdReg.totalMb -eq 16384) 'registry floor should win max()'
    Check ((Format-PqMemoryFloorHold $holdReg) -ceq 'free memory 3000 MB of 16384 MB is below floor 4096 MB') 'format below-floor mismatch'

    # Host floor wins when larger
    $snapOk5000 = [pscustomobject]@{ memory = [pscustomobject]@{ status = 'ok'; availableMb = 4500; totalMb = 16384; minFreeMemoryMb = 5000; error = '' } }
    $holdHost = Get-PqMemoryFloorHold -Registry $reg4096 -Snapshot $snapOk5000
    Check ($null -ne $holdHost -and $holdHost.floorMb -eq 5000) 'host floor should win max()'

    # Boundary: availableMb == effectiveFloor passes
    $snapExact = [pscustomobject]@{ memory = [pscustomobject]@{ status = 'ok'; availableMb = 4096; totalMb = 16384; minFreeMemoryMb = 2048; error = '' } }
    Check ($null -eq (Get-PqMemoryFloorHold -Registry $reg4096 -Snapshot $snapExact)) 'availableMb == floor must allow launch'

    # Both floors 0 => disabled even when memory is unknown
    $snapUnk0 = [pscustomobject]@{ memory = [pscustomobject]@{ status = 'unknown'; availableMb = $null; totalMb = $null; minFreeMemoryMb = 0; error = 'unreadable' } }
    Check ($null -eq (Get-PqMemoryFloorHold -Registry $reg0 -Snapshot $snapUnk0)) 'floor 0 must disable hold even on unknown'

    # Unsupported FileDO => no-op ($null)
    Check ($null -eq (Get-PqMemoryFloorHold -Registry $reg4096 -Supported $false)) 'unsupported FileDO must return $null'

    # Unknown memory with effective floor > 0 fails closed
    $holdUnk = Get-PqMemoryFloorHold -Registry $reg4096 -Snapshot $snapUnk0
    Check ($null -ne $holdUnk -and $holdUnk.status -ceq 'unknown' -and $holdUnk.floorMb -eq 4096) 'unknown memory must fail closed'
    Check ((Format-PqMemoryFloorHold $holdUnk) -match 'unknown' -and (Format-PqMemoryFloorHold $holdUnk) -match '4096') 'format unknown mismatch'

    # Event deduplication: jittered MB does not re-emit; status change and floor change do
    $log = Open-PqLog -Writer 'w1' -Run 'RTEST'
    try {
        $waitState = @{}
        $e1 = Send-PqMemoryFloorWait -State $waitState -Log $log -RunId 'RTEST' -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0001' -Verify 'edit' -Hold $holdReg
        $holdJitter = [pscustomobject]@{ blocked = $true; status = 'ok'; availableMb = 2900; totalMb = 16384; floorMb = 4096; error = '' }
        $e2 = Send-PqMemoryFloorWait -State $waitState -Log $log -RunId 'RTEST' -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0001' -Verify 'edit' -Hold $holdJitter
        $e3 = Send-PqMemoryFloorWait -State $waitState -Log $log -RunId 'RTEST' -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0001' -Verify 'edit' -Hold $holdUnk
        $holdFloor2 = [pscustomobject]@{ blocked = $true; status = 'unknown'; availableMb = $null; totalMb = $null; floorMb = 6144; error = 'err' }
        $e4 = Send-PqMemoryFloorWait -State $waitState -Log $log -RunId 'RTEST' -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0001' -Verify 'edit' -Hold $holdFloor2
        $waitState.Remove('__memoryFloor__')
        $e5 = Send-PqMemoryFloorWait -State $waitState -Log $log -RunId 'RTEST' -Slot 1 -RepoKey 'demo' -TicketId 'DEMO-0001' -Verify 'edit' -Hold $holdReg
        Check ($e1 -and -not $e2 -and $e3 -and $e4 -and $e5) "dedup flags unexpected: $e1,$e2,$e3,$e4,$e5"
    }
    finally { Close-PqLog -Log $log }
    Write-Host ' PASS' -ForegroundColor Green

    # -----------------------------------------------------------------------------------------
    # Case 5: Start-PqLoop integration under low-memory and unknown-memory floor waits
    # -----------------------------------------------------------------------------------------
    Case 'Start-PqLoop blocks launches under low and unknown memory floors with deduplicated events'
    $logDir = Join-Path $portfolio 'log'
    foreach ($lf in [IO.Directory]::GetFiles($logDir, '*.jsonl')) { [IO.File]::Delete($lf) }
    [IO.File]::WriteAllText((Join-Path $demoRepo '.sza-profile.json'), '{"version":"1"}', $utf8)
    [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\DEMO-0001_test.md'), "# DEMO-0001_test`n`n**Status:** Approved`n**Complexity:** 5 - medium`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $demoRepo 'PLAN\spec-catalog.jsonl'), '{"id":"DEMO-0001","name":"test","status":"Approved","priority":50,"file":"PLAN/DEMO-0001_test.md","created":"2026-12-29","updated":"2026-12-29 10:00"}' + "`n", $utf8)
    $loopRegObj = [ordered]@{
        schemaVersion  = '1.0'
        maxWorkers     = 1
        pollSeconds    = 1
        fill           = 'depth'
        permissionMode = 'bypassPermissions'
        resources      = [ordered]@{ build = 3; emulator = 1; minFreeMemoryMb = 4096 }
        agentOrder     = @('gemini')
        agents         = @([ordered]@{ name = 'gemini'; command = 'agy'; model = 'g1'; effort = 'high'; maxParallel = 1; promptForm = 'file' })
        repos          = @([ordered]@{ key = 'demo'; path = $demoRepo; enabled = $true; concurrent = $false; maxWorkers = 1; permissionMode = 'bypassPermissions' })
    }
    $loopRegPath = Join-Path $portfolio 'repos.json'
    [IO.File]::WriteAllText($loopRegPath, ($loopRegObj | ConvertTo-Json -Depth 10), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'PORTFOLIO_QUEUE.md'), "# Queue`n`n## 1`n- demo:DEMO-0001`n", $utf8)
    $loopReg = (Read-PqRegistry -Path $loopRegPath).registry

    $script:loopLaunches = 0
    $script:memProbeCalls = 0
    function Read-PqRegistry { return @{ ok = $true; hash = 'h1'; registry = (ConvertFrom-Json ([IO.File]::ReadAllText($loopRegPath)) -DateKind String) } }
    function Get-PqQueuePath($Registry) { return (Join-Path $portfolio 'PORTFOLIO_QUEUE.md') }
    function Get-PqCodeMaxWriteTime { return [datetime]::MinValue }
    function Sync-PqRegisteredQueues { param($Path, $Registry, $Key, [switch]$Log) return $null }
    function Invoke-PqDiscovery { param($Registry, $Seen, $HarnessRoot, $Log, $Run, $Worker) return $null }
    function Invoke-PqLedgerWatch { param($Registry, $Log, $Run, $Worker, $Repos, $LivePasses, $PathsCache) return $null }
    function Get-PqTranscriptOccupiedRepos { param($Registry, $HarnessRoot) return @{} }
    function Write-PqOwnerAction { param($Verb) return $null }
    function Get-PqNextRank {
        param($Registry, $HarnessRoot, $Exclude, $Occupied, $Slots, $StopAfter, $NamedTicket, $OnlyRepo, [switch]$FirstHead, [switch]$CheckXrepo, $HeadFilter, $HeadLift, $PickerCache, $RankSnapshots)
        $cand = [pscustomobject]@{ repo = 'demo'; id = 'DEMO-0001'; status = 'Approved'; title = 'Test ticket'; priority = 50; source = 'queueFile'; score = 50 }
        return @{ candidates = @($cand); events = @(); skipped = @(); autoSkipReasons = @{}; heads = @($cand); thrashHeld = @(); headRefused = @(); lifts = @(); ms = 1 }
    }
    function Get-PqXrepoBlock { param($Registry, $RepoKey, $TicketId, $Snapshots) return $null }
    function Get-PqRepoOccupancy { param($Repo, $Registry, $HarnessRoot, [switch]$SkipTranscript, $TicketId) return @{ occupied = $false } }
    function Get-PqTicketRecord { param($RepoPath, $Id, $HarnessRoot) return [pscustomobject]@{ id = $Id; name = 'test'; title = 'Test ticket'; status = 'Approved'; updated = '2026-12-29 10:00'; file = 'PLAN/DEMO-0001_test.md' } }
    function Get-PqTicketLevelInfo { param($RepoPath, $TicketId) return [pscustomobject]@{ level = 'medium'; grade = 50; numeric = $true; pinned = $false; parallel = $false; spec = (Join-Path $demoRepo 'PLAN\DEMO-0001_test.md') } }
    function Select-PqAgent {
        param($Registry, $RepoPath, $Level, $Skip, $Score, $Avoid)
        return @{
            agent = 'gemini'; template = '/spec-all {id}'; score = 50; fallbacks = @(); route = $null
            record = [pscustomobject]@{ name = 'gemini'; command = 'agy'; argsTemplate = @('--print', '{prompt}'); maxParallel = 1; promptForm = 'file' }
        }
    }
    function Get-PqPrimaryResetWait { param($Registry, $TicketStatus, $PickedAgent) return $null }
    function Get-PqTicketVerify { param($RepoPath, $TicketId) return 'edit' }
    function Test-PqFileDoSessionResourcesSupported { param([string]$FileDoPath = '') return $true }
    function Get-SzaFileDoSessionResources {
        param([string]$FileDoPath = '')
        $script:memProbeCalls++
        if ($script:memProbeCalls -ge 4) {
            [IO.File]::WriteAllText((Join-Path $portfolio 'STOP'), '{"level":"pass","by":"test"}', $utf8)
        }
        if ($script:memProbeCalls -le 2) {
            $avail = if ($script:memProbeCalls -eq 1) { 1800 } else { 1750 }
            return [pscustomobject]@{ ok = $true; memory = [pscustomobject]@{ status = 'ok'; availableMb = $avail; totalMb = 16384; minFreeMemoryMb = 2048; error = '' } }
        }
        return [pscustomobject]@{ ok = $true; memory = [pscustomobject]@{ status = 'unknown'; availableMb = $null; totalMb = $null; minFreeMemoryMb = 2048; error = 'sensor offline' } }
    }
    function Invoke-PqPassChild {
        param($Script, $RepoPath, $TicketId, $TicketTitle, $Instance, $PermissionMode, $OnStarted, $AgentArgs, $OnTick, $StopWatcher, $OnBeat, $Follow, $Agent)
        $script:loopLaunches++
        return @{ code = 0; pid = 1234; killed = $false; halted = $false; failed = $false; error = '' }
    }

    $savedWaitMs = $script:PqWaitPollMsOverride
    $script:PqWaitPollMsOverride = 20
    try {
        $null = Start-PqLoop -Registry $loopReg -PollSeconds 1 -Until ([DateTime]::Now.AddSeconds(15)) 6>$null
    }
    finally {
        $script:PqWaitPollMsOverride = $savedWaitMs
        Remove-Item -LiteralPath (Join-Path $portfolio 'STOP') -Force -ErrorAction SilentlyContinue
    }
    Check ($script:loopLaunches -eq 0) "expected 0 launches under memory floor, got $($script:loopLaunches)"
    Check ($script:memProbeCalls -eq 4) "expected 4 memory probes, got $($script:memProbeCalls)"
    $evFiles = @([IO.Directory]::GetFiles($logDir, 'events-*.jsonl'))
    $allEvs = @(foreach ($ef in $evFiles) { foreach ($ln in [IO.File]::ReadAllLines($ef)) { if ($ln.Trim()) { ConvertFrom-Json $ln -DateKind String } } })
    $memSkips = @($allEvs | Where-Object { $_.ev -ceq 'dispatch.skip' -and $_.d.why -ceq 'memoryFloor' })
    $memWaits = @($allEvs | Where-Object { $_.ev -ceq 'resource.wait' -and $_.d.resource -ceq 'memory' })
    Check ($memSkips.Count -eq 2 -and $memWaits.Count -eq 2) "expected 2 deduped memoryFloor skips & waits (1 ok, 1 unknown), got $($memSkips.Count)/$($memWaits.Count)"
    Check ($memSkips[0].d.memoryStatus -ceq 'ok' -and $memSkips[0].d.availableMb -eq 1800 -and $memSkips[0].d.floorMb -eq 4096) 'first skip payload mismatch'
    Check ($memSkips[1].d.memoryStatus -ceq 'unknown' -and $memWaits[1].d.held -eq -1) 'second (unknown) skip/wait payload mismatch'
    Write-Host ' PASS' -ForegroundColor Green

    Write-Host ''
    Write-Host "All $($script:case) test cases passed successfully." -ForegroundColor Green
}
finally {
    $env:FILEDO_CLI_DISABLE = $savedDisable
    $env:FILEDO_CLI_EXE = $savedExe
    $env:FILEDO_STATE_DIR = $savedStateDir
    $env:FAKE_FILEDO_MODE = $savedMode
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:SZA_PROJECT_ROOT = $savedProjectRoot
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}
