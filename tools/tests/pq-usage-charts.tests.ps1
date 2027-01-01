#requires -Version 7.0
<#
.SYNOPSIS
    Regression cases for pq-usage-charts.py, `pq charts`, and install-weekly-charts.ps1.
.DESCRIPTION
    Exercises offline HTML chart generation, incremental history preservation/upsert,
    --rebuild behavior, `pq.ps1 charts -NoOpen -Json`, and `install-weekly-charts.ps1 -DryRun`
    inside a throwaway scratch folder under the system temp directory.
    Cases:
      1  initial generation from synthetic runs.jsonl: exit 0, valid embedded JSON, accurate metrics, zero CDN URLs
      2  incremental update: adds new passes and preserves old rows removed from runs.jsonl without duplicates
      3  --rebuild drops removed rows and rebuilds strictly from runs.jsonl
      4  pq.ps1 charts -NoOpen -Json returns valid JSON and writes htmlPath
      5  install-weekly-charts.ps1 -DryRun exits 0 and prints the weekly task plan
      6  --since persists cutoff in history, hides earlier rows from HTML while keeping raw history, and 'all' clears it
      6  rows sharing a pass id all survive, a schema 1 history entry is re-keyed, a status change counts over the
         way the process ended, an orphaned row adds no hours
      7  usage of gemini-plan and muse rows is read from their session stores, kept on the next run, and
         Get-StorePassUsage returns it to the runner
      8  claude-usage-export.ps1 counts a repeated request once and writes numbers only; the dashboard imports it as
         interactive sessions, priced, and a second run adds nothing
     16  Invoke-PqUsageFlush -IfChanged builds a missing report, skips when nothing changed, and runs after a new
         runs.jsonl or PORTFOLIO_QUEUE.md
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$pyScript = Join-Path $repoRoot 'tools\pq-usage-charts.py'
$pqScript = Join-Path $repoRoot 'tools\harness\portfolio\pq.ps1'
$installScript = Join-Path $repoRoot 'tools\harness\portfolio\install-weekly-charts.ps1'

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-usage-charts-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$savedRoot = $env:SZA_PORTFOLIO_ROOT
$utf8 = [Text.UTF8Encoding]::new($false)

try {
    $runsPath = Join-Path $scratch 'runs.jsonl'
    $reportsDir = Join-Path $scratch 'reports'
    $htmlPath = Join-Path $reportsDir 'pq-usage-charts.html'
    $histPath = Join-Path $reportsDir 'pq-usage-history.json'

    $row1 = '{"pass":"R1.1","repo":"alpha","id":"A-1","agent":"gemini","model":"gemini-4-neon","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":120,"finishedAt":"2026-12-01T10:00:00","costUsd":0.5}'
    $row2 = '{"pass":"R1.2","repo":"alpha","id":"A-2","agent":"claude","model":"sonnet","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"no-progress","seconds":60,"finishedAt":"2026-12-02T11:00:00","costUsd":1.2}'
    $row3 = '{"pass":"R1.3","repo":"beta","id":"B-1","agent":"codex","model":"gpt-6.1-terra","statusBefore":"Approved","statusAfter":"BlockQuestions","moved":true,"outcome":"ok","seconds":90,"finishedAt":"2026-12-02T12:00:00"}'
    $row4 = '{"pass":"R1.4","repo":"beta","id":"B-2","agent":"gemini","model":"gemini-4-neon","statusBefore":"Draft","statusAfter":"Draft","moved":false,"outcome":"limit-hit","seconds":15,"finishedAt":"2026-12-03T09:00:00"}'

    Run-Case '1. initial build produces offline HTML with valid embedded JSON and accurate counts' {
        [IO.File]::WriteAllText($runsPath, (@($row1, $row2, $row3, $row4) -join "`n") + "`n", $utf8)
        $out = & python $pyScript --portfolio-root $scratch --out $htmlPath --json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $meta = $out | ConvertFrom-Json
        Assert-That ($meta.totalPasses -eq 4) "expected 4 passes, got $($meta.totalPasses)"
        Assert-That ($meta.addedPasses -eq 4) "expected 4 added, got $($meta.addedPasses)"
        Assert-That ($meta.providers -eq 3 -and $meta.models -eq 3 -and $meta.projects -eq 2) 'unexpected dimension counts'
        Assert-That ([IO.File]::Exists($htmlPath) -and [IO.File]::Exists($histPath)) 'missing output files'

        $html = [IO.File]::ReadAllText($htmlPath, $utf8)
        Assert-That ($html -notmatch '<script[^>]+src="https?://' -and $html -notmatch '<link[^>]+href="https?://') 'HTML must be fully offline with zero CDN links'
        $m = [regex]::Match($html, '<script id="pq-data" type="application/json">(.+?)</script>', [Text.RegularExpressions.RegexOptions]::Singleline)
        Assert-That $m.Success 'embedded pq-data script block missing'
        $data = $m.Groups[1].Value | ConvertFrom-Json
        Assert-That (@($data.rows).Count -eq 4) 'embedded row count mismatch'
        $movedCount = @($data.rows | Where-Object { $_[5] -eq 1 }).Count
        Assert-That ($movedCount -eq 2) "expected 2 moved rows, got $movedCount"
        $infraIdx = $data.cats.IndexOf('infra')
        $delivIdx = $data.cats.IndexOf('delivered')
        Assert-That (@($data.rows | Where-Object { $_[6] -eq $infraIdx }).Count -eq 1) 'expected 1 infra row'
        Assert-That (@($data.rows | Where-Object { $_[6] -eq $delivIdx }).Count -eq 1) 'expected 1 delivered row'
    }

    Run-Case '2. incremental update preserves removed rows and appends new rows without duplicates' {
        $row5 = '{"pass":"R2.1","repo":"gamma","id":"G-1","agent":"zai","model":"glm-5.3","statusBefore":"Draft","statusAfter":"Verified","moved":true,"outcome":"ok","seconds":240,"finishedAt":"2026-12-04T08:00:00"}'
        # Simulate log rotation dropping row1 while keeping row2..row4 and adding row5
        [IO.File]::WriteAllText($runsPath, (@($row2, $row3, $row4, $row5) -join "`n") + "`n", $utf8)
        $out = & python $pyScript --portfolio-root $scratch --out $htmlPath --json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $meta = $out | ConvertFrom-Json
        Assert-That ($meta.totalPasses -eq 5) "expected 5 preserved+appended passes, got $($meta.totalPasses)"
        Assert-That ($meta.addedPasses -eq 1) "expected 1 added pass, got $($meta.addedPasses)"
        Assert-That ($meta.updatedPasses -eq 0) "expected 0 updated passes, got $($meta.updatedPasses)"
    }

    Run-Case '3. --rebuild discards history and matches current runs.jsonl strictly' {
        $out = & python $pyScript --portfolio-root $scratch --out $htmlPath --rebuild --json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $meta = $out | ConvertFrom-Json
        Assert-That ($meta.totalPasses -eq 4) "expected 4 passes after rebuild, got $($meta.totalPasses)"
        Assert-That ($meta.minDay -eq '2026-12-02' -and $meta.maxDay -eq '2026-12-04') "unexpected rebuilt range $($meta.minDay)..$($meta.maxDay)"
    }

    Run-Case '4. pq.ps1 charts -NoOpen -Json works via portfolio root' {
        $env:SZA_PORTFOLIO_ROOT = $scratch
        $out = & $pqScript charts -NoOpen -Json -Days 7
        Assert-That ($LASTEXITCODE -eq 0) "expected pq charts exit 0, got $LASTEXITCODE"
        $meta = ($out -join "`n") | ConvertFrom-Json
        Assert-That ([IO.File]::Exists($meta.htmlPath)) "htmlPath does not exist: $($meta.htmlPath)"
        Assert-That ($meta.totalPasses -eq 4) "expected 4 passes via pq charts, got $($meta.totalPasses)"
    }

    Run-Case '5. install-weekly-charts.ps1 -DryRun exits 0 and prints schedule plan' {
        $out = (& $installScript -DryRun -DayOfWeek Sunday -At '09:30' *>&1) -join "`n"
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        Assert-That ($out -match 'weekly on Sunday at 09:30' -and $out -match 'charts -NoOpen') "unexpected DryRun output: $out"
    }

    Run-Case '6. --since persists cutoff across updates without deleting raw history and all clears it' {
        $env:SZA_PORTFOLIO_ROOT = $scratch
        $out1 = & $pqScript charts -NoOpen -Since '2026-12-03' -Json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0 setting -Since, got $LASTEXITCODE"
        $m1 = ($out1 -join "`n") | ConvertFrom-Json
        Assert-That ($m1.since -eq '2026-12-03') "expected since=2026-12-03, got '$($m1.since)'"
        Assert-That ($m1.totalPasses -eq 2 -and $m1.excludedPasses -eq 2) "expected 2 shown / 2 excluded, got $($m1.totalPasses)/$($m1.excludedPasses)"
        Assert-That ($m1.minDay -eq '2026-12-03') "expected minDay=2026-12-03, got $($m1.minDay)"

        $histObj = [IO.File]::ReadAllText($histPath, $utf8) | ConvertFrom-Json
        Assert-That ($histObj.since -eq '2026-12-03') 'history must store since cutoff'
        Assert-That (@($histObj.records.PSObject.Properties).Count -eq 4) 'history must preserve pre-cutoff raw records'

        # Subsequent update without -Since keeps the persisted cutoff.
        $out2 = & $pqScript charts -NoOpen -Json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0 on persisted run, got $LASTEXITCODE"
        $m2 = ($out2 -join "`n") | ConvertFrom-Json
        Assert-That ($m2.since -eq '2026-12-03' -and $m2.totalPasses -eq 2 -and $m2.excludedPasses -eq 2) 'persisted cutoff was not reused'

        # Clearing with -Since all restores earlier records into HTML.
        $out3 = & $pqScript charts -NoOpen -Since 'all' -Json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0 clearing -Since, got $LASTEXITCODE"
        $m3 = ($out3 -join "`n") | ConvertFrom-Json
        Assert-That ($m3.since -eq '' -and $m3.totalPasses -eq 4 -and $m3.excludedPasses -eq 0 -and $m3.minDay -eq '2026-12-02') 'expected all 4 rows restored after -Since all'
    }

    Run-Case '7. shared pass ids, schema 1 history, classification and orphaned time' {
        $root6 = Join-Path $scratch 'c6'
        $null = [IO.Directory]::CreateDirectory((Join-Path $root6 'reports'))
        $a = '{"pass":"P-orphaned-w1","repo":"alpha","id":"A-7","agent":"claude","model":"sonnet","statusBefore":"Approved","statusAfter":"Approved","moved":false,"outcome":"orphaned","seconds":36000,"finishedAt":"2026-12-05T10:00:00"}'
        $b = '{"pass":"P-orphaned-w1","repo":"beta","id":"B-7","agent":"claude","model":"sonnet","statusBefore":"Approved","statusAfter":"Implemented","moved":true,"outcome":"limit-hit","seconds":100,"finishedAt":"2026-12-05T11:00:00","usage":{"input":10,"output":20,"cacheRead":30,"cacheWrite":40,"requests":2}}'
        $old = '{"schemaVersion":1,"records":{"P-orphaned-w1":{"ts":"2026-12-05T11:00:00","day":"2026-12-05","agent":"claude","model":"sonnet","repo":"beta","sec":100,"moved":true,"sb":"Approved","sa":"Implemented","out":"limit-hit","cat":"infra"}}}'
        [IO.File]::WriteAllText((Join-Path $root6 'runs.jsonl'), "$a`n$b`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $root6 'reports\pq-usage-history.json'), $old, $utf8)
        $out = & python $pyScript --portfolio-root $root6 --json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $meta = $out | ConvertFrom-Json
        Assert-That ($meta.totalPasses -eq 2) "expected 2 passes, got $($meta.totalPasses)"
        $html = [IO.File]::ReadAllText($meta.htmlPath, $utf8)
        $data = [regex]::Match($html, '<script id="pq-data" type="application/json">(.+?)</script>', 'Singleline').Groups[1].Value | ConvertFrom-Json
        $first = $data.rows[0]; $second = $data.rows[1]
        Assert-That ($first[4] -eq -1) "orphaned duration must be unknown, got $($first[4])"
        Assert-That ($data.cats[$second[6]] -eq 'delivered') "moved to Implemented must be delivered, got $($data.cats[$second[6]])"
        Assert-That ($second[9] -eq 10 -and $second[12] -eq 40) 'tokens missing from the row'
        Assert-That ($first[9] -eq -1) 'a row without usage must stay unknown, not zero'
    }

    Run-Case '8. gemini-plan and muse usage comes from the session stores' {
        $root7 = Join-Path $scratch 'c7'
        $repoDir = Join-Path $root7 'repo'
        $muse = Join-Path $root7 'muse'
        $null = [IO.Directory]::CreateDirectory($repoDir); $null = [IO.Directory]::CreateDirectory($muse)
        $db = Join-Path $root7 'opencode.db'
        $maker = Join-Path $root7 'make_stores.py'
        [IO.File]::WriteAllText($maker, @'
import datetime, json, os, sqlite3, sys
db, muse, repo = sys.argv[1:4]
at = datetime.datetime.fromisoformat('2026-12-06T10:00:00').timestamp()
con = sqlite3.connect(db)
con.execute('create table session_v2 (id text, directory text, time_created integer)')
con.execute('create table session_message (session_id text, type text, seq integer, data text)')
con.execute('insert into session_v2 values (?,?,?)', ('s1', repo.replace('\\', '/'), int((at - 50) * 1000)))
con.execute('insert into session_message values (?,?,?,?)', ('s1', 'user', 1, json.dumps({'text': 'lease LEASE-1 for G-9'})))
for seq in (2, 3):
    con.execute('insert into session_message values (?,?,?,?)', ('s1', 'assistant', seq, json.dumps(
        {'model': {'id': 'gemini-4-neon'}, 'tokens': {'input': 1000000, 'output': 100, 'reasoning': 50, 'cache': {'read': 7, 'write': 0}}})))
con.commit(); con.close()
log = os.path.join(muse, 'session.jsonl')
rec = {'kind': 'goal_usage_attribution', 'record': {'usage_id': 'u1', 'usage_family': 'provider',
       'quantity': {'input_tokens': 500, 'cached_tokens': 400, 'output_tokens': 30}}}
with open(log, 'w') as fh:
    fh.write(json.dumps({'children': [{'record_json': json.dumps({'payload': {'event': rec}})}]}) + '\n')
    fh.write(json.dumps({'payload': {'event': rec}}) + '\n')
con = sqlite3.connect(os.path.join(muse, 'session-index.db'))
con.execute('create table sessions (session_id text, session_log_path text, workspace_root text, created_at_us integer, model_id text, first_user_prompt text)')
con.execute('insert into sessions values (?,?,?,?,?,?)', ('m1', log, '\\\\?\\' + repo, int((at - 50) * 1000000), 'muse-x', 'ticket M-9'))
con.commit(); con.close()
'@, $utf8)
        & python $maker $db $muse $repoDir
        Assert-That ($LASTEXITCODE -eq 0) 'could not build the synthetic stores'
        [IO.File]::WriteAllText((Join-Path $root7 'repos.json'), (@{ repos = @(@{ key = 'alpha'; path = $repoDir }) } | ConvertTo-Json -Depth 4), $utf8)
        $g = '{"pass":"R7.1","repo":"alpha","id":"G-9","agent":"gemini-plan","model":"gemini-4-neon","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-06T10:00:00"}'
        $m = '{"pass":"R7.2","repo":"alpha","id":"M-9","agent":"muse","model":"muse-x","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-06T10:00:00"}'
        [IO.File]::WriteAllText((Join-Path $root7 'runs.jsonl'), "$g`n$m`n", $utf8)
        $savedDb = $env:SZA_OPENCODE_DB; $savedMuse = $env:SZA_MUSE_HOME
        try {
            $env:SZA_OPENCODE_DB = $db; $env:SZA_MUSE_HOME = $muse
            $meta = & python $pyScript --portfolio-root $root7 --json | ConvertFrom-Json
            Assert-That ($meta.filledPasses -eq 2 -and $meta.withUsage -eq 2) "expected 2 filled, got $($meta.filledPasses)/$($meta.withUsage)"
            Assert-That ($meta.priced -eq 1) "only the model with a list price is priced, got $($meta.priced)"
            $hist = Get-Content -LiteralPath $meta.historyPath -Raw | ConvertFrom-Json -AsHashtable
            $gr = @($hist.records.Values | Where-Object { $_.agent -eq 'gemini-plan' })[0]
            $mr = @($hist.records.Values | Where-Object { $_.agent -eq 'muse' })[0]
            Assert-That ($gr.tin -eq 2000000 -and $gr.tout -eq 300 -and $gr.req -eq 2) "opencode sum wrong: $($gr.tin)/$($gr.tout)/$($gr.req)"
            Assert-That ($mr.tin -eq 100 -and $mr.tcr -eq 400 -and $mr.tout -eq 30) "muse sum wrong: $($mr.tin)/$($mr.tcr)/$($mr.tout)"
            [IO.File]::Delete($db)
            $again = & python $pyScript --portfolio-root $root7 --json | ConvertFrom-Json
            Assert-That ($again.withUsage -eq 2 -and $again.updatedPasses -eq 0) "usage must survive a pruned store: $($again.withUsage)/$($again.updatedPasses)"

            . (Join-Path $repoRoot 'tools\harness\batch\_pass-usage.ps1')
            $since = [datetime]::Parse('2026-12-06T09:59:00', [Globalization.CultureInfo]::InvariantCulture)
            $u = Get-StorePassUsage -Store muse -TicketId 'M-9' -RepoRoot $repoDir -Since $since
            Assert-That ($null -ne $u -and $u.usage.cacheRead -eq 400 -and $null -eq $u.costUsd) 'runner read of the muse store failed'
            Assert-That ($null -eq (Get-StorePassUsage -Store muse -TicketId 'M-1' -RepoRoot $repoDir -Since $since)) 'an unmatched pass must be unknown'
        }
        finally { $env:SZA_OPENCODE_DB = $savedDb; $env:SZA_MUSE_HOME = $savedMuse }
    }

    Run-Case '9. export from another machine is imported as interactive sessions' {
        $root8 = Join-Path $scratch 'c8'
        $claude = Join-Path $root8 'claude\projects\some-project'
        $ext = Join-Path $root8 'external'
        $null = [IO.Directory]::CreateDirectory($claude); $null = [IO.Directory]::CreateDirectory($ext)
        $line = '{"type":"assistant","requestId":"q1","sessionId":"s-1","timestamp":"2026-12-07T10:00:00.000Z","message":{"model":"claude-opus-5-6","content":[{"text":"SECRET-TEXT"}],"usage":{"input_tokens":1000000,"output_tokens":100000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
        [IO.File]::WriteAllText((Join-Path $claude 's-1.jsonl'), "$line`n$line`n", $utf8)
        $exporter = Join-Path $repoRoot 'tools\claude-usage-export.ps1'
        $file = Join-Path $ext 'laptop.json'
        $null = & pwsh -NoProfile -File $exporter -ClaudeHome (Join-Path $root8 'claude') -Out $file
        Assert-That ($LASTEXITCODE -eq 0) "export exit $LASTEXITCODE"
        $text = [IO.File]::ReadAllText($file, $utf8)
        Assert-That ($text -notmatch 'SECRET-TEXT|some-project|s-1"') 'the export must carry numbers only'
        [IO.File]::WriteAllText((Join-Path $root8 'runs.jsonl'), '', $utf8)
        $meta = & python $pyScript --portfolio-root $root8 --json | ConvertFrom-Json
        Assert-That ($meta.externalRows -eq 1 -and $meta.priced -eq 1) "expected 1 priced external row, got $($meta.externalRows)/$($meta.priced)"
        $hist = Get-Content -LiteralPath $meta.historyPath -Raw | ConvertFrom-Json -AsHashtable
        $row = @($hist.records.Values)[0]
        Assert-That ($row.repo.Length -eq 6 -and [int]$row.repo[0] -eq 0x440) "unexpected project name $($row.repo)"
        Assert-That ($row.tin -eq 1000000 -and $row.req -eq 1 -and [math]::Abs($row.cost - 6.0) -lt 0.001) "wrong sums: $($row.tin)/$($row.req)/$($row.cost)"
        $again = & python $pyScript --portfolio-root $root8 --json | ConvertFrom-Json
        Assert-That ($again.addedPasses -eq 0 -and $again.updatedPasses -eq 0) 'a second import must add nothing'
    }

    Run-Case '10. Claude aliases pin to 5.5 on or before 2026-12-22 while usage.model 5.6 stays separate' {
        $root10 = Join-Path $scratch 'c10'
        $null = [IO.Directory]::CreateDirectory((Join-Path $root10 'reports'))
        $r1 = '{"pass":"R10.1","repo":"alpha","id":"A-1","agent":"claude","model":"opus","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-20T10:00:00"}'
        $r2 = '{"pass":"R10.2","repo":"alpha","id":"A-2","agent":"claude","model":"sonnet","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-21T10:00:00"}'
        $r3 = '{"pass":"R10.3","repo":"alpha","id":"A-3","agent":"claude","model":"haiku","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-22T01:00:00"}'
        $r4 = '{"pass":"R10.4","repo":"alpha","id":"A-4","agent":"claude","model":"opus","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-23T10:00:00","usage":{"model":"claude-opus-5-6","input":100,"output":50,"cacheRead":0,"cacheWrite":0,"requests":1}}'
        $r5 = '{"pass":"R10.5","repo":"alpha","id":"A-5","agent":"claude-api","model":"sonnet","statusBefore":"Draft","statusAfter":"Implemented","moved":true,"outcome":"ok","seconds":60,"finishedAt":"2026-12-19T10:00:00"}'
        [IO.File]::WriteAllText((Join-Path $root10 'runs.jsonl'), (@($r1, $r2, $r3, $r4, $r5) -join "`n") + "`n", $utf8)
        $meta = & python $pyScript --portfolio-root $root10 --json | ConvertFrom-Json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        $hist = Get-Content -LiteralPath $meta.historyPath -Raw | ConvertFrom-Json -AsHashtable
        $byId = @{}
        foreach ($v in $hist.records.Values) { $byId[$v.id] = $v.model }
        Assert-That ($byId['A-1'] -eq 'claude-opus-5-5') "expected opus->5-5, got $($byId['A-1'])"
        Assert-That ($byId['A-2'] -eq 'claude-sonnet-5-5') "expected sonnet->5-5, got $($byId['A-2'])"
        Assert-That ($byId['A-3'] -eq 'claude-haiku-5-5') "expected haiku->5-5, got $($byId['A-3'])"
        Assert-That ($byId['A-4'] -eq 'claude-opus-5-6') "expected usage.model 5-6 kept, got $($byId['A-4'])"
        Assert-That ($byId['A-5'] -eq 'claude-sonnet-5-5') "expected claude-api sonnet->5-5, got $($byId['A-5'])"
    }

    Run-Case '11. local interactive Claude ingest captures fable, skips robot passes, and survives deletion' {
        $root11 = Join-Path $scratch 'c11'
        $cProj = Join-Path $root11 'claude-projects\p--WINDOWS-DemoApp'
        $subDir = Join-Path $cProj 'inter-1\subagents'
        $null = [IO.Directory]::CreateDirectory($subDir)
        [IO.File]::WriteAllText((Join-Path $root11 'runs.jsonl'), '', $utf8)

        $interFile = Join-Path $cProj 'inter-1.jsonl'
        $i1 = '{"type":"user","timestamp":"2026-11-25T10:00:00Z","message":{"content":"help design charts"}}'
        $i2 = '{"type":"assistant","requestId":"req-f1","timestamp":"2026-11-25T10:01:00Z","message":{"model":"claude-fable-5-2","usage":{"input_tokens":1000,"output_tokens":500,"cache_read_input_tokens":2000,"cache_creation_input_tokens":100}}}'
        $i3 = '{"type":"assistant","requestId":"req-f1","timestamp":"2026-11-25T10:01:01Z","message":{"model":"claude-fable-5-2","usage":{"input_tokens":1000,"output_tokens":600,"cache_read_input_tokens":2000,"cache_creation_input_tokens":100}}}'
        [IO.File]::WriteAllText($interFile, (@($i1, $i2, $i3) -join "`n") + "`n", $utf8)

        $subFile = Join-Path $subDir 'agent-1.jsonl'
        $s1 = '{"type":"assistant","requestId":"req-s1","timestamp":"2026-11-25T10:02:00Z","message":{"model":"claude-fable-5-2","usage":{"input_tokens":200,"output_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
        [IO.File]::WriteAllText($subFile, "$s1`n", $utf8)

        $robFile = Join-Path $cProj 'robot-1.jsonl'
        $rb1 = '{"type":"user","timestamp":"2026-11-25T11:00:00Z","message":{"content":"<command-name>/sza:spec-to-audit</command-name> DEMO-1"}}'
        $rb2 = '{"type":"assistant","requestId":"req-r1","timestamp":"2026-11-25T11:01:00Z","message":{"model":"claude-opus-5-5","usage":{"input_tokens":5000,"output_tokens":500,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
        [IO.File]::WriteAllText($robFile, (@($rb1, $rb2) -join "`n") + "`n", $utf8)

        $savedCp = $env:SZA_CLAUDE_PROJECTS
        try {
            $env:SZA_CLAUDE_PROJECTS = (Join-Path $root11 'claude-projects')
            $m1 = & python $pyScript --portfolio-root $root11 --json | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
            Assert-That ($m1.localClaudeRows -eq 2) "expected 2 local Claude rows (main + subagent, robot skipped), got $($m1.localClaudeRows)"
            $hist = Get-Content -LiteralPath $m1.historyPath -Raw | ConvertFrom-Json -AsHashtable
            $fableRows = @($hist.records.Values | Where-Object { $_.model -eq 'claude-fable-5-2' -and $_.cat -eq 'manual' })
            Assert-That ($fableRows.Count -eq 2) "expected 2 fable manual rows, got $($fableRows.Count)"
            $mainRow = @($fableRows | Where-Object { $_.tin -eq 1000 })[0]
            Assert-That ($mainRow.tout -eq 600 -and $mainRow.req -eq 1) "requestId dedup wrong: tout=$($mainRow.tout) req=$($mainRow.req)"

            # Delete JSONL files to simulate 30-day cleaner; rows must persist in history.
            [IO.File]::Delete($interFile)
            [IO.File]::Delete($subFile)
            $m2 = & python $pyScript --portfolio-root $root11 --json | ConvertFrom-Json
            Assert-That ($LASTEXITCODE -eq 0 -and $m2.localClaudeRows -eq 2 -and $m2.addedPasses -eq 0) "deleted local Claude rows must persist in history: rows=$($m2.localClaudeRows) added=$($m2.addedPasses)"
        }
        finally { $env:SZA_CLAUDE_PROJECTS = $savedCp }
    }

    Run-Case '12. stale history lock is reclaimed and removed on exit' {
        $root12 = Join-Path $scratch 'c12'
        $rep12 = Join-Path $root12 'reports'
        $null = [IO.Directory]::CreateDirectory($rep12)
        [IO.File]::WriteAllText((Join-Path $root12 'runs.jsonl'), "$row1`n", $utf8)
        $lockFile = Join-Path $rep12 'pq-usage-history.json.lock'
        [IO.File]::WriteAllText($lockFile, '99999 0', $utf8)
        [IO.File]::SetLastWriteTime($lockFile, (Get-Date).AddMinutes(-10))
        $meta = & python $pyScript --portfolio-root $root12 --json | ConvertFrom-Json
        Assert-That ($LASTEXITCODE -eq 0 -and $meta.totalPasses -eq 1) "expected stale lock reclaimed and 1 pass written"
        Assert-That (-not [IO.File]::Exists($lockFile)) 'lock file must be deleted after completion'

        # An old lock of a running process is not stale: exit 3, the lock stays, and the flush calls it busy.
        $held = "$PID 0"
        [IO.File]::WriteAllText($lockFile, $held, $utf8)
        [IO.File]::SetLastWriteTime($lockFile, (Get-Date).AddMinutes(-10))
        $env:SZA_PQ_CHARTS_LOCK_TIMEOUT = '0'
        try {
            $null = & python $pyScript --portfolio-root $root12 --json 2>$null
            Assert-That ($LASTEXITCODE -eq 3) "expected exit 3 on a held lock, got $LASTEXITCODE"
            $busy = Invoke-PqUsageFlush -Root $root12
            Assert-That ($busy.ok -and -not $busy.ran -and $busy.reason -ceq 'busy') "expected busy, got $($busy.reason)"
            Assert-That ([IO.File]::ReadAllText($lockFile) -ceq $held) 'the lock of a running process must stay'
        }
        finally { Remove-Item Env:SZA_PQ_CHARTS_LOCK_TIMEOUT -ErrorAction SilentlyContinue }
    }

    Run-Case '13. Invoke-PqUsageFlush runs once per UTC day with -OncePerUtcDay' {
        $root13 = Join-Path $scratch 'c13'
        $null = [IO.Directory]::CreateDirectory($root13)
        [IO.File]::WriteAllText((Join-Path $root13 'runs.jsonl'), "$row1`n", $utf8)
        . (Join-Path $repoRoot 'tools\harness\portfolio\lib\events.ps1')
        $f1 = Invoke-PqUsageFlush -Root $root13 -OncePerUtcDay
        Assert-That ($f1.ran -and $f1.ok) "first flush must run and succeed: $($f1.reason)"
        $f2 = Invoke-PqUsageFlush -Root $root13 -OncePerUtcDay
        Assert-That ((-not $f2.ran) -and $f2.reason -eq 'already-today') "second flush same UTC day must skip: $($f2.reason)"
        $f3 = Invoke-PqUsageFlush -Root $root13
        Assert-That ($f3.ran -and $f3.ok) "flush without -OncePerUtcDay must run: $($f3.reason)"
    }

    Run-Case '14. clean-temp.ps1 flushes portfolio stats before mutating disk unless -DryRun or -SkipStatsFlush' {
        $root14 = Join-Path $scratch 'c14-pf'
        $repo14 = Join-Path $scratch 'c14-repo'
        $null = [IO.Directory]::CreateDirectory($root14)
        $null = [IO.Directory]::CreateDirectory((Join-Path $repo14 'temp'))
        [IO.File]::WriteAllText((Join-Path $repo14 '.sza-profile.json'), '{"projectName":"t14"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $root14 'runs.jsonl'), "$row1`n", $utf8)
        $cleaner = Join-Path $repoRoot 'tools\harness\temp\clean-temp.ps1'
        $env:SZA_PORTFOLIO_ROOT = $root14

        $null = & $cleaner -RepoRoot $repo14 -DryRun -Json
        Assert-That ($LASTEXITCODE -eq 0) "clean-temp DryRun exit $LASTEXITCODE"
        Assert-That (-not [IO.File]::Exists((Join-Path $root14 'reports\pq-usage-history.json'))) 'DryRun must not flush stats'

        $null = & $cleaner -RepoRoot $repo14 -SkipStatsFlush -Json
        Assert-That ($LASTEXITCODE -eq 0) "clean-temp SkipStatsFlush exit $LASTEXITCODE"
        Assert-That (-not [IO.File]::Exists((Join-Path $root14 'reports\pq-usage-history.json'))) 'SkipStatsFlush must not flush stats'

        $null = & $cleaner -RepoRoot $repo14 -Json
        Assert-That ($LASTEXITCODE -eq 0) "clean-temp normal exit $LASTEXITCODE"
        Assert-That ([IO.File]::Exists((Join-Path $root14 'reports\pq-usage-history.json'))) 'clean-temp must flush stats before cleanup'
    }

    Run-Case '15. model-agnostic ticket accounting normalizes 1-10 x 10 + 0-100 complexity and caches specs' {
        $root15 = Join-Path $scratch 'c15-pf'
        $repo15 = Join-Path $scratch 'c15-repo'
        $plan15 = Join-Path $repo15 'PLAN'
        $arch15 = Join-Path $plan15 'archive'
        $null = [IO.Directory]::CreateDirectory($root15)
        $null = [IO.Directory]::CreateDirectory($arch15)
        [IO.File]::WriteAllText((Join-Path $repo15 '.sza-profile.json'), '{"projectName":"t15"}', $utf8)
        [IO.File]::WriteAllText((Join-Path $root15 'repos.json'), (@{ repos = @(@{ key = 'demo'; path = $repo15 }) } | ConvertTo-Json -Depth 4), $utf8)
        [IO.File]::WriteAllText((Join-Path $root15 'runs.jsonl'), "$row1`n", $utf8)

        [IO.File]::WriteAllText((Join-Path $plan15 'T-1.md'), "# T-1`n**Complexity:** 3 - old scale`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $arch15 'T-2.md'), "# T-2`n**Complexity:** 7 pinned - old pinned`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $plan15 'T-3.md'), "# T-3`n**Complexity:** 45 - new scale`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $arch15 'T-4.md'), "# T-4`n**Complexity:** 100 - max new`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $plan15 'T-5.md'), "# T-5`n**Complexity:** medium - word grade`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $plan15 'T-6.md'), "# T-6`nno complexity line`n", $utf8)

        $jLines = @(
            '{"id":"T-1","status":"Draft","created":"2026-11-15","updated":"2026-11-15","file":"PLAN/T-1.md"}'
            '{"id":"T-3","status":"Implemented","created":"2026-12-02","updated":"2026-12-03","file":"PLAN/T-3.md"}'
            '{"id":"T-5","status":"Draft","created":"2026-12-03","updated":"2026-12-03","file":"PLAN/T-5.md"}'
            '{"id":"T-6","status":"Draft","created":"2026-12-04","updated":"2026-12-04","file":"PLAN/T-6.md"}'
        )
        $aLines = @(
            '{"id":"T-2","status":"Archived","created":"2026-11-01","updated":"2026-11-25","closed_at":"2026-11-20","file":"PLAN/archive/T-2.md"}'
            '{"id":"T-4","status":"Archived","created":"2026-12-01","updated":"2026-12-05","file":"PLAN/archive/T-4.md"}'
        )
        [IO.File]::WriteAllText((Join-Path $plan15 'spec-catalog.jsonl'), ($jLines -join "`n") + "`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $plan15 'spec-catalog-archive.jsonl'), ($aLines -join "`n") + "`n", $utf8)

        $m1 = & python $pyScript --portfolio-root $root15 --json | ConvertFrom-Json
        Assert-That ($LASTEXITCODE -eq 0) "expected exit 0, got $LASTEXITCODE"
        Assert-That ($m1.ticketsTotal -eq 6 -and $m1.ticketsCreated -eq 6 -and $m1.ticketsArchived -eq 2) "unexpected counts: $($m1.ticketsTotal)/$($m1.ticketsCreated)/$($m1.ticketsArchived)"

        $hist = Get-Content -LiteralPath $m1.historyPath -Raw | ConvertFrom-Json -AsHashtable
        Assert-That ($hist.tickets['demo:T-1'].cx -eq 30) "expected 3->30, got $($hist.tickets['demo:T-1'].cx)"
        Assert-That ($hist.tickets['demo:T-2'].cx -eq 70 -and $hist.tickets['demo:T-2'].a -eq '2026-11-20') "expected 7->70 & closed_at date, got $($hist.tickets['demo:T-2'].cx)/$($hist.tickets['demo:T-2'].a)"
        Assert-That ($hist.tickets['demo:T-3'].cx -eq 45) "expected 45, got $($hist.tickets['demo:T-3'].cx)"
        Assert-That ($hist.tickets['demo:T-4'].cx -eq 100 -and $hist.tickets['demo:T-4'].a -eq '2026-12-05') "expected 100 & fallback updated date"
        Assert-That ($hist.tickets['demo:T-5'].cx -eq 50) "expected medium->50, got $($hist.tickets['demo:T-5'].cx)"
        Assert-That ($hist.tickets['demo:T-6'].cx -eq -1) "expected unrated->-1, got $($hist.tickets['demo:T-6'].cx)"
        $cxSum = 0
        foreach ($v in $hist.tickets.Values) { if ($v.cx -ge 0) { $cxSum += $v.cx } }
        Assert-That ($cxSum -eq 295) "expected normalized complexity sum 295, got $cxSum"

        # Second run reuses ticketFileCache cleanly
        $m2 = & python $pyScript --portfolio-root $root15 --json | ConvertFrom-Json
        Assert-That ($LASTEXITCODE -eq 0 -and $m2.ticketsAdded -eq 0 -and $m2.ticketsUpdated -eq 0) "expected cached second run: +$($m2.ticketsAdded)/~$($m2.ticketsUpdated)"

        # --since filters HTML ticketData while preserving all 6 raw tickets in history
        $m3 = & python $pyScript --portfolio-root $root15 --since 2026-12-01 --json | ConvertFrom-Json
        Assert-That ($LASTEXITCODE -eq 0 -and $m3.ticketsTotal -eq 4 -and $m3.ticketsCreated -eq 4 -and $m3.ticketsArchived -eq 1) "unexpected since counts: $($m3.ticketsTotal)/$($m3.ticketsCreated)/$($m3.ticketsArchived)"
        $hist3 = Get-Content -LiteralPath $m3.historyPath -Raw | ConvertFrom-Json -AsHashtable
        Assert-That ($hist3.tickets.Count -eq 6) "raw tickets must stay intact in history after --since"
    }

    Run-Case '16. Invoke-PqUsageFlush -IfChanged runs only after a pass ended or a ticket changed' {
        $root16 = Join-Path $scratch 'c16'
        $null = [IO.Directory]::CreateDirectory($root16)
        $runs16 = Join-Path $root16 'runs.jsonl'
        $queue16 = Join-Path $root16 'PORTFOLIO_QUEUE.md'
        [IO.File]::WriteAllText($runs16, "$row1`n", $utf8)
        [IO.File]::WriteAllText($queue16, "1`n", $utf8)
        $hourAgo = [DateTime]::UtcNow.AddHours(-1)
        foreach ($f in @($runs16, $queue16)) { [IO.File]::SetLastWriteTimeUtc($f, $hourAgo) }
        . (Join-Path $repoRoot 'tools\harness\portfolio\lib\events.ps1')
        $r = Invoke-PqUsageFlush -Root $root16 -IfChanged
        Assert-That ($r.ran -and $r.ok) "a missing report must be built: $($r.reason)"
        $r = Invoke-PqUsageFlush -Root $root16 -IfChanged
        Assert-That ((-not $r.ran) -and $r.reason -ceq 'unchanged') "nothing changed, yet: $($r.reason)"
        foreach ($f in @($runs16, $queue16)) {
            [IO.File]::SetLastWriteTimeUtc($f, [DateTime]::UtcNow)
            $r = Invoke-PqUsageFlush -Root $root16 -IfChanged
            Assert-That ($r.ran -and $r.ok) "$([IO.Path]::GetFileName($f)) changed, yet: $($r.reason)"
            [IO.File]::SetLastWriteTimeUtc($f, $hourAgo)
        }
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedRoot
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        [IO.Directory]::Delete($scratch, $true)
    }
}

$clock.Stop()
Write-Host ("`npq-usage-charts.tests: {0}/{1} passed ({2} failed) in {3:0.00}s" -f $passed, $run, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
