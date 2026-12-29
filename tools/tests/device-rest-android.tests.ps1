#requires -Version 7.0
<#
.SYNOPSIS
    Fast hermetic contract suite for physical Android mute-on-claim and quiet/audio-verify/mute/sleep on device release (CANONR-1487, CANONR-1490).

.DESCRIPTION
    Exercises Get-AndroidActiveAudioFromDump, Resolve-DeviceRestAndroidPackages, Invoke-AndroidDeviceMuteMedia,
    Invoke-DevicePrepare, Invoke-AndroidDeviceQuiet, Stop-LeasedAndroidDevice, Invoke-DeviceRest, and
    device-lease.ps1 Claim/Release/Rest against scratch directories and an in-process adb stub. No real adb server,
    phone, tablet, or emulator is touched.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$devicesDir = Join-Path $repoRoot 'tools/harness/devices'
$cliPath = Join-Path $devicesDir 'device-lease.ps1'

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('device-rest-android-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$portfolio = Join-Path $scratch 'portfolio'
$profileHome = Join-Path $scratch 'home'
$projA = Join-Path $scratch 'proj-a'
$projB = Join-Path $scratch 'proj-b'
New-Item -ItemType Directory -Path $portfolio, $profileHome, $projA, $projB | Out-Null
$utf8 = [System.Text.UTF8Encoding]::new($false)

$saved = @{}
foreach ($k in 'SZA_PORTFOLIO_ROOT', 'SZA_PROJECT_ROOT', 'SZA_AGENT_ID', 'USERPROFILE', 'SZA_DEVICE_HOLDER', 'SZA_STAGE_HYPERV', 'SZA_STAGE_CONFIG', 'SZA_ANDROID_ADB', 'SZA_TICKET_SOURCE', 'FILEDO_CLI_DISABLE') {
    $saved[$k] = [Environment]::GetEnvironmentVariable($k)
}

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Seed-Lease([string]$Key, [string]$Session, [string]$Project, [int]$ClaimedMinutesAgo = 5, [int]$QuietMinutes = 1) {
    $dir = Join-Path $portfolio 'devices'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $transcripts = Join-Path $profileHome '.claude/projects/p'
    if (-not (Test-Path -LiteralPath $transcripts)) { New-Item -ItemType Directory -Path $transcripts | Out-Null }
    $transcript = Join-Path $transcripts "$Session.jsonl"
    [IO.File]::WriteAllText($transcript, "{}`n", $utf8)
    (Get-Item -LiteralPath $transcript).LastWriteTime = (Get-Date).AddMinutes(-$QuietMinutes)
    $claimed = [DateTimeOffset]::UtcNow.AddMinutes(-$ClaimedMinutesAgo).ToUnixTimeMilliseconds()
    $seen = [DateTimeOffset]::UtcNow.AddMinutes(-$QuietMinutes).ToUnixTimeMilliseconds()
    $rec = [ordered]@{
        schema = 1; id = $Key; sessionId = $Session; holder = ''; project = $Project; host = 'TESTHOST'; pid = $PID
        reason = 'test-walk'; claimedAt = $claimed; lastSeenAt = $seen; transcriptPath = $transcript
    }
    [IO.File]::WriteAllText((Join-Path $dir (($Key -replace ':', '_') + '.json')), ($rec | ConvertTo-Json -Compress), $utf8)
}

$restKeyRegex = [regex]'^device-rest:\s*(?<key>[A-Za-z0-9][A-Za-z0-9._:-]{0,95})\s+(?<detail>.*)$'

try {
    [IO.File]::WriteAllText((Join-Path $projA '.sza-profile.json'), (@{
                version = '1'; projectName = 'AlphaApp'; envPrefix = 'SZA'
                android = @{ packageId = 'com.example.alpha' }
            } | ConvertTo-Json -Depth 6), $utf8)
    [IO.File]::WriteAllText((Join-Path $projB '.sza-profile.json'), (@{
                version = '1'; projectName = 'BetaApp'; envPrefix = 'SZA'
                android = @{ packageId = 'com.example.beta'; debugPackageId = 'com.example.beta.dev' }
            } | ConvertTo-Json -Depth 6), $utf8)
    [IO.File]::WriteAllText((Join-Path $portfolio 'repos.json'), (@{
                repos = @(
                    @{ key = 'alpha'; path = $projA }
                    @{ key = 'beta'; path = $projB }
                )
            } | ConvertTo-Json -Depth 6), $utf8)

    $env:SZA_PORTFOLIO_ROOT = $portfolio
    $env:SZA_PROJECT_ROOT = $projA
    $env:SZA_AGENT_ID = 'sess-rest-a'
    $env:USERPROFILE = $profileHome
    $env:SZA_DEVICE_HOLDER = $null
    $env:SZA_STAGE_CONFIG = $null
    $env:SZA_TICKET_SOURCE = $null
    $env:FILEDO_CLI_DISABLE = '1'
    $env:SZA_STAGE_HYPERV = Join-Path $scratch 'hyperv-stub.ps1'
    [IO.File]::WriteAllText($env:SZA_STAGE_HYPERV, '$global:SzaRestStubLog.Add("vm:$args")', $utf8)

    $global:SzaRestStubLog = [Collections.Generic.List[string]]::new()
    $global:SzaRestStubOnline = [Collections.Generic.List[string]]::new()
    $global:SzaRestStubAudioDump = ''
    $global:SzaRestStubHwMap = @{}
    $global:SzaRestStubAvdMap = @{}
    $global:SzaRestStubMediaVol = @{}
    $global:SzaRestStubMediaMode = @{}
    function global:Invoke-RestAndroidStubAdb {
        $global:LASTEXITCODE = 0
        $all = @($args)
        $global:SzaRestStubLog.Add("adb:$($all -join ' ')")
        if ($all.Count -ge 1 -and $all[0] -eq 'devices') {
            'List of devices attached'
            foreach ($s in $global:SzaRestStubOnline) { "$s`tdevice" }
            return
        }
        if ($all.Count -ge 2 -and $all[0] -eq '-s') {
            $ser = $all[1]
            $rest = @($all | Select-Object -Skip 2)
            if ($rest.Count -ge 3 -and $rest[0] -eq 'emu' -and $rest[1] -eq 'avd' -and $rest[2] -eq 'name') {
                if ($global:SzaRestStubAvdMap.ContainsKey($ser)) { $global:SzaRestStubAvdMap[$ser]; 'OK'; return }
                $global:LASTEXITCODE = 1; return
            }
            if ($rest.Count -ge 2 -and $rest[0] -eq 'emu' -and $rest[1] -eq 'kill') {
                [void]$global:SzaRestStubOnline.Remove($ser)
                $global:SzaRestStubLog.Add("kill:$ser")
                return
            }
            if ($rest.Count -ge 2 -and $rest[0] -eq 'shell') {
                $cmd = ($rest | Select-Object -Skip 1) -join ' '
                if ($cmd -eq 'getprop ro.serialno' -or $cmd -eq 'getprop ro.boot.serialno') {
                    if ($global:SzaRestStubHwMap.ContainsKey($ser)) { $global:SzaRestStubHwMap[$ser] }
                    return
                }
                if ($cmd -eq 'dumpsys audio') {
                    if ($global:SzaRestStubAudioDump) { Write-Output $global:SzaRestStubAudioDump }
                    return
                }
                $volKey = if ($global:SzaRestStubHwMap.ContainsKey($ser) -and $global:SzaRestStubHwMap[$ser]) { $global:SzaRestStubHwMap[$ser] } else { $ser }
                $volMode = if ($global:SzaRestStubMediaMode.ContainsKey($volKey)) { $global:SzaRestStubMediaMode[$volKey] } elseif ($global:SzaRestStubMediaMode.ContainsKey($ser)) { $global:SzaRestStubMediaMode[$ser] } else { 'normal' }
                $volVal = if ($global:SzaRestStubMediaVol.ContainsKey($volKey)) { [string]$global:SzaRestStubMediaVol[$volKey] } elseif ($global:SzaRestStubMediaVol.ContainsKey($ser)) { [string]$global:SzaRestStubMediaVol[$ser] } else { '0' }
                if ($cmd -eq 'cmd media_session volume --stream 3 --get' -or $cmd -eq 'media volume --stream 3 --get') {
                    if ($volMode -eq 'unreadable') { Write-Output "Error: Can't find service: media_session"; $global:LASTEXITCODE = 1; return }
                    if ($volMode -eq 'fallback-media' -and $cmd -like 'cmd media_session*') { Write-Output "Can't find service: media_session"; $global:LASTEXITCODE = 1; return }
                    Write-Output '[v] will control stream=3 (STREAM_MUSIC)'
                    Write-Output "[v] volume is $volVal in range [0..15]"
                    return
                }
                if ($cmd -match '^(?:cmd media_session volume|media volume) --stream 3 --set (\d+)$') {
                    $newVol = $Matches[1]
                    if ($volMode -eq 'unreadable') { Write-Output "Error: Can't find service: media_session"; $global:LASTEXITCODE = 1; return }
                    if ($volMode -eq 'fallback-media' -and $cmd -like 'cmd media_session*') { Write-Output "Can't find service: media_session"; $global:LASTEXITCODE = 1; return }
                    if ($volMode -eq 'stuck') { Write-Output "[v] will set volume to $newVol"; return }
                    $global:SzaRestStubMediaVol[$volKey] = $newVol
                    Write-Output "[v] will set volume to $newVol"
                    return
                }
                if ($cmd -eq 'settings get system volume_music_speaker') {
                    if ($volMode -eq 'unreadable') { Write-Output 'null' } else { Write-Output $volVal }
                    return
                }
            }
        }
    }
    $env:SZA_ANDROID_ADB = 'function:Invoke-RestAndroidStubAdb'

    . (Join-Path $devicesDir '_device-lease.ps1')
    . (Join-Path $devicesDir '_device-rest.ps1')

    Run-Case '1. Get-AndroidActiveAudioFromDump parses active players/recordings and ignores event history' {
        $empty = Get-AndroidActiveAudioFromDump -Text ''
        Assert-That (-not $empty.active -and $empty.players.Count -eq 0 -and $empty.recordings.Count -eq 0) 'empty dump must be inactive'

        $historyOnly = @'
PlaybackActivityMonitor dump time: 23:00:00
  AudioPlaybackConfiguration piid:10 type:android.media.AudioTrack u/pid:10100/2001 state:idle
  AudioPlaybackConfiguration piid:11 type:android.media.AudioTrack u/pid:10100/2001 state:paused
  AudioPlaybackConfiguration piid:12 type:android.media.AudioTrack u/pid:10100/2001 state:stopped
  AudioPlaybackConfiguration piid:13 type:android.media.AudioTrack u/pid:10100/2001 state:released
  Playback events:
    12-29 22:59:00:000 player piid:10 state:started uid:10100 pkg:com.example.alpha
    AudioPlaybackConfiguration piid:99 type:android.media.AudioTrack u/pid:10100/2001 state:started
RecordActivityMonitor dump time: 23:00:00
  riid 4; active ? false
    pack:com.example.alpha uid:10100 src:MIC
  Record events:
    12-29 22:59:10:000 rec start riid:4 uid:10100 pack:com.example.alpha
    riid 88; active ? true
'@
        $hRes = Get-AndroidActiveAudioFromDump -Text $historyOnly
        Assert-That (-not $hRes.active -and $hRes.players.Count -eq 0 -and $hRes.recordings.Count -eq 0) "history/inactive lines must not match: $($hRes | ConvertTo-Json -Compress)"

        $activeDump = @'
PlaybackActivityMonitor dump time: 23:01:00
  AudioPlaybackConfiguration piid:15 type:android.media.AudioTrack u/pid:10234/5678 state:started pkg:com.example.alpha
  AudioPlaybackConfiguration piid:16 type:OpenSL ES AudioPlayer u/pid:10234/5679 state:started
  AudioPlaybackConfiguration piid:17 type:android.media.AudioTrack u/pid:10234/5680 state:paused
RecordActivityMonitor dump time: 23:01:00
  riid 7; active ? true
    pack:com.example.beta clientUid:10300 pid:7777 src:MIC
  riid 8; active ? false
    pack:com.example.ignored src:CAMCORDER
  AudioRecordingConfiguration riid:9 active:true pack:com.example.gamma src:VOICE_RECOGNITION
AudioFocus:
  AudioPlaybackConfiguration piid:77 type:android.media.AudioTrack u/pid:1/1 state:started
'@
        $aRes = Get-AndroidActiveAudioFromDump -Text $activeDump
        Assert-That ($aRes.active -and $aRes.players.Count -eq 2 -and $aRes.recordings.Count -eq 2) "expected 2 players + 2 recordings, got p=$($aRes.players.Count) r=$($aRes.recordings.Count)"
        Assert-That ($aRes.players[0].piid -eq '15' -and $aRes.players[0].uid -eq '10234' -and $aRes.players[0].pid -eq '5678' -and $aRes.players[0].package -eq 'com.example.alpha') 'first player metadata mismatch'
        Assert-That ($aRes.players[1].type -eq 'OpenSL ES AudioPlayer') "OpenSL type mismatch: '$($aRes.players[1].type)'"
        Assert-That ($aRes.recordings[0].riid -eq '7' -and $aRes.recordings[0].package -eq 'com.example.beta' -and $aRes.recordings[0].uid -eq '10300' -and $aRes.recordings[0].pid -eq '7777' -and $aRes.recordings[0].src -eq 'MIC') 'active riid detail mismatch'
        Assert-That ($aRes.recordings[1].riid -eq '9' -and $aRes.recordings[1].package -eq 'com.example.gamma') 'standalone recording mismatch'
    }

    Run-Case '2. Release on Wi-Fi Android serial force-stops project packages, checks audio, sleeps screen, never clears data' {
        $global:SzaRestStubLog.Clear()
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubOnline.Add('192.168.1.50:5555')
        $global:SzaRestStubAudioDump = "PlaybackActivityMonitor:`n  AudioPlaybackConfiguration piid:5 type:android.media.AudioTrack state:stopped`n"
        $env:SZA_AGENT_ID = 'sess-wifi'
        $env:SZA_PROJECT_ROOT = $projA
        $null = & $cliPath -Verb Claim -Id '192.168.1.50:5555' -Reason 'audio-test'
        Assert-That ($LASTEXITCODE -eq 0) 'claim failed'
        $global:SzaRestStubLog.Clear()
        $out = @(& $cliPath -Verb Release -Id '192.168.1.50:5555')
        $code = $LASTEXITCODE
        $joined = $out -join "`n"
        Assert-That ($code -eq 0) "release failed: $code $joined"
        $restLine = @($out | Where-Object { $_ -like 'device-rest:*' })[0]
        Assert-That ($restLine -match $restKeyRegex -and $restLine -like '*quieted*' -and $restLine -like '*192.168.1.50:5555*') "unexpected device-rest line: $restLine"
        $cmds = @($global:SzaRestStubLog)
        Assert-That (@($cmds | Where-Object { $_ -eq 'adb:-s 192.168.1.50:5555 shell am force-stop com.example.alpha.debug' }).Count -eq 1) 'must force-stop debug package'
        Assert-That (@($cmds | Where-Object { $_ -eq 'adb:-s 192.168.1.50:5555 shell am force-stop com.example.alpha' }).Count -eq 1) 'must force-stop base package'
        Assert-That (@($cmds | Where-Object { $_ -eq 'adb:-s 192.168.1.50:5555 shell dumpsys audio' }).Count -eq 1) 'must check dumpsys audio'
        Assert-That (@($cmds | Where-Object { $_ -eq 'adb:-s 192.168.1.50:5555 shell input keyevent KEYCODE_SLEEP' }).Count -eq 1) 'must send KEYCODE_SLEEP'
        Assert-That (@($cmds | Where-Object { $_ -match 'pm clear|uninstall' }).Count -eq 0) 'must never clear app data or uninstall'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $portfolio 'devices/192.168.1.50_5555.json'))) 'lease file must be released'
    }

    Run-Case '3. Release -All -OwnerSessionId from unrelated folder resolves lease project via repos.json' {
        $global:SzaRestStubLog.Clear()
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubOnline.Add('TABSER01')
        $global:SzaRestStubAudioDump = ''
        $env:SZA_PROJECT_ROOT = $projA
        Seed-Lease -Key 'TABSER01' -Session 'sess-finished-beta' -Project 'beta'
        $out = @(& $cliPath -Verb Release -All -OwnerSessionId 'sess-finished-beta')
        Assert-That ($LASTEXITCODE -eq 0) "forced release failed: $($out -join "`n")"
        $cmds = @($global:SzaRestStubLog)
        Assert-That (@($cmds | Where-Object { $_ -like '*force-stop com.example.beta.dev*' }).Count -eq 1) 'must resolve beta debugPackageId from repos.json'
        Assert-That (@($cmds | Where-Object { $_ -like '*force-stop com.example.beta' }).Count -eq 1) 'must resolve beta packageId from repos.json'
        Assert-That (@($cmds | Where-Object { $_ -like '*force-stop com.example.alpha*' }).Count -eq 0) 'must never stop caller directory app'
        Assert-That (@($cmds | Where-Object { $_ -like '*KEYCODE_SLEEP*' }).Count -eq 1) 'must send KEYCODE_SLEEP'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $portfolio 'devices/TABSER01.json'))) 'finished session lease must be removed'
    }

    Run-Case '4. Active audio player or recording remaining emits left active, still sleeps screen and releases lease' {
        $global:SzaRestStubLog.Clear()
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubOnline.Add('TABSER02')
        $global:SzaRestStubAudioDump = "PlaybackActivityMonitor:`n  AudioPlaybackConfiguration piid:42 type:android.media.AudioTrack u/pid:10123/4567 state:started pkg:com.example.alpha`n"
        $env:SZA_AGENT_ID = 'sess-active'
        $env:SZA_PROJECT_ROOT = $projA
        $null = & $cliPath -Verb Claim -Id 'TABSER02' -Reason 'stuck-audio'
        $global:SzaRestStubLog.Clear()
        $out = @(& $cliPath -Verb Release -Id 'TABSER02')
        Assert-That ($LASTEXITCODE -eq 0) 'release must still exit 0'
        $restLine = @($out | Where-Object { $_ -like 'device-rest:*' })[0]
        Assert-That ($restLine -match $restKeyRegex -and $restLine -like '*left active:*' -and $restLine -like '*piid=42*') "expected left active detail: $restLine"
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like '*KEYCODE_SLEEP*' }).Count -eq 1) 'must still send KEYCODE_SLEEP'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $portfolio 'devices/TABSER02.json'))) 'lease must still be released'
    }

    Run-Case '5. -KeepRunning skips quiet; foreign release touches nothing; aliases deduplicate; non-Android skips adb; Rest -Package works' {
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubOnline.Add('USB01')
        $global:SzaRestStubOnline.Add('192.168.1.99:5555')
        $global:SzaRestStubHwMap.Clear()
        $global:SzaRestStubHwMap['192.168.1.99:5555'] = 'USB01'
        $global:SzaRestStubAudioDump = ''
        $env:SZA_PROJECT_ROOT = $projA
        $env:SZA_AGENT_ID = 'sess-owner'

        # -KeepRunning skips quiet
        $null = & $cliPath -Verb Claim -Id 'USB01'
        $global:SzaRestStubLog.Clear()
        $null = & $cliPath -Verb Release -Id 'USB01' -KeepRunning
        Assert-That ($LASTEXITCODE -eq 0 -and @($global:SzaRestStubLog | Where-Object { $_ -like '*force-stop*' -or $_ -like '*KEYCODE_SLEEP*' }).Count -eq 0) '-KeepRunning must skip quiet'

        # Foreign release refused (exit 4) touches nothing
        Seed-Lease -Key 'USB01' -Session 'sess-other' -Project 'alpha'
        $global:SzaRestStubLog.Clear()
        $null = & $cliPath -Verb Release -Id 'USB01'
        Assert-That ($LASTEXITCODE -eq 4 -and $global:SzaRestStubLog.Count -eq 0) 'foreign release must touch nothing'
        $null = & $cliPath -Verb Release -All -OwnerSessionId 'sess-other' -KeepRunning

        # USB + Wi-Fi aliases deduplicate to one quiet sequence
        $null = & $cliPath -Verb Claim -Id 'USB01,192.168.1.99:5555'
        $global:SzaRestStubLog.Clear()
        $null = & $cliPath -Verb Release -All
        Assert-That ($LASTEXITCODE -eq 0 -and @($global:SzaRestStubLog | Where-Object { $_ -like '*KEYCODE_SLEEP*' }).Count -eq 1) "aliases must quiet only once: $($global:SzaRestStubLog -join '; ')"

        # node:/browser: never invoke adb
        $null = & $cliPath -Verb Claim -Id 'node:PC1,browser:lab1'
        $global:SzaRestStubLog.Clear()
        $null = & $cliPath -Verb Release -All
        Assert-That ($LASTEXITCODE -eq 0 -and $global:SzaRestStubLog.Count -eq 0) "non-Android keys must not invoke adb: $($global:SzaRestStubLog -join '; ')"

        # Rest -Id <serial> -Package <pkg> quiets unleased device and leaves no lease
        $global:SzaRestStubLog.Clear()
        $restOut = @(& $cliPath -Verb Rest -Id 'USB01' -Package 'com.example.override')
        Assert-That ($LASTEXITCODE -eq 0 -and ($restOut -join "`n") -like '*quieted*') "Rest failed: $($restOut -join "`n")"
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -eq 'adb:-s USB01 shell am force-stop com.example.override' }).Count -eq 1) 'Rest must honour -Package'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $portfolio 'devices/USB01.json'))) 'Rest must leave no lease behind'
    }

    Run-Case '6. Mixed release rests emulator, stage VM, and physical Android while ignoring node:PC' {
        [IO.File]::WriteAllText((Join-Path $portfolio 'stage.json'), '{"stages":[{"ssh":"s1","leaseKey":"node:S1","vm":"VM1"},{"ssh":"pc","leaseKey":"node:PC"}]}', $utf8)
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubOnline.Add('emulator-5556')
        $global:SzaRestStubOnline.Add('PHONE1')
        $global:SzaRestStubAvdMap['emulator-5556'] = 'Rest_B'
        $global:SzaRestStubAudioDump = ''
        $env:SZA_AGENT_ID = 'sess-mix'
        $env:SZA_PROJECT_ROOT = $projA
        $null = & $cliPath -Verb Claim -Id 'avd:Rest_B,node:S1,node:PC,PHONE1'
        $global:SzaRestStubLog.Clear()
        $out = @(& $cliPath -Verb Release -All)
        Assert-That ($LASTEXITCODE -eq 0) "mixed release failed: $($out -join "`n")"
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -eq 'kill:emulator-5556' }).Count -eq 1) 'emulator must be killed'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -eq 'vm:VM1 save' }).Count -eq 1) 'stage VM must be saved'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like 'adb:-s PHONE1 shell am force-stop com.example.alpha.debug' }).Count -eq 1) 'PHONE1 app must be force-stopped'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like 'adb:-s PHONE1 shell input keyevent KEYCODE_SLEEP' }).Count -eq 1) 'PHONE1 screen must sleep'
    }

    Run-Case '7. Invoke-AndroidDeviceMuteMedia mutes stream 3, skips redundant set at 0, falls back, reports stuck/unreadable' {
        $global:SzaRestStubMediaVol.Clear()
        $global:SzaRestStubMediaMode.Clear()
        $global:SzaRestStubHwMap.Clear()
        $global:SzaRestStubLog.Clear()

        $global:SzaRestStubMediaVol['MUTE01'] = '7'
        $m1 = Invoke-AndroidDeviceMuteMedia -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'MUTE01'
        Assert-That ($m1.ok -and $m1.muted -and $m1.original -eq 7 -and $m1.current -eq 0 -and $m1.detail -eq 'muted media volume (was 7, now 0)') "unexpected mute result: $($m1 | ConvertTo-Json -Compress)"
        Assert-That ($global:SzaRestStubMediaVol['MUTE01'] -eq '0') 'stub stream 3 must now be 0'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -match '--stream\s+[245]\b' }).Count -eq 0) 'must never touch ring/alarm/notification streams'

        # Already muted avoids redundant --set 0
        $global:SzaRestStubLog.Clear()
        $m2 = Invoke-AndroidDeviceMuteMedia -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'MUTE01'
        Assert-That ($m2.ok -and $m2.original -eq 0 -and $m2.current -eq 0) 'already-0 mute must succeed'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like '*--set*' }).Count -eq 0) 'already-0 must not emit redundant --set'

        # Fallback to media volume
        $global:SzaRestStubMediaVol['MUTE02'] = '5'
        $global:SzaRestStubMediaMode['MUTE02'] = 'fallback-media'
        $global:SzaRestStubLog.Clear()
        $m3 = Invoke-AndroidDeviceMuteMedia -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'MUTE02'
        Assert-That ($m3.ok -and $m3.original -eq 5 -and $m3.current -eq 0) 'fallback mute must succeed'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -eq 'adb:-s MUTE02 shell media volume --stream 3 --set 0' }).Count -eq 1) 'must fall back to media volume --set 0'

        # Stuck and unreadable return ok=$false without throwing
        $global:SzaRestStubMediaVol['MUTE03'] = '4'
        $global:SzaRestStubMediaMode['MUTE03'] = 'stuck'
        $m4 = Invoke-AndroidDeviceMuteMedia -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'MUTE03'
        Assert-That (-not $m4.ok -and -not $m4.muted -and $m4.original -eq 4 -and $m4.current -eq 4) "stuck must fail cleanly: $($m4 | ConvertTo-Json -Compress)"

        $global:SzaRestStubMediaMode['MUTE04'] = 'unreadable'
        $m5 = Invoke-AndroidDeviceMuteMedia -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'MUTE04'
        Assert-That (-not $m5.ok -and -not $m5.muted -and $null -eq $m5.original -and $null -eq $m5.current) "unreadable must fail cleanly: $($m5 | ConvertTo-Json -Compress)"
    }

    Run-Case '8. Claim mutes physical stream 3, deduplicates aliases, skips non-physical, stays exit 0 offline/no-adb, ignores lost claim' {
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubHwMap.Clear()
        $global:SzaRestStubMediaVol.Clear()
        $global:SzaRestStubMediaMode.Clear()
        $global:SzaRestStubOnline.Add('CLM01')
        $global:SzaRestStubOnline.Add('192.168.1.77:5555')
        $global:SzaRestStubHwMap['192.168.1.77:5555'] = 'CLM01'
        $global:SzaRestStubMediaVol['CLM01'] = '8'
        $env:SZA_AGENT_ID = 'sess-claim-mute'
        $env:SZA_PROJECT_ROOT = $projA

        # Text mode Claim with USB + Wi-Fi aliases deduplicates to one --set 0
        $global:SzaRestStubLog.Clear()
        $textOut = @(& $cliPath -Verb Claim -Id 'CLM01,192.168.1.77:5555' -Reason 'mute-check')
        Assert-That ($LASTEXITCODE -eq 0) "claim failed: $LASTEXITCODE $($textOut -join "`n")"
        $prepLines = @($textOut | Where-Object { $_ -like 'device-prepare:*' })
        Assert-That ($prepLines.Count -eq 1 -and $prepLines[0] -eq 'device-prepare: CLM01 (CLM01) muted media volume (was 8, now 0).') "unexpected prepare lines: $($prepLines -join ' | ')"
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like '*--set 0*' }).Count -eq 1) 'aliases must mute only once'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -match '--stream\s+[245]\b' }).Count -eq 0) 'claim mute must never touch ring/alarm'

        # JSON mode Claim attaches prepared array
        $global:SzaRestStubMediaVol['CLM01'] = '9'
        $jsonRaw = @(& $cliPath -Verb Claim -Id 'CLM01' -Reason 're-claim' -Json) -join ''
        Assert-That ($LASTEXITCODE -eq 0) "json claim failed: $jsonRaw"
        $jsonObj = $jsonRaw | ConvertFrom-Json
        Assert-That (@($jsonObj.prepared).Count -eq 1 -and $jsonObj.prepared[0] -eq 'device-prepare: CLM01 (CLM01) muted media volume (was 9, now 0).') "json prepared mismatch: $jsonRaw"

        # Lost claim (exit 3) does not probe or mute target
        $global:SzaRestStubMediaVol['CLM01'] = '7'
        $env:SZA_AGENT_ID = 'sess-claim-loser'
        $global:SzaRestStubLog.Clear()
        $null = & $cliPath -Verb Claim -Id 'CLM01' -Reason 'contend' -Json
        Assert-That ($LASTEXITCODE -eq 3 -and $global:SzaRestStubLog.Count -eq 0 -and $global:SzaRestStubMediaVol['CLM01'] -eq '7') 'lost claim must not touch adb or volume'

        $env:SZA_AGENT_ID = 'sess-claim-mute'
        $null = & $cliPath -Verb Release -Id 'CLM01,192.168.1.77:5555' -KeepRunning

        # Non-physical keys skip adb and emit no prepared field
        $global:SzaRestStubLog.Clear()
        $nonPhysRaw = @(& $cliPath -Verb Claim -Id 'node:PC9,browser:lab9,avd:NoBoot,host:H9' -Json) -join ''
        Assert-That ($LASTEXITCODE -eq 0) "non-physical claim failed: $nonPhysRaw"
        $nonPhysObj = $nonPhysRaw | ConvertFrom-Json
        Assert-That ($global:SzaRestStubLog.Count -eq 0 -and -not $nonPhysObj.PSObject.Properties['prepared']) 'non-physical claim must skip adb and omit prepared'
        $null = & $cliPath -Verb Release -All -KeepRunning

        # Offline physical key stays exit 0 with no prepared field
        $global:SzaRestStubLog.Clear()
        $offRaw = @(& $cliPath -Verb Claim -Id 'OFFLINE99' -Json) -join ''
        Assert-That ($LASTEXITCODE -eq 0) "offline claim must exit 0: $offRaw"
        $offObj = $offRaw | ConvertFrom-Json
        Assert-That (-not $offObj.PSObject.Properties['prepared']) 'offline claim must omit prepared'
        $null = & $cliPath -Verb Release -All -KeepRunning

        # Absent SZA_ANDROID_ADB with no running adb.exe (stubbed process list is empty when disabled or no adb) stays exit 0
        $savedAdb = $env:SZA_ANDROID_ADB
        $prevPath = $env:PATH
        try {
            $env:SZA_ANDROID_ADB = $null
            $env:PATH = $scratch
            $global:SzaRestStubLog.Clear()
            $noAdbOut = @(& $cliPath -Verb Claim -Id 'NOADB01' -Json) -join ''
            Assert-That ($LASTEXITCODE -eq 0) "no-adb claim must exit 0: $noAdbOut"
            Assert-That ($global:SzaRestStubLog.Count -eq 0) 'no-adb claim must not call stub adb'
            $null = & $cliPath -Verb Release -All -KeepRunning
        }
        finally {
            $env:SZA_ANDROID_ADB = $savedAdb
            $env:PATH = $prevPath
        }
    }

    Run-Case '9. Release/Rest re-mute drifted stream 3, mark stuck as left active, and leave emulator volume untouched' {
        $global:SzaRestStubOnline.Clear()
        $global:SzaRestStubHwMap.Clear()
        $global:SzaRestStubMediaVol.Clear()
        $global:SzaRestStubMediaMode.Clear()
        $global:SzaRestStubAudioDump = ''
        $global:SzaRestStubOnline.Add('REL01')
        $global:SzaRestStubOnline.Add('emulator-5556')
        $env:SZA_AGENT_ID = 'sess-rel-mute'
        $env:SZA_PROJECT_ROOT = $projA

        $null = & $cliPath -Verb Claim -Id 'REL01'
        # Simulate drift during run
        $global:SzaRestStubMediaVol['REL01'] = '6'
        $global:SzaRestStubLog.Clear()
        $out = @(& $cliPath -Verb Release -Id 'REL01')
        Assert-That ($LASTEXITCODE -eq 0) "release failed: $($out -join "`n")"
        $restLine = @($out | Where-Object { $_ -like 'device-rest:*' })[0]
        Assert-That ($restLine -match $restKeyRegex -and $restLine -like '*quieted*' -and $restLine -like '*media volume muted (was 6, now 0)*') "unexpected rest line: $restLine"
        Assert-That ($global:SzaRestStubMediaVol['REL01'] -eq '0') 'release must re-mute drifted stream 3 to 0'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -match '--stream\s+[245]\b' }).Count -eq 0) 'release must never touch ring/alarm'

        # Rest re-mutes drifted stream 3
        $global:SzaRestStubMediaVol['REL01'] = '4'
        $global:SzaRestStubLog.Clear()
        $rOut = @(& $cliPath -Verb Rest -Id 'REL01')
        Assert-That ($LASTEXITCODE -eq 0) "rest failed: $($rOut -join "`n")"
        $rLine = @($rOut | Where-Object { $_ -like 'device-rest:*' })[0]
        Assert-That ($rLine -match $restKeyRegex -and $rLine -like '*quieted*' -and $rLine -like '*media volume muted (was 4, now 0)*') "unexpected Rest line: $rLine"
        Assert-That ($global:SzaRestStubMediaVol['REL01'] -eq '0') 'Rest must re-mute stream 3 to 0'

        # Stuck stream 3 emits left active while still sleeping screen and releasing lease
        $global:SzaRestStubMediaVol['REL01'] = '3'
        $global:SzaRestStubMediaMode['REL01'] = 'stuck'
        $null = & $cliPath -Verb Claim -Id 'REL01'
        $global:SzaRestStubLog.Clear()
        $sOut = @(& $cliPath -Verb Release -Id 'REL01')
        Assert-That ($LASTEXITCODE -eq 0) 'stuck-volume release must exit 0'
        $sLine = @($sOut | Where-Object { $_ -like 'device-rest:*' })[0]
        Assert-That ($sLine -match $restKeyRegex -and $sLine -like '*left active:*' -and $sLine -like '*could not mute media volume*') "expected left active for stuck volume: $sLine"
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like '*KEYCODE_SLEEP*' }).Count -eq 1) 'must still send KEYCODE_SLEEP'
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $portfolio 'devices/REL01.json'))) 'lease must still be released'

        # Invoke-AndroidDeviceQuiet on emulator leaves volume untouched
        $global:SzaRestStubMediaVol['emulator-5556'] = '11'
        $global:SzaRestStubLog.Clear()
        $eq = Invoke-AndroidDeviceQuiet -AdbPath 'Invoke-RestAndroidStubAdb' -Serial 'emulator-5556'
        Assert-That ($eq.ok -and $eq.mediaMuted -and $null -eq $eq.mediaVolume -and $global:SzaRestStubMediaVol['emulator-5556'] -eq '11') 'emulator quiet must leave media volume untouched'
        Assert-That (@($global:SzaRestStubLog | Where-Object { $_ -like '*media_session*' -or $_ -like '*media volume*' }).Count -eq 0) 'emulator quiet must not probe media volume'
    }
}
finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    Remove-Item function:global:Invoke-RestAndroidStubAdb -ErrorAction SilentlyContinue
    Remove-Variable -Scope Global -Name SzaRestStubLog, SzaRestStubOnline, SzaRestStubAudioDump, SzaRestStubHwMap, SzaRestStubAvdMap, SzaRestStubMediaVol, SzaRestStubMediaMode -ErrorAction SilentlyContinue
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("{0} cases, {1} passed, {2} failed, {3:N1} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
