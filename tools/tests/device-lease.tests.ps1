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
    stage VM it owns, leaves both with -KeepRunning, and Rest skips a held target.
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
foreach ($name in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_DEVICE_HOLDER', 'SZA_STAGE_HYPERV', 'SZA_STAGE_CONFIG', 'SZA_ANDROID_ADB') { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }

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
}
finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}
Write-Host ("{0} cases, {1} passed, {2} failed, {3:N1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
