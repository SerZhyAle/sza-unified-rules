#requires -Version 7.0
<#
.SYNOPSIS
    Offline tests of the daily routine's signed-in part, its report, its run record and its schedule (CANONR-0425).

.DESCRIPTION
    No model, no browser and no network: the model run is a stub, the pages are fixtures. Scratch under temp/.
    Cases:
       1. The launch of the unattended reader holds no click, type, upload, script or file tool
      1a. The mail run: one search, one query; the guard refuses the rest; no word in the targets file, no search
       2. Every answer form is closed: each object names all its fields as required
       3. The CLI's answer: good, failed, unparsable and formless
       4. One group: ok, partial, signed out, failed (the last good data stays) and Chrome closed
      4a. The missing pages of a group are asked for alone and put into the first reading
       5. The snapshots: a page that was not read gives no number
       6. Ticket lookup by the console's issue title, whole and by its last part
       7. Unanswered Play reviews stay open until a reply is seen
      7a. A store that gives only the number of ratings: the page, the refused cookies, a new rating, a failed day
       8. The release probe's console text as readings, refusals and changes
       9. Findings: what goes to which section
      10. Findings of an earlier day, NEW marks, and a review that takes too long
      11. Comments in topics the browser does not read stay open until we answer
     11a. Answers on Reddit, from the letters of the site
      12. The report: section order, tickets, drafts, what was not read
      13. daily-watch.ps1 offline over a console state: report, run record, -OncePerDay
      14. pq brief: fresh, overdue and incomplete runs
      15. install-daily-routine.ps1: the plan, the repeats, a refused -RepeatHours
#>
[CmdletBinding()]
param([switch] $KeepScratch)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repoRoot 'tools/daily-console-lib.ps1')
. (Join-Path $repoRoot 'tools/daily-watch-report.ps1')
$scratch = Join-Path $repoRoot ('temp/daily-console-pass-tests-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force
$passed = 0; $failed = 0

function Assert-That { param([bool] $Condition, [string] $Message) if (-not $Condition) { throw $Message } }
function Test-Case {
    param([string] $Name, [scriptblock] $Body)
    try { & $Body; Write-Output "PASS: $Name"; $script:passed++ }
    catch { Write-Output "FAIL: $Name - $($_.Exception.Message)"; $script:failed++ }
}
function ConvertTo-Obj { param($Value) return ($Value | ConvertTo-Json -Depth 20 | ConvertFrom-Json -Depth 20 -DateKind String) }

$now = [datetime]::new(2026, 12, 14, 9, 7, 0)
$targets = ConvertTo-Obj @{
    play = @{ developerId = '1'; apps = @(
            @{ package = 'com.ex.one'; name = 'One'; appId = '11'; repo = 'one-mob' }, @{ package = 'com.ex.two'; name = 'Two'; appId = '22'; repo = 'two-mob' }, @{ package = 'com.ex.three'; name = 'Three'; appId = '33'; repo = 'three-mob' }) }
    microsoft = @{ products = @(@{ storeId = '9AAA'; name = 'Win'; repo = 'win' }, @{ storeId = '9BBB'; name = 'Desk'; repo = 'desk' }); edge = @(@{ id = 'ext'; productId = 'p'; name = 'Ext'; repo = 'win' }) }
    forums = @{ accounts = @{ '4pda' = 'Me' } }
}
function New-Fact { param($State, $Title = '', $Detail = '', $Date = '', $FixBy = '') return @{ state = $State; title = $Title; detail = $Detail; date = $Date; fixBy = $FixBy; url = '' } }
function New-App { param($Package, $Facts = @(), $Loaded = $true) return @{ package = $Package; loaded = $Loaded; managedPublishing = 'on'; facts = @($Facts) } }
function New-Product {
    param($Id, $State = 'live', [bool] $Update = $false, [bool] $Reviews = $true, $Crash = 0)
    return @{ id = $Id; state = $State; detail = 'd'; updateInCertification = $Update; statusLoaded = $true; reviewsLoaded = $Reviews; healthLoaded = $true; reviewCount = 4; averageRating = '4'; unansweredCount = 1; reviews = @(); crashCount = $Crash; hangCount = 0 }
}
function New-Thread {
    param($Id, $State = 'ok', $Author = 'Ann', [bool] $Waiting = $false, $Question = '', $Draft = '')
    return @{ id = $Id; state = $State; lastPostAuthor = $Author; lastPostAt = '2026-12-13T08:15:30'; lastPostText = 't'; byUs = ($Author -eq 'Me'); byModerator = $false; waitingForAnswer = $Waiting; question = $Question; ambiguous = $false; replyDraft = $Draft }
}
function New-Console {
    param($Apps = @(), $Products = @(), $Threads = @(), $Day = '2026-12-14', $Status = 'ok', $HomeCard = '')
    $g = { param($Data) @{ status = $Status; at = "${Day}T09:05:00"; date = $Day; seconds = 1; costUsd = 0.5; turns = 1; reason = ''; data = $Data; dataAt = "${Day}T09:05:00" } }
    return ConvertTo-Obj @{ schema = 1; checkedAt = "${Day}T09:05:00"; groups = @{
            play = (& $g @{ signedIn = $true; homeCard = $HomeCard; apps = @($Apps); openReviews = @(); notes = @() })
            microsoft = (& $g @{ signedIn = $true; products = @($Products); notes = @('a note') })
            forums = (& $g @{ signedIn = $true; threads = @($Threads); notes = @() }) } }
}
function New-Flight { param($Repo, $Key, $Kind, $Version, $State, $At = '2026-12-12T10:00:00+01:00') return [pscustomobject]@{ repo = $Repo; key = $Key; kind = $Kind; version = $Version; state = $State; at = $At; url = ''; note = '' } }

try {
    Test-Case '1. the launch holds no click, type, upload, script or file tool' {
        $a = Get-DcLaunchArguments -Schema '{}' -Model 'sonnet' -MaxBudgetUsd 2.5
        $value = { param($n) $a[[Array]::IndexOf($a, $n) + 1] }
        $allowed = @((& $value '--allowedTools') -split ',' | ForEach-Object { $_ -replace '^mcp__claude-in-chrome__', '' })
        Assert-That ((($allowed | Sort-Object) -join ',') -ceq 'find,get_page_text,navigate,read_page,tabs_close_mcp,tabs_context_mcp,tabs_create_mcp') "allowed: $($allowed -join ',')"
        $denied = (& $value '--disallowedTools') -split ','
        foreach ($t in 'computer', 'javascript_tool', 'form_input', 'file_upload', 'browser_batch') { Assert-That ($denied -ccontains "mcp__claude-in-chrome__$t") "$t is not denied by name" }
        Assert-That ((& $value '--tools') -ceq '') 'a built-in tool is left in the run'
        Assert-That ($a -ccontains '--restricted' -and $a -ccontains '--strict-mcp-config' -and (& $value '--permission-prompts') -ceq 'none') "flags: $($a -join ' ')"
        Assert-That (@($a | Where-Object { $_ -match 'dangerously|bypass' }).Count -eq 0) 'the run skips permissions'
        Assert-That ((& $value '--max-budget-usd') -ceq '2.5') 'the budget is written with a local decimal comma'
    }

    Test-Case '1a. the mail run: one search, one query, and the guard before every call' {
        $a = Get-DcMailLaunchArguments -Schema '{}' -Model 'sonnet' -MaxBudgetUsd 0.5
        $value = { param($n) $a[[Array]::IndexOf($a, $n) + 1] }
        Assert-That ((& $value '--allowedTools') -ceq 'mcp__claude_ai_Gmail__search_threads' -and (& $value '--setting-sources') -ceq '' -and (& $value '--permission-mode') -ceq 'default' -and (& $value '--permission-prompts') -ceq 'none') "flags: $($a -join ' ')"
        Assert-That ($a -cnotcontains '--chrome' -and @($a | Where-Object { $_ -match 'dangerously|bypass' }).Count -eq 0) 'the mail run holds the browser or skips permissions'
        $hook = @((& $value '--settings' | ConvertFrom-Json).hooks.PreToolUse)
        Assert-That ($hook.Count -eq 1 -and $hook[0].matcher -ceq '*' -and $hook[0].hooks[0].command.Contains('daily-mail-guard.ps1') -and $hook[0].hooks[0].command.Contains($script:DcMailQuery)) "hook: $($hook | ConvertTo-Json -Depth 5 -Compress)"

        $guard = Join-Path $repoRoot 'tools/daily-mail-guard.ps1'
        $verdict = { param([string] $EventText, [string] $Query = $script:DcMailQuery)
            $in = [Console]::In; $err = [Console]::Error
            try { [Console]::SetIn([IO.StringReader]::new($EventText)); [Console]::SetError([IO.StringWriter]::new()); & $guard -Tool $script:DcMailTool -Query $Query; return $LASTEXITCODE }
            finally { [Console]::SetIn($in); [Console]::SetError($err) } }
        $call = { param($Tool, $Params) & $verdict (@{ tool_name = $Tool; tool_input = $Params } | ConvertTo-Json -Depth 5) }
        $q = $script:DcMailQuery
        Assert-That ((& $call $script:DcMailTool @{ query = $q }) -eq 0 -and (& $call $script:DcMailTool @{ query = $q; pageSize = 20 }) -eq 0) 'the allowed search was refused'
        Assert-That ((& $call 'StructuredOutput' @{ signedIn = $true }) -eq 0 -and (& $call 'ToolSearch' @{ query = "select:$($script:DcMailTool)" }) -eq 0) 'the answer or the tool definition was refused'
        foreach ($bad in 'from:bank', '', "$q OR from:bank", $q.ToUpperInvariant()) { Assert-That ((& $call $script:DcMailTool @{ query = $bad }) -eq 2) "the query '$bad' passed" }
        Assert-That ((& $call $script:DcMailTool @{ pageSize = 5 }) -eq 2 -and (& $call $script:DcMailTool @{ query = $q; includeTrash = $true }) -eq 2) 'a search without the query, or in the trash, passed'
        foreach ($bad in 'mcp__claude_ai_Gmail__get_thread', 'mcp__claude_ai_Gmail__send_message', 'Read', 'Bash', 'ToolSearch') { Assert-That ((& $call $bad @{ query = $q }) -eq 2) "$bad passed" }
        Assert-That ((& $verdict 'no json') -eq 2 -and (& $verdict '' ) -eq 2 -and (& $verdict (@{ tool_name = $script:DcMailTool; tool_input = @{ query = '' } } | ConvertTo-Json) '') -eq 2) 'an event that cannot be read passed'

        Assert-That (@(Get-DcGroupIds -GroupName 'mail' -Targets $targets).Count -eq 0 -and @(Get-DcGroupIds -GroupName 'mail' -Targets (ConvertTo-Obj @{ mail = @{ reddit = $true } })).Count -eq 1) 'the mailbox is searched without the word in the targets file'
        $script:used = $null
        $off = Invoke-DcGroup -GroupName 'mail' -Prompt (New-DcMailPrompt) -ExpectedIds @('reddit') -Now $now -Runner { param($g, $prompt, $launch) $script:used = $launch; [pscustomobject]@{ exitCode = 0; stderr = ''; stdout = '{"is_error":false,"structured_output":{"signedIn":false,"letters":[],"notes":["no tool"]}}' } }
        Assert-That ($off.status -ceq 'failed' -and $off.reason -match 'Gmail connector' -and $script:used -ccontains '--settings') "no connector: $($off.status) $($off.reason)"
    }

    Test-Case '2. every answer form is closed' {
        $walk = { param($Node, $Path)
            if ([string](Get-DcProp $Node 'type' '') -ceq 'object') {
                $names = @($Node.properties.PSObject.Properties.Name | Sort-Object)
                Assert-That ($Node.additionalProperties -eq $false -and (($names -join ',') -ceq (@($Node.required | Sort-Object) -join ','))) "$Path is open"
                foreach ($n in $names) { & $walk $Node.properties.$n "$Path.$n" }
            } elseif ([string](Get-DcProp $Node 'type' '') -ceq 'array') { & $walk $Node.items "$Path[]" }
        }
        foreach ($g in $script:DcGroupNames) { & $walk (Get-DcSchema $g | ConvertFrom-Json -Depth 30) $g }
        $p = New-DcPlayPrompt -Targets $targets -OpenReviews @([pscustomobject]@{ package = 'com.ex.one'; reviewId = 'r1'; author = 'Ann'; starRating = '5'; lastModified = '2026-12-09' }) -Now $now
        Assert-That ($p.Contains('/developers/1/app/22/publishing') -and $p.Contains('reviewId r1')) 'the Play prompt misses a page or a review'
        $secs = [DateTimeOffset]::new([datetime]::new(2026, 12, 9, 12, 0, 0)).ToUnixTimeSeconds()
        $o = @(Get-DcOpenReviews (ConvertTo-Obj @{ items = @(@{ kind = 'play'; targetId = 'com.ex.one'; openReviews = @(@{ reviewId = 'r1'; author = 'Ann'; starRating = 5; lastModified = "$secs" }) }) }))
        Assert-That ($o.Count -eq 1 -and $o[0].lastModified -ceq '2026-12-09' -and (Format-DwDay (ConvertTo-DwDate "$secs")) -ceq '2026-12-09') "Unix seconds of the Reviews API: $($o | ConvertTo-Json -Compress)"
    }

    Test-Case '3. the answer of the CLI' {
        $ok = ConvertFrom-DcCliOutput -Text '{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.5,"num_turns":7,"result":"","structured_output":{"signedIn":true,"threads":[]}}'
        Assert-That ($ok.ok -and $ok.costUsd -eq 0.5 -and $ok.turns -eq 7) 'a good answer was refused'
        $over = ConvertFrom-DcCliOutput -Text '{"type":"result","subtype":"error_max_budget_usd","is_error":true,"total_cost_usd":3.1,"num_turns":90,"result":"Budget exceeded"}' -ExitCode 1
        Assert-That (-not $over.ok -and $over.reason -match 'error_max_budget_usd' -and $over.costUsd -eq 3.1) "over budget: $($over.reason)"
        $none = ConvertFrom-DcCliOutput -Text '' -ExitCode 1 -ErrorText 'Usage limit reached'
        Assert-That (-not $none.ok -and $none.reason -match 'Usage limit reached') "no output: $($none.reason)"
        $free = ConvertFrom-DcCliOutput -Text '{"is_error":false,"result":"Everything looks fine!","total_cost_usd":0.1,"num_turns":2}'
        Assert-That (-not $free.ok -and $free.reason -match 'without the asked form') "free text: $($free.reason)"
    }

    Test-Case '4. one group: ok, partial, signed out, failed, Chrome closed' {
        $answer = { param($Data) $script:reply = [pscustomobject]@{ exitCode = 0; stderr = ''; stdout = (@{ is_error = $false; result = ''; total_cost_usd = 0.2; num_turns = 3; structured_output = $Data } | ConvertTo-Json -Depth 20) } }
        $runner = { param($g, $prompt, $launch) $script:reply }
        $old = ConvertTo-Obj @{ status = 'ok'; data = @{ signedIn = $true; marker = 'yesterday' }; dataAt = '2026-12-13T09:05:00' }
        $call = { Invoke-DcGroup -GroupName 'play' -Prompt 'p' -ExpectedIds @('com.ex.one', 'com.ex.two') -Previous $old -Runner $runner -Now $now }
        & $answer @{ signedIn = $true; apps = @((New-App 'com.ex.one'), (New-App 'com.ex.two')); openReviews = @(); notes = @() }
        $r = & $call; Assert-That ($r.status -ceq 'ok' -and $r.dataAt -ceq '2026-12-14T09:07:00') "ok: $($r.status) $($r.reason)"
        & $answer @{ signedIn = $true; apps = @((New-App 'com.ex.one'), (New-App 'com.ex.two' @() $false)); openReviews = @(); notes = @() }
        $r = & $call; Assert-That ($r.status -ceq 'partial' -and $r.reason -ceq 'not fully read: com.ex.two') "partial: $($r.status) $($r.reason)"
        & $answer @{ signedIn = $false; apps = @(); openReviews = @(); notes = @() }
        $r = & $call; Assert-That ($r.status -ceq 'failed' -and $r.reason -match 'sign in' -and $r.data.marker -ceq 'yesterday' -and $r.dataAt -ceq '2026-12-13T09:05:00') "signed out: $($r.status) $($r.reason)"
        $script:reply = [pscustomobject]@{ exitCode = 1; stderr = 'boom'; stdout = '' }
        $r = & $call; Assert-That ($r.status -ceq 'failed' -and $r.reason -match 'boom' -and $r.data.marker -ceq 'yesterday') "failed: $($r.status) $($r.reason)"
        $r = Invoke-DcGroup -GroupName 'play' -Prompt 'p' -Previous $old -SkipReason 'Chrome is closed' -Runner { throw 'the model was started' } -Now $now
        Assert-That ($r.status -ceq 'not-run' -and $r.data.marker -ceq 'yesterday') "closed: $($r.status)"
    }

    Test-Case '4a. the missing pages of a group are asked for alone and put into the first reading' {
        $one = { param($Products, $Status, $Notes) ConvertTo-Obj @{ status = $Status; at = '2026-12-14T09:07:00'; date = '2026-12-14'; seconds = 10; costUsd = 0.5; turns = 5; reason = 'x'; data = @{ signedIn = $true; products = @($Products); notes = @($Notes) }; dataAt = '2026-12-14T09:07:00' } }
        $ids = @(Get-DcGroupIds -GroupName 'microsoft' -Targets $targets)
        Assert-That (($ids -join ',') -ceq '9AAA,9BBB,ext') "ids: $($ids -join ',')"
        $first = & $one @((New-Product '9AAA'), (New-Product '9BBB' -Reviews $false), (New-Product 'ext' -Reviews $false -Crash 3)) 'partial' @('9BBB did not load', 'general')
        $left = @(Get-DcMissingIds -GroupName 'microsoft' -Data $first.data -ExpectedIds $ids)
        Assert-That (($left -join ',') -ceq '9BBB,ext') "missing: $($left -join ',')"
        $p = New-DcGroupPrompt -GroupName 'microsoft' -Targets $targets -Ids $left -Now $now
        Assert-That ($p.Contains('id 9BBB') -and $p.Contains('id ext') -and -not $p.Contains('9AAA')) 'the second prompt asks for a page that was read'
        $half = Merge-DcGroup -GroupName 'microsoft' -First $first -Second (& $one @((New-Product '9BBB' -Crash 1), (New-Product 'ext' -Reviews $false -Crash 0)) 'partial' @('ext still empty')) -Ids $left -ExpectedIds $ids -SameRun
        Assert-That ($half.status -ceq 'partial' -and $half.reason -ceq 'not fully read: ext' -and $half.costUsd -eq 1 -and $half.seconds -eq 20) "half: $($half.status) $($half.reason) $($half.costUsd)"
        Assert-That ((@($half.data.products | ForEach-Object { "$($_.id)=$($_.crashCount)" }) -join ',') -ceq '9AAA=0,9BBB=1,ext=3') "merged: $(@($half.data.products | ForEach-Object { "$($_.id)=$($_.crashCount)" }) -join ',')"
        Assert-That ((@($half.data.notes) -join '|') -ceq 'general|ext still empty') "notes: $(@($half.data.notes) -join '|')"
        $full = Merge-DcGroup -GroupName 'microsoft' -First $half -Second (& $one @((New-Product 'ext')) 'ok' @()) -Ids @('ext') -ExpectedIds $ids
        Assert-That ($full.status -ceq 'ok' -and $full.reason -ceq '' -and $full.costUsd -eq 0.5) "full: $($full.status) $($full.costUsd)"
        $dead = Merge-DcGroup -GroupName 'microsoft' -First $half -Second (ConvertTo-Obj @{ status = 'failed'; at = 'x'; date = '2026-12-14'; seconds = 1; costUsd = 0.1; turns = 1; reason = 'boom'; data = $null; dataAt = '' }) -Ids @('ext') -ExpectedIds $ids -SameRun
        Assert-That ($dead.status -ceq 'partial' -and @($dead.data.products).Count -eq 3 -and $dead.costUsd -eq 1.1) "a failed second reading: $($dead.status)"
    }

    Test-Case '5. a page that was not read gives no number' {
        $groups = (New-Console -Products @((New-Product '9AAA' -Crash 2), (New-Product '9BBB' -Reviews $false)) -Threads @((New-Thread '4pda:1'), (New-Thread '4pda:2' 'not-loaded'))).groups
        $groups.play.data.openReviews = @([pscustomobject]@{ reviewId = 'r1'; answered = 'yes' }, [pscustomobject]@{ reviewId = 'r2'; answered = 'unknown' })
        $s = ConvertTo-DcStoreSnapshot -Groups $groups -Targets $targets
        Assert-That ($s.items[0].id -ceq 'msstore:9AAA' -and $s.items[0].unrepliedCount -eq 1 -and $s.items[0].crashIssueCount -eq 2) "read product: $($s.items[0] | ConvertTo-Json -Compress)"
        Assert-That (-not $s.items[1].Contains('reviewCount') -and $s.items[1].detail -match 'reviews=not read') 'an unread review page turned into a count'
        Assert-That ((@($s.answeredReviews) -join ',') -ceq 'r1') "answered: $($s.answeredReviews -join ',')"
        $f = ConvertTo-DcForumSnapshot -Groups $groups
        Assert-That (@($f.items).Count -eq 1 -and @($f.items)[0].lastCommentId -ceq 'Ann@2026-12-13T08:15') "forum: $($f | ConvertTo-Json -Depth 5 -Compress)"
    }

    $plan = Join-Path $scratch 'one-mob/PLAN'
    $null = New-Item -ItemType Directory -Path (Join-Path $plan 'DONE/ONE-0007_watch') -Force
    [IO.File]::WriteAllText((Join-Path $plan 'DONE/ONE-0007_watch/ONE-0007_watch.md'), "# ONE-0007`n`n**Status:** Verified`n**Status note:** shipped in 2.0`n`nPlay rejected it for Watch shapes.`n")
    [IO.File]::WriteAllText((Join-Path $plan 'ONE-0003_other.md'), "# ONE-0003`n`n**Status:** Draft`n`nNothing of that.`n")

    Test-Case '6. tickets by the issue title, whole and by its last part' {
        $t = @(Find-DcTickets -SpecRoot $plan -Title 'Wear App Quality Guidelines: Watch shapes')
        Assert-That ($t.Count -eq 1 -and $t[0].id -ceq 'ONE-0007' -and $t[0].status -ceq 'Verified' -and $t[0].note -ceq 'shipped in 2.0') "found: $($t | ConvertTo-Json -Compress)"
        Assert-That (@(Find-DcTickets -SpecRoot $plan -Title 'Guidelines: Unknown thing').Count -eq 0) 'a ticket was found for an unknown title'
        Assert-That (@(Find-DcTickets -SpecRoot (Join-Path $scratch 'none') -Title 'Watch shapes').Count -eq 0) 'a missing folder was an error'
    }

    Test-Case '7. unanswered Play reviews stay open until a reply is seen' {
        & {
            . (Join-Path $repoRoot 'tools/store-watch.ps1')
            $item = { param($Open) ConvertTo-Obj @{ id = 'play:com.ex.one'; kind = 'play'; state = 'ok'; targetId = 'com.ex.one'; repo = 'one-mob'; reviewCount = 0; unrepliedCount = 0; reviews = @(); openReviews = @($Open); reviewsRead = $true; healthRead = $true; errorIssueCount = 0; crashIssueCount = 0; detail = '' } }
            $prev = & $item @(@{ reviewId = 'r1'; author = 'Ann'; starRating = 5; snippet = 'x'; lastModified = '2026-12-01' })
            $kept = @(Update-SwOpenReviews -Items @(& $item @()) -PreviousItems @($prev) -AnsweredIds @())
            Assert-That (@($kept[0].openReviews).Count -eq 1 -and $kept[0].unrepliedCount -eq 1) "a review older than the API window was dropped: $($kept[0] | ConvertTo-Json -Depth 5 -Compress)"
            $gone = @(Update-SwOpenReviews -Items @(& $item @()) -PreviousItems @($prev) -AnsweredIds @('r1'))
            Assert-That (@($gone[0].openReviews | Where-Object { $null -ne $_ }).Count -eq 0 -and $gone[0].unrepliedCount -eq 0) 'an answered review stayed open'
        }
    }

    Test-Case '7a. a store that gives only the number of ratings' {
        & {
            . (Join-Path $repoRoot 'tools/store-watch.ps1')
            $id = 'abcdefghijklmnopabcdefghijklmnop'
            $page = { param($Figures) "<span class=`"a`">1,438</span><span class=`"b`">users</span><script>AF_initDataCallback({key: 'ds:0', hash: '2', data:[[`"$id`",`"https://x/i`",`"A \`"B\`" [c], d`",$Figures,`"https://x/j`"]], sideChannel: {}});</script>" }
            $none = ConvertFrom-SwChromePage -Html (& $page 'null,null') -Id $id
            Assert-That ($none.ok -and $none.ratingCount -eq 0 -and $null -eq $none.averageRating -and $none.users -ceq '1,438') "no ratings yet: $($none | ConvertTo-Json -Compress)"
            $some = ConvertFrom-SwChromePage -Html (& $page '2.9917576297616395,44881') -Id $id
            Assert-That ($some.ok -and $some.ratingCount -eq 44881 -and $some.averageRating -eq 2.99) "rated: $($some | ConvertTo-Json -Compress)"
            Assert-That (-not (ConvertFrom-SwChromePage -Html '<title>Before you continue</title>' -Id $id).ok) 'a page without the data passed for "no ratings"'

            $consent = '<form action="https://consent.google.com/save"><input type="hidden" name="set_eom" value="false"><input type="submit" value="Accept all"></form><form action="https://consent.google.com/save"><input type="hidden" name="set_eom" value="true"><input type="hidden" name="continue" value="https://x/?a=1&amp;b=2"><input type="submit" value="Reject all"></form>'
            $form = Get-SwDeclineForm -Html $consent
            Assert-That ($form.fields.set_eom -ceq 'true' -and $form.fields.continue -ceq 'https://x/?a=1&b=2') "the refusal was not chosen: $($form | ConvertTo-Json -Compress)"
            Assert-That ($null -eq (Get-SwDeclineForm -Html $consent.Replace('Reject all', 'Accept all')) -and $null -eq (Get-SwDeclineForm -Html $consent.Replace('consent.google.com', 'example.com'))) 'a form without a refusal, or of another site, was taken'

            $item = { param($Count, $State = 'ok') ConvertTo-Obj @{ id = "chrome:$id"; kind = 'chrome'; state = $State; detailMode = 'public-page'; targetId = $id; repo = 'ext'; averageRating = $(if ($Count) { 4.5 } else { $null }); ratingCount = $Count; unrepliedCount = 0; openReviews = @(); detail = '' } }
            $first = @(Update-SwOpenReviews -Items @(& $item 2) -PreviousItems @() -Now $now)[0]
            Assert-That ($first.newRatings -eq 0) 'the first reading raised old ratings'
            $grown = @(Update-SwOpenReviews -Items @(& $item 3) -PreviousItems @($first) -Now $now)[0]
            Assert-That ($grown.newRatings -eq 1 -and $grown.newRatingsAt -ceq '2026-12-14') "a new rating was not seen: $($grown | ConvertTo-Json -Compress)"
            $down = @(Update-SwOpenReviews -Items @(& $item 0 'error') -PreviousItems @($grown) -Now $now.AddDays(1))[0]
            Assert-That ($down.ratingCount -eq 3 -and $down.newRatings -eq 1 -and @(Get-SwAlerts -CurrentItems @($down | Select-Object *, latestReviewId, errorIssueCount, totalErrorEvents) -PreviousItems @($grown)).Count -eq 0) "a failed reading changed the figures: $($down | ConvertTo-Json -Compress)"
            $back = @(Update-SwOpenReviews -Items @(& $item 3) -PreviousItems @($down) -Now $now.AddDays(2))[0]
            Assert-That ($back.newRatings -eq 1) 'the new rating was counted twice or lost after a failed day'
            Assert-That (@(Update-SwOpenReviews -Items @(& $item 3) -PreviousItems @($back) -Now $now.AddDays(8))[0].newRatings -eq 0) 'the notice never ends'
            $shown = @(Get-DwFindings -Targets $targets -StoreItems @($grown) -Now $now)
            Assert-That ($shown.Count -eq 1 -and $shown[0].section -ceq 'answer' -and $shown[0].title -ceq 'ext on Chrome Web Store' -and $shown[0].text -match '^1 new rating\(s\), now 3 with 4\.5 of 5') "finding: $($shown | ConvertTo-Json -Compress)"
        }
    }

    $probeText = @(
        'one-mob          probe'
        '  play-prod      unchanged'
        "  play-prod      reading: track production, release '2.0', lifecycle APPROVED_NOT_PUBLISHED, versionCodes 20 - approved"
        '  play-wear      reading: track wear:production, release lifecycle: the read did not answer (HTTP 403: Listing releases quota exceeded.); nothing is known from it'
        '  github         changed: 2.0 live'
        'two-mob          probe'
        '  probe failed (exit 1): boom'
        'pq releases -Probe: 4 channel(s): changed 1'
        '  play           changed: not a channel line')
    Test-Case '8. the console text of the release probe' {
        $p = ConvertFrom-DwProbeLines -Lines $probeText
        Assert-That (@($p.readings).Count -eq 1 -and $p.readings[0].repo -ceq 'one-mob' -and $p.readings[0].lifecycle -ceq 'APPROVED_NOT_PUBLISHED' -and $p.readings[0].release -ceq '2.0') "readings: $($p.readings | ConvertTo-Json -Compress)"
        Assert-That (@($p.changes).Count -eq 1 -and $p.changes[0].text -ceq '2.0 live') "changes: $($p.changes | ConvertTo-Json -Compress)"
        Assert-That (@($p.refused).Count -eq 2 -and $p.refused[0].tracks -eq 1 -and $p.refused[0].reason -match 'quota exceeded' -and $p.refused[1].reason -match 'boom') "refused: $($p.refused | ConvertTo-Json -Compress)"
    }

    $apps = @(
        (New-App 'com.ex.one' @((New-Fact 'in-review' '' 'Production 2.0.'), (New-Fact 'rejected' 'Wear App Quality Guidelines: Watch shapes' '' '2026-12-10')))
        (New-App 'com.ex.two' @((New-Fact 'policy-warning' 'Contacts Permission' '' '' '2027-01-28')))
        (New-App 'com.ex.three' @((New-Fact 'ready-to-publish' '' '3.0'))))
    $flights = @((New-Flight 'one-mob' 'play-prod' 'play' '2.0' 'submitted' '2026-12-02T10:00:00+01:00'), (New-Flight 'win' 'msstore' 'msstore' '5.0' 'submitted'), (New-Flight 'desk' 'msstore' 'msstore' '6.0' 'submitted'),
        (New-Flight 'cli' 'msstore' 'msstore' '7.0' 'pending'), (New-Flight 'cli' 'winget' 'winget' '7.0' 'rejected'))
    $store = @(ConvertTo-Obj @{ id = 'play:com.ex.two'; kind = 'play'; state = 'ok'; targetId = 'com.ex.two'; repo = 'two-mob'; detail = ''; unrepliedCount = 1; errorIssueCount = 1; crashIssueCount = 1
            issues = @(@{ type = 'CRASH'; cause = 'NullPointerException'; errorReportCount = 4; lastVersionCode = '105' }); openReviews = @(@{ reviewId = 'r'; author = 'Bob'; starRating = 2; snippet = 'slow'; lastModified = '2026-12-09' }) })
    $threads = @((New-Thread '4pda:1' 'ok' 'Ann' $true 'Ann asks for dark mode.' 'Есть в настройках.'), (New-Thread '4pda:2' 'ok' 'Me'))
    $forumItems = ConvertTo-Obj @(@{ id = '4pda:1'; repo = 'two-mob'; product = 'Two (`v1.2`)'; url = 'https://f/1'; state = 'ok'; venueKind = '4pda' }, @{ id = '4pda:2'; repo = 'two-mob'; product = 'Two'; url = 'https://f/2'; state = 'ok'; venueKind = '4pda' })
    $console = New-Console -Apps $apps -Products @((New-Product '9AAA'), (New-Product '9BBB' 'live' $true)) -Threads $threads
    $common = @{ Targets = $targets; StoreItems = $store; ForumItems = $forumItems; Flights = $flights; SpecRoots = @{ 'one-mob' = $plan }; Now = $now }

    Test-Case '9. what goes to which section' {
        $f = @(Get-DwFindings -Console $console @common)
        $in = { param($s) @($f | Where-Object section -ceq $s | ForEach-Object title) -join ' | ' }
        Assert-That ((& $in 'publish') -ceq 'Three is approved by Google Play') "publish: $(& $in 'publish')"
        Assert-That ((& $in 'stuck') -ceq 'Two: Contacts Permission | cli on msstore | cli on winget') "stuck: $(& $in 'stuck')"
        Assert-That ((& $in 'review') -ceq 'One on Google Play | desk on msstore') "review: $(& $in 'review')"
        Assert-That ((& $in 'answer') -ceq 'Two review by Bob | Two topic 4pda:1') "answer: $(& $in 'answer')"
        Assert-That ((& $in 'crash') -ceq 'Two on Google Play') "crash: $(& $in 'crash')"
        $one = @($f | Where-Object title -ceq 'One on Google Play')[0]
        Assert-That ($one.tickets[0].id -ceq 'ONE-0007' -and $one.text -match 'rejected 2026-12-10 - Wear App' -and $one.since -ceq '2026-12-10') "a rejection under a newer review: $($one | ConvertTo-Json -Compress)"
        $b = @(Get-DwBehind -Console $console -Targets $targets -Flights $flights -Now $now)
        Assert-That ($b.Count -eq 1 -and $b[0] -match '^win msstore 5\.0: Partner Center says live') "behind: $($b -join ' / ')"
        # an approval is named by the API even for an app whose page showed none, and by the account's own count
        $quiet = New-Console -Apps @((New-App 'com.ex.one'))
        $api = @(Get-DwFindings -Console $quiet -Targets $targets -Probe (ConvertFrom-DwProbeLines -Lines $probeText) -Now $now)
        Assert-That ($api.Count -eq 1 -and $api[0].section -ceq 'publish' -and $api[0].text -match 'waits for the publish button') "api: $($api | ConvertTo-Json -Compress)"
        $card = @(Get-DwFindings -Console (New-Console -HomeCard '1 ready to publish') -Targets $targets -Now $now)
        Assert-That ($card.Count -eq 1 -and $card[0].section -ceq 'publish') 'the count on the home page was lost'
        $none = @(Get-DwFindings -Console (New-Console -HomeCard '4 in review, 2 not yet sent for review') -Targets $targets -Now $now)
        Assert-That ($none.Count -eq 0) "nothing approved: $($none | ConvertTo-Json -Compress)"
    }

    Test-Case '10. an earlier day, NEW marks, a review that takes too long' {
        $first = @(Get-DwFindings -Console $console @common -FirstRun)
        Assert-That (@($first | Where-Object new).Count -eq 0) 'the first run marks findings as new'
        $open = @($first | Where-Object title -cne 'Two review by Bob' | ForEach-Object { [pscustomobject]@{ key = $_.key; section = $_.section; firstSeen = '2026-12-12'; new = $false } })
        $second = @(Get-DwFindings -Console $console @common -PreviousOpen $open)
        Assert-That ((@($second | Where-Object new | ForEach-Object title) -join '|') -ceq 'Two review by Bob') "new: $(@($second | Where-Object new | ForEach-Object title) -join '|')"
        $again = @(Get-DwFindings -Console $console @common -PreviousOpen @($second | ForEach-Object { [pscustomobject]@{ key = $_.key; firstSeen = $_.firstSeen; new = $_.new } }))
        Assert-That ((@($again | Where-Object new | ForEach-Object title) -join '|') -ceq 'Two review by Bob') 'a second run of the day lost the mark'
        $late = $common.Clone(); $late.Now = $now.AddDays(5)
        $f = @(Get-DwFindings -Console $console @late)
        $desk = @($f | Where-Object title -ceq 'desk on msstore')[0]
        Assert-That ($desk.section -ceq 'review' -or $desk.text -match 'waits for the store') 'desk vanished'
        $late.Now = $now.AddDays(9)
        $desk = @(Get-DwFindings -Console $console @late | Where-Object title -ceq 'desk on msstore')[0]
        Assert-That ($desk.section -ceq 'stuck' -and $desk.text -match '^waits for the store for 11 days') "late: $($desk | ConvertTo-Json -Compress)"
        $pub = @($f | Where-Object section -ceq 'publish')[0]
        Assert-That ($pub.text -match 'as read on 2026-12-14') "an earlier day is not said: $($pub.text)"
    }

    Test-Case '11. a comment outside the browser stays open until we answer' {
        $item = { param($Author, $Id) ConvertTo-Obj @{ id = 'devto:1'; repo = 'one-mob'; product = 'One'; venue = 'DEV.to'; url = 'u'; lastCommentAuthor = $Author; lastCommentId = $Id } }
        $change = ConvertTo-Obj @{ id = 'devto:1'; product = 'One'; url = 'u'; type = 'new-comments'; detail = ''; routing = @{ action = 'draft-for-owner' } }
        $a = @(Update-DwForumOpen -Items @(& $item 'Ann' 'c1') -Changes @($change) -OwnNames @('Me') -Now $now)
        Assert-That ($a.Count -eq 1 -and $a[0].text -ceq 'new comment by Ann in DEV.to' -and $a[0].since -ceq '2026-12-14') "opened: $($a | ConvertTo-Json -Compress)"
        $b = @(Update-DwForumOpen -Previous $a -Items @(& $item 'Ann' 'c1') -OwnNames @('Me') -Now $now.AddDays(1))
        Assert-That ($b.Count -eq 1 -and $b[0].since -ceq '2026-12-14') 'the comment was shown for one day only'
        Assert-That (@(Update-DwForumOpen -Previous $b -Items @(& $item 'Me' 'c2') -OwnNames @('Me') -Now $now).Count -eq 0) 'our answer did not close it'
        Assert-That (@(Update-DwForumOpen -Items @(& $item 'Ann' 'c1') -Changes @($change) -BrowserIds @('devto:1') -Now $now).Count -eq 0) 'a topic the browser reads was counted twice'
    }

    Test-Case '11a. answers on Reddit, from the letters of the site' {
        $bullet = [char]0x2022
        $data = @{ signedIn = $true; notes = @(); letters = @(
                @{ subject = 'u/Ann_1 replied to your post in r/winapps'; date = '2026-12-10T10:00:00Z'; text = "old $bullet Title" },
                @{ subject = 'u/Ann_1 replied to your comment in r/winapps'; date = '2026-12-12T10:00:00Z'; text = "Is it free? $bullet Title" },
                @{ subject = 'u/Bob mentioned you in r/other'; date = '2026-12-11T10:00:00Z'; text = 'look' },
                @{ subject = 'r/news: he replied to everything'; date = '2026-12-12T11:00:00Z'; text = 'digest' }) }
        $con = New-Console; $con.groups | Add-Member -NotePropertyName mail -NotePropertyValue (ConvertTo-Obj @{ status = 'ok'; dataAt = '2026-12-14T09:05:00'; data = $data })
        $topic = ConvertTo-Obj @{ id = 'reddit:WinApps:1'; repo = 'win'; url = 'https://x/topic'; venueKind = 'reddit'; state = 'ok' }
        $f = @(Get-DwFindings -Console $con -Targets $targets -ForumItems @($topic) -Now $now | Where-Object section -ceq 'answer')
        Assert-That ($f.Count -eq 2) "letters: $($f | ConvertTo-Json -Compress)"
        $ann = @($f | Where-Object title -ceq 'Reddit r/winapps: reply by u/Ann_1')
        Assert-That ($ann.Count -eq 1 -and $ann[0].repo -ceq 'win' -and $ann[0].url -ceq 'https://x/topic' -and $ann[0].text -ceq "'Is it free?' and 1 more. Archive the letter when it is answered" -and $ann[0].since -ceq '2026-12-12') "reply: $($ann | ConvertTo-Json -Compress)"
        $bob = @($f | Where-Object title -ceq 'Reddit r/other: mention by u/Bob')
        Assert-That ($bob.Count -eq 1 -and $bob[0].url -ceq 'https://www.reddit.com/r/other/') "mention: $($bob | ConvertTo-Json -Compress)"
        Assert-That (@(Get-DwLimits -ForumItems @($topic) -ByMail)[0] -match '^Reddit writes to us') 'the limit still says that nothing is known'
        $con.groups.mail.status = 'failed'; $con.groups.mail | Add-Member -NotePropertyName reason -NotePropertyValue 'no answer'
        Assert-That (@(Get-DwGaps -Console $con) -ccontains 'Reddit letters in Gmail: no answer (last read 2026-12-14 09:05)') 'an unread mailbox is not reported'
    }

    Test-Case '12. the report' {
        $f = @(Get-DwFindings -Console $console @common -PreviousOpen @())
        $md = Format-DwReport -Findings $f -Gaps @('Play API: quota') -Changes @('one-mob on github: 2.0 live') -Behind @('win is live') -Notes @('a note') -Now $now -Seconds 61 -CostUsd 1.5
        $last = -1
        foreach ($h in 'Ready to publish', 'Stuck', 'Waiting for an answer', 'Crashes and hangs', 'In review', 'Changed since', 'Already public', 'Not read', 'Notes of') {
            $at = $md.IndexOf("## $h"); Assert-That ($at -gt $last) "'$h' is missing or out of order"; $last = $at
        }
        Assert-That ($md -match '\*\*2026-12-14 09:07:\*\* 1 to publish, 3 stuck, 2 to answer, 1 with crashes, 2 in review; not everything was read') "first line: $(($md -split "`n")[2])"
        Assert-That ($md -match 'ticket one-mob:ONE-0007 Verified - shipped in 2\.0' -and $md -match 'draft, not checked against the product: Есть в настройках\.') 'a ticket or a draft is missing'
        $limits = @(Get-DwLimits -ForumItems @([pscustomobject]@{ venueKind = 'reddit'; id = 'reddit:sub:1'; url = 'https://x/1' }, [pscustomobject]@{ venueKind = '4pda'; id = '4pda:1'; url = 'u' }))
        $known = Format-DwReport -Limits $limits -Now $now
        Assert-That ($limits.Count -eq 1 -and $limits[0] -ceq 'Reddit refuses automated readers: [r/sub](https://x/1)' -and $known -match '## Look there yourself' -and $known -notmatch 'not everything was read') 'a permanent limit is reported as a gap of the day'
        $empty = Format-DwReport -Now $now
        Assert-That ($empty -match '(?s)## Ready to publish.*?Nothing\..*## Stuck.*?Nothing\.' -and $empty -notmatch '## Not read') 'the empty report'
        $gaps = @(Get-DwGaps -Console (ConvertTo-Obj @{ groups = @{ play = @{ status = 'not-run'; reason = 'Chrome is closed'; dataAt = '2026-12-13T09:05:00' }; microsoft = @{ status = 'ok' } } }))
        Assert-That ($gaps[0] -ceq 'Play Console: Chrome is closed (last read 2026-12-13 09:05)' -and $gaps[1] -ceq '4PDA and Ru-Board: not read' -and $gaps.Count -eq 2) "gaps: $($gaps -join ' / ')"
    }

    Test-Case '13. daily-watch.ps1 offline over a console state' {
        $dir = Join-Path $scratch 'run'; $null = New-Item -ItemType Directory -Path $dir -Force
        $day = (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        Write-DcJson -Path (Join-Path $dir 'targets.json') -Value $targets
        Write-DcJson -Path (Join-Path $dir 'console-watch-state.json') -Value (New-Console -Apps $apps -Products @((New-Product '9AAA')) -Threads $threads -Day $day)
        $daily = Join-Path $repoRoot 'tools/daily-watch.ps1'
        $a = @{ ConsoleTargetsPath = (Join-Path $dir 'targets.json'); StatePath = (Join-Path $dir 'state.json'); ReportPath = (Join-Path $dir 'report.md'); PortfolioSummaryPath = (Join-Path $dir 'summary.json')
            SkipStoreWatch = $true; SkipForumWatch = $true; SkipReleaseProbe = $true; SkipExternalBlocks = $true; Offline = $true }
        $dry = (& $daily @a -DryRun -Json) -join "`n" | ConvertFrom-Json -Depth 20
        Assert-That ($dry.counts.publish -eq 1 -and @(Get-ChildItem $dir).Count -eq 2) 'a dry run wrote a file or found nothing'
        $null = & $daily @a -Json
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $rec = Read-DcJson (Join-Path $dir 'daily-watch-run.json')
        Assert-That ($rec.date -ceq $day -and $rec.counts.publish -eq 1 -and $rec.parts.play.status -ceq 'ok' -and $rec.exitCode -eq 0) "record: $($rec | ConvertTo-Json -Depth 4 -Compress)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $dir 'report.md')).Contains('Three is approved by Google Play')) 'the report misses the approval'
        $stamp = (Get-Item (Join-Path $dir 'daily-watch-run.json')).LastWriteTimeUtc
        $said = @(& $daily @a -OncePerDay) -join ' '
        Assert-That ($LASTEXITCODE -eq 0 -and $said -match 'already complete' -and (Get-Item (Join-Path $dir 'daily-watch-run.json')).LastWriteTimeUtc -eq $stamp) "once per day: $said"
        $bad = $a.Clone(); $bad.ConsoleTargetsPath = Join-Path $dir 'no-such.json'
        $null = & $daily @bad -Json
        Assert-That ($LASTEXITCODE -eq 1 -and (Read-DcJson (Join-Path $dir 'daily-watch-run.json')).parts.console.status -ceq 'failed') 'a missing targets file passed as a clean run'

        $mk = { param($Status, $Attempts, $Date = '2026-12-14') ConvertTo-Obj @{ date = $Date; attempts = $Attempts; parts = @{ play = @{ status = 'ok'; reason = '' }; forums = @{ status = $Status; reason = '' } } } }
        Assert-That (Test-DwRunComplete -Record (& $mk 'ok' 1) -Now $now) 'a full day is not complete'
        Assert-That (-not (Test-DwRunComplete -Record (& $mk 'failed' 1) -Now $now)) 'a missing part is complete after one attempt'
        Assert-That (Test-DwRunComplete -Record (& $mk 'failed' 3) -Now $now) 'a fourth attempt is started'
        Assert-That (-not (Test-DwRunComplete -Record (& $mk 'ok' 1 '2026-12-13') -Now $now)) 'yesterday counts for today'
    }

    Test-Case '14. pq brief' {
        . (Join-Path $repoRoot 'tools/harness/portfolio/lib/registry.ps1')
        . (Join-Path $repoRoot 'tools/harness/portfolio/lib/brief.ps1')
        $offset = [DateTimeOffset]::new($now).ToString('zzz')
        $rec = ConvertTo-Obj @{ finishedAt = "2026-12-14T09:07:00$offset"; counts = @{ publish = 0; stuck = 3; answer = 1; crash = 0; review = 2 }; reportPath = 'C:\r.md'
            parts = [ordered]@{ store = @{ status = 'ok'; reason = '' }; forums = @{ status = 'not-run'; reason = 'Chrome is closed' } } }
        $l = @(Format-PqDailyWatchRunLines $rec $now.AddHours(3))
        Assert-That ($l[0] -ceq 'Daily watch 2026-12-14 09:07: 0 to publish, 3 stuck, 1 to answer, 0 with crashes, 2 in review | not read: forums (Chrome is closed)' -and $l[1] -ceq '  report: C:\r.md') "fresh: $($l -join ' / ')"
        $l = @(Format-PqDailyWatchRunLines $rec $now.AddHours(50))
        Assert-That ($l[0] -match '^Daily watch did not run for 50 h, last run 2026-12-14 09:07:') "overdue: $($l[0])"
        Assert-That (@(Format-PqDailyWatchRunLines ([pscustomobject]@{ finishedAt = '' }) $now).Count -eq 0) 'a record without a time printed a line'
    }

    Test-Case '15. the schedule' {
        $inst = Join-Path $repoRoot 'tools/harness/portfolio/install-daily-routine.ps1'
        $plan1 = (& $inst -DryRun -At '09:30' *>&1) -join ' '
        Assert-That ($LASTEXITCODE -eq 0 -and $plan1 -match 'daily at 09:30, again each hour for 6 h' -and $plan1 -match '--headless' -and $plan1 -match '-Quiet -OncePerDay') "plan: $plan1"
        $plain = Join-Path $scratch 'plain.ps1'; [IO.File]::WriteAllText($plain, "param([switch] `$Quiet)`n")
        $plan2 = (& $inst -DryRun -ScriptPath $plain *>&1) -join ' '
        Assert-That ($plan2 -match 'daily at 09:00: ' -and $plan2 -notmatch 'OncePerDay') "a script without the switch: $plan2"
        $null = & $inst -DryRun -RepeatHours 24 *>&1 2>&1
        Assert-That ($LASTEXITCODE -eq 2) "-RepeatHours 24: exit $LASTEXITCODE"
    }
} finally {
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Output "daily-console-pass: $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
