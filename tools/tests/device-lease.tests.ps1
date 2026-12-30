#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the machine-wide device lease (canon TESTING_AND_QA section 4, skill device-lease):
    tools/harness/devices/_device-lease.ps1 and its CLI device-lease.ps1.
.DESCRIPTION
    Everything runs against a scratch folder under the system temp directory: the portfolio root, the user profile (so no
    real transcript is read), two scratch projects. No adb, no device, no git, no agent. Sessions are told apart by the
    SZA_AGENT_ID variable the harness identity chain reads first. Cases: 1 a claim writes one lease outside the project, with
    its session and project; 2 a re-claim by the owner is "already mine" and keeps the claim time; 3 a second session of
    another project loses the claim, is told who holds it and the holder is untouched; 4 release is owner-checked, an absent
    lease is not an error; 5 -Any takes the first free key and exits 3 when every one is held; 6 several keys are all or
    nothing; 7 a quiet owner and an abandoned lease are swept, a live foreign one is not; 8 -All gives back this session's
    leases and no other; 9 a key that is not a plain name is refused and nothing is written; 10 a portfolio root inside a
    working tree is refused; 11 the CLI answers exit 3 with JSON and lists the live keys; 12 non-adb keys (node:<id>,
    browser:<name>) claim, contend across projects, filter Status and release; 13 -NodeMap and -Node resolve Windows PC,
    browser, emulator, phone serial and explicit leaseKey atomically; 14 missing/invalid node maps, unknown nodes and
    unresolved placeholders exit 1 and write nothing; 15 the forced release of a finished session; 16 the dead-owner sweep;
    17 two holders of one session contend (exit 3 naming the label, in text and data), the label compares without case and
    an unlabeled caller is its own holder; 18 release is holder-checked (-Id exit 4, -All keeps the other holder's),
    Status shows the label and the heartbeat is the holder's own; 19 a lease file without the field is unlabeled and the
    forced release takes every holder; 20 SZA_DEVICE_HOLDER is the default, -Holder wins, an invalid label exits 1
    (bad-holder) and writes nothing, the CLI forwards -Holder; 21 the CLI release shuts the emulator down and saves the
    stage VM it owns, leaves both with -KeepRunning, and Rest skips a held target; 22 in a robot pass, emulator claims
    are refused at the registry cap (exit 3, 'emulator slot'), non-emulator and already-mine claims still pass, owner
    sessions are exempt, and a robot succeeds after release or when the cap permits; 23 a second robot emulator needs
    free memory (one allowed, two max); 24 the CLI resolves running emulator-<port> serials to avd:<name> across Claim,
    Release, Status, List, Rest, -Any, all-or-nothing, -NodeMap, legacy serial leases, robot slots, and adb-miss fallback.
#>
[CmdletBinding()]
param([switch]$KeepScratch)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness'))
$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('device-lease-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$profileDir = Join-Path $scratch 'home'
$projA = Join-Path $scratch 'proj-a'
$projB = Join-Path $scratch 'proj-b'
$transcripts = Join-Path $profileDir '.claude\projects\p'
New-Item -ItemType Directory -Path $portfolio, $projA, $projB, $transcripts | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
$saved = @{}
foreach ($name in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_DEVICE_HOLDER', 'SZA_STAGE_HYPERV', 'SZA_STAGE_CONFIG', 'SZA_ANDROID_ADB', 'SZA_TICKET_SOURCE') { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

function Use-Session([string] $Session, [string] $Project) {
    $env:SZA_AGENT_ID = $Session
    $env:SZA_PROJECT_ROOT = $Project
}
function Get-LeaseFile([string] $Key) { return (Join-Path $portfolio ('devices\' + ($Key -replace ':', '_') + '.json')) }
function Read-LeaseFile([string] $Key) { return (Get-Content -LiteralPath (Get-LeaseFile $Key) -Raw | ConvertFrom-Json) }
# A lease some other session wrote: quiet for $QuietMinutes, claimed $ClaimedMinutesAgo ago, with a transcript or none.
function Seed-Lease([string] $Key, [string] $Session, [int] $ClaimedMinutesAgo, [int] $QuietMinutes, [bool] $WithTranscript, [string] $Holder = '') {
    $dir = Join-Path $portfolio 'devices'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $transcript = $null
    if ($WithTranscript) {
        $transcript = Join-Path $transcripts "$Session.jsonl"
        [IO.File]::WriteAllText($transcript, "{}`n", $utf8)
        (Get-Item -LiteralPath $transcript).LastWriteTime = (Get-Date).AddMinutes(-$QuietMinutes)
    }
    $claimed = [DateTimeOffset]::UtcNow.AddMinutes(-$ClaimedMinutesAgo).ToUnixTimeMilliseconds()
    $seen = [DateTimeOffset]::UtcNow.AddMinutes(-$QuietMinutes).ToUnixTimeMilliseconds()
    $record = [ordered]@{
        schema = 1; id = $Key; sessionId = $Session; project = 'seeded'; host = 'TESTHOST'; pid = 1; reason = 'seeded'
        claimedAt = $claimed; lastSeenAt = $seen; transcriptPath = $transcript
    }
    # Without a label the record has no holder field, as a lease written before the field existed.
    if ($Holder) { $record.holder = $Holder }
    [IO.File]::WriteAllText((Get-LeaseFile $Key), ($record | ConvertTo-Json -Compress), $utf8)
}
try {
    # The libraries resolve the project root and the identity from the environment, so it is set before they load.
    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:USERPROFILE = $profileDir
    $env:SZA_DEVICE_HOLDER = $null
    # An agent's claim is under the emulator slot cap, so the suite runs as the owner's console: no robot mark, no agent
    # runtime variable and no host walk. Case 22 sets the agent marks itself.
    $env:SZA_TICKET_SOURCE = $null
    foreach ($name in @([Environment]::GetEnvironmentVariables().Keys)) {
        if ($name -match '^(?:CLAUDECODE|CLAUDE_CODE_SESSION_ID|CODEX_(?!HOME$)|ANTIGRAVITY_|COPILOT_|MUSE_PLUGIN_ROOT|GEMINI_CLI|SZA_AGENT_RUNTIME)') {
            [Environment]::SetEnvironmentVariable($name, $null)
        }
    }
    $env:SZA_AGENT_HOST_WALK = '0'
    Use-Session 'sess-A' $projA
    . (Join-Path $harness 'devices\_device-lease.ps1')
    Assert-That ((Get-AgentSessionId) -ceq 'sess-A') 'the identity chain must answer the SZA_AGENT_ID variable first'

    Run-Case '1. a claim writes one lease outside the project, with its session and project' {
        $r = Invoke-DeviceLease -Verb Claim -Id 'emulator-5554' -Reason 'ticket one'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'claimed') "first claim: $($r.Exit) $($r.Outcome) $($r.Text)"
        $rec = Read-LeaseFile 'emulator-5554'
        Assert-That ($rec.sessionId -ceq 'sess-A' -and $rec.project -ceq 'proj-a' -and $rec.reason -ceq 'ticket one') 'the lease must name session, project and reason'
        Assert-That ((Get-LeaseFile 'emulator-5554').StartsWith($portfolio)) 'the store must be the portfolio root'
        Assert-That (@(Get-ChildItem -LiteralPath $projA -Recurse -Force).Count -eq 0) 'nothing may be written inside the project'
        $r2 = Invoke-DeviceLease -Verb Claim -Id '192.168.1.5:5555'
        Assert-That ($r2.Exit -eq 0 -and (Test-Path -LiteralPath (Join-Path $portfolio 'devices\192.168.1.5_5555.json'))) 'a wireless serial keeps its port, the colon is written as an underscore'
    }
    Run-Case '2. a re-claim by the owner is already-mine and keeps the claim time' {
        $before = (Read-LeaseFile 'emulator-5554').claimedAt
        $r = Invoke-DeviceLease -Verb Claim -Id 'emulator-5554'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'already-mine') "re-claim: $($r.Exit) $($r.Outcome)"
        Assert-That ((Read-LeaseFile 'emulator-5554').claimedAt -eq $before) 'the claim time must stay frozen'
    }
    Run-Case '3. a second session of another project loses the claim and is told who holds it' {
        Use-Session 'sess-B' $projB
        $r = Invoke-DeviceLease -Verb Claim -Id 'emulator-5554'
        Assert-That ($r.Exit -eq 3 -and $r.Outcome -ceq 'claim-lost') "claim of a held target: $($r.Exit) $($r.Outcome)"
        Assert-That ($r.Text -like '*proj-a*' -and $r.Text -like '*ticket one*') "the message must name the holder's project and reason: $($r.Text)"
        Assert-That ($r.Text -like '*do not wait*') 'the message must say what to do instead'
        Assert-That ($r.Data.heldBy -ceq 'sess-A' -and $r.Data.project -ceq 'proj-a') 'the data must name the holder'
        Assert-That ((Read-LeaseFile 'emulator-5554').sessionId -ceq 'sess-A') 'the holder must be untouched'
    }
    Run-Case '4. release is owner-checked; an absent lease is not an error' {
        $r = Invoke-DeviceLease -Verb Release -Id 'emulator-5554'
        Assert-That ($r.Exit -eq 4 -and $r.Outcome -ceq 'release-refused') "foreign release: $($r.Exit) $($r.Outcome)"
        Assert-That (Test-Path -LiteralPath (Get-LeaseFile 'emulator-5554')) 'the lease must survive a refused release'
        Use-Session 'sess-A' $projA
        $r = Invoke-DeviceLease -Verb Release -Id 'emulator-5554'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'released' -and -not (Test-Path -LiteralPath (Get-LeaseFile 'emulator-5554'))) 'the owner releases'
        $r = Invoke-DeviceLease -Verb Release -Id 'emulator-5554'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'absent') 'releasing a lease nobody holds is exit 0'
    }
    Run-Case '5. -Any takes the first free key and exits 3 when every one is held' {
        $null = Invoke-DeviceLease -Verb Claim -Id 'avd:Pixel_9'
        Use-Session 'sess-B' $projB
        $r = Invoke-DeviceLease -Verb Claim -Id 'avd:Pixel_9,avd:Pixel_6' -Any
        Assert-That ($r.Exit -eq 0 -and $r.Data.id -ceq 'avd:Pixel_6') "the free key must be taken: $($r.Exit) $($r.Text)"
        Use-Session 'sess-C' $projB
        $r = Invoke-DeviceLease -Verb Claim -Id 'avd:Pixel_9,avd:Pixel_6' -Any
        Assert-That ($r.Exit -eq 3) 'every key held must be exit 3'
        Assert-That ($r.Data.ids.Count -eq 2) 'both held keys must be reported'
    }
    Run-Case '6. several keys are all or nothing' {
        Use-Session 'sess-B' $projB
        $r = Invoke-DeviceLease -Verb Claim -Id 'watch-usb,avd:Pixel_9'
        Assert-That ($r.Exit -eq 3) 'one held key must lose the whole claim'
        Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'watch-usb'))) 'a key taken before the loss must be given back'
        $r = Invoke-DeviceLease -Verb Claim -Id 'watch-usb,watch-wifi'
        Assert-That ($r.Exit -eq 0 -and (Test-Path -LiteralPath (Get-LeaseFile 'watch-usb')) -and (Test-Path -LiteralPath (Get-LeaseFile 'watch-wifi'))) 'two free keys are both taken'
    }
    Run-Case '7. a quiet owner and an abandoned lease are swept, a live foreign one is not' {
        Use-Session 'sess-A' $projA
        Seed-Lease 'quiet-1' 'sess-D' 60 60 $false
        $r = Invoke-DeviceLease -Verb Claim -Id 'quiet-1'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'claimed') "a lease quiet for an hour must be taken over: $($r.Exit) $($r.Text)"
        Seed-Lease 'old-1' 'sess-E' 150 1 $true
        $r = Invoke-DeviceLease -Verb Claim -Id 'old-1'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'claimed') 'a lease past the ceiling must be swept even with a live transcript'
        Seed-Lease 'live-1' 'sess-F' 10 1 $true
        $r = Invoke-DeviceLease -Verb Claim -Id 'live-1'
        Assert-That ($r.Exit -eq 3) 'a live foreign lease must be respected'
        Assert-That ((Read-LeaseFile 'live-1').sessionId -ceq 'sess-F') 'a live foreign lease must not be removed'
        Seed-Lease 'quiet-2' 'sess-G' 60 60 $false
        $r = Invoke-DeviceLease -Verb Sweep
        Assert-That ($r.Exit -eq 0 -and @($r.Data.removed) -contains 'quiet-2' -and (Test-Path -LiteralPath (Get-LeaseFile 'live-1'))) 'Sweep drops the stale and keeps the live'
    }
    Run-Case '8. -All gives back this session leases and no other' {
        Use-Session 'sess-A' $projA
        $mineBefore = @((Invoke-DeviceLease -Verb Status).Data | Where-Object { $_.mine }).Count
        Assert-That ($mineBefore -ge 2) 'the session must hold several leases by now'
        $r = Invoke-DeviceLease -Verb Release -All
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'released') "release all: $($r.Exit) $($r.Outcome)"
        Assert-That (@((Invoke-DeviceLease -Verb Status).Data | Where-Object { $_.mine }).Count -eq 0) 'nothing of this session may remain'
        Assert-That ((Test-Path -LiteralPath (Get-LeaseFile 'avd:Pixel_6')) -and (Test-Path -LiteralPath (Get-LeaseFile 'live-1'))) 'the leases of other sessions must remain'
        $r = Invoke-DeviceLease -Verb Release -All
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'absent') 'nothing held is exit 0'
    }
    Run-Case '9. a key that is not a plain name is refused and nothing is written' {
        $count = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count
        foreach ($bad in '../x', 'a b', 'x/y', '.hidden', 'a\b') {
            $r = Invoke-DeviceLease -Verb Claim -Id $bad
            Assert-That ($r.Exit -eq 1 -and $r.Outcome -ceq 'bad-id') "'$bad' must be refused: $($r.Exit) $($r.Outcome)"
        }
        Assert-That ((Invoke-DeviceLease -Verb Claim).Exit -eq 1) 'a claim with no key is an error'
        Assert-That (@(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count -eq $count) 'a refused key must write nothing'
    }
    Run-Case '10. a portfolio root inside a working tree is refused' {
        $repo = Join-Path $scratch 'repo'
        New-Item -ItemType Directory -Path (Join-Path $repo '.git'), (Join-Path $repo 'state') | Out-Null
        $env:SZA_PORTFOLIO_ROOT = Join-Path $repo 'state'
        try {
            $threw = $false
            try { $null = Invoke-DeviceLease -Verb Claim -Id 'emulator-5554' } catch { $threw = ($_.Exception.Message -like '*PortfolioRootInsideRepository*') }
            Assert-That $threw 'the store must never enter version control'
            Assert-That (-not (Test-Path -LiteralPath (Join-Path $repo 'state\devices'))) 'nothing may be created there'
        }
        finally { $env:SZA_PORTFOLIO_ROOT = $portfolio }
    }
    Run-Case '11. the CLI answers exit 3 with JSON and lists the live keys' {
        Use-Session 'sess-B' $projB
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        $json = & pwsh -NoProfile -File $cli -Verb Claim -Id 'live-1' -Json
        $code = $LASTEXITCODE
        Assert-That ($code -eq 3) "the CLI must exit 3 for a lost claim, got $code"
        $obj = ($json -join '') | ConvertFrom-Json
        Assert-That ($obj.outcome -ceq 'claim-lost' -and $obj.heldBy -ceq 'sess-F') 'the JSON must carry the outcome and the holder'
        $list = @(& pwsh -NoProfile -File $cli -Verb List)
        Assert-That ($LASTEXITCODE -eq 0 -and $list -contains 'live-1' -and $list -contains 'avd:Pixel_6') "the list must name the live keys: $($list -join ',')"
    }
    Run-Case '12. non-adb keys (node:<id>, browser:<name>) claim, contend, filter Status and release' {
        Use-Session 'sess-A' $projA
        $r = Invoke-DeviceLease -Verb Claim -Id 'node:W25,node:P7,browser:lab' -Reason 'lab scenario F03-01'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'claimed') "non-adb claim: $($r.Exit) $($r.Text)"
        Assert-That ((Test-Path -LiteralPath (Get-LeaseFile 'node:W25')) -and (Test-Path -LiteralPath (Get-LeaseFile 'node:P7')) -and (Test-Path -LiteralPath (Get-LeaseFile 'browser:lab'))) 'non-adb lease files must exist'
        Use-Session 'sess-B' $projB
        $lost = Invoke-DeviceLease -Verb Claim -Id 'node:W25' -Reason 'restart server'
        Assert-That ($lost.Exit -eq 3 -and $lost.Outcome -ceq 'claim-lost' -and $lost.Data.heldBy -ceq 'sess-A') 'second session must lose claim on node:W25'
        $filtered = Invoke-DeviceLease -Verb Status -Id 'node:W25,browser:lab'
        $filteredIds = @($filtered.Data | ForEach-Object { $_.id })
        Assert-That ($filtered.Exit -eq 0 -and $filteredIds.Count -eq 2 -and ($filteredIds -contains 'node:W25') -and ($filteredIds -contains 'browser:lab') -and -not ($filteredIds -contains 'node:P7')) "Status filter mismatch: $($filteredIds -join ',')"
        $listFiltered = Invoke-DeviceLease -Verb List -Id 'node:P7'
        Assert-That ($listFiltered.Exit -eq 0 -and @($listFiltered.Data).Count -eq 1 -and @($listFiltered.Data)[0] -ceq 'node:P7') 'List filter mismatch'
        Use-Session 'sess-A' $projA
        $rel = Invoke-DeviceLease -Verb Release -Id 'node:W25,node:P7,browser:lab'
        Assert-That ($rel.Exit -eq 0 -and $rel.Outcome -ceq 'released') 'owner must release non-adb keys'
    }
    Run-Case '13. -NodeMap and -Node resolve PC, browser, emulator, phone and leaseKey atomically' {
        $nodeMapPath = Join-Path $scratch 'nodes.json'
        $nodeMap = [ordered]@{
            nodes = @(
                [ordered]@{ id = 'W25'; kind = 'windows-server' }
                [ordered]@{ id = 'lab-browser'; kind = 'browser' }
                [ordered]@{ id = 'avd-phone'; kind = 'android-emulator'; avd = 'Pixel_9' }
                [ordered]@{ id = 'phone'; kind = 'android-phone'; adbSerial = 'RFCR110NBQJ' }
                [ordered]@{ id = 'P7'; kind = 'windows-pc'; leaseKey = 'host:P7-main' }
            )
        }
        [IO.File]::WriteAllText($nodeMapPath, ($nodeMap | ConvertTo-Json -Depth 6), $utf8)
        Use-Session 'sess-A' $projA
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        $cliOut = & $cli -Verb Claim -NodeMap $nodeMapPath -Node 'W25,lab-browser,phone' -Id 'browser:extra' -Reason 'F03-01' -Json
        Assert-That ($LASTEXITCODE -eq 0) "CLI -NodeMap claim failed ($LASTEXITCODE): $($cliOut -join ' ')"
        $cliObj = ($cliOut -join '') | ConvertFrom-Json
        Assert-That (@($cliObj.ids) -contains 'node:W25' -and @($cliObj.ids) -contains 'browser:lab-browser' -and @($cliObj.ids) -contains 'RFCR110NBQJ' -and @($cliObj.ids) -contains 'browser:extra') "resolved ids mismatch: $($cliObj.ids -join ',')"
        $rFail = Invoke-DeviceLease -Verb Claim -NodeMap $nodeMapPath -Node 'P7' -Id 'avd:Pixel_6'
        Assert-That ($rFail.Exit -eq 3 -and -not (Test-Path -LiteralPath (Get-LeaseFile 'host:P7-main'))) 'all-or-nothing must roll back host:P7-main when avd:Pixel_6 is held'
        $rCustom = Invoke-DeviceLease -Verb Claim -NodeMap $nodeMapPath -Node 'P7,avd-phone'
        Assert-That ($rCustom.Exit -eq 0 -and @($rCustom.Data.ids) -contains 'host:P7-main' -and @($rCustom.Data.ids) -contains 'avd:Pixel_9') 'leaseKey and avd must resolve'
        $null = Invoke-DeviceLease -Verb Release -All
    }
    Run-Case '14. node-map refusals exit 1 and write nothing' {
        $beforeCount = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count
        $rNoMap = Invoke-DeviceLease -Verb Claim -Node 'W25'
        Assert-That ($rNoMap.Exit -eq 1 -and $rNoMap.Outcome -ceq 'no-node-map') "missing -NodeMap: $($rNoMap.Exit) $($rNoMap.Outcome)"
        $rMissingFile = Invoke-DeviceLease -Verb Claim -NodeMap (Join-Path $scratch 'absent.json') -Node 'W25'
        Assert-That ($rMissingFile.Exit -eq 1 -and $rMissingFile.Outcome -ceq 'bad-node-map') "absent file: $($rMissingFile.Exit) $($rMissingFile.Outcome)"
        $badJsonPath = Join-Path $scratch 'bad.json'
        [IO.File]::WriteAllText($badJsonPath, '{not json', $utf8)
        $rBadJson = Invoke-DeviceLease -Verb Claim -NodeMap $badJsonPath -Node 'W25'
        Assert-That ($rBadJson.Exit -eq 1 -and $rBadJson.Outcome -ceq 'bad-node-map') "bad JSON: $($rBadJson.Exit) $($rBadJson.Outcome)"
        $placeholderMapPath = Join-Path $scratch 'placeholder-nodes.json'
        $placeholderMap = [ordered]@{
            nodes = @(
                [ordered]@{ id = 'avd-phone'; kind = 'android-emulator'; avd = '<phone AVD name>' }
                [ordered]@{ id = 'phone'; kind = 'android-phone'; adbSerial = '<adb serial>' }
            )
        }
        [IO.File]::WriteAllText($placeholderMapPath, ($placeholderMap | ConvertTo-Json -Depth 4), $utf8)
        $rUnknown = Invoke-DeviceLease -Verb Claim -NodeMap $placeholderMapPath -Node 'NOPE'
        Assert-That ($rUnknown.Exit -eq 1 -and $rUnknown.Outcome -ceq 'unknown-node') "unknown node: $($rUnknown.Exit) $($rUnknown.Outcome)"
        $rAvdPlaceholder = Invoke-DeviceLease -Verb Claim -NodeMap $placeholderMapPath -Node 'avd-phone'
        Assert-That ($rAvdPlaceholder.Exit -eq 1 -and $rAvdPlaceholder.Outcome -ceq 'bad-node-map') "avd placeholder: $($rAvdPlaceholder.Exit) $($rAvdPlaceholder.Outcome)"
        $rSerialPlaceholder = Invoke-DeviceLease -Verb Claim -NodeMap $placeholderMapPath -Node 'phone'
        Assert-That ($rSerialPlaceholder.Exit -eq 1 -and $rSerialPlaceholder.Outcome -ceq 'bad-node-map') "serial placeholder: $($rSerialPlaceholder.Exit) $($rSerialPlaceholder.Outcome)"
        Assert-That (@(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count -eq $beforeCount) 'refused node-map calls must write nothing'
    }
    Run-Case '15. Release -All -OwnerSessionId releases the finished session leases with no liveness check' {
        Use-Session 'sess-A' $projA
        Seed-Lease 'gone-1' 'sess-X' 2 2 $false
        Seed-Lease 'gone-2' 'sess-X' 2 2 $false
        Seed-Lease 'kept-1' 'sess-Y' 2 2 $true
        $r = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-X'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'released') "forced release: $($r.Exit) $($r.Outcome) $($r.Text)"
        Assert-That (@($r.Data.released) -contains 'gone-1' -and @($r.Data.released) -contains 'gone-2') 'both leases of the finished session must be reported'
        Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'gone-1')) -and -not (Test-Path -LiteralPath (Get-LeaseFile 'gone-2'))) 'both lease files must be gone'
        Assert-That (Test-Path -LiteralPath (Get-LeaseFile 'kept-1')) 'another session must be untouched'
        $r = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-X'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'absent') 'a second forced release is absent, not an error'
        $r = Invoke-DeviceLease -Verb Release -OwnerSessionId 'sess-Y'
        Assert-That ($r.Exit -eq 1 -and $r.Outcome -ceq 'bad-session') '-OwnerSessionId needs -All'
        $r = Invoke-DeviceLease -Verb Claim -Id 'kept-1' -OwnerSessionId 'sess-Y'
        Assert-That ($r.Exit -eq 1 -and $r.Outcome -ceq 'bad-session') '-OwnerSessionId is refused outside Release -All'
        Seed-Lease 'gone-3' 'sess-Z' 2 2 $false
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        $json = & $cli -Verb Release -All -OwnerSessionId 'sess-Z' -Json
        Assert-That ($LASTEXITCODE -eq 0) "the CLI forced release exited $LASTEXITCODE"
        $obj = ($json -join '') | ConvertFrom-Json
        Assert-That ($obj.outcome -ceq 'released' -and @($obj.released) -contains 'gone-3') 'the CLI must report the finished session lease released'
        Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'gone-3'))) 'the CLI must remove the lease file'
        $r = Invoke-DeviceLease -Verb Claim -Id 'gone-3' -Reason 'retry after runner release'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'claimed') 'a sibling retries at once after the forced release'
    }
    Run-Case '16. Sweep drops a pid-dead lease past the grace and keeps fresh or pid-live ones' {
        Use-Session 'sess-A' $projA
        Seed-Lease 'dead-old' 'sess-H' 11 11 $false
        Seed-Lease 'dead-fresh' 'sess-I' 2 2 $false
        $dir = Join-Path $portfolio 'devices'
        $claimed = [DateTimeOffset]::UtcNow.AddMinutes(-1).ToUnixTimeMilliseconds()
        $quiet20 = [DateTimeOffset]::UtcNow.AddMinutes(-20).ToUnixTimeMilliseconds()
        $liveRec = [ordered]@{ schema = 1; id = 'live-pid'; sessionId = 'sess-J'; project = 'seeded'; host = 'TESTHOST'; pid = $PID; reason = 'seeded'; claimedAt = $claimed; lastSeenAt = $quiet20; transcriptPath = $null }
        [IO.File]::WriteAllText((Join-Path $dir 'live-pid.json'), ($liveRec | ConvertTo-Json -Compress), $utf8)
        $r = Invoke-DeviceLease -Verb Sweep
        Assert-That ($r.Exit -eq 0 -and @($r.Data.removed) -contains 'dead-old') "a pid-dead lease quiet past the grace must be swept: $($r.Text)"
        Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'dead-old'))) 'the swept lease file must be gone'
        Assert-That (@($r.Data.removed) -notcontains 'dead-fresh' -and (Test-Path -LiteralPath (Get-LeaseFile 'dead-fresh'))) 'a pid-dead lease inside the grace stays'
        Assert-That (@($r.Data.removed) -notcontains 'live-pid' -and (Test-Path -LiteralPath (Get-LeaseFile 'live-pid'))) 'a lease whose owner process runs stays'
        Assert-That (@($r.Data.removed) -notcontains 'kept-1' -and (Test-Path -LiteralPath (Get-LeaseFile 'kept-1'))) 'a transcript-fresh lease of another session stays'
    }
    Run-Case '17. two holders of one session contend; the refusal names the label' {
        Use-Session 'sess-M' $projA
        $r = Invoke-DeviceLease -Verb Claim -Id 'hold-1' -Holder 'agent-a'
        Assert-That ($r.Exit -eq 0 -and (Read-LeaseFile 'hold-1').holder -ceq 'agent-a') "labeled claim: $($r.Exit) $($r.Text)"
        $r = Invoke-DeviceLease -Verb Claim -Id 'hold-1' -Holder 'AGENT-A'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'already-mine') "the label compares without case: $($r.Exit) $($r.Outcome)"
        foreach ($other in 'agent-b', '') {
            $r = Invoke-DeviceLease -Verb Claim -Id 'hold-1' -Holder $other
            Assert-That ($r.Exit -eq 3 -and $r.Outcome -ceq 'claim-lost') "holder '$other' must lose: $($r.Exit) $($r.Outcome)"
            Assert-That ($r.Text -like "*holder 'agent-a'*" -and $r.Data.heldByHolder -ceq 'agent-a') "the refusal must name the label: $($r.Text)"
        }
        $null = Invoke-DeviceLease -Verb Claim -Id 'hold-2'
        $r = Invoke-DeviceLease -Verb Claim -Id 'hold-2' -Holder 'agent-b'
        Assert-That ($r.Exit -eq 3 -and $r.Text -like '*no holder label*' -and $r.Data.heldByHolder -ceq '') "an unlabeled lease refuses a label: $($r.Exit) $($r.Text)"
        $r = Invoke-DeviceLease -Verb Claim -Id 'hold-1,hold-3' -Any -Holder 'agent-b'
        Assert-That ($r.Exit -eq 0 -and $r.Data.id -ceq 'hold-3') "-Any skips the other holder's key: $($r.Exit) $($r.Text)"
    }
    Run-Case '18. release is holder-checked; -All keeps the other holders' {
        Use-Session 'sess-M' $projA
        $r = Invoke-DeviceLease -Verb Release -Id 'hold-1' -Holder 'agent-b'
        Assert-That ($r.Exit -eq 4 -and $r.Outcome -ceq 'release-refused' -and $r.Text -like "*holder 'agent-a'*" -and $r.Data.heldByHolder -ceq 'agent-a') "foreign holder release: $($r.Exit) $($r.Text)"
        $r = Invoke-DeviceLease -Verb Release -Id 'hold-2' -Holder 'agent-b'
        Assert-That ($r.Exit -eq 4 -and $r.Text -like '*no holder label*') "an unlabeled lease refuses a labeled release: $($r.Exit) $($r.Text)"
        $status = Invoke-DeviceLease -Verb Status -Id 'hold-1,hold-3' -Holder 'agent-a'
        $rows = @($status.Data)
        Assert-That (($rows | Where-Object { $_.id -ceq 'hold-1' }).mine -and -not ($rows | Where-Object { $_.id -ceq 'hold-3' }).mine) 'mine needs the holder too'
        Assert-That ($status.Text -like '*holder agent-a*' -and $status.Text -like '*holder agent-b*') "Status shows the labels: $($status.Text)"
        Seed-Lease 'beat-a' 'sess-M' 30 30 $false 'agent-a'
        Seed-Lease 'beat-b' 'sess-M' 30 30 $false 'agent-b'
        $before = (Read-LeaseFile 'beat-b').lastSeenAt
        $null = Invoke-DeviceLease -Verb Status -Holder 'agent-a'
        Assert-That ((Read-LeaseFile 'beat-a').lastSeenAt -gt $before -and (Read-LeaseFile 'beat-b').lastSeenAt -eq $before) 'the heartbeat is the holder''s own'
        $r = Invoke-DeviceLease -Verb Release -All
        Assert-That ($r.Exit -eq 0 -and -not (Test-Path -LiteralPath (Get-LeaseFile 'hold-2'))) "unlabeled -All takes the unlabeled lease: $($r.Text)"
        Assert-That ((Test-Path -LiteralPath (Get-LeaseFile 'hold-1')) -and (Test-Path -LiteralPath (Get-LeaseFile 'hold-3'))) 'unlabeled -All keeps the labeled leases'
        $r = Invoke-DeviceLease -Verb Release -All -Holder 'agent-b'
        Assert-That ($r.Exit -eq 0 -and -not (Test-Path -LiteralPath (Get-LeaseFile 'hold-3')) -and (Test-Path -LiteralPath (Get-LeaseFile 'hold-1'))) "-All of agent-b: $($r.Text)"
    }
    Run-Case '19. a lease without the field is unlabeled; the forced release takes every holder' {
        Use-Session 'sess-N' $projA
        Seed-Lease 'legacy-1' 'sess-N' 2 2 $false
        $r = Invoke-DeviceLease -Verb Claim -Id 'legacy-1' -Holder 'agent-a'
        Assert-That ($r.Exit -eq 3 -and $r.Data.heldByHolder -ceq '') "a label loses against a legacy lease: $($r.Exit) $($r.Text)"
        $r = Invoke-DeviceLease -Verb Claim -Id 'legacy-1'
        Assert-That ($r.Exit -eq 0 -and $r.Outcome -ceq 'already-mine') "a legacy lease is the unlabeled caller's: $($r.Exit) $($r.Text)"
        Seed-Lease 'legacy-2' 'sess-N' 2 2 $false 'agent-z'
        $r = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-N'
        Assert-That (@($r.Data.released) -contains 'legacy-1' -and @($r.Data.released) -contains 'legacy-2') "forced release must take every holder: $($r.Text)"
    }
    Run-Case '20. SZA_DEVICE_HOLDER is the default; a bad label writes nothing; the CLI forwards -Holder' {
        Use-Session 'sess-M' $projA
        $env:SZA_DEVICE_HOLDER = 'env-a'
        try {
            $null = Invoke-DeviceLease -Verb Claim -Id 'env-1'
            Assert-That ((Read-LeaseFile 'env-1').holder -ceq 'env-a') 'the variable names the holder'
            $r = Invoke-DeviceLease -Verb Claim -Id 'env-1' -Holder 'agent-b'
            Assert-That ($r.Exit -eq 3 -and $r.Data.heldByHolder -ceq 'env-a') "-Holder wins over the variable: $($r.Exit) $($r.Text)"
        }
        finally { $env:SZA_DEVICE_HOLDER = $null }
        $count = @(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count
        foreach ($bad in 'a b', '-x', ('h' * 65)) {
            $r = Invoke-DeviceLease -Verb Claim -Id 'bad-holder-key' -Holder $bad
            Assert-That ($r.Exit -eq 1 -and $r.Outcome -ceq 'bad-holder') "'$bad' must be refused: $($r.Exit) $($r.Outcome)"
        }
        Assert-That (@(Get-ChildItem -LiteralPath (Join-Path $portfolio 'devices') -Filter '*.json').Count -eq $count) 'a refused label must write nothing'
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        # In process: a child PowerShell costs about a second of this suite's budget.
        $json = & $cli -Verb Claim -Id 'env-1' -Holder 'agent-c' -Json
        $code = $LASTEXITCODE
        $obj = ($json -join '') | ConvertFrom-Json
        Assert-That ($code -eq 3 -and $obj.heldByHolder -ceq 'env-a') "the CLI must forward -Holder: $code $($json -join '')"
    }
    Run-Case '21. a CLI release puts the owned emulator and stage VM to rest, and nothing else' {
        Use-Session 'sess-R' $projA
        $env:SZA_DEVICE_HOLDER = $null
        $env:SZA_STAGE_CONFIG = $null
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        $global:SzaRestLog = [Collections.Generic.List[string]]::new()
        $global:SzaRestEmulators = [Collections.Generic.List[string]]::new()
        function global:Invoke-RestStubAdb {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'devices') { 'List of devices attached'; "PHONE1`tdevice"; foreach ($e in $global:SzaRestEmulators) { "$e`tdevice" }; return }
            if ("$args" -match '^-s (\S+) emu avd name$') { if ($Matches[1] -eq 'emulator-5554') { 'Rest_A' } else { 'Rest_B' }; 'OK'; return }
            if ("$args" -match '^-s (\S+) emu kill$') { $global:SzaRestLog.Add("kill $($Matches[1])"); [void]$global:SzaRestEmulators.Remove($Matches[1]) }
        }
        $env:SZA_ANDROID_ADB = 'function:Invoke-RestStubAdb'
        $env:SZA_STAGE_HYPERV = Join-Path $scratch 'hyperv-stub.ps1'
        [IO.File]::WriteAllText($env:SZA_STAGE_HYPERV, '$global:SzaRestLog.Add("$args")', $utf8)
        [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '{"stages":[{"ssh":"s1","leaseKey":"node:S1","vm":"VM1"},{"ssh":"s2","leaseKey":"node:S2","vm":"VM2"},{"ssh":"pc","leaseKey":"node:PC"}]}', $utf8)
        try {
            $global:SzaRestEmulators.AddRange([string[]]@('emulator-5554', 'emulator-5556'))
            $null = & $cli -Verb Claim -Id 'avd:Rest_B,node:S1,node:PC,PHONE1'
            Seed-Lease 'node:S2' 'sess-other' 1 1 $true
            $out = @(& $cli -Verb Release -All) -join "`n"
            Assert-That ($LASTEXITCODE -eq 0 -and $out -like '*released*') "release: $LASTEXITCODE $out"
            Assert-That ((@($global:SzaRestLog | Sort-Object) -join ',') -ceq 'kill emulator-5556,VM1 save') "only the owned targets rest: $($global:SzaRestLog -join ',')"
            $global:SzaRestLog.Clear()
            $null = & $cli -Verb Release -Id 'node:S2'
            Assert-That ($LASTEXITCODE -eq 4 -and $global:SzaRestLog.Count -eq 0) 'a refused release must not touch the target'
            $null = & $cli -Verb Claim -Id 'avd:Rest_A,node:S1'
            $null = & $cli -Verb Release -All -KeepRunning
            Assert-That ($LASTEXITCODE -eq 0 -and $global:SzaRestLog.Count -eq 0) '-KeepRunning must leave the targets up'
            $out = @(& $cli -Verb Rest) -join "`n"
            Assert-That ($LASTEXITCODE -eq 0 -and ($global:SzaRestLog -join ',') -ceq 'VM1 save' -and $out -like '*node:S2 is in use*') "Rest: $($global:SzaRestLog -join ',') $out"
            Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'node:S1'))) 'Rest leaves no lease behind'
            $global:SzaRestLog.Clear()
            $json = (@(& $cli -Verb Release -All -OwnerSessionId 'sess-other' -Json) -join '') | ConvertFrom-Json
            Assert-That ($json.outcome -ceq 'released' -and ($global:SzaRestLog -join ',') -ceq 'VM2 save' -and @($json.rested).Count -eq 1) "a finished session's stage must sleep: $($global:SzaRestLog -join ',')"
        }
        finally {
            Remove-Item function:global:Invoke-RestStubAdb
            Remove-Variable -Scope Global -Name SzaRestLog, SzaRestEmulators
        }
    }
    Run-Case '22. agent emulator claims obey registry cap, the owner console is exempt, already-mine and post-release succeed' {
        $regPath = Join-Path $portfolio 'repos.json'
        $prevSource = $env:SZA_TICKET_SOURCE
        $prevFree = $env:SZA_DEVICE_FREE_MEMORY_GB
        try {
            $env:SZA_DEVICE_FREE_MEMORY_GB = '64'
            $devDir = Join-Path $portfolio 'devices'
            if (Test-Path -LiteralPath $devDir) { Get-ChildItem -LiteralPath $devDir -Filter '*.json' | Remove-Item -Force }
            Seed-Lease 'avd:Slot_Holder' 'sess-slot-1' 1 1 $true
            [IO.File]::WriteAllText($regPath, '{"resources":{"emulator":1}}', $utf8)
            $env:SZA_TICKET_SOURCE = 'robot'
            Use-Session 'sess-robot' $projA
            foreach ($emuKey in 'avd:Slot_New', 'emulator-5560') {
                $r = Invoke-DeviceLease -Verb Claim -Id $emuKey -Reason 'robot emu'
                Assert-That ($r.Exit -eq 3 -and $r.Outcome -ceq 'emulator-slot' -and $r.Text -like '*emulator slot*' -and $r.Data.heldCount -eq 1 -and $r.Data.cap -eq 1) "robot $emuKey must be refused at cap 1: $($r.Exit) $($r.Outcome) $($r.Text)"
                Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile $emuKey))) "refused robot claim must write nothing for $emuKey"
            }
            $rNonEmu = Invoke-DeviceLease -Verb Claim -Id 'PHONE_SLOT,node:SLOT_PC'
            Assert-That ($rNonEmu.Exit -eq 0 -and $rNonEmu.Outcome -ceq 'claimed') "non-emulator claims must pass at emu cap: $($rNonEmu.Exit) $($rNonEmu.Text)"
            $rAny = Invoke-DeviceLease -Verb Claim -Id 'avd:Slot_New,PHONE_ANY' -Any
            Assert-That ($rAny.Exit -eq 0 -and $rAny.Data.id -ceq 'PHONE_ANY') "-Any must skip blocked emulator and claim phone: $($rAny.Exit) $($rAny.Text)"
            $rAllOrNone = Invoke-DeviceLease -Verb Claim -Id 'ROLLBACK_PHONE,avd:Slot_New'
            Assert-That ($rAllOrNone.Exit -eq 3 -and $rAllOrNone.Outcome -ceq 'emulator-slot' -and -not (Test-Path -LiteralPath (Get-LeaseFile 'ROLLBACK_PHONE'))) "all-or-nothing must roll back phone on emulator-slot: $($rAllOrNone.Exit) $($rAllOrNone.Text)"
            $rSelfSame = Invoke-DeviceLease -Verb Claim -Id 'avd:Slot_Holder'
            Assert-That ($rSelfSame.Exit -eq 3 -and $rSelfSame.Outcome -ceq 'emulator-slot' -and $rSelfSame.Text -like '*emulator slot*' -and $rSelfSame.Text -like '*seeded*') "robot claim of held AVD at cap 1 must report emulator slot and holder: $($rSelfSame.Exit) $($rSelfSame.Outcome) $($rSelfSame.Text)"

            $env:SZA_TICKET_SOURCE = $null
            $env:CLAUDECODE = '1'
            Use-Session 'sess-interactive' $projB
            $rAgent = Invoke-DeviceLease -Verb Claim -Id 'avd:Agent_New' -Reason 'interactive agent'
            Assert-That ($rAgent.Exit -eq 3 -and $rAgent.Outcome -ceq 'emulator-slot') "an interactive agent must be refused at cap 1: $($rAgent.Exit) $($rAgent.Outcome) $($rAgent.Text)"
            $rRest = Invoke-DeviceLease -Verb Claim -Id 'avd:Agent_New' -Reason 'device-rest' -Uncapped
            Assert-That ($rRest.Exit -eq 0 -and $rRest.Outcome -ceq 'claimed') "a claim that shuts a target down takes no slot: $($rRest.Exit) $($rRest.Text)"
            $null = Invoke-DeviceLease -Verb Release -Id 'avd:Agent_New'
            $env:CLAUDECODE = $null

            Use-Session 'sess-owner' $projB
            $rOwner = Invoke-DeviceLease -Verb Claim -Id 'avd:Owner_OK' -Reason 'owner session'
            Assert-That ($rOwner.Exit -eq 0 -and $rOwner.Outcome -ceq 'claimed') "the owner console must bypass cap: $($rOwner.Exit) $($rOwner.Text)"

            $env:SZA_TICKET_SOURCE = 'robot'
            Use-Session 'sess-owner' $projB
            $rIdemp = Invoke-DeviceLease -Verb Claim -Id 'avd:Owner_OK'
            Assert-That ($rIdemp.Exit -eq 0 -and $rIdemp.Outcome -ceq 'already-mine') "already-mine emulator claim must stay idempotent even while another session holds a slot: $($rIdemp.Exit) $($rIdemp.Outcome) $($rIdemp.Text)"
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-slot-1'
            $rSubagent = Invoke-DeviceLease -Verb Claim -Id 'avd:Sub_B' -Holder 'agent-b'
            Assert-That ($rSubagent.Exit -eq 3 -and $rSubagent.Outcome -ceq 'emulator-slot' -and @($rSubagent.Data.slotHolders) -contains 'avd:Owner_OK') "a different holder in the same session must count as another slot holder: $($rSubagent.Exit) $($rSubagent.Outcome) $($rSubagent.Text)"

            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-owner'
            Use-Session 'sess-robot' $projA
            $rAfter = Invoke-DeviceLease -Verb Claim -Id 'avd:Slot_New' -Reason 'after release'
            Assert-That ($rAfter.Exit -eq 0 -and $rAfter.Outcome -ceq 'claimed') "robot must succeed after release: $($rAfter.Exit) $($rAfter.Text)"
            $null = Invoke-DeviceLease -Verb Release -Id 'avd:Slot_New'

            # Missing repos.json defaults to cap 1; resources.emulator=2 allows 1/2 and refuses 2/2.
            Remove-Item -LiteralPath $regPath -Force
            Seed-Lease 'avd:Cap2_A' 'sess-cap2-1' 1 1 $true
            $rDefaultCap = Invoke-DeviceLease -Verb Claim -Id 'avd:Cap2_B'
            Assert-That ($rDefaultCap.Exit -eq 3 -and $rDefaultCap.Outcome -ceq 'emulator-slot' -and $rDefaultCap.Data.cap -eq 1) "missing repos.json must default to cap 1: $($rDefaultCap.Exit) $($rDefaultCap.Outcome)"
            [IO.File]::WriteAllText($regPath, '{"resources":{"emulator":2}}', $utf8)
            $rCap2Ok = Invoke-DeviceLease -Verb Claim -Id 'avd:Cap2_B'
            Assert-That ($rCap2Ok.Exit -eq 0 -and $rCap2Ok.Outcome -ceq 'claimed') "robot must succeed at 1/2: $($rCap2Ok.Exit) $($rCap2Ok.Text)"
            $null = Invoke-DeviceLease -Verb Release -Id 'avd:Cap2_B'
            Seed-Lease 'avd:Cap2_C' 'sess-cap2-2' 1 1 $true
            $rCap2Full = Invoke-DeviceLease -Verb Claim -Id 'avd:Cap2_D'
            Assert-That ($rCap2Full.Exit -eq 3 -and $rCap2Full.Outcome -ceq 'emulator-slot' -and $rCap2Full.Data.heldCount -eq 2 -and $rCap2Full.Data.cap -eq 2) "robot must be refused at 2/2: $($rCap2Full.Exit) $($rCap2Full.Outcome) $($rCap2Full.Text)"
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-cap2-1'
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-cap2-2'
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-robot'
        }
        finally {
            $env:SZA_TICKET_SOURCE = $prevSource
            $env:SZA_DEVICE_FREE_MEMORY_GB = $prevFree
            if (Test-Path -LiteralPath $regPath) { Remove-Item -LiteralPath $regPath -Force }
        }
    }
    Run-Case '23. a second robot emulator needs free memory; one is always allowed and two is the most' {
        $regPath = Join-Path $portfolio 'repos.json'
        $prevSource = $env:SZA_TICKET_SOURCE
        $prevFree = $env:SZA_DEVICE_FREE_MEMORY_GB
        try {
            $devDir = Join-Path $portfolio 'devices'
            if (Test-Path -LiteralPath $devDir) { Get-ChildItem -LiteralPath $devDir -Filter '*.json' | Remove-Item -Force }
            $env:SZA_TICKET_SOURCE = 'robot'
            Use-Session 'sess-mem' $projA
            [IO.File]::WriteAllText($regPath, '{"resources":{"emulator":3}}', $utf8)
            $env:SZA_DEVICE_FREE_MEMORY_GB = '1'
            $first = Invoke-DeviceLease -Verb Claim -Id 'avd:Mem_First'
            Assert-That ($first.Exit -eq 0) "the first emulator must not depend on memory: $($first.Exit) $($first.Text)"
            $null = Invoke-DeviceLease -Verb Release -Id 'avd:Mem_First'
            Seed-Lease 'avd:Mem_A' 'sess-mem-1' 1 1 $true
            foreach ($case in @(@('12', 0), @('11.9', 3), @('unreadable', 3))) {
                $env:SZA_DEVICE_FREE_MEMORY_GB = $case[0]
                $r = Invoke-DeviceLease -Verb Claim -Id 'avd:Mem_B'
                Assert-That ($r.Exit -eq $case[1] -and ($r.Exit -eq 0 -or $r.Data.cap -eq 1)) "free '$($case[0])' GB at default 12: $($r.Exit) $($r.Text)"
                $null = Invoke-DeviceLease -Verb Release -Id 'avd:Mem_B'
            }
            [IO.File]::WriteAllText($regPath, '{"resources":{"emulator":3,"emulatorSecondMinFreeGb":20}}', $utf8)
            $env:SZA_DEVICE_FREE_MEMORY_GB = '19'
            $low = Invoke-DeviceLease -Verb Claim -Id 'avd:Mem_B'
            Assert-That ($low.Exit -eq 3 -and $low.Outcome -ceq 'emulator-slot') "19 GB under a 20 GB limit must be refused: $($low.Exit) $($low.Text)"
            $env:SZA_DEVICE_FREE_MEMORY_GB = '64'
            $ok = Invoke-DeviceLease -Verb Claim -Id 'avd:Mem_B'
            Assert-That ($ok.Exit -eq 0) "64 GB must allow the second: $($ok.Exit) $($ok.Text)"
            $null = Invoke-DeviceLease -Verb Release -Id 'avd:Mem_B'
            Seed-Lease 'avd:Mem_C' 'sess-mem-2' 1 1 $true
            $third = Invoke-DeviceLease -Verb Claim -Id 'avd:Mem_D'
            Assert-That ($third.Exit -eq 3 -and $third.Data.cap -eq 2) "a third emulator must be refused: $($third.Exit) $($third.Text)"
            $env:SZA_DEVICE_FREE_MEMORY_GB = $null
            $live = Get-DeviceFreeMemoryGb
            Assert-That ($live -gt 0) "the live reading must return a number: '$live'"
        }
        finally {
            $env:SZA_TICKET_SOURCE = $prevSource
            $env:SZA_DEVICE_FREE_MEMORY_GB = $prevFree
            if (Test-Path -LiteralPath $devDir) { Get-ChildItem -LiteralPath $devDir -Filter '*.json' | Remove-Item -Force }
            if (Test-Path -LiteralPath $regPath) { Remove-Item -LiteralPath $regPath -Force }
        }
    }
    Run-Case '24. CLI resolves running emulator serials to avd:<name> and honours AVD and legacy leases' {
        $regPath = Join-Path $portfolio 'repos.json'
        $nodeMapPath = Join-Path $scratch 'emu-nodes.json'
        $prevAdb = $env:SZA_ANDROID_ADB
        $prevSource = $env:SZA_TICKET_SOURCE
        $prevFree = $env:SZA_DEVICE_FREE_MEMORY_GB
        $cli = Join-Path $harness 'devices\device-lease.ps1'
        $global:SzaAliasLog = [Collections.Generic.List[string]]::new()
        $global:SzaAliasEmus = [Collections.Generic.List[string]]::new()
        function global:Invoke-AliasStubAdb {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'devices') { 'List of devices attached'; foreach ($e in $global:SzaAliasEmus) { "$e`tdevice" }; return }
            if ("$args" -match '^-s (\S+) emu avd name$') {
                if ($Matches[1] -eq 'emulator-5560') { 'Wear_OS_Large_Round'; 'OK'; return }
                $global:LASTEXITCODE = 1
                "error: device '$($Matches[1])' not found"
                return
            }
            if ("$args" -match '^-s (\S+) emu kill$') { $global:SzaAliasLog.Add("kill $($Matches[1])"); [void]$global:SzaAliasEmus.Remove($Matches[1]); return }
        }
        try {
            $devDir = Join-Path $portfolio 'devices'
            if (Test-Path -LiteralPath $devDir) { Get-ChildItem -LiteralPath $devDir -Filter '*.json' | Remove-Item -Force }
            $env:SZA_ANDROID_ADB = 'function:Invoke-AliasStubAdb'
            $env:SZA_TICKET_SOURCE = $null
            $env:SZA_DEVICE_FREE_MEMORY_GB = '64'
            $global:SzaAliasEmus.Add('emulator-5560')
            [IO.File]::WriteAllText($nodeMapPath, '{"nodes":[{"id":"watch-emu","kind":"android-emulator","adbSerial":"emulator-5560"}]}', $utf8)

            # Live foreign AVD lease blocks Claim by serial (text, JSON, -NodeMap, all-or-nothing, -Any, Rest, Release).
            Seed-Lease 'avd:Wear_OS_Large_Round' 'sess-avd-holder' 1 1 $true
            Use-Session 'sess-caller' $projB
            $json = & $cli -Verb Claim -Id 'emulator-5560' -Json
            $code = $LASTEXITCODE
            $obj = ($json -join '') | ConvertFrom-Json
            Assert-That ($code -eq 3 -and $obj.outcome -ceq 'claim-lost' -and $obj.id -ceq 'avd:Wear_OS_Large_Round' -and $obj.heldBy -ceq 'sess-avd-holder') "serial claim must lose to AVD lease: $code $($json -join '')"
            Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'emulator-5560'))) 'lost serial claim must write no serial lease file'

            $text = @(& $cli -Verb Claim -Id 'emulator-5560') -join "`n"
            Assert-That ($LASTEXITCODE -eq 3 -and $text -like '*avd:Wear_OS_Large_Round*' -and $text -like '*seeded*') "claim text must name AVD and holder: $LASTEXITCODE $text"

            $env:SZA_TICKET_SOURCE = 'robot'
            [IO.File]::WriteAllText($regPath, '{"resources":{"emulator":1}}', $utf8)
            $rRobot = (@(& $cli -Verb Claim -Id 'emulator-5560' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 3 -and $rRobot.outcome -ceq 'emulator-slot' -and @($rRobot.slotHolders) -contains 'avd:Wear_OS_Large_Round') "robot serial claim must report emulator-slot on AVD: $LASTEXITCODE $($rRobot | ConvertTo-Json -Compress)"
            $env:SZA_TICKET_SOURCE = $null

            $rNode = (@(& $cli -Verb Claim -NodeMap $nodeMapPath -Node 'watch-emu' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 3 -and $rNode.id -ceq 'avd:Wear_OS_Large_Round') "-NodeMap adbSerial must resolve to AVD: $LASTEXITCODE $($rNode | ConvertTo-Json -Compress)"

            $null = & $cli -Verb Claim -Id 'emulator-5560,PHONE_ROLL' -Json
            Assert-That ($LASTEXITCODE -eq 3 -and -not (Test-Path -LiteralPath (Get-LeaseFile 'PHONE_ROLL'))) 'all-or-nothing must roll back phone on AVD collision'

            $rAny = (@(& $cli -Verb Claim -Id 'emulator-5560,PHONE_ANY' -Any -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and $rAny.id -ceq 'PHONE_ANY') "-Any must skip held emulator serial: $LASTEXITCODE $($rAny | ConvertTo-Json -Compress)"
            $null = & $cli -Verb Release -Id 'PHONE_ANY'

            $st = (@(& $cli -Verb Status -Id 'emulator-5560' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and @($st).Count -eq 1 -and @($st)[0].id -ceq 'avd:Wear_OS_Large_Round') "Status -Id serial must match AVD: $LASTEXITCODE $($st | ConvertTo-Json -Compress)"
            $ls = @(& $cli -Verb List -Id 'emulator-5560')
            Assert-That ($LASTEXITCODE -eq 0 -and $ls -contains 'avd:Wear_OS_Large_Round') "List -Id serial must match AVD: $LASTEXITCODE $($ls -join ',')"

            $restOut = @(& $cli -Verb Rest -Id 'emulator-5560') -join "`n"
            Assert-That ($LASTEXITCODE -eq 0 -and $restOut -like '*avd:Wear_OS_Large_Round is in use*' -and $global:SzaAliasLog.Count -eq 0) "Rest -Id serial must leave held AVD running: $restOut"

            $null = & $cli -Verb Release -Id 'emulator-5560'
            Assert-That ($LASTEXITCODE -eq 4 -and (Test-Path -LiteralPath (Get-LeaseFile 'avd:Wear_OS_Large_Round'))) 'foreign Release -Id serial must exit 4'

            # Free AVD: Claim by serial takes avd:<name>, re-claim is already-mine, Release by serial shuts it down and frees it.
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-avd-holder'
            $rClaim = (@(& $cli -Verb Claim -Id 'emulator-5560' -Reason 'own run' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and $rClaim.id -ceq 'avd:Wear_OS_Large_Round' -and (Test-Path -LiteralPath (Get-LeaseFile 'avd:Wear_OS_Large_Round')) -and -not (Test-Path -LiteralPath (Get-LeaseFile 'emulator-5560'))) "free serial claim must store AVD lease: $LASTEXITCODE $($rClaim | ConvertTo-Json -Compress)"
            $rReclaim = (@(& $cli -Verb Claim -Id 'emulator-5560' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and $rReclaim.outcome -ceq 'already-mine' -and $rReclaim.id -ceq 'avd:Wear_OS_Large_Round') 're-claim by serial must be already-mine'
            $null = & $cli -Verb Release -Id 'emulator-5560'
            Assert-That ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath (Get-LeaseFile 'avd:Wear_OS_Large_Round')) -and ($global:SzaAliasLog -join ',') -ceq 'kill emulator-5560') "Release by serial must rest and drop AVD lease: $($global:SzaAliasLog -join ',')"

            # Legacy serial lease held by a foreign session still blocks Claim by serial.
            Seed-Lease 'emulator-5560' 'sess-legacy' 1 1 $true
            $rLegacy = (@(& $cli -Verb Claim -Id 'emulator-5560' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 3 -and $rLegacy.outcome -ceq 'claim-lost' -and $rLegacy.id -ceq 'emulator-5560' -and $rLegacy.heldBy -ceq 'sess-legacy') "legacy serial lease must still block claim: $LASTEXITCODE $($rLegacy | ConvertTo-Json -Compress)"
            Assert-That (-not (Test-Path -LiteralPath (Get-LeaseFile 'avd:Wear_OS_Large_Round'))) 'legacy collision must write no AVD lease'
            $null = Invoke-DeviceLease -Verb Release -All -OwnerSessionId 'sess-legacy'

            # Unresolvable serial falls back to literal serial key.
            $rMiss = (@(& $cli -Verb Claim -Id 'emulator-5562' -Json) -join '') | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and $rMiss.id -ceq 'emulator-5562' -and (Test-Path -LiteralPath (Get-LeaseFile 'emulator-5562'))) "adb-miss must fall back to literal serial: $LASTEXITCODE $($rMiss | ConvertTo-Json -Compress)"
            $null = & $cli -Verb Release -Id 'emulator-5562' -KeepRunning
        }
        finally {
            $env:SZA_ANDROID_ADB = $prevAdb
            $env:SZA_TICKET_SOURCE = $prevSource
            $env:SZA_DEVICE_FREE_MEMORY_GB = $prevFree
            if (Test-Path -LiteralPath $regPath) { Remove-Item -LiteralPath $regPath -Force }
            if (Test-Path -LiteralPath $devDir) { Get-ChildItem -LiteralPath $devDir -Filter '*.json' | Remove-Item -Force }
            Remove-Item function:global:Invoke-AliasStubAdb -ErrorAction SilentlyContinue
            Remove-Variable -Scope Global -Name SzaAliasLog, SzaAliasEmus -ErrorAction SilentlyContinue
        }
    }
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}
Write-Host ("{0} cases, {1} passed, {2} failed, {3:N1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
