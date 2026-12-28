# The findings, the report and the run record of tools/daily-watch.ps1.
#
# Dot-source this file after tools/daily-console-lib.ps1 (it uses Get-DcProp and Find-DcTickets); it defines functions
# only, has no parameters and prints nothing.
#
#   ConvertFrom-DwProbeLines  what `pq releases -Probe` printed, as readings, refusals and changes
#   Get-DwFindings            every open finding of one run
#   Get-DwBehind              what is public while the release ledger still says it is on its way
#   Get-DwGaps                what the run did not read today, one sentence each
#   Get-DwLimits              what no run can read
#   Format-DwReport           the Markdown report, sections in the order the owner acts on them
#   New-DwRunRecord           the record `pq brief` reads: when the routine last ran, its counts, the part that is missing
#   Test-DwRunComplete        whether the day needs no further run
#
# Sections: publish (approved, waits for the publish button), stuck, answer (a review or a post waits for a reply), crash,
# review (in somebody else's hands, nothing to do). A finding is derived again on every run, so it stays in the report
# until its source no longer shows it.

$script:DwSections = [ordered]@{
    publish = 'Ready to publish - needs your button'
    stuck   = 'Stuck - needs a decision or a fix'
    answer  = 'Waiting for an answer'
    crash   = 'Crashes and hangs'
    review  = 'In review - nothing to do'
}
$script:DwReviewLimitDays = 7
$script:DwStoreNames = @{ play = 'Google Play'; msstore = 'Microsoft Store'; edge = 'Edge Add-ons'; chrome = 'Chrome Web Store'; vscode = 'VS Code Marketplace' }

function ConvertTo-DwDate {
    # A date or a timestamp written by a page, a ledger or this routine, or the Unix seconds of the Play Reviews API, as a
    # DateTime; $null when it is none.
    param([AllowNull()][string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    if ($Text -match '^\d{9,11}$') { return [DateTimeOffset]::FromUnixTimeSeconds([long]$Text).LocalDateTime }
    $d = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal, [ref]$d)) { return $d.LocalDateTime }
    return $null
}

function Format-DwDay { param([Parameter(Mandatory)][datetime] $Date) return $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }

function Get-DwGroup {
    # One console group as { data; fresh; asOf }. Data of an earlier day is still used - a finding does not vanish because
    # the browser was closed today - and every line made from it says from which day it is.
    param([AllowNull()] $Console, [Parameter(Mandatory)][string] $Name, [Parameter(Mandatory)][datetime] $Now)
    $g = Get-DcProp (Get-DcProp $Console 'groups') $Name
    $at = [string](Get-DcProp $g 'dataAt' '')
    $fresh = ($null -ne $g -and [string](Get-DcProp $g 'status' '') -cin @('ok', 'partial') -and $at.StartsWith((Format-DwDay $Now), [StringComparison]::Ordinal))
    return [pscustomobject]@{ data = (Get-DcProp $g 'data'); fresh = $fresh; asOf = $(if ($fresh -or $at.Length -lt 10) { '' } else { " (as read on $($at.Substring(0, 10)))" }) }
}

function Get-DwList { param([AllowNull()] $Obj, [Parameter(Mandatory)][string] $Name) return [object[]]@(Get-DcProp $Obj $Name @() | Where-Object { $null -ne $_ }) }

function Get-DwProductName {
    # The product of a watched topic without the version its ledger row carries: a title must not change with a release.
    param([AllowNull()] $Thread)
    return ([string](Get-DcProp $Thread 'product' '') -replace '\s*\(`?v?[\d.]+[^)]*\)', '').Trim()
}

function ConvertFrom-DwProbeLines {
    # The console text of `pq releases -Probe` as { readings: [{ repo; key; track; release; lifecycle }];
    # refused: [{ repo; reason; tracks }]; changes: [{ repo; key; text }] }.
    param([AllowEmptyCollection()][AllowEmptyString()][string[]] $Lines = @())
    $readings = [System.Collections.Generic.List[object]]::new(); $changes = [System.Collections.Generic.List[object]]::new()
    $refused = [ordered]@{}
    $repo = ''
    foreach ($line in $Lines) {
        if ($line -cmatch '^(\S+)\s+probe(\s|$)') { $repo = $Matches[1]; continue }
        if ($line -cmatch '^\S') { $repo = ''; continue }
        if (-not $repo) { continue }
        if ($line -cmatch "^\s+(\S+)\s+reading: track (\S+), release '([^']*)', lifecycle ([A-Z_]+)") {
            $readings.Add([pscustomobject]@{ repo = $repo; key = $Matches[1]; track = $Matches[2]; release = $Matches[3]; lifecycle = $Matches[4] })
        } elseif ($line -cmatch '^\s+(\S+)\s+(?:reading: track (\S+),.* did not answer|unverified: .*release lifecycle of track \S+) \(([^)]*)\)') {
            if (-not $refused.Contains($repo)) { $refused[$repo] = [pscustomobject]@{ repo = $repo; reason = $Matches[3]; tracks = 0 } }
            $refused[$repo].tracks++
        } elseif ($line -cmatch '^\s+(\S+)\s+changed: (.+)$') { $changes.Add([pscustomobject]@{ repo = $repo; key = $Matches[1]; text = $Matches[2].Trim() }) }
        elseif ($line -cmatch '^\s+probe failed (.+)$') { $refused[$repo] = [pscustomobject]@{ repo = $repo; reason = "probe failed $($Matches[1])"; tracks = 0 } }
    }
    return [pscustomobject]@{ readings = $readings.ToArray(); changes = $changes.ToArray(); refused = [object[]]@($refused.Values) }
}

function Get-DwFlights {
    # The in-flight versions of `pq releases -Json`, flat: [{ repo; key; kind; version; state; at; url; note }].
    param([AllowNull()][object[]] $ReleaseRepos)
    $out = foreach ($r in @($ReleaseRepos | Where-Object { $null -ne $_ })) {
        foreach ($c in (Get-DwList $r 'channels')) {
            foreach ($f in (Get-DwList $c 'inFlight')) {
                [pscustomobject]@{ repo = [string]$r.key; key = [string]$c.key; kind = [string]$c.kind; version = [string]$f.version; state = [string]$f.state; at = [string](Get-DcProp $f 'at' ''); url = [string](Get-DcProp $f 'url' ''); note = [string](Get-DcProp $f 'note' '') }
            }
        }
    }
    return [object[]]@($out)
}

function Get-DwMicrosoftState {
    # What Partner Center showed for a repository's channel: '' when it was not read.
    param([AllowNull()] $Group, [AllowNull()] $Targets, [Parameter(Mandatory)][string] $Repo, [Parameter(Mandatory)][string] $Kind)
    $ms = Get-DcProp $Targets 'microsoft'
    $ids = if ($Kind -ceq 'msstore') { @(Get-DwList $ms 'products' | Where-Object { $_.repo -ceq $Repo } | ForEach-Object { [string]$_.storeId }) }
    elseif ($Kind -ceq 'edge') { @(Get-DwList $ms 'edge' | Where-Object { $_.repo -ceq $Repo } | ForEach-Object { [string]$_.id }) } else { @() }
    $p = @(Get-DwList $Group.data 'products' | Where-Object { $ids -ccontains [string]$_.id -and [bool]$_.statusLoaded }) | Select-Object -First 1
    if ($null -eq $p) { return '' }
    if ([bool]$p.updateInCertification) { return 'in-certification' }
    return [string]$p.state
}

function Get-DwLetters {
    # Reddit's letters as [{ title; repo; url; text; since }], one per author and place, the newest text first. The site itself
    # is closed to programs, so nobody can see there that a letter was answered: it stays until it leaves the inbox or the
    # search window of 14 days.
    param([AllowNull()] $Data, [object[]] $ForumItems = @())
    $rows = [ordered]@{}
    foreach ($l in @(Get-DwList $Data 'letters' | Sort-Object { [string]$_.date } -Descending)) {
        $m = [regex]::Match([string]$l.subject, '\bu/([\w-]+)\s+(replied|mentioned)\b.*?\br/(\w+)')
        if (-not $m.Success) { continue }
        $sub = $m.Groups[3].Value
        $title = "Reddit r/${sub}: $(if ($m.Groups[2].Value -ceq 'replied') { 'reply' } else { 'mention' }) by u/$($m.Groups[1].Value)"
        if ($rows.Contains($title)) { $rows[$title].more++; continue }
        $topics = @($ForumItems | Where-Object { $null -ne $_ -and ([string](Get-DcProp $_ 'id' '')).StartsWith("reddit:${sub}:", [StringComparison]::OrdinalIgnoreCase) })
        $one = if ($topics.Count -eq 1) { $topics[0] } else { $null }
        # After the comment Reddit puts a bullet and the title of the topic.
        $words = (([string]$l.text -split ' \u2022 ')[0] -replace '\s+', ' ').Trim()
        $rows[$title] = [pscustomobject]@{
            title = $title; repo = [string](Get-DcProp $one 'repo' 'reddit'); url = [string](Get-DcProp $one 'url' "https://www.reddit.com/r/$sub/")
            text = $words; since = [string]$l.date; more = 0
        }
    }
    return [object[]]@($rows.Values)
}

function Get-DwFindings {
    # [{ key; section; repo; title; text; url; tickets; draft; since; firstSeen; new }]. -PreviousOpen is the last record's
    # `open`; -FirstRun marks nothing as new, because on the first run everything would be.
    param(
        [AllowNull()] $Console, [AllowNull()] $Targets, [object[]] $StoreItems = @(), [object[]] $ForumItems = @(), [object[]] $ForumOpen = @(),
        [AllowNull()] $Probe, [object[]] $Flights = @(), [hashtable] $SpecRoots = @{},
        [object[]] $PreviousOpen = @(), [switch] $FirstRun, [Parameter(Mandatory)][datetime] $Now
    )
    $list = [System.Collections.Generic.List[object]]::new()
    $add = {
        param([string]$Section, [string]$Repo, [string]$Title, [string]$Text, [string]$Url = '', $Tickets = @(), [string]$Draft = '', [string]$Since = '')
        $list.Add([pscustomobject]@{ key = "$Repo|$Title"; section = $Section; repo = $Repo; title = $Title; text = $Text; url = $Url; tickets = @($Tickets | Where-Object { $null -ne $_ }); draft = $Draft; since = $Since; firstSeen = ''; new = $false })
    }

    # Google Play: the console, and the Play API for what the console did not say.
    $playTargets = Get-DcProp $Targets 'play'
    $apps = Get-DwList $playTargets 'apps'
    $play = Get-DwGroup -Console $Console -Name 'play' -Now $Now
    $base = "https://play.google.com/console/u/0/developers/$([string](Get-DcProp $playTargets 'developerId' ''))"
    $readRepos = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($a in (Get-DwList $play.data 'apps')) {
        $app = @($apps | Where-Object { $_.package -ceq [string]$a.package }) | Select-Object -First 1
        if ($null -eq $app -or -not [bool]$a.loaded) { continue }
        $null = $readRepos.Add([string]$app.repo)
        $name = [string]$app.name
        $facts = Get-DwList $a 'facts'
        $inReview = @($facts | Where-Object { $_.state -ceq 'in-review' })
        $page = "$base/app/$($app.appId)/publishing"
        $past = [System.Collections.Generic.List[string]]::new(); $pastTickets = @()
        foreach ($f in $facts) {
            switch -CaseSensitive ([string]$f.state) {
                'ready-to-publish' { & $add 'publish' $app.repo "$name is approved by Google Play" "$($f.detail)$($play.asOf)" $page; break }
                'not-sent' { & $add 'stuck' $app.repo "${name}: changes not sent for review" "$($f.detail)$($play.asOf)" $page; break }
                'removed' { & $add 'stuck' $app.repo "$name is removed from Google Play" "$($f.detail)$($play.asOf)" $page; break }
                { $_ -cin @('rejected', 'policy-issue', 'policy-warning') } {
                    $root = [string]$SpecRoots[[string]$app.repo]
                    $tickets = if ($root -and [string]$f.title) { @(Find-DcTickets -SpecRoot $root -Title ([string]$f.title)) } else { @() }
                    $what = switch ([string]$f.state) { 'rejected' { "rejected$(if ($f.date) { " $($f.date)" })" } 'policy-issue' { 'policy issue' } default { 'policy warning' } }
                    if ($f.fixBy) { $what += ", fix by $($f.fixBy)" }
                    if ($inReview.Count -gt 0) { $past.Add("$what - $($f.title)"); $pastTickets += $tickets }
                    else { & $add 'stuck' $app.repo "${name}: $($f.title)" "$what; no newer version is in review$($play.asOf)" "$base/app/$($app.appId)/policy-center" $tickets }
                }
            }
        }
        if ($inReview.Count -gt 0) {
            $detail = (@($inReview | ForEach-Object { ([string]$_.detail).Trim().TrimEnd('.') } | Where-Object { $_ } | Select-Object -Unique) -join '; ')
            $sent = @($Flights | Where-Object { $_.repo -ceq $app.repo -and $_.kind -ceq 'play' -and $_.state -ceq 'submitted' -and $_.version -and $detail.Contains($_.version) } | Sort-Object at | Select-Object -First 1)
            if ($past.Count -gt 0) { $detail += "; open on the policy page: $($past -join '; ')" }
            # A version sent again after a rejection waits since the rejection, whatever day it was first sent.
            $since = @(@($(if ($sent.Count -gt 0) { $sent[0].at })) + @($facts | Where-Object { $_.state -ceq 'rejected' } | ForEach-Object { [string]$_.date }) |
                    ForEach-Object { ConvertTo-DwDate ([string]$_) } | Where-Object { $null -ne $_ } | Sort-Object -Descending | Select-Object -First 1)
            & $add 'review' $app.repo "$name on Google Play" "$detail$($play.asOf)" $page $pastTickets '' $(if ($since.Count -gt 0) { Format-DwDay $since[0] } else { '' })
        }
    }
    # The home page counts all apps of the account by itself. When it counts an approval that no app page showed, the count
    # is the finding: a missed publish button is the costliest silence.
    $card = [string](Get-DcProp $play.data 'homeCard' '')
    if ($card -match '(?i)ready to publish|approved' -and @($list | Where-Object section -ceq 'publish').Count -eq 0) {
        & $add 'publish' '' 'Play Console home counts an approved app' "$card; no app page showed it$($play.asOf)" "$base/home"
    }
    $said = @{ APPROVED_NOT_PUBLISHED = @('publish', 'approved, waits for the publish button'); NOT_SENT_FOR_REVIEW = @('stuck', 'not sent for review'); NOT_APPROVED = @('stuck', 'rejected'); IN_REVIEW = @('review', 'in review') }
    foreach ($rd in (Get-DwList $Probe 'readings')) {
        $s = $said[[string]$rd.lifecycle]
        if ($null -eq $s) { continue }
        # The console page of today names the same release with more around it, so the API adds only what the page could not:
        # an approval always, and anything but a plain review while the page is from an earlier day.
        $known = $readRepos.Contains([string]$rd.repo)
        if ($s[0] -ceq 'publish') { if (@($list | Where-Object { $_.section -ceq 'publish' -and $_.repo -ceq $rd.repo }).Count -gt 0) { continue } }
        elseif ($known -and ($play.fresh -or $s[0] -ceq 'review')) { continue }
        & $add $s[0] $rd.repo "$($rd.repo) $($rd.key)" "$($rd.release): $($s[1]) (Play API, track $($rd.track))" $base
    }

    # The other stores: the release ledgers after today's probe, and what Partner Center asks for.
    $ms = Get-DwGroup -Console $Console -Name 'microsoft' -Now $Now
    foreach ($f in @($Flights | Where-Object { $null -ne $_ -and $_.kind -cnotin @('play', 'manual') })) {
        $live = (Get-DwMicrosoftState -Group $ms -Targets $Targets -Repo $f.repo -Kind $f.kind) -ceq 'live'
        $tail = if ($f.note) { " - $($f.note)" } else { '' }
        if ($f.state -ceq 'submitted') { if (-not $live) { & $add 'review' $f.repo "$($f.repo) on $($f.key)" "$($f.version) is submitted" $f.url @() '' $f.at } }
        elseif ($f.state -ceq 'pending') { if (-not $live) { & $add 'stuck' $f.repo "$($f.repo) on $($f.key)" "$($f.version) is prepared and not handed to the store$tail" $f.url @() '' $f.at } }
        else { & $add 'stuck' $f.repo "$($f.repo) on $($f.key)" "$($f.version) is $($f.state)$tail" $f.url @() '' $f.at }
    }
    $msTargets = @(@(Get-DwList (Get-DcProp $Targets 'microsoft') 'products') + @(Get-DwList (Get-DcProp $Targets 'microsoft') 'edge'))
    foreach ($p in @(Get-DwList $ms.data 'products' | Where-Object { [bool]$_.statusLoaded -and [string]$_.state -ceq 'needs-attention' })) {
        $t = @($msTargets | Where-Object { [string](Get-DcProp $_ 'storeId' (Get-DcProp $_ 'id' '')) -ceq [string]$p.id }) | Select-Object -First 1
        if ($null -ne $t) { & $add 'stuck' $t.repo "$($t.name) in Partner Center" "$($p.detail)$($ms.asOf)" 'https://partner.microsoft.com/en-us/dashboard/home' }
    }

    # Reviews without a reply, and crashes.
    foreach ($it in @($StoreItems | Where-Object { $null -ne $_ })) {
        $where = [string]$script:DwStoreNames[[string]$it.kind]
        $app = @($apps | Where-Object { $_.package -ceq [string](Get-DcProp $it 'targetId' '') }) | Select-Object -First 1
        $tgt = @($msTargets | Where-Object { [string](Get-DcProp $_ 'storeId' (Get-DcProp $_ 'id' '')) -ceq [string](Get-DcProp $it 'targetId' '') }) | Select-Object -First 1
        $name = if ($null -ne $app) { [string]$app.name } elseif ($null -ne $tgt) { [string]$tgt.name } else { [string]$it.repo }
        $url = if ($null -ne $app) { "$base/app/$($app.appId)/user-feedback/reviews" } else { '' }
        $open = @(Get-DwList $it 'openReviews')
        foreach ($r in $open) {
            $stars = [string](Get-DcProp $r 'starRating' (Get-DcProp $r 'stars' '?'))
            $words = [string](Get-DcProp $r 'snippet' (Get-DcProp $r 'text' ''))
            $words = if ($words) { ": '$words'" } else { ', without text' }
            & $add 'answer' $it.repo "$name review by $([string](Get-DcProp $r 'author' 'a user'))" "$stars stars on $where$words" $url @() '' ([string](Get-DcProp $r 'lastModified' (Get-DcProp $r 'date' '')))
        }
        if ($open.Count -eq 0 -and [int](Get-DcProp $it 'unrepliedCount' 0) -gt 0) { & $add 'answer' $it.repo "$name reviews" "$($it.unrepliedCount) without a reply on $where" $url }
        if ([int](Get-DcProp $it 'newRatings' 0) -gt 0) {
            $id = [string](Get-DcProp $it 'targetId' '')
            $read = switch ([string]$it.kind) { 'chrome' { "https://chromewebstore.google.com/detail/$id/reviews" } 'vscode' { "https://marketplace.visualstudio.com/items?itemName=$id&ssr=false#review-details" } default { '' } }
            & $add 'answer' $it.repo "$name on $where" "$($it.newRatings) new rating(s), now $($it.ratingCount) with $($it.averageRating) of 5 on average; the words are on the store page only" $read @() '' ([string](Get-DcProp $it 'newRatingsAt' ''))
        }
        if ([int](Get-DcProp $it 'errorIssueCount' 0) -gt 0) {
            $top = @(Get-DwList $it 'issues' | Select-Object -First 2 | ForEach-Object { "$($_.type) in $($_.cause), $($_.errorReportCount) report(s), version code $($_.lastVersionCode)" }) -join '; '
            $sum = if ($top) { "$($it.errorIssueCount) issue(s): $top" } else { "crashes $([int]$it.crashIssueCount), hangs $([int]$it.errorIssueCount - [int]$it.crashIssueCount) in the last 30 days" }
            & $add 'crash' $it.repo "$name on $where" $sum
        }
    }

    # Forum topics: the browser pass says who waits; for a venue with a public feed the watcher says that a comment came.
    $fm = Get-DwGroup -Console $Console -Name 'forums' -Now $Now
    foreach ($t in (Get-DwList $fm.data 'threads')) {
        $f = @($ForumItems | Where-Object { [string]$_.id -ceq [string]$t.id }) | Select-Object -First 1
        $repo = [string](Get-DcProp $f 'repo' ''); $link = [string](Get-DcProp $f 'url' '')
        $label = "$(Get-DwProductName $f) topic $($t.id)".Trim()
        if ([string]$t.state -ceq 'removed') { & $add 'stuck' $repo $label "the topic is closed, deleted or not found$($fm.asOf)" $link }
        if ([bool]$t.waitingForAnswer) {
            & $add 'answer' $repo $label "$($t.question)$(if ([bool]$t.byModerator) { " Last post by a moderator, $($t.lastPostAuthor)." })$(if ([bool]$t.ambiguous) { ' Needs your decision.' })$($fm.asOf)" $link @() ([string]$t.replyDraft) ([string]$t.lastPostAt)
        }
    }
    foreach ($o in @($ForumOpen | Where-Object { $null -ne $_ })) { & $add 'answer' ([string](Get-DcProp $o 'repo' '')) "$(Get-DwProductName $o) topic $($o.id)" ([string]$o.text) ([string]$o.url) @() '' ([string](Get-DcProp $o 'since' '')) }

    # Answers on Reddit, from the letters the site sends about them.
    $mail = Get-DwGroup -Console $Console -Name 'mail' -Now $Now
    foreach ($l in (Get-DwLetters -Data $mail.data -ForumItems $ForumItems)) {
        & $add 'answer' $l.repo $l.title "'$($l.text)'$(if ($l.more -gt 0) { " and $($l.more) more" }). Archive the letter when it is answered$($mail.asOf)" $l.url @() '' $l.since
    }

    # Since when, what is new, and a review that takes longer than a store needs for it.
    $before = @{}
    foreach ($p in @($PreviousOpen | Where-Object { $null -ne $_ })) { $before[[string]$p.key] = $p }
    $today = Format-DwDay $Now
    foreach ($x in $list) {
        $p = $before[$x.key]
        $x.firstSeen = if ($null -ne $p) { [string]$p.firstSeen } else { $today }
        # A second run of the same day keeps the mark of the first one.
        $x.new = if ($null -ne $p) { $x.firstSeen -ceq $today -and [bool](Get-DcProp $p 'new' $false) } else { -not $FirstRun }
        $d = ConvertTo-DwDate $(if ($x.since) { $x.since } else { $x.firstSeen })
        $x.since = if ($null -ne $d) { Format-DwDay $d } else { $x.firstSeen }
        if ($x.section -ceq 'review' -and $null -ne $d -and ($Now.Date - $d.Date).Days -gt $script:DwReviewLimitDays) {
            $x.section = 'stuck'; $x.text = "waits for the store for $(($Now.Date - $d.Date).Days) days: $($x.text)"
        }
    }
    return [object[]]$list.ToArray()
}

function Update-DwForumOpen {
    # Comments in topics that the browser pass does not read (DEV.to, Hsoub): [{ id; repo; product; url; text; commentId;
    # since }]. A new comment by somebody else opens one; it stays until our account writes the last comment or the topic
    # leaves the inventory. Such a venue names the writer only sometimes, so an unnamed one is kept open.
    param([object[]] $Previous = @(), [object[]] $Items = @(), [object[]] $Changes = @(), [string[]] $BrowserIds = @(), [string[]] $OwnNames = @(), [Parameter(Mandatory)][datetime] $Now)
    $open = [ordered]@{}
    foreach ($p in @($Previous | Where-Object { $null -ne $_ })) { $open[[string]$p.id] = $p }
    foreach ($c in @($Changes | Where-Object { $null -ne $_ -and $null -ne (Get-DcProp $_ 'routing') -and $BrowserIds -cnotcontains [string]$_.id })) {
        $i = @($Items | Where-Object { [string]$_.id -ceq [string]$c.id }) | Select-Object -First 1
        $who = [string](Get-DcProp $i 'lastCommentAuthor' '')
        $open[[string]$c.id] = [pscustomobject]@{
            id = [string]$c.id; repo = [string](Get-DcProp $i 'repo' ''); product = [string]$c.product; url = [string]$c.url
            text = "new comment$(if ($who) { " by $who" }) in $([string](Get-DcProp $i 'venue' 'the topic'))$(if ([string](Get-DcProp $c 'type' '') -ceq 'moderation-change') { '; the moderation state changed' })"
            commentId = [string](Get-DcProp $i 'lastCommentId' ''); since = (Format-DwDay $Now)
        }
    }
    foreach ($id in @($open.Keys)) {
        $i = @($Items | Where-Object { [string]$_.id -ceq $id }) | Select-Object -First 1
        if ($BrowserIds -ccontains $id -or ($Items.Count -gt 0 -and $null -eq $i) -or ($null -ne $i -and $OwnNames -contains [string](Get-DcProp $i 'lastCommentAuthor' ''))) { $open.Remove($id) }
    }
    return [object[]]@($open.Values)
}

function Get-DwBehind {
    # Versions a store already serves while the release ledger still says submitted or pending: one sentence each. The
    # routine confirms nothing itself - a Play reading is not a proof of publication (RELEASE-LEDGER rule 12).
    param([AllowNull()] $Console, [AllowNull()] $Targets, [AllowNull()] $Probe, [object[]] $Flights = @(), [Parameter(Mandatory)][datetime] $Now)
    $ms = Get-DwGroup -Console $Console -Name 'microsoft' -Now $Now
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($f in @($Flights | Where-Object { $null -ne $_ -and $_.state -cin @('submitted', 'pending') })) {
        if ($f.kind -ceq 'play') {
            $hit = @(Get-DwList $Probe 'readings' | Where-Object { $_.repo -ceq $f.repo -and $_.key -ceq $f.key -and $_.lifecycle -ceq 'PUBLISHED' -and $f.version -and ([string]$_.release).Contains($f.version) })
            if ($hit.Count -gt 0) { $out.Add("$($f.repo) $($f.key) $($f.version): Google Play says published, the ledger says $($f.state)") }
        } elseif ((Get-DwMicrosoftState -Group $ms -Targets $Targets -Repo $f.repo -Kind $f.kind) -ceq 'live') {
            $out.Add("$($f.repo) $($f.key) $($f.version): Partner Center says live with nothing in certification, the ledger says $($f.state)$($ms.asOf)")
        }
    }
    return [string[]]$out.ToArray()
}

function Get-DwGaps {
    param([AllowNull()] $Console, [object[]] $StoreItems = @(), [object[]] $ForumItems = @(), [AllowNull()] $Probe, [string[]] $StepErrors = @())
    $out = [System.Collections.Generic.List[string]]::new()
    $names = [ordered]@{ play = 'Play Console'; microsoft = 'Partner Center'; forums = '4PDA and Ru-Board'; mail = 'Reddit letters in Gmail' }
    foreach ($g in $names.Keys) {
        $x = Get-DcProp (Get-DcProp $Console 'groups') $g
        if ($null -eq $x) { if ($null -ne $Console -and $g -cne 'mail') { $out.Add("$($names[$g]): not read") }; continue }
        if ([string]$x.status -ceq 'ok') { continue }
        $last = [string](Get-DcProp $x 'dataAt' '')
        $out.Add("$($names[$g]): $($x.reason)$(if ([string]$x.status -cne 'partial' -and $last.Length -ge 16) { " (last read $($last.Substring(0, 16).Replace('T', ' ')))" })")
    }
    foreach ($r in (Get-DwList $Probe 'refused')) { $out.Add("Play API, $($r.repo): $($r.reason.TrimEnd('.'))$(if ([int]$r.tracks -gt 0) { ", $($r.tracks) track(s)" })") }
    foreach ($it in @($StoreItems | Where-Object { $null -ne $_ -and [string]$_.state -ceq 'error' })) { $out.Add("$($it.repo) ($($it.id)): $($it.detail)") }
    foreach ($it in @($ForumItems | Where-Object { $null -ne $_ -and [string]$_.state -ceq 'error' })) { $out.Add("forum topic $($it.id): $([string](Get-DcProp $it 'detail' 'read error'))") }
    foreach ($e in @($StepErrors | Where-Object { $_ })) { $out.Add($e) }
    return [string[]]$out.ToArray()
}

function Get-DwLimits {
    # What no run can read. Kept apart from the gaps: a first line that says "not everything was read" every day would hide
    # the day on which it matters.
    param([object[]] $ForumItems = @(), [switch] $ByMail)
    $out = [System.Collections.Generic.List[string]]::new()
    $reddit = @($ForumItems | Where-Object { $null -ne $_ -and [string]$_.venueKind -ceq 'reddit' })
    if ($reddit.Count -gt 0) {
        $links = @($reddit | ForEach-Object { $u = [string](Get-DcProp $_ 'url' ''); $n = "$(([string](Get-DcProp $_ 'id' 'topic') -split ':')[1])"; if ($u) { "[r/$n]($u)" } else { "r/$n" } })
        $why = if ($ByMail) { 'Reddit writes to us about answers to us; comments to other people are seen on the site only' } else { 'Reddit refuses automated readers' }
        $out.Add("${why}: $($links -join ', ')")
    }
    return [string[]]$out.ToArray()
}

function Get-DwNotes {
    # What the browser reader wrote beside its answers today, each note once.
    param([AllowNull()] $Console, [Parameter(Mandatory)][datetime] $Now)
    $out = foreach ($n in $script:DcGroupNames) {
        $g = Get-DwGroup -Console $Console -Name $n -Now $Now
        if ($g.fresh) { Get-DwList $g.data 'notes' | ForEach-Object { ([string]$_ -replace '\s+', ' ').Trim() } | Where-Object { $_ } }
    }
    return [string[]]@($out | Select-Object -Unique)
}

function Get-DwCounts {
    param([AllowEmptyCollection()][object[]] $Findings = @())
    $c = [ordered]@{}
    foreach ($s in $script:DwSections.Keys) { $c[$s] = @($Findings | Where-Object { $_.section -ceq $s }).Count }
    return $c
}

function Format-DwReport {
    param(
        [AllowEmptyCollection()][object[]] $Findings = @(), [AllowEmptyCollection()][string[]] $Gaps = @(), [AllowEmptyCollection()][string[]] $Changes = @(),
        [AllowEmptyCollection()][string[]] $Behind = @(), [AllowEmptyCollection()][string[]] $Notes = @(), [AllowEmptyCollection()][string[]] $Limits = @(), [Parameter(Mandatory)][datetime] $Now, [int] $Seconds = 0, [double] $CostUsd = 0
    )
    $c = Get-DwCounts -Findings $Findings
    $md = [System.Collections.Generic.List[string]]::new()
    $md.Add('# Daily watch'); $md.Add('')
    $md.Add("**$($Now.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)):** $($c.publish) to publish, $($c.stuck) stuck, $($c.answer) to answer, $($c.crash) with crashes, $($c.review) in review$(if ($Gaps.Count -gt 0) { "; not everything was read, see Not read" })")
    foreach ($s in $script:DwSections.Keys) {
        $rows = @($Findings | Where-Object { $_.section -ceq $s } | Sort-Object @{ Expression = { -not $_.new } }, since, title)
        $md.Add(''); $md.Add("## $($script:DwSections[$s])"); $md.Add('')
        if ($rows.Count -eq 0) { $md.Add('Nothing.'); continue }
        foreach ($f in $rows) {
            $md.Add("- $(if ($f.new) { '**NEW** ' })**$($f.title)** - $($f.text) (since $($f.since))$(if ($f.url) { " [open]($($f.url))" })")
            foreach ($t in @($f.tickets)) {
                $note = [string]$t.note
                if ($note.Length -gt 120) { $note = $note.Substring(0, 118).TrimEnd() + '..' }
                $md.Add("  - ticket $($f.repo):$($t.id) $($t.status)$(if ($note) { " - $note" })")
            }
            if ($f.draft) { $md.Add("  - draft, not checked against the product: $(([string]$f.draft -replace '\s+', ' ').Trim())") }
        }
    }
    foreach ($part in @(@('Changed since the last run', $Changes), @('Already public, release ledger behind', $Behind), @('Not read', $Gaps), @('Look there yourself', $Limits), @('Notes of the browser reader', $Notes))) {
        $lines = @($part[1] | Where-Object { $_ })
        if ($lines.Count -eq 0) { continue }
        $md.Add(''); $md.Add("## $($part[0])"); $md.Add('')
        foreach ($l in $lines) { $md.Add("- $l") }
    }
    $md.Add(''); $md.Add("Run time $([int][Math]::Ceiling($Seconds / 60)) min$(if ($CostUsd -gt 0) { ", model use $($CostUsd.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)) USD by the CLI's own count" }). The routine only reads the stores and the forums: it publishes nothing and answers nobody.")
    return ($md -join "`n") + "`n"
}

function New-DwRunRecord {
    param(
        [AllowEmptyCollection()][object[]] $Findings = @(), [AllowNull()] $Console, [AllowNull()] $Probe, [hashtable] $Steps = @{}, [string] $ReportPath = '',
        [AllowEmptyCollection()][object[]] $ForumOpen = @(), [AllowEmptyCollection()][string[]] $Changes = @(),
        [Parameter(Mandatory)][datetime] $Started, [Parameter(Mandatory)][datetime] $Finished, [int] $ExitCode = 0, [int] $Attempts = 1
    )
    $iso = { param([datetime]$D) $D.ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture) }
    $parts = [ordered]@{}
    foreach ($k in @('store', 'forum', 'releases', 'externalBlocks', 'damagedBlocks', 'console')) { if ($Steps.ContainsKey($k)) { $parts[$k] = [ordered]@{ status = [string]$Steps[$k]; reason = '' } } }
    foreach ($g in $script:DcGroupNames) {
        $x = Get-DcProp (Get-DcProp $Console 'groups') $g
        if ($null -eq $x) { continue }
        # A status of an earlier day says nothing about this one.
        $today = ([string](Get-DcProp $x 'date' '') -ceq (Format-DwDay $Started))
        $parts[$g] = [ordered]@{ status = $(if ($today) { [string]$x.status } else { 'not-run' }); reason = $(if ($today) { [string]$x.reason } else { 'not read today' }) }
    }
    return [ordered]@{
        schema = 1; date = (Format-DwDay $Started); startedAt = (& $iso $Started); finishedAt = (& $iso $Finished)
        exitCode = $ExitCode; attempts = $Attempts; counts = (Get-DwCounts -Findings $Findings); parts = $parts; reportPath = $ReportPath
        open = [object[]]@($Findings | ForEach-Object { [ordered]@{ key = $_.key; section = $_.section; firstSeen = $_.firstSeen; new = $_.new } })
        forumOpen = [object[]]@($ForumOpen); changes = [string[]]@($Changes); probe = $Probe
    }
}

function Test-DwRunComplete {
    # Whether the record's day needs no further run: every browser part was read, or the day had -MaxAttempts runs that did
    # read. A run that found Chrome closed read nothing and costs nothing, so it is not counted.
    param([AllowNull()] $Record, [Parameter(Mandatory)][datetime] $Now, [int] $MaxAttempts = 3)
    if ($null -eq $Record -or [string](Get-DcProp $Record 'date' '') -cne (Format-DwDay $Now)) { return $false }
    $parts = Get-DcProp $Record 'parts'
    $open = @((@('console') + $script:DcGroupNames) | Where-Object { $null -ne (Get-DcProp $parts $_) -and [string](Get-DcProp (Get-DcProp $parts $_) 'status' '') -cne 'ok' })
    return ($open.Count -eq 0 -or [int](Get-DcProp $Record 'attempts' 1) -ge $MaxAttempts)
}
