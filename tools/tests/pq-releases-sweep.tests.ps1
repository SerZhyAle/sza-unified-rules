#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for the release views of pq (CANONR-0392, RELEASE-LEDGER 0.4 rule 7): the brief, the unbuilt backlog line
    and the probe sweep, over throwaway ledgers - no real repository, no network.

      1. pq brief shows one review per channel, ends the release block with "(+N superseded, see pq releases)" when
         older reviews were folded, and pq releases prints the superseded versions on their own line.
      2. The "closed without a build:" line of pq brief and pq status: 9 tickets absent, 10 present, the kind of the
         newest build shown (TASK-FLOW 0.36 rule 23), the biggest backlog first; the helper reads the release ledger of
         the repositories at the threshold only.
      3. pq releases -Probe: a changed, an unchanged and an unverified channel, a Play channel with the exact confirm
         command (RELEASE-LEDGER rule 12), a dry run that writes nothing, a second sweep that changes nothing, and a
         repository whose probe fails - through the real release-ledger CLI in this process with a stubbed channel.
      4. Forum threads (CANONR-0406): a 'forum-' channel is compared with the live github version of its package -
         waiting the day before a month has passed, due on the day, current, no post recorded, no github version; only a
         due thread reaches pq brief, and a store version newer than the github one is not the public version.

    Takes -KeepScratch to leave the throwaway folder for inspection.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$releases = Join-Path $SourceRoot 'tools/harness/releases'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('c0392-sweep-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null
$savedNow = $env:SZA_RELEASES_NOW
$savedStub = $env:SZA_RELEASES_PROBE_STUB

. (Join-Path $releases '_lib.ps1')
. (Join-Path $releases '_probes.ps1')
. (Join-Path $SourceRoot 'tools/harness/portfolio/lib/releases.ps1')
. (Join-Path $SourceRoot 'tools/harness/portfolio/lib/brief.ps1')

$script:n = 0
function New-Ledger([string]$Channels) {
    $script:n++
    $dir = Join-Path $scratch "l$($script:n)"
    New-Item -ItemType Directory -Path $dir | Out-Null
    if ($Channels) { [IO.File]::WriteAllText((Join-Path $dir 'channels.json'), $Channels) }
    return $dir
}
function Add-Line([string]$Dir, [string]$Line) { [IO.File]::AppendAllText((Join-Path $Dir 'history.jsonl'), $Line + "`n") }
$twoChannels = '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"github","channel":"github","repo":"o/r"},{"key":"forum-x","channel":"url","url":"https://f.example/t"}]}'
# The registry library is not loaded here; the two helpers Get-PqReleases needs are replaced by their plain form.
function Get-PqValue($Object, [string]$Name, $Default = $null) { $p = $Object.PSObject.Properties[$Name]; if ($null -eq $p) { return $Default }; return $p.Value }
function Get-PqRepoOrder($Registry) { $i = 0; @(foreach ($r in @($Registry.repos)) { [pscustomobject]@{ key = [string]$r.key; rank = 100; index = $i }; $i++ }) }
$rlCli = Join-Path $releases 'release-ledger.ps1'
function Invoke-RlCli([hashtable]$Arguments) {
    $out = & $rlCli @Arguments 2>&1
    return [pscustomobject]@{ code = $LASTEXITCODE; text = (@($out | ForEach-Object { "$_" }) -join "`n") }
}
function Get-FileSha([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

try {
    Test-Case 'pq brief shows one review per channel and counts the folded ones; pq releases lists them apart' {
        $chan = { param($key, $flights, $sup) [pscustomobject]@{ key = $key; channel = 'msstore'; kind = 'msstore'; package = 'app'; inFlight = $flights; superseded = $sup } }
        $v = { param($ver, $state) [pscustomobject]@{ version = $ver; state = $state; at = '2026-12-07T10:00:00+02:00' } }
        $rel = [pscustomobject]@{ repos = @(
                [pscustomobject]@{ key = 'filedo'; error = $null; warnings = @(); channels = @(
                        (& $chan 'msstore' @((& $v '26.1207.1149.0' 'pending')) @((& $v '26.1127.100.0' 'submitted'), (& $v '26.1117.1800.0' 'blocked'), (& $v '26.1111.217.0' 'submitted'))),
                        (& $chan 'winget' @() @()) ) },
                [pscustomobject]@{ key = 'fms-a'; error = $null; warnings = @(); channels = @((& $chan 'play' @((& $v '2.61.2040.130' 'submitted')) @((& $v '2.61.1250.223' 'submitted')))) },
                [pscustomobject]@{ key = 'plain'; error = $null; warnings = @(); channels = @((& $chan 'github' @((& $v '1.0' 'submitted')) @())) }
            ) }
        $lines = @(Get-PqBriefReleaseLines $rel)
        Assert-That ($lines[0] -ceq 'Release reviews (recorded): 3') "first line: $($lines[0])"
        Assert-That ($lines.Count -eq 5 -and $lines[1] -ceq '  filedo/msstore app | 26.1207.1149.0 (pending)' -and $lines[2] -ceq '  fms-a/play app | 2.61.2040.130 (submitted)') "reviews: $($lines -join ' / ')"
        Assert-That ($lines[-1] -ceq '(+3 superseded, see pq releases)') "last line: $($lines[-1])"
        $none = @(Get-PqBriefReleaseLines ([pscustomobject]@{ repos = @($rel.repos[2]) }))
        Assert-That ($none.Count -eq 2 -and -not ($none -join '').Contains('superseded')) "nothing folded must print no superseded line: $($none -join ' / ')"
        $sup = Format-PqReleaseSuperseded $rel.repos[0].channels[0]
        Assert-That ($sup -ceq 'superseded: submitted 26.1127.100.0 (2026-12-07); blocked 26.1117.1800.0 (2026-12-07); submitted 26.1111.217.0 (2026-12-07)') "superseded line: $sup"
        Assert-That ((Format-PqReleaseSuperseded $rel.repos[2].channels[0]) -ceq '') 'a channel with nothing superseded printed a line'
        # through the real ledger folder: the portfolio reader carries the list
        $d = New-Ledger $twoChannels
        Add-Line $d '{"at":"2026-11-11T10:00:00+02:00","key":"github","package":"app","version":"A","state":"submitted","source":"release"}'
        Add-Line $d '{"at":"2026-11-27T10:00:00+02:00","key":"github","package":"app","version":"C","state":"submitted","source":"release"}'
        $repo = Join-Path $scratch 'sup-repo'
        New-Item -ItemType Directory -Path (Join-Path $repo 'docs/releases') -Force | Out-Null
        Copy-Item (Join-Path $d '*') (Join-Path $repo 'docs/releases')
        $pq = (Get-PqReleases ([pscustomobject]@{ repos = @([pscustomobject]@{ key = 'sup'; path = $repo }) })).repos[0]
        $gh = @($pq.channels | Where-Object key -ceq 'github')[0]
        Assert-That ((($gh.inFlight | ForEach-Object version) -join ',') -ceq 'C' -and (($gh.superseded | ForEach-Object version) -join ',') -ceq 'A') 'the portfolio reader lost the superseded list'
        Assert-That ((Format-PqReleaseChannel $gh) -notmatch 'A') 'the channel line still names the superseded version'
    }

    Test-Case 'the unbuilt backlog line: 9 absent, 10 present, the kind of the newest build shown' {
        $entry = { param($n, $at, $kind, $avail) [ordered]@{ available = $avail; why = ''; lastBuiltAt = $at; lastKind = $kind; implemented = $n; sinceBuild = $n } }
        $c = [ordered]@{ nine = (& $entry 9 '2026-12-11T10:00:00' 'release' $true); fmsa = (& $entry 12 '2026-12-11T10:00:00' 'debug' $true); win = (& $entry 48 '2026-11-27T09:00:00' 'release' $true); off = (& $entry 99 '' '' $false) }
        $line = Format-PqClosedUnbuiltLine $c
        Assert-That ($line -ceq 'closed without a build: win 48 since 2026-11-27 (release), fmsa 12 since 2026-12-11 (debug)') "the line: $line"
        Assert-That ((Format-PqClosedUnbuiltLine ([ordered]@{ nine = (& $entry 9 '2026-12-11T10:00:00' 'debug' $true) })) -ceq '') 'nine tickets printed a line'
        Assert-That ((Format-PqClosedUnbuiltLine ([ordered]@{ ten = (& $entry 10 '2026-12-11T10:00:00' 'test' $true) })) -ceq 'closed without a build: ten 10 since 2026-12-11 (test)') 'ten tickets did not print, or the kind is missing'
        Assert-That ((Format-PqClosedUnbuiltLine ([ordered]@{})) -ceq '') 'an empty figure printed a line'
        # the real figure carries the kind of the newest build of any kind (TASK-FLOW 0.36 rule 23)
        $builds = @(
            [pscustomobject]@{ package = 'app'; flavor = 'x64'; kind = 'release'; version = '1.0'; builtAt = '2026-11-10T12:00:00' },
            [pscustomobject]@{ package = 'app'; flavor = 'x64'; kind = 'debug'; version = '1.1'; builtAt = '2026-11-12T12:00:00' })
        $rows = @(1..10 | ForEach-Object { [pscustomobject]@{ repo = 'a'; id = "S$_"; status = 'Implemented'; updated = '2026-11-13 10:00' } })
        $rel = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'a'; hasLedger = $true; error = $null; builds = $builds }) }
        $real = Get-PqClosedUnbuilt -Releases $rel -Tickets $rows -Skipped @()
        Assert-That ($real.a.lastKind -ceq 'debug' -and $real.a.sinceBuild -eq 10) "the kind is '$($real.a.lastKind)', figure $($real.a.sinceBuild)"
        Assert-That ((Format-PqClosedUnbuiltLine $real) -ceq 'closed without a build: a 10 since 2026-11-12 (debug)') "the real line: $(Format-PqClosedUnbuiltLine $real)"
        # the backlog helper reads the release ledgers of the repositories at the threshold only
        $repoA = Join-Path $scratch 'unbuilt-a'
        New-Item -ItemType Directory -Path (Join-Path $repoA 'docs/releases') -Force | Out-Null
        Set-RlBuild -Dir (Join-Path $repoA 'docs/releases') -Build ([ordered]@{ package = 'app'; flavor = 'x64'; kind = 'debug'; version = '1.1'; builtAt = '2026-11-12T12:00:00' })
        $reg = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'a'; path = $repoA }, [pscustomobject]@{ key = 'b'; path = (Join-Path $scratch 'no-such-repo') }) }
        $bRows = @(1..9 | ForEach-Object { [pscustomobject]@{ repo = 'b'; id = "S$_"; status = 'Implemented'; updated = '2026-11-13 10:00' } })
        $back = Get-PqUnbuiltBacklog -Registry $reg -Rows @($rows + $bRows) -Skipped @()
        Assert-That ($back.Contains('a') -and -not $back.Contains('b') -and $back['a'].sinceBuild -eq 10) "the backlog helper: $(@($back.Keys) -join ',')"
    }

    Test-Case 'pq releases -Probe: changed, unchanged and unverified channels, the Play confirm command, a dry run, a failed probe' {
        $repo = Join-Path $scratch 'sweep-repo'
        $rd = Join-Path $repo 'docs/releases'
        New-Item -ItemType Directory -Path $rd -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $rd 'channels.json'), '{"schema":"1","packages":[{"id":"app"}],"channels":[{"key":"github","channel":"github","repo":"o/r"},{"key":"forum-x","channel":"url","url":"https://f.example/t"},{"key":"vr-x","channel":"meta-horizon"},{"key":"play","channel":"play","id":"com.x","track":"production"}]}')
        Add-Line $rd '{"at":"2026-11-01T10:00:00+02:00","key":"github","package":"app","version":"1.0","state":"live","source":"release"}'
        Add-Line $rd '{"at":"2026-11-02T10:00:00+02:00","key":"forum-x","package":"app","version":"1.0","state":"submitted","source":"manual"}'
        Add-Line $rd '{"at":"2026-12-02T10:00:00+02:00","key":"play","package":"app","version":"2.0","state":"submitted","source":"manual"}'
        $stub = Join-Path $scratch 'sweep-stub.json'
        [IO.File]::WriteAllText($stub, '{"github":{"ok":true,"observed":[{"version":"1.0","state":"live"},{"version":"1.1","state":"pending"}]},"forum-x":{"ok":true,"observed":[{"version":"1.0","state":"submitted"}]},"vr-x":{"ok":false,"reason":"confirmed by hand"},"play":{"ok":true,"observed":[],"diagnostics":[{"kind":"play-track","app":"com.x","track":"production","release":"2.0","status":"inProgress","versionCodes":["200"],"rollout":0.2,"claim":"none"}]}}')
        $env:SZA_RELEASES_PROBE_STUB = $stub
        $env:SZA_RELEASES_NOW = '2026-12-10T10:00:00+02:00'
        $histPath = Join-Path $rd 'history.jsonl'
        $h0 = Get-FileSha $histPath
        $runner = { param($RepoPath, $Dry)
            $a = @{ Verb = 'probe'; RepoRoot = $RepoPath }
            if ($Dry) { $a.DryRun = $true }
            $o = Invoke-RlCli $a
            [pscustomobject]@{ code = $o.code; lines = @($o.text -split "`n") } }
        $releases = Get-PqReleases ([pscustomobject]@{ repos = @([pscustomobject]@{ key = 'sweep'; path = $repo }, [pscustomobject]@{ key = 'bare'; path = (Join-Path $scratch 'no-such-repo') }) })
        $dry = Invoke-PqReleasesProbe -Releases $releases -DryRun -Runner $runner
        Assert-That ($dry.failed -eq 0) "a dry run failed: $($dry.lines -join ' / ')"
        Assert-That ((Get-FileSha $histPath) -ceq $h0) 'a dry run wrote to history.jsonl'
        Assert-That (($dry.lines -join "`n") -match 'github\s+changed: 1\.1 pending' -and ($dry.lines -join "`n") -match '\(dry run, nothing written\)') "dry run lines: $($dry.lines -join ' / ')"
        $real = Invoke-PqReleasesProbe -Releases $releases -Runner $runner
        $by = @{}; foreach ($r in $real.results) { $by[$r.key] = $r }
        Assert-That ($by['github'].result -ceq 'changed' -and $by['github'].detail -match '1\.1 pending') "github: $($by['github'].result) $($by['github'].detail)"
        Assert-That ($by['forum-x'].result -ceq 'unchanged') "forum-x: $($by['forum-x'].result)"
        Assert-That ($by['vr-x'].result -ceq 'unverified' -and $by['vr-x'].detail -match 'confirmed by hand') "vr-x: $($by['vr-x'].result) $($by['vr-x'].detail)"
        Assert-That ($by['play'].result -ceq 'unchanged' -and $by['play'].confirm -match 'release-ledger\.ps1" confirm -RepoRoot ".*" -Key play -Version 2\.0 -State live$') "play confirm: $($by['play'].confirm)"
        $text = $real.lines -join "`n"
        Assert-That ($text -match 'manual confirm needed' -and $text -match 'channel\(s\): changed 1, unchanged 2, unverified 1$') "summary: $text"
        $rows = @(Get-Content $histPath | Where-Object { $_ })
        Assert-That ($rows.Count -eq 4 -and ($rows[-1] | ConvertFrom-Json -DateKind String).source -ceq 'probe') "the sweep wrote $($rows.Count) rows"
        $again = Invoke-PqReleasesProbe -Releases $releases -Runner $runner
        Assert-That (@($again.results | Where-Object result -ceq 'changed').Count -eq 0 -and @(Get-Content $histPath | Where-Object { $_ }).Count -eq 4) 'a second sweep changed something'
        # a repository whose probe fails is named, and the others are still probed
        $bad = Invoke-PqReleasesProbe -Releases $releases -Runner { param($RepoPath, $Dry) [pscustomobject]@{ code = 1; lines = @('release-ledger: channels.json: boom') } }
        Assert-That ($bad.failed -eq 1 -and ($bad.lines -join "`n") -match 'probe failed \(exit 1\): release-ledger: channels.json: boom') "failed probe lines: $($bad.lines -join ' / ')"
        # the parser alone: a channel the probe printed nothing for is unverified, never unchanged
        $parsed = @(ConvertFrom-PqProbeOutput -Lines @('same        a              1.0 live') -Channels @([pscustomobject]@{ key = 'a'; kind = 'github' }, [pscustomobject]@{ key = 'b'; kind = 'github' }))
        Assert-That ($parsed[0].result -ceq 'unchanged' -and $parsed[1].result -ceq 'unverified') 'the parser folded a silent channel as unchanged'
        # a lifecycle reading is kept beside the result; a track reading is not, and neither turns into a change
        $life = @(ConvertFrom-PqProbeOutput -Lines @("reading     play           track production, release '2.0', lifecycle IN_REVIEW, versionCodes 20 - submitted and in review", 'reading     play           track production, release status completed', 'unverified  play2          no answer') -Channels @([pscustomobject]@{ key = 'play'; kind = 'play' }, [pscustomobject]@{ key = 'play2'; kind = 'play' }))
        Assert-That ($life[0].result -ceq 'unchanged' -and @($life[0].readings).Count -eq 1 -and $life[0].readings[0] -match '^track production, release .2\.0., lifecycle IN_REVIEW') "readings: $($life[0].readings -join ' / ')"
        Assert-That ($life[1].result -ceq 'unverified' -and $life[1].detail -ceq 'no answer') "unverified: $($life[1].detail)"
    }

    Test-Case 'forum threads: current, waiting, due after one month, no post, no public version' {
        $repo = Join-Path $scratch 'thread-repo'
        $rd = Join-Path $repo 'docs/releases'
        New-Item -ItemType Directory -Path $rd -Force | Out-Null
        $key = { param($k, $p) "{`"key`":`"$k`",`"channel`":`"manual`",`"package`":`"$p`"}" }
        [IO.File]::WriteAllText((Join-Path $rd 'channels.json'), ('{"schema":"1","packages":[{"id":"app"},{"id":"bare"}],"channels":[{"key":"github","channel":"github","package":"app","repo":"o/r"},{"key":"store","channel":"msstore","package":"app"},' +
                ((@((& $key 'forum-old' 'app'), (& $key 'forum-same' 'app'), (& $key 'forum-empty' 'app'), (& $key 'forum-bare' 'bare'), (& $key 'forumlike' 'app'))) -join ',') + ']}'))
        Add-Line $rd '{"at":"2026-12-11T20:00:00+01:00","key":"github","package":"app","version":"2.61.2111.238","state":"live","source":"release"}'
        Add-Line $rd '{"at":"2026-12-12T20:00:00+01:00","key":"store","package":"app","version":"9.9","state":"live","source":"release"}'
        Add-Line $rd '{"at":"2026-12-04T19:21:00+01:00","key":"forum-old","package":"app","version":"2.61.2040.130","state":"live","source":"manual","url":"https://f.example/t#1"}'
        Add-Line $rd '{"at":"2026-10-01T10:00:00+01:00","key":"forum-same","package":"app","version":"v2.61.2111.238","state":"live","source":"manual"}'
        Add-Line $rd '{"at":"2026-10-01T10:00:00+01:00","key":"forum-bare","package":"bare","version":"1.0","state":"live","source":"manual"}'
        Add-Line $rd '{"at":"2026-10-01T10:00:00+01:00","key":"forumlike","package":"app","version":"1.0","state":"live","source":"manual"}'
        $reg = [pscustomobject]@{ repos = @([pscustomobject]@{ key = 'p'; path = $repo }) }
        $at = { param($now) $env:SZA_RELEASES_NOW = $now; $r = Get-PqReleases $reg -ChannelsOnly; $m = @{}; foreach ($t in $r.repos[0].threads) { $m[$t.key] = $t }; [pscustomobject]@{ map = $m; brief = @(Get-PqThreadBriefLines $r) } }
        $before = & $at '2027-01-03T23:00:00+01:00'
        Assert-That ($before.map.Count -eq 4 -and -not $before.map.ContainsKey('forumlike')) "threads: $(@($before.map.Keys) -join ',')"
        Assert-That ($before.map['forum-old'].state -ceq 'waiting' -and $before.map['forum-old'].dueOn -ceq '2027-01-04') "the day before: $($before.map['forum-old'].state) $($before.map['forum-old'].dueOn)"
        Assert-That ((Format-PqThreadLine $before.map['forum-old']) -ceq 'thread update due on 2027-01-04: 2.61.2111.238 is public') "waiting line: $(Format-PqThreadLine $before.map['forum-old'])"
        Assert-That ($before.brief.Count -eq 0) "nothing is due, the brief printed: $($before.brief -join ' / ')"
        $after = & $at '2027-01-04T08:00:00+01:00'
        Assert-That ($after.map['forum-old'].state -ceq 'due' -and $after.map['forum-old'].url -ceq 'https://f.example/t#1') "one month later: $($after.map['forum-old'].state)"
        Assert-That ($after.brief.Count -eq 2 -and $after.brief[1] -ceq '  p/forum-old | 2.61.2040.130 -> 2.61.2111.238, last post 2026-12-04') "brief: $($after.brief -join ' / ')"
        Assert-That ($after.map['forum-same'].state -ceq 'current' -and (Format-PqThreadLine $after.map['forum-same']) -ceq '') 'a thread with the public version is not current'
        Assert-That ($after.map['forum-empty'].state -ceq 'unknown' -and $after.map['forum-empty'].why -ceq 'no post recorded') "no post: $($after.map['forum-empty'].why)"
        Assert-That ($after.map['forum-bare'].state -ceq 'unknown' -and $after.map['forum-bare'].why -match 'package bare') "no github channel: $($after.map['forum-bare'].why)"
    }
} finally {
    $env:SZA_RELEASES_NOW = $savedNow
    $env:SZA_RELEASES_PROBE_STUB = $savedStub
    if ($KeepScratch) { Write-Host "scratch kept: $scratch" } else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host "pq-releases-sweep tests: $passed of $run passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0