#requires -Version 7.0

<#
.SYNOPSIS
    pq - work the portfolio queue, inspect its logs and manage its repositories.

.DESCRIPTION
    One queue over every registered repository. Page: https://github.com/SerZhyAle/sza-unified-rules
    Guide: README.md beside this script. 'pq -Help' prints the running version first.
    Author: Serhii Zhyhunenko - https://sza.od.ua

    pq register -Path <dir> [-Key <k>] [-Enable] [-PermissionMode <mode>]
                                                   add a repository to the registry (repos.json in the portfolio
                                                   root); it joins disabled unless -Enable, with maxWorkers 1 and
                                                   concurrent false; -PermissionMode (acceptEdits, auto,
                                                   bypassPermissions, manual, dontAsk, plan) is written on its record
    pq list [-Json]                                 the registered repositories; hold=true|queue|true+queue|false
    pq dry-run [-Slots <n>] [-Json] [-All]          the global order and the slot plan; launches and writes nothing
    pq queue [-Init] [-NoOpen]                      open PORTFOLIO_QUEUE.md, synced first: every registered
                                                   repository's queued tickets, new ones added to their project's
                                                   rows, changed and status refreshed, closed ones removed; then
                                                   arranged as pq arrange; -Init writes a first one when none exists
    pq tickets [<repo>] [-NoOpen]                   open a repository's own ticket queue file (PLAN/RELEASE_QUEUE.md
                                                   unless its profile says otherwise); without a key, list every
                                                   registered repository with that file's path
    pq rank [<repo> -Rank <n>] [-Order <k1,k2,..>]  the project order (registry rank ascending, equal ranks in
                                                   array order); with <repo> -Rank set one repository's rank; with
                                                   -Order put the listed projects first in that order, the rest
                                                   after them, and write ranks 10, 20, 30, ..; bare, list it
    pq arrange                                      line PORTFOLIO_QUEUE.md up in the order of work: one package 1,
                                                   the projects by rank, each project's rows in their own order;
                                                   hold is not touched, and the order of work does not change;
                                                   under pq order list: by dependency instead - pinned rows first,
                                                   blockers above the rows they hold, heavier first, releases last
    pq order [rank|list]                            how the robots walk the queue: rank (the default) - the projects
                                                   by rank, the file orders only inside one; list - the rows of
                                                   PORTFOLIO_QUEUE.md across projects, top to bottom, the first row
                                                   with a free project slot first; list also arranges the file by
                                                   dependency at once and after every sync that adds a row; bare, print it
    pq finish [<repo>] [-Phase <p>] [-Note <t>] [-Lift] [-Json]
                                                   manage finishing mode on the shared release-prep.json state
                                                   (TASK-FLOW 0.87 section 62): bare, list finishing repositories,
                                                   their release chain and held new epics; with <repo>, open
                                                   finishing mode (phase runs by default); with -Lift, lift it
    pq pin <repo:id>                                put a ticket at the top of the first numbered package, marked # pin
    pq unpin <repo:id>                              remove the # pin marker from a ticket row, keeping other comments
    pq move <repo:id> -Up|-Down|-Top|-Bottom|-Before <repo:id>|-After <repo:id>
                                                    move an active ticket row without crossing into or out of hold
    pq sync [-Path <repository>]                    refresh the portfolio projection, optionally for one repository
    pq hold <repo[:id]>                             move a row under the hold heading
    pq release <repo[:id]>                          remove a row from under hold; a bare key also clears the
                                                    registry hold of that repository (TASK-FLOW rule 41), and a
                                                    <repo:id> target also lifts persistent thrash quarantine (0.59)
    pq agents [-Order <p1,p2,..>] [-Release <p>] [-Json]
                                                   the model providers (openai, anthropic, anthropic-api, gemini, zai, mistral,
                                                   meta, gemini-plan, local) and the order they spend tokens in; bare, list them with their
                                                   position, CLI and usage-limit hold; with -Order choose the
                                                   providers and their order (the first works until its limit is
                                                   spent, the next takes over only then) - a provider without a
                                                   record gets the shipped one; with -Release clear a provider's
                                                   limit hold, so it is tried again at once
    pq agents -Settings [-Json] | -Apply <file.json> [-Json]
                                                   the grade routes of every agent record, the raters and escalateBy
                                                   (TASK-FLOW 0.32/0.33); -Apply writes a JSON object of routes
                                                   (agent -> rows, [] removes), raters ([] removes) and escalateBy
                                                   (null removes): only the keys it names, the rest of every record
                                                   kept, refused whole when the registry check fails
    pq reserve [<percent>] [-NoOpus on|off] [-Json]
                                                   the share of the weekly Claude limit kept for the owner (TASK-FLOW 0.70):
                                                   bare, print the setting, the weekly figure Claude Code reports and whether
                                                   the robots are stopped on the subscription; <percent> (0-95, 0 = off)
                                                   sets it - the robots stop taking new passes on the subscription once
                                                   the week is 100 minus <percent> used, and return at its reset; -NoOpus on
                                                   keeps the opus routes away from the subscription's robots. Both are off
                                                   by default; the other providers are never touched
    pq cross-audit [on|off|<repo:id>] [-Json]      independent cross-model audit (TASK-FLOW 0.74 section 50): bare, print
                                                   enabled state, thresholds, counts and pending/skipped/capped entries;
                                                   on|off toggles crossModelAudit.enabled in repos.json; <repo:id> manually
                                                   queues or re-queues a closed ticket (Implemented, Verified or
                                                   BlockNeedUserTest) and resets bounces to 0
    pq doctor [-All]                                check the enabled repositories (all with -All); writes nothing
    pq start [-Drain] [-MaxTickets <n>] [-Until <time>] [-Ticket <key:id> | -Repo <key> [-StrictRepo]]
                                                   run one worker; wait when empty, or exit with -Drain; -Until
                                                   ends the run at a clock time (HH:mm, today or tomorrow, or a
                                                   full date and time): no new pass after it, a waiting worker ends
                                                   at once; -Ticket <key:id> runs exactly that ticket whatever its
                                                   rank - one pass through the normal path (occupancy, repository
                                                   lock, lease, resources, provider order), then exit; it never waits
                                                   and never takes another ticket; it passes through the hold lines
                                                   of PORTFOLIO_QUEUE.md that name its project or itself (they stay
                                                   in the file) and nothing else - the registry's hold and enabled
                                                   flags, stops, occupancy, leases and the picker's gates still
                                                   apply; -MaxTickets with it must be 0 or 1; -Repo <key> pins the
                                                   worker to that project (every hold kept, own open session there
                                                   ignored, lease/lock/hold still apply): each turn tries that
                                                   project first (cross-audits included) and falls back to the
                                                   general queue when it offers nothing (owner transcripts in
                                                   other projects are honored); with -StrictRepo it keeps the
                                                   one-project-only policy (no fallback, own-project sync only, no
                                                   other-project transcript scan); neither changes the project
                                                   order, reorders the queue file, or runs discovery; -Ticket with
                                                   -Repo and -StrictRepo without -Repo or with -Ticket are refused
    pq stop [-Level drain|pass|halt|kill] [-Kill] [-Cancel] [-Worker <n>] [-Repo <key>] [-Agent <name>] [-Ticket <key:id>]
                                                   stop; the level is pass by default (the passes in flight end, then
                                                   the worker stops), drain lets a pass-in-flight ticket go on while it
                                                   moves, halt sends a polite sessionInterrupt with grace for host-backed
                                                   passes (or ends at once when halt is none), kill ends the pass at once; -Kill is
                                                   -Level kill; -Cancel removes a pending stop file for the target (or
                                                   every worker). Without a target every worker stops; with one, only that
                                                   worker, repository (it also stays on hold), agent or ticket. Exit 0
                                                   when the request was recorded (or cancelled / absent with -Cancel), 2 when
                                                   nothing matched the target, 3 when no worker is running (no file is written)
    pq pause                                        no worker launches a new pass; passes in flight are not touched
    pq resume                                       undo pause
    pq status [-Json] [-Next]                      workers, today's (the local day) pass outcomes, STOP and pause,
                                                   the live device leases of the machine;
                                                   the rank runs only with -Next, which also prints the next ticket;
                                                   the last line is what waits for the owner -> pq inbox
    pq inbox [-Json]                               what waits for the owner across all projects, read-only: one line
                                                   per kind (count, oldest age, the command that clears it), then the
                                                   tickets with id, age and note; BlockByOtherTask as chain roots
    pq brief                                      compact read-only environment status for chat: workers, providers,
                                                   owner questions and actions, chains, stalls, reviews and phone inbox
    pq releases [-Repo <key>] [-Json]              the release ledger of every registered project, read-only: the last
                                                   build, the live and in-flight version per channel, older versions a newer
                                                   pending, submitted or live event superseded (on their own line), release builds no
                                                   channel carries yet (RELEASE-LEDGER; written by releases/release-ledger.ps1)
    pq releases -Probe [-Repo <key>] [-DryRun] [-Json]
                                                   first run each ledger-keeping project's own `release-ledger.ps1 probe` in turn
                                                   (read-only on the channels; appends to a project's history.jsonl only what changed,
                                                   nothing with -DryRun) and print one line per channel - changed, unchanged or
                                                   unverified with the reason; a Play channel also prints the exact confirm command, because
                                                   a Play probe writes nothing (RELEASE-LEDGER rule 12); then the table above. Exit 1 when a
                                                   project's probe failed
    pq tail [<repo:id>] [-Worker <n>] [-Last <n>]   follow what the agent of a running pass is doing, read from the
                                                   FileDO session host when host-backed, else from the provider
                                                   transcript or stdout log; Ctrl+C leaves, it ends by itself with the pass
    pq message [<repo:id>] [-Worker <n>] -Text <msg> [-Sender <id>] [-Json]
                                                   send a message into a running FileDO session host pass; refuses
                                                   with a non-zero exit if no pass matches or it runs directly
    pq log [-Last <n>] [-Repo <key>] [-Ev <name>] [-Json]  recent events across all writers (default 40)
    pq report [-Days <n>] [-Json]                   the last n days (7): passes, outcomes, splits by agent, model,
                                                   complexity and repository (only where n is at least 5), waiting,
                                                   occupancy, resources, stops, robot-filed tickets, limits, log health
                                                   and the open findings
    pq breaker [-Since <t>] [-Until <t>] [-NoProbe] [-Json]
                                                   replay the route breaker over runs.jsonl, read-only: which agent and model
                                                   would have tripped and when, and the passes and minutes held back;
                                                   -NoProbe reopens a route when its hold ends, without the probe pass
    pq problems [-Days <n>] [-Json]                 the open findings only, severity first, with their evidence
    pq trace <repo:id> [-Json]                      one ticket's events in time order
    pq export [-What runs|events] [-Format jsonl|csv] [-Days <n>]
                                                   the run rows (default) or the events of the window, to stdout
    pq compare [-By canon|plugin|registryHash|profileHash|agent|model|complexity|repo] [-Days <n>] [-Json]
                                                   the run rows of the window split by one field, with n, ok share and a
                                                   verdict between the last two values (better, worse, no evidence)
    pq charts [-Days <n>] [-Since <YYYY-MM-DD|all>] [-Out <file>] [-NoOpen] [-Rebuild] [-Json]
                                                   update the incremental usage history and render an offline HTML
                                                   dashboard of providers, models, projects, daily timeline, and
                                                   status-change success (-Since persists in history; 'all' clears it)
    pq project-stats [-Json] [-NoOpen]             collect today's statistics of every registered project into the
                                                   daily history and render the offline HTML report

    start uses registry pollSeconds (60 by default); -PollSeconds overrides it. Each repository needs an
    explicit permissionMode, in its own record or inherited from the registry, before unattended work starts.

    The portfolio root is SZA_PORTFOLIO_ROOT, else %USERPROFILE%\.sza\portfolio.

    Exit codes: 0 done; 1 doctor found a failure; 2 invalid invocation or a named error ('pq: <Name> - <message>'
    on stderr; a malformed -Ticket, an unknown project key and -Ticket with -Repo are refused this way before a worker
    slot is taken); 3 start -Drain ran no pass, or a previous STOP is still draining live workers, or start -Ticket did
    not run its ticket ('pq: ticket <key:id> not run - <reason>' on the console; exit 0 only when its pass ran).
#>
param(
    [string]$Verb,
    [string]$Target,
    [string]$Path,
    [string]$Out,
    [string]$Since,
    [string]$Key,
    [string]$PermissionMode,
    [int]$Slots = -1,
    [switch]$Enable,
    [switch]$All,
    [switch]$Init,
    [switch]$Json,
    [switch]$NoOpen,
    [switch]$Drain,
    [ValidateRange(0, [int]::MaxValue)][int]$MaxTickets = 0,
    [ValidateRange(0, [int]::MaxValue)][int]$PollSeconds = 0,
    [string]$RunnerScript,
    [switch]$Kill,
    [switch]$Cancel,
    [int]$Last = 40,
    [string]$Repo,
    [switch]$StrictRepo,
    [string]$Ev,
    [string]$Rank,
    [string[]]$Order,
    [string]$Release,
    [switch]$Settings,
    [string]$Apply,
    [string]$NoOpus,
    [ValidateSet('', 'drain', 'pass', 'halt', 'kill')][string]$Level = '',
    [ValidateRange(0, [int]::MaxValue)][int]$Worker = 0,
    [string]$Agent,
    [string]$Ticket,
    [string]$Until,
    [ValidateRange(1, 3650)][int]$Days = 0,
    [string]$By,
    [ValidateSet('', 'jsonl', 'csv')][string]$Format = '',
    [ValidateSet('', 'runs', 'events')][string]$What = '',
    [switch]$Next,
    [switch]$Probe,
    [switch]$DryRun,
    [switch]$Rebuild,
    [switch]$NoProbe,
    [switch]$Lift,
    [switch]$Up,
    [switch]$Down,
    [switch]$Top,
    [switch]$Bottom,
    [string]$Before,
    [string]$After,
    [string]$Phase,
    [string]$Note,
    [string]$Text,
    [string]$Sender,
    [switch]$Raw,
    [switch]$Help
)

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$lib = Join-Path $PSScriptRoot 'lib'
$pqLeanLoad = ($Help -or -not $Verb -or ($Verb -ceq 'status' -and -not $Next))
# CANONR-0681: only the real entry point may start the Claude CLI for its mode check.
$script:PqClaudeModeProbeEnabled = $true
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'delivery.ps1')
. (Join-Path $lib 'registry.ps1')
. (Join-Path $lib 'queue-file.ps1')
. (Join-Path $lib 'health.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'xrepo.ps1')
. (Join-Path $lib 'inbox.ps1')
. (Join-Path $lib 'inbox-spool.ps1')
. (Join-Path $lib 'inbox-drain.ps1')
. (Join-Path $lib 'state-read.ps1')
. (Join-Path $lib 'claude-mode.ps1')
. (Join-Path $lib 'breaker.ps1')
. (Join-Path $lib 'stop.ps1')
. (Join-Path $lib 'resources.ps1')
. (Join-Path $lib 'releases.ps1')
. (Join-Path $lib 'status-cache.ps1')
. (Join-Path $PSScriptRoot '..\spec_catalog\_release-prep.ps1')
. (Join-Path $PSScriptRoot '..\spec_catalog\_portfolio-order.ps1')
if (-not $pqLeanLoad) {
    . (Join-Path $lib 'picker.ps1')
    . (Join-Path $lib 'rank.ps1')
    . (Join-Path $lib 'queue-order.ps1')
    . (Join-Path $lib 'discovery.ps1')
    . (Join-Path $lib 'loop.ps1')
    . (Join-Path $lib 'agents.ps1')
    . (Join-Path $lib 'occupancy.ps1')
    . (Join-Path $lib 'safety-net.ps1')
    . (Join-Path $lib 'waiting.ps1')
    . (Join-Path $lib 'console.ps1')
    if (-not (Test-Path -LiteralPath 'Function:\Send-SzaFileDoSessionMessage')) { . (Join-Path $PSScriptRoot '..\lib\filedo-session.ps1') }
    . (Join-Path $lib 'analysis.ps1')
    . (Join-Path $PSScriptRoot '..\spec_catalog\_queue-flow.ps1')
}

function Write-PqError([string]$Name, [string]$Message) {
    # CANONR-0641: a thrown message carries its own '<Name>: ' prefix - strip it, the line already names the error once.
    if ($Message.StartsWith("${Name}: ", [StringComparison]::Ordinal)) { $Message = $Message.Substring($Name.Length + 2) }
    [Console]::Error.WriteLine("pq: $Name - $Message")
}

# owner.action after a successful write: the verb and the NAMES of the parameters used, never their values.
# Fail-open: a failed event write never changes the exit code.
function Write-PqOwnerAction([string]$VerbName) {
    try {
        $opened = $false
        $cliLog = $null
        if ($null -eq $script:PqDefaultLog) {
            $cliLog = Open-PqLog -Writer cli
            $opened = $true
        }
        $names = @($script:PqBound | Where-Object { $_ -cne 'Verb' })
        $null = Write-PqEvent -Ev 'owner.action' -D ([ordered]@{ verb = $VerbName; args = $names })
        if ($opened -and $null -ne $cliLog) { $null = Close-PqLog -Log $cliLog }
    }
    catch { }
}

function Get-PqRegistryOrFail {
    $read = Read-PqRegistry
    if (-not $read.ok) {
        foreach ($e in @($read.errors)) {
            if ($e.name -ceq 'RegistryMissing') { Write-PqError 'RegistryMissing' "no registry at $($read.path); run 'pq register'" }
            else { Write-PqError $e.name "$($e.where) - $($e.message)" }
        }
        return $null
    }
    return $read
}

# The registry when one exists (for -KnownRepos and paths.portfolioQueue), else $null.
function Read-PqRegistryIfAny {
    $p = Get-PqPath -Kind registry
    if (-not (Test-SzaFileDoPath -Path $p -PathType Leaf -DotNet)) { return $null }
    $read = Read-PqRegistry -Path $p
    if (-not $read.ok) { return $null }
    return $read.registry
}

# ---- verbs ----

function Invoke-PqSync {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $registry = $read.registry
    $syncKey = ''
    if ($Path) {
        $full = [IO.Path]::GetFullPath($Path)
        $repo = @($registry.repos | Where-Object { (ConvertTo-PqPathKey ([IO.Path]::GetFullPath([string]$_.path))) -ceq (ConvertTo-PqPathKey $full) }) | Select-Object -First 1
        if ($null -eq $repo) { Write-PqError 'UnknownRepoPath' "repository '$full' is not registered"; return 2 }
        $syncKey = [string]$repo.key
    }
    $qp = Get-PqQueuePath $registry
    $result = Sync-PqRegisteredQueues -Path $qp -Registry $registry -Key $syncKey
    if ($result.ok) {
        "pq sync: $($result.added) added, $($result.updated) updated, $($result.removed) removed"
        if (@($result.unreadable).Count -gt 0) {
            Write-PqError 'TicketQueueUnreadable' "no complete ticket queue for: $($result.unreadable -join ', ')"
            return 2
        }
        return 0
    }
    Write-PqError $result.error $result.message
    return 2
}

function Invoke-PqRegister {
    if (-not $Path) { Write-PqError 'ArgumentMissing' 'register needs -Path <dir>'; return 2 }
    $full = if ([IO.Path]::IsPathFullyQualified($Path)) { $Path } else { [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path)) }
    $a = @{ Path = $full; Enable = $Enable; Log = $true }
    if ($Key) { $a.Key = $Key }
    if ($PermissionMode) { $a.PermissionMode = $PermissionMode }
    $null = Initialize-PqRoot
    $r = Add-PqRepo @a
    if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
    if ($r.status -ceq 'already') { "already registered $($r.key)" }
    else { "registered $($r.key)"; Write-PqOwnerAction 'register' }
    return 0
}

function Invoke-PqList {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    if ($Json) { ConvertTo-Json -InputObject $read.document -Depth 64; return 0 }
    # hold= names who holds the project (S0044): true is the registry's flag, queue a whole-project row under the
    # hold heading of PORTFOLIO_QUEUE.md, true+queue both; the rank skips the project for either.
    $queueHeld = @(Get-PqQueueHeldRepoKeys $read.registry)
    foreach ($r in @($read.registry.repos)) {
        '{0}  enabled={1}  hold={2}  rank={3}  maxWorkers={4}  {5}' -f $r.key, $r.enabled.ToString().ToLowerInvariant(),
        (Format-PqHoldFlag -RegistryHold ($r.hold -eq $true) -QueueHold ($queueHeld -ccontains [string]$r.key)), $r.rank, $r.maxWorkers, $r.path
    }
    if (@($read.registry.repos).Count -eq 0) { 'no repositories registered' }
    return 0
}

# The keys a whole-project row under the queue file's hold heading holds; none when the file is absent or unreadable.
function Get-PqQueueHeldRepoKeys($Registry) {
    try {
        $qp = Get-PqQueuePath $Registry
        if (-not [IO.File]::Exists($qp)) { return @() } # native-guard: repeated by the status watch loop
        return @(Get-PqQueueHeldRepos (Read-PqQueueFile -Path $qp))
    }
    catch { return @() }
}

function Invoke-PqQueueWriter([string]$Which) {
    if (-not $Target) { Write-PqError 'ArgumentMissing' "$Which needs a target"; return 2 }
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $known = Get-PqKnownKeys $read.registry
    $qp = Get-PqQueuePath $read.registry
    $null = Open-PqLog -Writer cli
    # TASK-FLOW 0.37: a pin or hold by an old id is written with the current id, so it holds the ticket and survives
    # the sync (CANONR-0195 G3). Keep the caller's raw target too so release clears any legacy hold or quarantine key.
    $rawTarget = $Target
    $tq = ConvertTo-PqQueueTarget $Target
    if ($null -ne $tq -and $tq.id -and $Which -in @('pin', 'unpin', 'hold', 'release')) {
        $cur = Resolve-PqCurrentTicketId -Registry $read.registry -Repo $tq.repo -Id $tq.id
        if ($cur -and $cur -cne $tq.id) { $Target = "$($tq.repo):$cur" }
    }
    $r = switch ($Which) {
        'pin' { Add-PqQueuePin -Path $qp -Ticket $Target -KnownRepos $known -Log }
        'unpin' {
            $q = Remove-PqQueuePin -Path $qp -Ticket $Target -KnownRepos $known -Log
            if ($q.ok -and -not $q.changed -and $rawTarget -cne $Target) {
                $qRaw = Remove-PqQueuePin -Path $qp -Ticket $rawTarget -KnownRepos $known -Log
                if ($qRaw.ok -and $qRaw.changed) { $q = $qRaw }
            }
            $q
        }
        'hold' { Set-PqQueueHold -Path $qp -Target $Target -KnownRepos $known -Log }
        'release' {
            $t = ConvertTo-PqQueueTarget $Target
            if ($null -ne $t -and -not ($known -ccontains $t.repo)) { @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$($t.repo)' in the registry" } }
            else {
                $q = Remove-PqQueueHold -Path $qp -Target $Target -Log
                if ($rawTarget -cne $Target) {
                    $qRaw = Remove-PqQueueHold -Path $qp -Target $rawTarget -Log
                    if ($qRaw.ok -and $qRaw.changed) {
                        $q = @{ ok = $true; changed = $true; error = $null; message = $qRaw.message }
                    }
                }
                # A bare key also clears the registry hold (rule 41); a ticket key also lifts persistent thrash quarantine (0.59).
                if ($null -ne $t -and $null -eq $t.id) {
                    $h = Set-PqRepoHold -Key $t.repo -Hold $false -Log
                    if ($h.ok -and $h.changed) { $q = @{ ok = $true; changed = $true; error = $null; message = 'registry hold cleared' } }
                }
                elseif ($null -ne $t -and $null -ne $t.id) {
                    $altKeys = if ($rawTarget -cne $Target) { @($rawTarget) } else { @() }
                    $cl = Clear-PqQuarantine -Key $Target -AlternateKeys $altKeys -Registry $read.registry
                    if ($cl.ok -and $cl.changed) {
                        $msg = if ($q.changed) { 'queue hold and quarantine cleared' } else { 'quarantine cleared' }
                        $q = @{ ok = $true; changed = $true; error = $null; message = $msg }
                    }
                }
                $q
            }
        }
    }
    if (-not $r.ok) {
        $message = if ($r.message) { $r.message } else { $r.error }
        Write-PqError $r.error $message
        return 2
    }
    # TASK-FLOW 0.84 section 59 item C: a pin takes what the ticket waits on with it, so the file is arranged now.
    if ($Which -ceq 'pin' -and (Get-PqQueueOrder $read.registry) -ceq 'list') { $null = Invoke-PqSyncArrange -Path $qp -Registry $read.registry -Log }
    if ($r.error -ceq 'NotHeld') { "$Target is not held" }
    elseif ($r.changed) {
        if ($Which -ceq 'hold' -and $null -ne $tq -and $null -eq $tq.id) {
            "$Which $Target (pauses all tickets of $Target; individual ticket lines stay in PORTFOLIO_QUEUE.md as saved order)"
        }
        elseif ($Which -ceq 'release' -and $null -ne $tq -and $null -eq $tq.id) {
            "$Which $Target"
            "note: $Target is now unlisted in PORTFOLIO_QUEUE.md (it still runs by project rank; run 'pq sync' or 'pq queue' to list it again)"
        }
        else { "$Which $Target" }
    }
    else { "$Which $Target - no change" }
    Write-PqOwnerAction $Which
    return 0
}

function Invoke-PqMove {
    if (-not $Target) { Write-PqError 'ArgumentMissing' 'move needs <repo:id> and one of -Up, -Down, -Top, -Bottom, -Before <repo:id>, -After <repo:id>'; return 2 }
    $modes = [Collections.Generic.List[string]]::new()
    if ($Up) { $modes.Add('Up') }
    if ($Down) { $modes.Add('Down') }
    if ($Top) { $modes.Add('Top') }
    if ($Bottom) { $modes.Add('Bottom') }
    if ($script:PqBound -contains 'Before') { $modes.Add('Before') }
    if ($script:PqBound -contains 'After') { $modes.Add('After') }
    if ($modes.Count -eq 0) { Write-PqError 'ArgumentMissing' 'move needs one of -Up, -Down, -Top, -Bottom, -Before <repo:id>, -After <repo:id>'; return 2 }
    if ($modes.Count -gt 1) { Write-PqError 'ArgumentConflict' "move accepts only one direction flag, got: $($modes -join ', ')"; return 2 }
    $mode = $modes[0]
    $anchor = ''
    if ($mode -ceq 'Before') { $anchor = $Before }
    elseif ($mode -ceq 'After') { $anchor = $After }
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $known = Get-PqKnownKeys $read.registry
    $qp = Get-PqQueuePath $read.registry
    $null = Open-PqLog -Writer cli
    $tq = ConvertTo-PqQueueTarget $Target
    if ($null -ne $tq -and $tq.id) {
        $cur = Resolve-PqCurrentTicketId -Registry $read.registry -Repo $tq.repo -Id $tq.id
        if ($cur -and $cur -cne $tq.id) { $Target = "$($tq.repo):$cur" }
    }
    if ($anchor) {
        $aq = ConvertTo-PqQueueTarget $anchor
        if ($null -ne $aq -and $aq.id) {
            $curAnchor = Resolve-PqCurrentTicketId -Registry $read.registry -Repo $aq.repo -Id $aq.id
            if ($curAnchor -and $curAnchor -cne $aq.id) { $anchor = "$($aq.repo):$curAnchor" }
        }
    }
    $r = Move-PqQueueRow -Path $qp -Ticket $Target -Mode $mode -Anchor $anchor -KnownRepos $known -Log
    if (-not $r.ok) {
        $message = if ($r.message) { $r.message } else { $r.error }
        Write-PqError $r.error $message
        return 2
    }
    $suffix = if ($anchor) { " $anchor" } else { '' }
    $noChange = if (-not $r.changed) { ' - no change' } else { '' }
    "move $Target $($mode.ToLowerInvariant())$suffix$noChange"
    Write-PqOwnerAction 'move'
    return 0
}

function Invoke-PqRank {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $keys = @(@($Order) | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($keys.Count -gt 0 -and ($Target -or $Rank)) { Write-PqError 'ArgumentConflict' 'rank takes either <repo> -Rank <n> or -Order, not both'; return 2 }
    $r = $null
    if ($keys.Count -gt 0) {
        $r = Set-PqRepoOrder -Keys $keys -Log
    }
    elseif ($Target -or $Rank) {
        $value = [long]0
        if (-not $Target -or -not [long]::TryParse($Rank, [ref]$value)) { Write-PqError 'ArgumentMissing' 'rank needs <repo> -Rank <integer>'; return 2 }
        $r = Set-PqRepoRank -Key $Target -Rank $value -Log
    }
    if ($null -ne $r) {
        if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
        if ($r.changed) { Write-PqOwnerAction 'rank' }
        $read = Get-PqRegistryOrFail
        if ($null -eq $read) { return 2 }
        # TASK-FLOW 0.68 section 44 item D: under list the file is the order of work, so a new project order regroups
        # it by rank (0.13) and then arranges it by dependency.
        if ($r.changed -and (Get-PqQueueOrder $read.registry) -ceq 'list') {
            $qp = Get-PqQueuePath $read.registry
            if (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet) {
                $null = Open-PqLog -Writer cli
                $keys = [string[]]@(Get-PqRepoOrder $read.registry | ForEach-Object { $_.key })
                $nightKeys = (Get-PqSyncNightPriority).keys
                $g = Sort-PqQueueByRank -Path $qp -ProjectOrder $keys -NightPriority $nightKeys -Log
                if (-not $g.ok) { Write-PqError $g.error "arrange skipped: $($g.message)" }
                else { Format-PqDependencyArrange (Invoke-PqDependencyArrange -Path $qp -Registry $read.registry -Log) 'arranged' }
            }
        }
    }
    $i = 0
    foreach ($o in (Get-PqRepoOrder $read.registry)) {
        $i++
        '{0,2}. {1}  rank={2}' -f $i, $o.key, $o.rank
    }
    if ($i -eq 0) { 'no repositories registered' }
    if ($null -ne $r -and -not $r.changed) { 'rank - no change' }
    return 0
}

# TASK-FLOW 0.70 (CANONR-0535): the share of the weekly Claude limit kept for the owner, and no opus on the subscription.
# Reads or writes the two keys of the agent record `claude` through Set-PqAgentSettings, then prints the setting, the weekly
# figure Claude Code reports and whether the robots are stopped on the subscription.
function Invoke-PqReserve {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $parsed = ConvertTo-PqReserveEdit -Percent $Target -NoOpus $NoOpus -NoOpusGiven ($script:PqBound -contains 'NoOpus')
    if (-not $parsed.ok) { Write-PqError $parsed.error $parsed.message; return 2 }
    $edit = $parsed.edit
    $written = $false
    if ($edit.Count -gt 0) {
        $has = @(@(Get-PqValue $read.registry 'agents' @()) | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq 'claude' }).Count
        if ($has -eq 0) { Write-PqError 'UnknownAgent' "no agent record 'claude' in the registry: put the Anthropic provider in the order first (pq agents -Order ..)"; return 2 }
        $r = Set-PqAgentSettings -Settings @{ reserve = @{ claude = $edit } } -Log
        if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
        if ($r.changed) { Write-PqOwnerAction 'agents' }
        $written = [bool]$r.changed
        $read = Get-PqRegistryOrFail
        if ($null -eq $read) { return 2 }
    }
    $rec = @(@(Get-PqValue $read.registry 'agents' @()) | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq 'claude' }) | Select-Object -First 1
    if ($null -eq $rec) { Write-PqError 'UnknownAgent' "no agent record 'claude' in the registry: there is no subscription to keep a share of"; return 2 }
    $status = Get-PqReserveStatus -Agent $rec
    if ($Json) { $status.changed = $written; ConvertTo-Json -InputObject $status -Depth 4; return 0 }
    if ($written) { 'reserve - settings written; a running worker uses them from its next ticket' }
    elseif ($edit.Count -gt 0) { 'reserve - no change' }
    $resetText = if ($null -ne $status.until) { ([DateTimeOffset]::Parse([string]$status.until)).LocalDateTime.ToString('yyyy-MM-dd HH:mm') } else { '' }
    '{0,-9}: {1}' -f 'reserve', $(if ($status.percent -le 0) { 'off - the robots may use the whole week' } else { "$($status.percent)% kept for the owner - the robots stop on the subscription at $($status.mark)% of the week" })
    '{0,-9}: {1}' -f 'week', $(if ($status.unread) { "not read ($($status.why))" } else { "$($status.used)% used, resets $resetText" })
    '{0,-9}: {1}' -f 'robots', $(if ($status.blocked) { "stopped on the subscription until $resetText; the other providers keep working" } elseif ($status.unread -and $status.percent -gt 0) { 'not stopped - the figure is unread, so the subscription is used as usual' } else { 'take the subscription as usual' })
    '{0,-9}: {1}' -f 'no opus', $(if ($status.noOpus) { 'on - the subscription takes no opus route' } else { 'off' })
    return 0
}

# TASK-FLOW 0.74 section 50 item A: independent cross-model audit state, on/off toggle, and manual queue/re-queue.
function Invoke-PqCrossAudit {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    if (-not $Target) {
        $cfg = Get-PqCrossAuditConfig -Registry $read.registry
        $sum = Get-PqCrossAuditSummary
        $payload = [ordered]@{
            enabled                   = [bool]$cfg.enabled
            minGrade                  = [int]$cfg.minGrade
            auditCheckFreeImplemented = [bool]$cfg.auditCheckFreeImplemented
            allowSameProviderStronger = [bool]$cfg.allowSameProviderStronger
            allowMetered              = [bool]$cfg.allowMetered
            maxBounces                = [int]$cfg.maxBounces
            counts                    = [ordered]@{
                pending           = [int]$sum.pending
                skipped           = [int]$sum.skipped
                skippedNoReviewer = [int]$sum.skippedNoReviewer
                skippedFailed     = [int]$sum.skippedFailed
                skippedReopened   = [int]$sum.skippedReopened
                capped            = [int]$sum.capped
                passed            = [int]$sum.passed
                bounced           = [int]$sum.bounced
            }
            pending = @($sum.pendingItems)
            skipped = @($sum.skippedItems)
            capped  = @($sum.cappedItems)
        }
        if ($Json) { ConvertTo-Json -InputObject $payload -Depth 8; return 0 }
        "cross-audit: $(if ($cfg.enabled) { 'on' } else { 'off' })  minGrade=$($cfg.minGrade)  checkFreeImplemented=$($cfg.auditCheckFreeImplemented.ToString().ToLowerInvariant())  sameProviderStronger=$($cfg.allowSameProviderStronger.ToString().ToLowerInvariant())  allowMetered=$($cfg.allowMetered.ToString().ToLowerInvariant())  maxBounces=$($cfg.maxBounces)"
        "counts: pending $($sum.pending), skipped $($sum.skipped) (noQualifyingReviewer $($sum.skippedNoReviewer), auditFailed $($sum.skippedFailed), reopened $($sum.skippedReopened)), capped $($sum.capped), passed $($sum.passed), bounced $($sum.bounced)"
        foreach ($e in @($sum.pendingItems)) {
            "  pending  $($e.repo):$($e.id)  trigger=$($e.trigger)  grade=$($e.grade)  bounces=$($e.bounces)  attempts=$($e.auditAttempts)  impl=$($e.implementerAgent)/$($e.implementerModel)"
        }
        foreach ($e in @($sum.skippedItems)) {
            $why = [string](Get-PqValue $e 'skipReason' '')
            "  skipped  $($e.repo):$($e.id)  why=$why  bounces=$($e.bounces)  attempts=$($e.auditAttempts)  impl=$($e.implementerAgent)/$($e.implementerModel)"
        }
        foreach ($e in @($sum.cappedItems)) {
            "  capped   $($e.repo):$($e.id)  bounces=$($e.bounces)  trigger=$($e.trigger)  impl=$($e.implementerAgent)/$($e.implementerModel)"
        }
        return 0
    }
    if ($Target -cin @('on', 'off')) {
        $want = ($Target -ceq 'on')
        $doc = $read.document
        $alreadySet = (Test-PqHasKey $doc 'crossModelAudit') -and (Test-PqObjectValue $doc.crossModelAudit) -and (Test-PqHasKey $doc.crossModelAudit 'enabled') -and ($doc.crossModelAudit.enabled -is [bool]) -and ($doc.crossModelAudit.enabled -eq $want)
        if ($alreadySet) {
            if ($Json) { ConvertTo-Json -InputObject ([ordered]@{ enabled = $want; changed = $false }) -Depth 4; return 0 }
            "cross-audit $Target - no change"
            return 0
        }
        if (-not (Test-PqHasKey $doc 'crossModelAudit') -or -not (Test-PqObjectValue $doc.crossModelAudit)) {
            $doc | Add-Member -NotePropertyName crossModelAudit -NotePropertyValue ([pscustomobject][ordered]@{ enabled = $want }) -Force
        }
        else {
            $doc.crossModelAudit | Add-Member -NotePropertyName enabled -NotePropertyValue $want -Force
        }
        $w = Write-PqRegistry -Registry $doc -Path $read.path -ExpectedHash $read.hash
        if (-not $w.ok) { Write-PqError $w.error $w.message; return 2 }
        Write-PqOwnerAction 'crossAudit'
        if ($Json) { ConvertTo-Json -InputObject ([ordered]@{ enabled = $want; changed = $true }) -Depth 4; return 0 }
        "cross-audit $Target"
        return 0
    }
    $tq = ConvertTo-PqQueueTarget $Target
    if ($null -eq $tq -or -not $tq.id) { Write-PqError 'ArgumentInvalid' "cross-audit takes on, off, or <repo:id>, not '$Target'"; return 2 }
    $repoRec = @($read.registry.repos | Where-Object { [string]$_.key -ceq $tq.repo }) | Select-Object -First 1
    if ($null -eq $repoRec) { Write-PqError 'UnknownRepoKey' "no repository '$($tq.repo)' in the registry"; return 2 }
    $ticketId = $tq.id
    $curId = Resolve-PqCurrentTicketId -Registry $read.registry -Repo $tq.repo -Id $ticketId
    if ($curId) { $ticketId = $curId }
    $repoPath = [string]$repoRec.path
    $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $rec = Get-PqTicketRecord -RepoPath $repoPath -Id $ticketId -HarnessRoot $harness
    if ($null -eq $rec) { Write-PqError 'TicketNotFound' "ticket '$($tq.repo):$ticketId' not found"; return 2 }
    $curStatus = [string](Get-PqValue $rec 'status' '')
    if ($curStatus -cnotin @('Implemented', 'Verified', 'BlockNeedUserTest')) {
        Write-PqError 'TicketNotClosed' "ticket '$($tq.repo):$ticketId' is $curStatus; cross-audit requires Implemented, Verified, or BlockNeedUserTest"
        return 2
    }
    $caKey = Get-PqCrossAuditKey -Repo $tq.repo -Id $ticketId
    $caState = Read-PqCrossAuditState
    $existing = if ($caState.entries.Contains($caKey)) { $caState.entries[$caKey] } else { $null }
    $implAgent = if ($null -ne $existing) { [string](Get-PqValue $existing 'implementerAgent' '') } else { '' }
    $implModel = if ($null -ne $existing) { [string](Get-PqValue $existing 'implementerModel' '') } else { '' }
    $implRouteMax = if ($null -ne $existing) { [int](Get-PqValue $existing 'implementerRouteMax' 100) } else { 100 }
    $implPass = if ($null -ne $existing) { [string](Get-PqValue $existing 'implementerPass' '') } else { '' }
    $grade = 50
    try {
        $info = Get-PqTicketLevelInfo -RepoPath $repoPath -TicketId $ticketId
        $g = Get-PqInfoGrade $info
        if ($g -ge 0 -and $g -le 100) { $grade = $g }
    }
    catch { $grade = 50 }
    $entry = Set-PqCrossAuditEntry -Repo $tq.repo -Id $ticketId -Status 'pending' -Trigger 'manual' -Grade $grade -StatusAtClose $curStatus `
        -ImplementerAgent $implAgent -ImplementerModel $implModel -ImplementerRouteMax $implRouteMax -ImplementerPass $implPass `
        -ReviewerAgent '' -ReviewerModel '' -Bounces 0 -AuditAttempts 0
    try {
        $opened = $false
        $cliLog = $null
        if ($null -eq $script:PqDefaultLog) { $cliLog = Open-PqLog -Writer cli; $opened = $true }
        $null = Write-PqEvent -Ev 'crossAudit.queued' -Repo $tq.repo -Id $ticketId -D ([ordered]@{
            repo = $tq.repo; id = $ticketId; trigger = 'manual'; grade = $grade; statusAtClose = $curStatus; implAgent = $implAgent; implModel = $implModel; bounces = 0
        })
        if ($opened -and $null -ne $cliLog) { $null = Close-PqLog -Log $cliLog }
    }
    catch { }
    Write-PqOwnerAction 'crossAudit'
    if ($Json) { ConvertTo-Json -InputObject $entry -Depth 6; return 0 }
    "queued $($tq.repo):$ticketId for cross-audit (bounces reset to 0)"
    return 0
}

function Invoke-PqAgents {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $names = @(@($Order) | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($names.Count -gt 0 -and $Release) { Write-PqError 'ArgumentConflict' 'agents takes either -Order or -Release, not both'; return 2 }
    # S0141: the routes, raters and escalateBy the owner edits beside the order (the PQShell Routes dialog).
    if ($Settings -or $Apply) {
        if ($names.Count -gt 0 -or $Release) { Write-PqError 'ArgumentConflict' 'agents -Settings/-Apply takes no -Order or -Release'; return 2 }
        if ($Apply) {
            if (-not (Test-SzaFileDoPath -Path $Apply -PathType Leaf -DotNet)) { Write-PqError 'ApplyFileMissing' "no settings file '$Apply'"; return 2 }
            try { $edit = Get-SzaFileDoText -Path $Apply | ConvertFrom-Json -Depth 12 }
            catch { Write-PqError 'ApplyFileInvalid' "the settings file is not JSON: $($_.Exception.Message)"; return 2 }
            $r = Set-PqAgentSettings -Settings $edit -Log
            if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
            if ($r.changed) { Write-PqOwnerAction 'agents' }
            $read = Get-PqRegistryOrFail
            if ($null -eq $read) { return 2 }
            if (-not $Json) { if ($r.changed) { 'agents - settings written; a running worker uses them from its next ticket' } else { 'agents - settings: no change' } }
        }
        $s = Get-PqAgentSettings -Registry $read.registry
        if ($Json) { ConvertTo-Json -InputObject $s -Depth 8; return 0 }
        foreach ($a in ($s.agents | Sort-Object { if ($_.position -gt 0) { $_.position } else { 99 } })) {
            $rows = if (@($a.routes).Count -eq 0) { 'every grade (no routes)' } else {
                (@($a.routes) | ForEach-Object { $t = "<=$($_.max)"; foreach ($k in 'model', 'effort', 'parallel') { if ($_.Contains($k)) { $t += " $($_[$k])" } }; $t }) -join ', ' }
            $pos = if ($a.position -gt 0) { '{0,2}.' -f $a.position } else { ' -' }
            '{0} {1,-14} {2}' -f $pos, $a.name, $rows
        }
        $rt = if (@($s.raters).Count -eq 0) { 'none (nothing is rated)' } else { (@($s.raters) | ForEach-Object { "$($_.name) ($($_.command) $($_.model))" }) -join ', ' }
        "raters: $rt"
        "escalateBy: $($s.escalateBy)$(if (-not $s.escalateBySet) { ' (default)' })"
        return 0
    }
    if ($Release) {
        $p = Resolve-PqProvider $Release
        if ($null -eq $p) { Write-PqError 'UnknownProvider' "no provider '$Release'"; return 2 }
        $released = $false
        # The end of a hold is written as any other (TASK-FLOW 0.50): agent.resume by the owner, and the end of its
        # agent.fallback. Fail-open like owner.action: a failed event write changes nothing.
        $cliLog = $null
        if ($null -eq $script:PqDefaultLog) { $cliLog = Open-PqLog -Writer cli }
        try {
            foreach ($agentName in @(Get-PqProviderAgents $p)) {
                if (Remove-PqAgentHoldAfterPass -Log $script:PqDefaultLog -Name $agentName -By owner) { $released = $true }
            }
        }
        finally {
            if ($null -ne $cliLog) { $null = Close-PqLog -Log $cliLog }
        }
        Write-PqOwnerAction 'agents'
        if (-not $Json) { if ($released) { "released $($p.id) - its limit hold is cleared" } else { "$($p.id) was not held" } }
    }
    elseif ($names.Count -gt 0) {
        $r = Set-PqAgentOrder -Names $names -Log
        if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
        if ($r.changed) { Write-PqOwnerAction 'agents' }
        $read = Get-PqRegistryOrFail
        if ($null -eq $read) { return 2 }
        if (-not $Json -and -not $r.changed) { 'agents - no change' }
    }
    $rows = @(Get-PqProviderStatus -Registry $read.registry)
    if ($Json) { ConvertTo-Json -InputObject $rows -Depth 6; return 0 }
    foreach ($row in ($rows | Sort-Object { if ($_.position -gt 0) { $_.position } else { 99 } })) {
        $pos = if ($row.position -gt 0) { '{0,2}.' -f $row.position } else { ' -' }
        $state = @()
        if ($row.position -eq 0) { $state += 'not in the order' }
        if (-not $row.cliFound) { $state += $row.cliNote }
        if ($row.held) {
            $at = ([DateTimeOffset]::Parse([string]$row.holdUntil)).LocalDateTime.ToString('yyyy-MM-dd HH:mm')
            $state += $(if ($row.holdReason -ceq 'server-down') { "server does not answer (its watcher starts it at 60 GB commit or less: pwsh -NoProfile -File ~/.sza/local-llm/local-llm.ps1 start), probed again at $at" }
                elseif ($row.holdKind -ceq 'resets') { "usage limit spent, back at $at" } else { "usage limit spent, probed again at $at" })
        }
        elseif ($row.modeHold) { $state += "held - $($row.modeHold)" }
        elseif ($row.localMemoryHold) { $state += "held - $($row.localMemoryHold)" }
        elseif ($null -ne $row.reserve -and $row.reserve.blocked) {
            # TASK-FLOW 0.70: the owner's weekly reserve, one line with the reset time.
            $at = ([DateTimeOffset]::Parse([string]$row.reserve.until)).LocalDateTime.ToString('yyyy-MM-dd HH:mm')
            $state += "weekly reserve $($row.reserve.percent)% kept for the owner, robots stopped until $at"
        }
        '{0} {1,-9} {2,-20} {3}' -f $pos, $row.id, $row.label, ($state -join '; ')
    }
    return 0
}

function Format-PqMovedCount($Result) {
    $total = [int]$Result.moved
    $hasSplit = ($Result -is [Collections.IDictionary]) -and $Result.Contains('movedTickets') -and $Result.Contains('movedProjects')
    if (-not $hasSplit) { return "$total rows moved" }
    $t = [int]$Result.movedTickets
    $p = [int]$Result.movedProjects
    $parts = @()
    if ($t -gt 0) { $parts += "$t ticket" }
    if ($p -gt 0) { $parts += "$p project" }
    if ($parts.Count -gt 0) { return "$total rows moved ($($parts -join ', '))" }
    return "$total rows moved"
}

# One console line for an arrangement by dependency (TASK-FLOW 0.68 section 44 item D), and its error on stderr.
function Format-PqDependencyArrange($Result, [string]$Word = 'arrange') {
    if (-not $Result.ok) {
        Write-PqError $Result.error "$Word by dependency skipped: $(if ($Result.message) { $Result.message } else { $Result.error })"
        return
    }
    $tail = @()
    if ($Result.ContainsKey('edges')) { $tail += "$($Result.edges) rows wait on another row" }
    if (@($Result.cycles).Count -gt 0) { $tail += "cycle left as found: $(@($Result.cycles) -join ', ')" }
    if ([int]$Result.violations -gt 0) { $tail += "$($Result.violations) waits left above their blocker (pinned)" }
    if ($Result.ContainsKey('unreadable') -and [int]$Result.unreadable -gt 0) { $tail += "$($Result.unreadable) rows unreadable" }
    if ($Result.ContainsKey('agentLaneWaiting') -and [int]$Result.agentLaneWaiting -gt 0) {
        $lc = $Result.agentLaneCounts
        $laneDesc = ''
        if ($null -ne $lc -and $lc.Count -eq 1) {
            $onlyLane = @($lc.Keys)[0]
            $laneDesc = " ($onlyLane)"
        }
        elseif ($null -ne $lc -and $lc.Count -gt 1) {
            $parts = @(foreach ($lk in $lc.Keys) { "$lk`: $($lc[$lk])" })
            $laneDesc = " ($($parts -join ', '))"
        }
        $tail += "$($Result.agentLaneWaiting) waiting for lane$laneDesc"
    }
    $note = if ($tail.Count -gt 0) { '; ' + ($tail -join '; ') } else { '' }
    if ($Result.changed) { "$Word by dependency - $(Format-PqMovedCount $Result)$note" } else { "$Word by dependency - no change$note" }
}

function Invoke-PqOrder {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    if (-not $Target) { "order=$(Get-PqQueueOrder $read.registry)"; return 0 }
    if ($Target -cnotin @('rank', 'list')) { Write-PqError 'ArgumentInvalid' "order takes rank or list, not '$Target'"; return 2 }
    $null = Open-PqLog -Writer cli
    $r = Set-PqQueueOrder -Order $Target -Log
    if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
    if ($r.changed) { "order $Target"; Write-PqOwnerAction 'order' } else { "order $Target - no change" }
    # Section 44 item D: switching to list arranges the file once; switching back leaves it as it stands.
    if ($Target -ceq 'list') {
        $read = Get-PqRegistryOrFail
        if ($null -eq $read) { return 2 }
        $qp = Get-PqQueuePath $read.registry
        if (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet) {
            $d = Invoke-PqDependencyArrange -Path $qp -Registry $read.registry -Log
            Format-PqDependencyArrange $d 'arranged'
            if ($d.ok -and $d.Contains('projectRows') -and [int]$d.projectRows -gt 0) {
                'note: bare project rows stay below their ticket lines as placeholders for new tickets of each project'
            }
        }
    }
    return 0
}

function Invoke-PqFinish {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $reg = $read.registry
    if (-not $Target) {
        if ($Lift) { Write-PqError 'ArgumentMissing' 'finish -Lift needs <repo>'; return 2 }
        if ($Phase) { Write-PqError 'ArgumentConflict' 'finish -Phase needs <repo>'; return 2 }
        $items = [Collections.Generic.List[object]]::new()
        foreach ($r in @($reg.repos)) {
            try {
                $rpPaths = Get-PqRepoPaths -RepoPath ([string]$r.path)
                $rpState = Read-ReleasePrepState -SpecsDir $rpPaths.SpecsDir
                if (-not $rpState.open) { continue }
                $rpSnap = Get-PqLedgerSnapshot -Paths $rpPaths -SkipArchive
                $rpRecords = if ($rpSnap.complete -and $rpSnap.ledgerRead) { @($rpSnap.tickets.Values) } else { @() }
                if ($rpSnap.complete -and $rpSnap.PSObject.Properties['statusNotes']) {
                    $notes = $rpSnap.statusNotes
                    $rpRecords = @(foreach ($rec in $rpRecords) {
                        $rid = [string]$rec.id
                        $rn = if ($notes.ContainsKey($rid)) { [string]$notes[$rid] } else { '' }
                        [pscustomobject]@{
                            id = $rid; name = [string](Get-PqValue $rec 'name' ''); status = [string]$rec.status
                            file = [string](Get-PqValue $rec 'file' ''); type = [string](Get-PqValue $rec 'type' '')
                            tags = @(Get-PqValue $rec 'tags' @()); source = [string](Get-PqValue $rec 'source' '')
                            kind = [string](Get-PqValue $rec 'kind' ''); statusNote = $rn
                        }
                    })
                }
                $rpHeld = Get-ReleasePrepHeldCounts -SpecsDir $rpPaths.SpecsDir -ProjectRoot ([string]$r.path) -Records $rpRecords -State $rpState
                $items.Add([ordered]@{
                    repo             = [string]$r.key
                    open             = $true
                    phase            = [string]$rpState.phase
                    freezeActive     = [bool]$rpState.freezeActive
                    note             = $rpState.note
                    openedAt         = $rpState.openedAt
                    releaseChain     = @($rpHeld.releaseChainIds)
                    remainingPasses  = [int]$rpHeld.releaseChainCount
                    heldNewEpics     = @($rpHeld.finishingNewEpicIds)
                    heldReleasePrep  = [int]$rpHeld.releasePrep
                    heldAfterRelease = [int]$rpHeld.afterRelease
                })
            }
            catch { }
        }
        if ($Json) { ConvertTo-Json -InputObject @($items) -Depth 6; return 0 }
        if ($items.Count -eq 0) { 'no repositories in finishing state'; return 0 }
        foreach ($it in $items) {
            $chainText = if (@($it.releaseChain).Count -gt 0) { (@($it.releaseChain) -join ', ') } else { 'none' }
            "finishing $($it.repo) (phase=$($it.phase))  remaining: $($it.remainingPasses) [$chainText]  held new epics: $(@($it.heldNewEpics).Count)"
        }
        return 0
    }
    $repoRec = @($reg.repos | Where-Object { [string]$_.key -ceq $Target }) | Select-Object -First 1
    if ($null -eq $repoRec) { Write-PqError 'UnknownRepoKey' "no repository '$Target' in the registry"; return 2 }
    if ($Lift -and $Phase) { Write-PqError 'ArgumentConflict' 'finish takes either -Lift or -Phase, not both'; return 2 }
    $rpPaths = Get-PqRepoPaths -RepoPath ([string]$repoRec.path)
    $null = Open-PqLog -Writer cli
    if ($Lift) {
        $closeArgs = @{ SpecsDir = $rpPaths.SpecsDir; ClosedBy = 'lift'; ProjectRoot = [string]$repoRec.path }
        if ($script:PqBound -contains 'Note') { $closeArgs.Note = $Note }
        $res = Close-ReleasePrepState @closeArgs
        if ((Get-PqQueueOrder $reg) -ceq 'list') {
            $qp = Get-PqQueuePath $reg
            if (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet) { $null = Invoke-PqDependencyArrange -Path $qp -Registry $reg -Log }
        }
        Write-PqOwnerAction 'finish'
        if ($Json) {
            ConvertTo-Json -InputObject ([ordered]@{
                repo        = [string]$repoRec.key
                action      = 'lift'
                wasOpen     = [bool]$res.wasOpen
                open        = [bool]$res.state.open
                removedFrom = @($res.removedFrom)
                path        = [string]$res.state.path
            }) -Depth 6
            return 0
        }
        "finish $Target - lifted (removed after-release header from $($res.removedFrom.Count) ticket(s))"
        return 0
    }
    $targetPhase = if (-not [string]::IsNullOrWhiteSpace($Phase)) { $Phase.Trim().ToLowerInvariant() } else { 'runs' }
    if ($script:ReleasePrepPhases -cnotcontains $targetPhase) {
        Write-PqError 'ArgumentInvalid' "invalid -Phase '$Phase' (expected: $($script:ReleasePrepPhases -join ', '))"
        return 2
    }
    $openArgs = @{ SpecsDir = $rpPaths.SpecsDir; Phase = $targetPhase }
    if ($script:PqBound -contains 'Note') { $openArgs.Note = $Note }
    $res = Open-ReleasePrepState @openArgs
    if ((Get-PqQueueOrder $reg) -ceq 'list') {
        $qp = Get-PqQueuePath $reg
        if (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet) { $null = Invoke-PqDependencyArrange -Path $qp -Registry $reg -Log }
    }
    Write-PqOwnerAction 'finish'
    $rpSnap = Get-PqLedgerSnapshot -Paths $rpPaths -SkipArchive
    $rpRecords = if ($rpSnap.complete -and $rpSnap.ledgerRead) { @($rpSnap.tickets.Values) } else { @() }
    if ($rpSnap.complete -and $rpSnap.PSObject.Properties['statusNotes']) {
        $notes = $rpSnap.statusNotes
        $rpRecords = @(foreach ($rec in $rpRecords) {
            $rid = [string]$rec.id
            $rn = if ($notes.ContainsKey($rid)) { [string]$notes[$rid] } else { '' }
            [pscustomobject]@{
                id = $rid; name = [string](Get-PqValue $rec 'name' ''); status = [string]$rec.status
                file = [string](Get-PqValue $rec 'file' ''); type = [string](Get-PqValue $rec 'type' '')
                tags = @(Get-PqValue $rec 'tags' @()); source = [string](Get-PqValue $rec 'source' '')
                kind = [string](Get-PqValue $rec 'kind' ''); statusNote = $rn
            }
        })
    }
    $rpHeld = Get-ReleasePrepHeldCounts -SpecsDir $rpPaths.SpecsDir -ProjectRoot ([string]$repoRec.path) -Records $rpRecords -State $res.state
    if ($Json) {
        ConvertTo-Json -InputObject ([ordered]@{
            repo            = [string]$repoRec.key
            action          = 'open'
            wasOpen         = [bool]$res.wasOpen
            open            = [bool]$res.state.open
            phase           = [string]$res.state.phase
            note            = $res.state.note
            path            = [string]$res.state.path
            releaseChain    = @($rpHeld.releaseChainIds)
            remainingPasses = [int]$rpHeld.releaseChainCount
            heldNewEpics    = @($rpHeld.finishingNewEpicIds)
        }) -Depth 6
        return 0
    }
    "finish $Target - open (phase=$($res.state.phase)); release chain: $($rpHeld.releaseChainCount); held new epics: $($rpHeld.finishingNewEpic)"
    return 0
}

function Invoke-PqArrange {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $qp = Get-PqQueuePath $read.registry
    $null = Open-PqLog -Writer cli
    if ((Get-PqQueueOrder $read.registry) -ceq 'list') {
        $d = Invoke-PqDependencyArrange -Path $qp -Registry $read.registry -Log
        if (-not $d.ok) { Write-PqError $d.error $(if ($d.message) { $d.message } else { $d.error }); return 2 }
        Format-PqDependencyArrange $d 'arrange'
        if ($d.changed) { Write-PqOwnerAction 'arrange' }
        return 0
    }
    $keys = [string[]]@(Get-PqRepoOrder $read.registry | ForEach-Object { $_.key })
    $nightKeys = (Get-PqSyncNightPriority).keys
    $r = Sort-PqQueueByRank -Path $qp -ProjectOrder $keys -NightPriority $nightKeys -Log
    if (-not $r.ok) {
        $message = if ($r.message) { $r.message } else { $r.error }
        Write-PqError $r.error $message
        return 2
    }
    if ($r.changed) { "arrange - $(Format-PqMovedCount $r)"; Write-PqOwnerAction 'arrange' }
    else { 'arrange - no change' }
    return 0
}

function Invoke-PqQueue {
    $registry = Read-PqRegistryIfAny
    $qp = Get-PqQueuePath $registry
    if ($Init) {
        if ($null -eq $registry) {
            $read = Get-PqRegistryOrFail
            if ($null -eq $read) { return 2 }
            $registry = $read.registry
        }
        $null = Open-PqLog -Writer cli
        $r = Initialize-PqQueueFile -Path $qp -Registry $registry -Log
        if (-not $r.ok) { Write-PqError $r.error $r.message; return 2 }
        if ($r.status -ceq 'exists') { "exists $qp - not changed" } else { "written $qp"; Write-PqOwnerAction 'queue' }
        if (-not $NoOpen -and $r.status -ceq 'written') { Open-PqEditor $qp }
        return 0
    }
    if (-not (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) { Write-PqError 'QueueFileMissing' "run 'pq queue -Init'"; return 2 }
    # Bring the file up to date before the owner sees it: new tickets added, changed and status current, then the rows
    # in the order of work, so the file reads like the project list of PQ Control Panel (rule 44).
    if ($null -ne $registry) {
        $null = Open-PqLog -Writer cli
        $s = Sync-PqRegisteredQueues -Path $qp -Registry $registry -Log
        if (-not $s.ok) { Write-PqError $s.error "sync skipped: $($s.message)" }
        elseif ($s.changed) { "synced $qp - $($s.added) added, $($s.updated) updated, $($s.removed) removed" }
        if ((Get-PqQueueOrder $registry) -ceq 'list') {
            # Section 44 item D: under list the file is arranged by dependency, never regrouped by rank.
            $d = Invoke-PqDependencyArrange -Path $qp -Registry $registry -Log
            if (-not $d.ok -or $d.changed) { Format-PqDependencyArrange $d 'arranged' }
        }
        else {
            $keys = [string[]]@(Get-PqRepoOrder $registry | ForEach-Object { $_.key })
            $nightKeys = (Get-PqSyncNightPriority).keys
            $a = Sort-PqQueueByRank -Path $qp -ProjectOrder $keys -NightPriority $nightKeys -Log
            if (-not $a.ok) { Write-PqError $a.error "arrange skipped: $($a.message)" }
            elseif ($a.changed) { "arranged $qp - $(Format-PqMovedCount $a)" }
        }
    }
    if ($NoOpen) { $qp; return 0 }
    Open-PqEditor $qp
    return 0
}

function Open-PqEditor([string]$File) {
    $editor = if ($env:EDITOR) { $env:EDITOR } else { 'notepad' }
    Start-Process -FilePath $editor -ArgumentList @("`"$File`"") | Out-Null
}

# A repository's own ticket queue (TASK-FLOW rule 14), where its plan tool adds new tickets; the sync carries them into
# PORTFOLIO_QUEUE.md. Get-PqTicketQueuePath is in lib/queue-file.ps1.
function Invoke-PqTickets {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $repos = @($read.registry.repos)
    if (-not $Target) {
        foreach ($r in $repos) {
            $qp = Get-PqTicketQueuePath $r
            '{0}  {1}  {2}' -f $r.key, $(if ([IO.File]::Exists($qp)) { 'file   ' } else { 'MISSING' }), $qp # native-guard: per-item loop, the wrapper costs about 21 ms per call
        }
        if ($repos.Count -eq 0) { 'no repositories registered' }
        return 0
    }
    $repo = @($repos | Where-Object { [string]$_.key -ceq $Target }) | Select-Object -First 1
    if ($null -eq $repo) { Write-PqError 'UnknownRepoKey' "no repository '$Target' in the registry"; return 2 }
    $qp = Get-PqTicketQueuePath $repo
    if (-not (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet)) { Write-PqError 'TicketQueueMissing' "no ticket queue file at $qp"; return 2 }
    if ($NoOpen) { $qp; return 0 }
    Open-PqEditor $qp
    return 0
}

# The graph of the walk's ticket rows: @{ weights = @{ "repo:id" -> rows it holds back }; edges = @{ "repo:id" -> blockers };
# cycles; unreadable }. Read-only; a failure is an empty graph with its message, never a failed dry-run.
function Get-PqDryRunDependencies($Registry, $Walk) {
    try {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $rows = [Collections.Generic.List[object]]::new()
        foreach ($w in @($Walk)) {
            if ([string]$w.kind -cne 'ticket' -or -not $w.id) { continue }
            $k = "$($w.repo):$($w.id)"
            if (-not $seen.Add($k)) { continue }
            $rows.Add([pscustomobject]@{ key = $k; repo = [string]$w.repo; kind = 'ticket'; pinned = $false; release = $false })
        }
        $g = Get-PqQueueDependencies -Registry $Registry -Keys ([string[]]@($rows | ForEach-Object { $_.key })) -NoFinishing
        $o = Get-PqDependencyOrder -Rows $rows.ToArray() -Edges $g.edges
        $weights = [ordered]@{}
        foreach ($k in @($o.weights.Keys | Sort-Object)) { if ([int]$o.weights[$k] -gt 0) { $weights[$k] = [int]$o.weights[$k] } }
        return [ordered]@{ weights = $weights; edges = $g.edges; cycles = @($o.cycles); unreadable = @($g.unreadable); error = $null }
    }
    catch { return [ordered]@{ weights = [ordered]@{}; edges = @{}; cycles = @(); unreadable = @(); error = $_.Exception.Message } }
}

function Format-PqDryRunOrder([string]$Order) {
    switch ($Order) {
        'rank' { return 'project rank order' }
        'list' { return 'queue list order' }
        default { return $Order }
    }
}

function Format-PqDryRunFill([string]$Fill) {
    switch ($Fill) {
        'depth'   { return 'top project first' }
        'breadth' { return 'spread across projects' }
        default   { return $Fill }
    }
}

function Format-PqDryRunRule([string]$Rule) {
    switch ($Rule) {
        'queueFile'   { return 'from queue file' }
        'repoRank'    { return 'by project rank' }
        'blockerLift' { return 'lifted blocker' }
        default       { return $Rule }
    }
}

function Format-PqDryRunWhy([string]$Why) {
    if ($Why -cmatch '^notOffered:(.+)$') { return "not ready ($($Matches[1]))" }
    switch ($Why) {
        'laterRepoRank' { return 'waiting behind a higher-ranked project' }
        'laterRow'      { return 'lower in the queue list' }
        'lowerPackage'  { return 'in a later package' }
        'lowerPriority' { return 'lower ticket priority' }
        'fillCap'       { return 'project worker cap reached' }
        'slotsFull'     { return 'all worker slots full' }
        default         { return $Why }
    }
}

function Format-PqDryRunSkip([string]$Why) {
    switch ($Why) {
        'disabled'     { return 'disabled in registry' }
        'hold'         { return 'on hold in registry' }
        'heldByQueue'  { return "paused under 'hold' in PORTFOLIO_QUEUE.md" }
        'stopped'      { return 'stopped by queue stop file' }
        'occupied'     { return 'worker already running' }
        'noCandidate'  { return 'no ready tickets' }
        'pickerFailed' { return 'could not read project queue' }
        default        { return $Why }
    }
}

function Invoke-PqDryRun {
    # Read-only: no log, no root, no registry write, no temp file; the picker runs -NoDrift without its claim switch.
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $registry = $read.registry
    $enabled = @(@($registry.repos) | Where-Object { $_.enabled -eq $true })
    $n = if ($Slots -ge 0) { $Slots } else { [int]$registry.maxWorkers }
    if ($enabled.Count -eq 0) {
        if ($Json) { ConvertTo-Json -InputObject ([ordered]@{ candidates = @(); plan = @(); skipped = @(); excluded = [ordered]@{}; fill = $registry.fill; order = (Get-PqQueueOrder $registry); walk = @() }) -Depth 16 }
        else { "pq dry-run: $(Format-PqDryRunOrder (Get-PqQueueOrder $registry)), $(Format-PqDryRunFill ([string]$registry.fill)) | slots $n | enabled 0 | candidates 0"; 'no enabled repositories' }
        return 0
    }
    $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $rank = Get-PqNextRank -Registry $registry -HarnessRoot $harness -Slots $n -FirstHead:(-not $All) -CheckXrepo
    if ($Json) {
        # TASK-FLOW 0.68 section 44 (CANONR-0521): the whole walk and the graph of the queue's ticket rows, for the panel.
        $deps = Get-PqDryRunDependencies -Registry $registry -Walk @($rank.walk)
        ConvertTo-Json -InputObject ([ordered]@{ candidates = $rank.candidates; plan = $rank.plan; skipped = $rank.skipped; excluded = $rank.excluded
                autoSkipReasons = $rank.autoSkipReasons; fill = $rank.fill; heads = $rank.heads; ms = $rank.ms; queueRows = $rank.queueRows; queueBad = $rank.queueBad
                lifts = @($rank.lifts); thrashHeld = @($rank.thrashHeld); order = $rank.order; walk = @($rank.walk); deps = $deps }) -Depth 16
        return 0
    }
    "pq dry-run: $(Format-PqDryRunOrder ([string]$rank.order)), $(Format-PqDryRunFill ([string]$rank.fill)) | slots $n | enabled $($enabled.Count) | candidates $(@($rank.candidates).Count)"
    $i = 0
    foreach ($c in @($rank.candidates)) {
        $i++
        '{0,2}. {1}:{2}  pri {3}  {4}  ({5})  {6}' -f $i, $c.repo, $c.id, $c.priority, $c.status, (Format-PqDryRunRule ([string]$c.rule)), (ConvertTo-PqCut ([string]$c.title) 80)
        if ($c.Contains('liftedFor')) { "      root of the chain behind $($c.liftedFor) - worked first (rule 52, the lift)" }
        if ($i -le 3) { foreach ($a in @($c.alt)) { "      next up: $($a.repo):$($a.id) - $(Format-PqDryRunWhy ([string]$a.why))" } }
    }
    foreach ($p in @($rank.plan)) { "slot $($p.slot): $($p.repo):$($p.id)" }
    foreach ($s in @($rank.skipped)) { "skip $($s.repo) - $(Format-PqDryRunSkip ([string]$s.why))" }
    foreach ($th in @($rank.thrashHeld)) { "held $($th.key) - $($th.passes) offers of the last $($script:PqOfferHours) h advanced nothing (ticket.thrash); an edit of its spec lifts it" }
    foreach ($l in @($rank.lifts)) {
        "lift $($l.blocked) -> root $($l.root) ($($l.status)): " + $(if ($l.offered) { 'offered in its place' } else { "not worked ($($l.why))" })
    }
    foreach ($e in @($rank.events | Where-Object { $_.ev -ceq 'queue.row' })) { "queue row $($e.d.line) - $($e.d.kind): $($e.d.text)" }
    return 0
}

function Invoke-PqStart {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    # S0027: -Ticket <key>:<id>, -Repo <key>, and -StrictRepo are checked before a worker slot is taken; a bad one launches nothing.
    $target = Test-PqStartTarget -Registry $read.registry -Ticket $Ticket -Repo $Repo -MaxTickets $MaxTickets -StrictRepo:$StrictRepo
    if (-not $target.ok) { Write-PqError $target.name $target.message; return 2 }
    # Unattended work needs an explicit permissionMode, in the repository's own record or inherited from the registry,
    # before anything starts (the loop re-checks at every launch); refuse here, before a worker slot is taken.
    $regPerm = [string](Get-PqValue $read.registry 'permissionMode')
    $scope = if ($Repo) { @($read.registry.repos | Where-Object { [string]$_.key -ceq $Repo }) }
             elseif ($Ticket) { @($read.registry.repos | Where-Object { [string]$_.key -ceq (($Ticket -split ':', 2)[0]) }) }
             else { @($read.registry.repos | Where-Object { $_.enabled -eq $true }) }
    foreach ($r in @($scope)) {
        if (-not (Get-PqValue $r 'permissionMode') -and -not $regPerm) {
            Write-PqError 'PermissionModeMissing' "set permissionMode for $($r.key), or at the registry top level, before starting unattended work"
            return 2
        }
    }
    # An open-ended worker runs under a supervisor that starts it again when pq's own code changed (exit 75); a run with a
    # ceiling (-Ticket, -MaxTickets) never ends for that reason. The child of the supervisor is marked and runs the loop.
    if (-not $Ticket -and $MaxTickets -le 0 -and $env:SZA_PQ_SUPERVISED -cne '1') {
        $childArgs = [Collections.Generic.List[string]]::new()
        foreach ($k in $script:PqBound) {
            if ($k -ceq 'Verb') { continue }
            $v = Get-Variable -Name $k -ValueOnly
            if ($v -is [switch]) { if ($v.IsPresent) { $childArgs.Add("-$k") } }
            elseif ($v -is [array]) { $childArgs.Add("-$k"); foreach ($x in $v) { $childArgs.Add([string]$x) } }
            else { $childArgs.Add("-$k"); $childArgs.Add([string]$v) }
        }
        return (Invoke-PqSupervised -Script (Join-Path $PSScriptRoot 'pq.ps1') -Verb $Verb -Arguments @($childArgs))
    }
    $a = @{
        Registry = $read.registry
        Drain = $Drain
        MaxTickets = $MaxTickets
        PollSeconds = $PollSeconds
    }
    if ($Ticket) { $a.OnlyTicket = $Ticket }
    if ($Repo) { $a.OnlyRepo = $Repo }
    if ($StrictRepo) { $a.StrictRepo = $true }
    if ($RunnerScript) { $a.RunnerScript = $RunnerScript }
    if ($Until) {
        $at = ConvertTo-PqUntil $Until
        if ($null -eq $at) { Write-PqError 'ArgumentInvalid' "-Until '$Until' is not a time (HH:mm, or a date and time)"; return 2 }
        $a.Until = $at
    }
    return (Start-PqLoop @a)
}

# An end time for `pq start -Until`: HH:mm is the next such time (today, or tomorrow when it has passed), anything else is
# read as a date and time. $null when it reads as neither.
function ConvertTo-PqUntil([string]$Text) {
    $t = $Text.Trim()
    if ($t -match '^\d{1,2}:\d{2}$') {
        $span = [timespan]::Zero
        if (-not [timespan]::TryParse($t, [ref]$span) -or $span.TotalHours -ge 24) { return $null }
        $at = [datetime]::Today.Add($span)
        if ($at -le [DateTime]::Now) { $at = $at.AddDays(1) }
        return $at
    }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse($t, [ref]$parsed)) { return $parsed }
    return $null
}

# TASK-FLOW rule 47. The stop is a file in the portfolio root: STOP for everything, STOP-worker__<n>, STOP-repo__<key>,
# STOP-agent__<name> or STOP-ticket__<key>__<id> for one target; the workers read them. The kill is the dispatcher's own:
# every live worker kills the process tree of the pass it started (Invoke-PqPassChild), then releases that pass's lease.
# The runner's own -Stop -Kill is never called from here: it terminates every headless agent process on the machine,
# whichever repository or instance started it, so it would also kill the local runners' children and every other
# portfolio pass.
function Invoke-PqStop {
    if ($Cancel -and ($Level -or $Kill)) { Write-PqError 'ArgumentConflict' '-Cancel cannot be combined with -Level or -Kill'; return 2 }
    if ($Level -and $Kill -and $Level -cne 'kill') { Write-PqError 'ArgumentConflict' "-Kill is -Level kill, not -Level $Level"; return 2 }
    $level = if ($Level) { $Level } elseif ($Kill) { 'kill' } else { 'pass' }
    $targets = @(@(if ($Worker -gt 0) { 'worker' }) + @(if ($Repo) { 'repo' }) + @(if ($Agent) { 'agent' }) + @(if ($Ticket) { 'ticket' }))
    if ($targets.Count -gt 1) { Write-PqError 'ArgumentConflict' 'stop takes one target: -Worker, -Repo, -Agent or -Ticket'; return 2 }
    $kind = if ($targets.Count -eq 1) { $targets[0] } else { 'all' }

    $registry = Read-PqRegistryIfAny
    $keys = if ($null -ne $registry) { @(Get-PqKnownKeys $registry) } else { @() }
    $target = $null
    $label = 'every worker'
    if ($Cancel) {
        switch ($kind) {
            'worker' {
                $target = [string]$Worker; $label = "worker $Worker"
            }
            'repo' {
                if ($keys -cnotcontains $Repo) { Write-PqError 'UnknownRepoKey' "no repository '$Repo' in the registry"; return 2 }
                $target = $Repo; $label = "repository $Repo"
            }
            'agent' {
                $names = if ($null -ne $registry) { @(@($registry.agents) | ForEach-Object { [string]$_.name }) } else { @() }
                if ($names -cnotcontains $Agent) { Write-PqError 'UnknownAgent' "no agent '$Agent' in the registry"; return 2 }
                $target = $Agent; $label = "agent $Agent"
            }
            'ticket' {
                $parts = $Ticket -split ':', 2
                if ($parts.Count -ne 2 -or -not $parts[1]) { Write-PqError 'ArgumentInvalid' "-Ticket '$Ticket' is not <repo>:<id>"; return 2 }
                if ($keys -cnotcontains $parts[0]) { Write-PqError 'UnknownRepoKey' "no repository '$($parts[0])' in the registry"; return 2 }
                $target = "$($parts[0])__$($parts[1])"; $label = "ticket $Ticket"
            }
        }
        $root = Initialize-PqRoot
        $file = if ($kind -ceq 'all') { Join-Path $root 'STOP' } else { Get-PqPath -Kind stopTarget -StopKind $kind -Target $target }
        $removed = Invoke-PqStateLock {
            if (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet) {
                Remove-SzaFileDoItem -Path $file -Permanent -NoUndo -IgnoreErrors
                return $true
            }
            return $false
        }
        if ($removed) {
            Write-PqOwnerAction 'stop'
            "stop cancelled for $label"
        }
        else {
            "no pending stop for $label"
        }
        return 0
    }
    $workers = @(Get-PqWorkerFiles)
    switch ($kind) {
        'worker' {
            if (-not ($workers | Where-Object { $_.slot -eq $Worker })) { Write-PqError 'NoSuchTarget' "no running worker has slot $Worker"; return 2 }
            $target = [string]$Worker; $label = "worker $Worker"
        }
        'repo' {
            if ($keys -cnotcontains $Repo) { Write-PqError 'UnknownRepoKey' "no repository '$Repo' in the registry"; return 2 }
            $target = $Repo; $label = "repository $Repo"
        }
        'agent' {
            $names = if ($null -ne $registry) { @(@($registry.agents) | ForEach-Object { [string]$_.name }) } else { @() }
            if ($names -cnotcontains $Agent) { Write-PqError 'UnknownAgent' "no agent '$Agent' in the registry"; return 2 }
            $target = $Agent; $label = "agent $Agent"
        }
        'ticket' {
            $parts = $Ticket -split ':', 2
            if ($parts.Count -ne 2 -or -not $parts[1]) { Write-PqError 'ArgumentInvalid' "-Ticket '$Ticket' is not <repo>:<id>"; return 2 }
            if ($keys -cnotcontains $parts[0]) { Write-PqError 'UnknownRepoKey' "no repository '$($parts[0])' in the registry"; return 2 }
            $target = "$($parts[0])__$($parts[1])"; $label = "ticket $Ticket"
        }
    }
    # No run at all: nothing to stop, and no file is written (a file left behind would only be cleared by the next start).
    # A repository stop still sets the registry's hold, which is what a repository stop leaves behind.
    if ($workers.Count -eq 0) {
        if ($kind -ceq 'repo') {
            $h = Set-PqRepoHold -Key $Repo -Hold $true -Log
            Write-PqOwnerAction 'stop'
            "no worker is running; repository $Repo is on hold$(if ($h.ok -and -not $h.changed) { ' already' })"
        }
        else { 'no worker is running - nothing to stop' }
        return 3
    }

    $root = Initialize-PqRoot
    $file = if ($kind -ceq 'all') { Join-Path $root 'STOP' } else { Get-PqPath -Kind stopTarget -StopKind $kind -Target $target }
    $stopObj = [ordered]@{
        level = $level
        by = 'cli'
        at = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
        reason = 'owner'
    }
    $stoppedWorkers = [Collections.Generic.List[object]]::new()
    Invoke-PqStateLock {
        Set-SzaFileDoTextAtomic -Path $file -Content ($stopObj | ConvertTo-Json) -Bom
    }
    foreach ($w in $workers) {
        if (-not $w.key) { continue }
        $hit = switch ($kind) { 'all' { $true } 'worker' { $w.slot -eq $Worker } 'repo' { $w.repository -ceq $Repo } 'agent' { $w.agent -ceq $Agent } 'ticket' { $w.key -ceq $Ticket } }
        if ($hit) { $stoppedWorkers.Add($w) }
    }
    Write-PqOwnerAction 'stop'
    "stop requested ($level) for $label"
    foreach ($sw in $stoppedWorkers) {
        $p = $sw.key
        switch ($level) {
            'kill' { "  killing the pass on $p" }
            'halt' {
                $swAgentRec = if ($null -ne $registry) { @(@($registry.agents) | Where-Object { [string]$_.name -ceq [string]$sw.agent }) | Select-Object -First 1 } else { $null }
                Get-PqStopHaltLine -PassKey $p -AgentRecord $swAgentRec
            }
            'drain' { "  the pass on $p ends, and its ticket goes on while it moves" }
            default { "  finishing the pass on $p" }
        }
    }
    return 0
}

function Invoke-PqPause {
    $new = Set-PqPause
    Write-PqOwnerAction 'pause'
    if ($new) { 'paused - no worker launches a new pass; passes in flight finish (pq resume to continue)' } else { 'already paused' }
    if (@(Get-PqWorkerFiles).Count -eq 0) { '  (no worker is running; the pause waits in the portfolio root until one starts)' }
    return 0
}

function Invoke-PqResume {
    if (Clear-PqPause) { Write-PqOwnerAction 'resume'; 'resumed' } else { 'was not paused' }
    return 0
}

function Resolve-PqWorkerSessionInfo {
    param([Parameter(Mandatory)]$WorkerObj, $Registry = $null)
    $sid = [string](Get-PqValue $WorkerObj 'sessionId' '')
    $sLog = [string](Get-PqValue $WorkerObj 'sessionLogPath' '')
    $lb = [string](Get-PqValue $WorkerObj 'launchBackend' '')
    $fb = [string](Get-PqValue $WorkerObj 'fallbackReason' '')
    $fExe = [string](Get-PqValue $WorkerObj 'filedoExe' '')
    if ((-not $sid -or -not $lb) -and $null -ne $Registry -and $WorkerObj.repository -and [int]$WorkerObj.slot -gt 0) {
        $repoRec = @($Registry.repos | Where-Object { [string]$_.key -ceq [string]$WorkerObj.repository }) | Select-Object -First 1
        if ($null -ne $repoRec -and (Test-SzaFunction Read-PqActiveChildInfo)) {
            $ac = Read-PqActiveChildInfo -RepoPath ([string]$repoRec.path) -Instance "pq$($WorkerObj.slot)" -TicketId ([string]$WorkerObj.ticket)
            if ($null -ne $ac) {
                if (-not $sid) { $sid = $ac.sessionId }
                if (-not $sLog) { $sLog = $ac.sessionLogPath }
                if (-not $lb) { $lb = $ac.launchBackend }
                if (-not $fb) { $fb = $ac.fallbackReason }
                if (-not $fExe) { $fExe = $ac.filedoExe }
            }
        }
    }
    return [pscustomobject]@{
        sessionId      = $sid
        sessionLogPath = $sLog
        launchBackend  = $lb
        fallbackReason = $fb
        filedoExe      = $fExe
    }
}

# Delivers an operator or agent message into a running FileDO session host pass (TASK-FLOW 0.97 section 72).
function Invoke-PqMessage {
    if ([string]::IsNullOrWhiteSpace($Text)) {
        Write-PqError 'ArgumentMissing' 'message needs -Text <msg>'
        return 2
    }
    $workers = @(Get-PqWorkerFiles)
    $w = Get-PqLiveTarget -Workers $workers -Target $Target -Slot $Worker
    if ($null -eq $w) {
        $msg = if ($Target -or $Worker -gt 0) { 'no running pass matches that target' } else { 'no pass is running' }
        Write-PqError 'NoRunningPass' $msg
        return 3
    }
    $reg = Read-PqRegistryIfAny
    $info = Resolve-PqWorkerSessionInfo -WorkerObj $w -Registry $reg
    if (-not $info.sessionId -or ($info.launchBackend -and $info.launchBackend -cne 'filedoHost')) {
        $lb = if ($info.launchBackend) { $info.launchBackend } else { 'direct' }
        Write-PqError 'NotSessionHost' "pass $($w.key) (worker $($w.slot)) is not running in filedoHost (launchBackend=$lb); pq message requires a FileDO session host pass"
        return 3
    }
    $msgParams = @{ SessionId = $info.sessionId; Text = $Text; FileDoPath = $info.filedoExe }
    if (-not [string]::IsNullOrWhiteSpace($Sender)) { $msgParams.Sender = $Sender }
    $res = Send-SzaFileDoSessionMessage @msgParams
    if (-not $res.ok) {
        Write-PqError 'SessionMessageFailed' "could not deliver message to $($w.key) (session $($info.sessionId)): $($res.error)"
        return 2
    }
    $delivery = [string](Get-SzaSessionProp -Object $res.record -Name 'deliveryMode' '')
    if (-not $delivery) { $delivery = [string](Get-SzaSessionProp -Object $res.record -Name 'delivery' '') }
    if (-not $delivery) { $delivery = [string](Get-SzaSessionProp -Object $res.record -Name 'mode' '') }
    if (-not $delivery) { $delivery = 'sent' }
    $senderAttr = [string](Get-SzaSessionProp -Object $res.record -Name 'sender' '')
    if (-not $senderAttr) { $senderAttr = if (-not [string]::IsNullOrWhiteSpace($Sender)) { $Sender } else { 'owner' } }
    $senderRole = [string](Get-SzaSessionProp -Object $res.record -Name 'senderRole' '')
    if (-not $senderRole) { $senderRole = 'owner' }
    $state = [string]$res.state

    try {
        $opened = $false
        $cliLog = $null
        if ($null -eq $script:PqDefaultLog) {
            $cliLog = Open-PqLog -Writer cli
            $opened = $true
        }
        $evArgs = @{
            Ev     = 'pass.message'
            Worker = [int]$w.slot
            D      = [ordered]@{
                sessionId  = $info.sessionId
                delivery   = $delivery
                sender     = $senderAttr
                senderRole = $senderRole
                textLength = $Text.Length
            }
        }
        if ($w.run) { $evArgs.Run = [string]$w.run }
        if ($w.repository) { $evArgs.Repo = [string]$w.repository }
        if ($w.ticket) { $evArgs.Id = [string]$w.ticket }
        if ($w.pass) { $evArgs.Pass = [string]$w.pass }
        if ($w.agent) { $evArgs.Agent = [string]$w.agent }
        $null = Write-PqEvent @evArgs
        if ($opened -and $null -ne $cliLog) { $null = Close-PqLog -Log $cliLog }
    }
    catch { }
    Write-PqOwnerAction 'message'

    if ($Json) {
        ConvertTo-Json -InputObject ([ordered]@{
            ok         = $true
            target     = [string]$w.key
            worker     = [int]$w.slot
            agent      = [string]$w.agent
            sessionId  = $info.sessionId
            state      = $state
            delivery   = $delivery
            sender     = $senderAttr
            senderRole = $senderRole
            textLength = $Text.Length
        }) -Depth 6
        return 0
    }
    "message delivered to $($w.key) (worker $($w.slot), session $($info.sessionId)): delivery=$delivery, sender=$senderAttr ($senderRole)$(if ($state) { ", state=$state" })"
    return 0
}

# Follows what the agent of a running pass is doing across all providers (sessionHost, claude, zai, codex, agy, muse, mistral).
function Invoke-PqTail {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $workers = @(Get-PqWorkerFiles)
    $w = Get-PqLiveTarget -Workers $workers -Target $Target -Slot $Worker
    if ($null -eq $w) {
        if ($Target -or $Worker -gt 0) { 'no running pass matches that target' } else { 'no pass is running' }
        return 3
    }
    $repoRec = @($read.registry.repos | Where-Object { [string]$_.key -ceq $w.repository }) | Select-Object -First 1
    if ($null -eq $repoRec) { Write-PqError 'UnknownRepoKey' "no repository '$($w.repository)' in the registry"; return 2 }
    $agentRec = @($read.registry.agents | Where-Object { [string]$_.name -ceq [string]$w.agent }) | Select-Object -First 1
    $cmdName = if ($null -ne $agentRec) { [IO.Path]::GetFileNameWithoutExtension([string](Get-PqValue $agentRec 'command' '')) } else { '' }
    $hostInfo = Resolve-PqWorkerSessionInfo -WorkerObj $w -Registry $read.registry
    $followKind = if ($hostInfo.launchBackend -ceq 'filedoHost' -and $hostInfo.sessionId) { 'sessionHost' }
        elseif ([string]$w.agent -cmatch '^codex') { 'codex' }
        elseif ($cmdName -ieq 'agy') { 'agy' }
        elseif ($cmdName -ieq 'claude' -or ([string]$w.agent -ceq 'claude')) { 'claude' }
        else { 'log' }
    $repoPaths = Get-PqRepoPaths -RepoPath ([string]$repoRec.path)
    $logPath = Join-Path $repoPaths.RunsDir $(if ($w.agent) { "$($w.ticket).$($w.agent).log" } else { "$($w.ticket).log" })
    $mode = if ($Raw) { 'raw' } else { 'compact' }
    "following $($w.key) (worker $($w.slot), $followKind/$mode) - Ctrl+C leaves, the pass is not touched"
    $n = if ($Last -gt 0) { $Last } else { 10 }
    if ($followKind -ceq 'sessionHost') {
        $follower = New-PqPassFollower -RepoPath ([string]$repoRec.path) -TicketId ([string]$w.ticket) -Since ([DateTime]::Now.AddHours(-6)) -Kind 'sessionHost' -SessionId $hostInfo.sessionId -SessionLogPath $hostInfo.sessionLogPath -FileDoExe $hostInfo.filedoExe -Instance "pq$($w.slot)" -Slot ([int]$w.slot) -LogPath $logPath -Mode $mode
        $init = @(Step-PqPassFollower -State $follower -MaxLines 500)
        $from = [Math]::Max(0, $init.Count - $n)
        for ($i = $from; $i -lt $init.Count; $i++) {
            Write-Host $init[$i] -ForegroundColor (Get-PqLiveLineColor $init[$i])
        }
    }
    elseif ($followKind -ceq 'claude') {
        $tx = $null
        for ($i = 0; $i -lt 30; $i++) {
            $tx = Get-PqLiveTranscript -Repo $repoRec -TicketId $w.ticket
            if ($tx.ok) { break }
            Wait-SzaFileDoDuration -Duration '1s'
        }
        if (-not $tx.ok) { "cannot follow yet: $($tx.why)"; return 3 }
        $follower = New-PqPassFollower -RepoPath ([string]$repoRec.path) -TicketId ([string]$w.ticket) -Since ([DateTime]::Now.AddHours(-6)) -Kind 'claude' -Instance "pq$($w.slot)" -Slot ([int]$w.slot) -LogPath $logPath -Mode $mode
        $len = (Get-SzaFileDoFileInfo -Path $tx.path).SizeBytes
        $start = [Math]::Max(0, $len - 131072)
        $first = Read-PqTail -Path $tx.path -Offset $start
        $lines = @($first.lines)
        if ($start -gt 0 -and $lines.Count -gt 0) { $lines = $lines[1..($lines.Count - 1)] }
        $shown = [Collections.Generic.List[string]]::new()
        foreach ($l in $lines) {
            $items = if ($mode -ceq 'compact') { @(ConvertTo-PqCompactRecords -Kind 'claude' -Line $l -State $follower) } else { @(Format-PqTranscriptRecord $l) }
            foreach ($d in $items) {
                if ($mode -ceq 'compact') { Add-PqCompactLine -State $follower -Out $shown -Line $d }
                else { $shown.Add($d) }
            }
        }
        if ($mode -ceq 'compact') { Flush-PqReadBatch -State $follower -Out $shown }
        $from = [Math]::Max(0, $shown.Count - $n)
        for ($i = $from; $i -lt $shown.Count; $i++) {
            Write-Host $shown[$i] -ForegroundColor (Get-PqLiveLineColor $shown[$i])
        }
        $follower.session = $tx.session
        $follower.path = $tx.path
        $follower.offset = $first.offset
        $follower.carry = $first.carry
    }
    else {
        $follower = New-PqPassFollower -RepoPath ([string]$repoRec.path) -TicketId ([string]$w.ticket) -Since ([DateTime]::Now.AddHours(-6)) -Kind $followKind -Instance "pq$($w.slot)" -Slot ([int]$w.slot) -LogPath $logPath -Mode $mode
        $init = @(Step-PqPassFollower -State $follower -MaxLines 500)
        $from = [Math]::Max(0, $init.Count - $n)
        for ($i = $from; $i -lt $init.Count; $i++) {
            Write-Host $init[$i] -ForegroundColor (Get-PqLiveLineColor $init[$i])
        }
    }
    while ($true) {
        Wait-SzaFileDoDuration -Duration '1s'
        foreach ($d in @(Step-PqPassFollower -State $follower)) {
            Write-Host $d -ForegroundColor (Get-PqLiveLineColor $d)
        }
        $still = Get-PqLiveTarget -Workers @(Get-PqWorkerFiles) -Target $w.key
        if ($null -eq $still) { 'the pass has ended'; break }
    }
    return 0
}

function Get-PqStatusAgentLanes {
    param(
        $Registry,
        [object[]]$Tickets = @(),
        [string[]]$StoppedAgents = @(),
        [string[]]$DisabledRepos = @(),
        $LiveSnapshot = $null
    )
    if ($null -eq $Registry -or @($Tickets).Count -eq 0) { return @() }
    $active = @(foreach ($t in @($Tickets)) {
        if ($null -eq $t) { continue }
        $rk = [string](Get-PqValue $t 'repo' '')
        if ($DisabledRepos -ccontains $rk) { continue }
        $lanes = [string[]]@(Get-PqValue $t 'agentLane' @())
        if (@($lanes).Count -eq 0) { continue }
        $t
    })
    if ($active.Count -eq 0) { return @() }
    if ($null -eq $LiveSnapshot) {
        if (-not (Test-Path -LiteralPath 'Function:\Test-PqOwnerWindow')) {
            $owLib = Join-Path $PSScriptRoot 'lib\owner-window.ps1'
            if ([IO.File]::Exists($owLib)) { . $owLib } # native-guard: lazy-load guard
        }
        if (-not (Test-Path -LiteralPath 'Function:\Get-PqLiveProviderSnapshot')) {
            $agLib = Join-Path $PSScriptRoot 'lib\agents.ps1'
            if ([IO.File]::Exists($agLib)) { . $agLib } # native-guard: lazy-load guard
        }
    }
    $snap = if ($null -ne $LiveSnapshot) { $LiveSnapshot } else { Get-PqLiveProviderSnapshot -Registry $Registry -Skip $StoppedAgents }
    $fullOrder = [string[]]@(Get-PqValue $snap 'agentOrder' @())
    $agentMap = Get-PqValue $snap 'agents' @{}
    $groups = [ordered]@{}
    foreach ($t in $active) {
        $lanes = [string[]]@(Get-PqValue $t 'agentLane' @())
        $laneKey = $lanes -join ','
        if (-not $groups.Contains($laneKey)) {
            $inOrder = @($fullOrder | Where-Object { $lanes -ccontains [string]$_ })
            $state = 'unavailable'
            if (@($inOrder).Count -gt 0) {
                $anyReady = $false
                $anyBusy = $false
                $anyLimit = $false
                $anyStopped = $false
                $anyMemory = $false
                foreach ($an in $inOrder) {
                    if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($an)) { continue }
                    $info = $agentMap[$an]
                    if ($null -eq $info) { continue }
                    $memoryBlocked = [bool](Get-PqValue (Get-PqValue $info 'localMemory') 'blocked' $false)
                    $blocked = [bool]$info.stopped -or [bool]$info.held -or [bool]$info.claudeMode.blocked -or [bool]$info.weeklyReserve.blocked -or $memoryBlocked
                    if (-not $blocked -and [int]$info.live -lt [int]$info.maxParallel) { $anyReady = $true; break }
                    if (-not $blocked -and [int]$info.live -ge [int]$info.maxParallel) { $anyBusy = $true }
                    elseif ([bool]$info.held) { $anyLimit = $true }
                    elseif ([bool]$info.stopped) { $anyStopped = $true }
                    elseif ($memoryBlocked) { $anyMemory = $true }
                }
                $state = if ($anyReady) { 'ready' }
                    elseif ($anyBusy) { 'busy' }
                    elseif ($anyLimit) { 'limit' }
                    elseif ($anyStopped) { 'stopped' }
                    elseif ($anyMemory) { 'memory' }
                    else { 'unavailable' }
            }
            $groups[$laneKey] = [ordered]@{
                lane    = $laneKey
                agents  = [string[]]$lanes
                state   = $state
                waiting = ($state -cne 'ready')
                tickets = 0
                ids     = [Collections.Generic.List[string]]::new()
            }
        }
        $g = $groups[$laneKey]
        $g.tickets = [int]$g.tickets + 1
        $rk = [string](Get-PqValue $t 'repo' '')
        $tid = [string](Get-PqValue $t 'id' '')
        if ($rk -and $tid) { $g.ids.Add("$rk`:$tid") }
    }
    $out = [Collections.Generic.List[object]]::new()
    foreach ($g in $groups.Values) {
        $out.Add([ordered]@{
            lane    = $g.lane
            agents  = [string[]]$g.agents
            state   = $g.state
            waiting = [bool]$g.waiting
            tickets = [int]$g.tickets
            ids     = [string[]]$g.ids.ToArray()
        })
    }
    return $out.ToArray()
}

function Format-PqStatusAgentLanesLine([object[]]$Lanes) {
    if (@($Lanes).Count -eq 0) { return $null }
    $waiting = @($Lanes | Where-Object { [bool](Get-PqValue $_ 'waiting' $false) })
    $ready = @($Lanes | Where-Object { -not [bool](Get-PqValue $_ 'waiting' $false) })
    $fmt = {
        param($x, [bool]$IncludeState)
        $n = [int](Get-PqValue $x 'tickets' 0)
        $tw = if ($n -eq 1) { 'ticket' } else { 'tickets' }
        $ln = [string](Get-PqValue $x 'lane' '')
        if ($IncludeState) { "$ln ($n $tw - $([string](Get-PqValue $x 'state' 'unavailable')))" }
        else { "$ln ($n $tw)" }
    }
    if ($waiting.Count -gt 0) {
        $wParts = @(foreach ($x in $waiting) { & $fmt $x $true })
        $line = "Waiting for lane: $($wParts -join ', ')"
        if ($ready.Count -gt 0) {
            $rParts = @(foreach ($x in $ready) { & $fmt $x $false })
            $line += "; ready: $($rParts -join ', ')"
        }
        return $line
    }
    $rParts = @(foreach ($x in $ready) { & $fmt $x $true })
    return "Agent lanes: $($rParts -join ', ')"
}

function Invoke-PqStatus {
    $root = Get-PqRoot
    $stopFile = Join-Path $root 'STOP'
    $stopPresent = [IO.File]::Exists($stopFile) # native-guard: repeated by the status watch loop
    $stopLevel = $null
    if ($stopPresent) {
        try {
            $stopObj = ConvertFrom-Json -InputObject (Read-PqTextShared $stopFile) -DateKind String
            $stopLevel = [string]$stopObj.level
        }
        catch { $stopLevel = 'pass' }
    }

    $workers = [Collections.Generic.List[object]]::new()
    $runDir = Join-Path $root 'run'
    if ([IO.Directory]::Exists($runDir)) { # native-guard: repeated by the status watch loop
        $wFiles = [string[]]@([IO.Directory]::EnumerateFiles($runDir, 'worker-*.json')) # native-guard: repeated by the status watch loop
        [Array]::Sort($wFiles, [StringComparer]::Ordinal)
        if ($wFiles.Count -ge 2 -and (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) {
            try { Add-SzaFileDoTextCache -Path $wFiles } catch { }
        }
        foreach ($wf in $wFiles) {
            $fn = [IO.Path]::GetFileNameWithoutExtension($wf)
            $k = [int]($fn.Substring('worker-'.Length))
            try {
                $wObj = ConvertFrom-Json -InputObject (Read-PqTextShared $wf) -DateKind String
                $p = [int]$wObj.pid
                $alive = Test-PqStateOwner $wObj
                $target = if ($wObj.repository -and $wObj.ticket) { "$($wObj.repository):$($wObj.ticket)" } else { '-' }
                $title = if ($wObj.PSObject.Properties['title']) { [string]$wObj.title } else { '' }
                $seenRaw = if ($wObj.PSObject.Properties['seen']) { [string]$wObj.seen } else { [string]$wObj.since }
                $seenMin = $null
                if ($seenRaw) {
                    $seenDt = [DateTimeOffset]::MinValue
                    if ([DateTimeOffset]::TryParse($seenRaw, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$seenDt)) {
                        $seenMin = [int][Math]::Max(0, [Math]::Floor(([DateTimeOffset]::UtcNow - $seenDt).TotalMinutes))
                    }
                }
                $pinnedRepo = if ($wObj.PSObject.Properties['pinnedRepo'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.pinnedRepo)) { [string]$wObj.pinnedRepo } else { $null }
                $strictRepo = if ($wObj.PSObject.Properties['strictRepo'] -and $null -ne $wObj.strictRepo) { [bool]$wObj.strictRepo } else { $false }
                $workMode = if ($wObj.PSObject.Properties['workMode'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.workMode)) { [string]$wObj.workMode } else { $null }
                $sessionId = if ($wObj.PSObject.Properties['sessionId'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.sessionId)) { [string]$wObj.sessionId } else { $null }
                $sessionLogPath = if ($wObj.PSObject.Properties['sessionLogPath'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.sessionLogPath)) { [string]$wObj.sessionLogPath } else { $null }
                $launchBackend = if ($wObj.PSObject.Properties['launchBackend'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.launchBackend)) { [string]$wObj.launchBackend } else { $null }
                $fallbackReason = if ($wObj.PSObject.Properties['fallbackReason'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.fallbackReason)) { [string]$wObj.fallbackReason } else { $null }
                $filedoExe = if ($wObj.PSObject.Properties['filedoExe'] -and -not [string]::IsNullOrWhiteSpace([string]$wObj.filedoExe)) { [string]$wObj.filedoExe } else { $null }
                $workers.Add([ordered]@{
                    slot = $k
                    pid = $p
                    alive = $alive
                    target = $target
                    title = $title
                    pinnedRepo = $pinnedRepo
                    strictRepo = $strictRepo
                    workMode = $workMode
                    sessionId = $sessionId
                    sessionLogPath = $sessionLogPath
                    launchBackend = $launchBackend
                    fallbackReason = $fallbackReason
                    filedoExe = $filedoExe
                    since = [string]$wObj.since
                    seen = [string]$wObj.seen
                    seenMinutes = $seenMin
                })
            }
            catch { }
        }
    }

    $statusCache = Read-PqStatusCache $root
    $passesToday = Get-PqStatusPassesTodayCached -Root $root -Cache $statusCache

    # The rank is the expensive part (it walks every ledger and spec), so it runs only with -Next (S0025).
    $nextCandidate = $null
    $reg = Read-PqRegistryIfAny
    if ($Next -and $null -ne $reg) {
        try {
            $harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
            # Rule 52 inside the one walk (Get-PqRank -HeadFilter), as the loop does: not one walk per blocked head.
            $regNext = $reg
            $snapsNext = @{}
            $liftMemoNext = @{}
            # The lift of the root of a blocker chain (TASK-FLOW 0.38 section 16) shows here as it will happen in the loop.
            $liftNext = { param($k, $i, $refusal) Get-PqLiftTarget -Registry $regNext -Refusal $refusal -Memo $liftMemoNext -Snapshots $snapsNext }
            $rank = Get-PqNextRank -Registry $reg -HarnessRoot $harness -Slots 1 -StopAfter 1 -HeadLift $liftNext -HeadFilter { param($k, $i) Get-PqXrepoBlock -Registry $regNext -RepoKey $k -TicketId $i -Snapshots $snapsNext } -RankSnapshots $snapsNext
            if (@($rank.candidates).Count -gt 0) {
                $nextCandidate = [ordered]@{
                    repo = [string]$rank.candidates[0].repo
                    id = [string]$rank.candidates[0].id
                    status = [string]$rank.candidates[0].status
                    title = [string]$rank.candidates[0].title
                }
            }
        }
        catch { }
    }

    # What waits for the owner, across every registered ledger (S0025): the counts pq inbox reports in full.
    $waiting = [ordered]@{ questions = 0; tests = 0; outside = 0; chain = 0; unbuilt = 0 }
    $closedUnbuilt = [ordered]@{}
    # The blockers no robot will take (CANONR-0869): what waits behind them waits for the owner.
    $heldBlockers = @()
    $releasePrepList = [Collections.Generic.List[object]]::new()
    $agentLaneTickets = @()
    # One ledger snapshot per repository, shared by the counts, the held blockers and release preparation (CANONR-1475).
    $ledgerSnaps = @{}
    # The rank's memo (CANONR-1187): one call asks each repository's paths and blocker specs many times.
    $global:SzaRankMemo = @{}
    if ($null -ne $reg) {
        try {
            $repoBundle = Get-PqStatusRepoBundle -Registry $reg -Cache $statusCache -LedgerSnaps $ledgerSnaps
            $waiting = $repoBundle.waiting
            $closedUnbuilt = $repoBundle.closedUnbuilt
            $releasePrepList = $repoBundle.releasePrep
            $agentLaneTickets = @($repoBundle.agentLaneTickets)
            try {
                $heldBlockers = @(Get-PqStatusHeldBlockersCached -Registry $reg -Cache $statusCache -LedgerSnaps $ledgerSnaps -BtSig $repoBundle.btSig)
            } catch { }
        } catch { }
    }

    # The phone inbox spool (S0046): packets sitting in new/ or processing/ - printed only when the inbox root
    # exists, so a machine without the Drive channel sees no line at all.
    $spool = $null
    try { $spool = Get-InboxSpoolAge -Root (Resolve-InboxSpoolRoot '') } catch { }
    # S0047: the drain's half - tickets a packet filed that no drain has decided yet (run or recorded not-run).
    $drain = $null
    try { $drain = Get-InboxDrainSummary -Root (Resolve-InboxSpoolRoot '') -Spool $spool } catch { }
    # S0048: the newest build.delivered per project (project, version, age), read-only over the event log.
    $lastBuilds = @()
    try { $lastBuilds = @(Get-PqLastDeliveries) } catch { }
    $targetStops = @(Get-PqStopFiles | Where-Object { $_.kind -cne 'all' })
    $paused = Test-PqPaused
    # S0103: the two other reasons a project is not worked, each under its own word. frozen = an enabled project
    # whose own queue stop file exists (an owner stop or a release freeze, rule 26); disabled = enabled is false.
    $frozen = @()
    $disabled = @()
    if ($null -ne $reg) {
        try { $frozen = @(Get-PqStoppedRepos $reg) } catch { $frozen = @() }
        $disabled = @(@($reg.repos) | Where-Object { $_.enabled -ne $true } | ForEach-Object { [string]$_.key })
    }
    # S0044: every held project and who holds it - the registry flag (true), a queue-file hold row (queue) or both.
    $holds = [Collections.Generic.List[object]]::new()
    if ($null -ne $reg) {
        $queueHeld = @(Get-PqQueueHeldRepoKeys $reg)
        foreach ($r in @($reg.repos)) {
            $flag = Format-PqHoldFlag -RegistryHold ($r.hold -eq $true) -QueueHold ($queueHeld -ccontains [string]$r.key)
            if ($flag -cne 'false') { $holds.Add([ordered]@{ repo = [string]$r.key; hold = $flag }) }
        }
    }

    # TASK-FLOW 0.41 section 19 item D: the live device leases of the machine (canon TESTING_AND_QA section 4), read through
    # the lease tool. A store with no lease file costs no child process; a tool that cannot be read shows none.
    $deviceLeases = @()
    try { $deviceLeases = @((Get-PqDeviceLeases).leases) } catch { $deviceLeases = @() }

    $ownPrograms = $null
    try {
        if (Test-SzaFunction Read-PqOwnProgramsAdoption) {
            $ownPrograms = Read-PqOwnProgramsAdoption -Registry $reg
        }
    }
    catch { $ownPrograms = $null }

    $caEnabled = $false
    $caSum = [ordered]@{ present = $false; pending = 0; skipped = 0; skippedNoReviewer = 0; skippedFailed = 0; skippedReopened = 0; capped = 0 }
    try {
        if (Test-SzaFunction Get-PqCrossAuditConfig) {
            $caEnabled = [bool](Get-PqCrossAuditConfig -Registry $reg).enabled
        }
        if (Test-SzaFunction Get-PqCrossAuditSummary) {
            $caSum = Get-PqCrossAuditSummary
        }
        elseif (Test-SzaFunction Get-PqCrossAuditSummaryLite) {
            $caSum = Get-PqCrossAuditSummaryLite
        }
    }
    catch { }

    # TASK-FLOW 0.75 section 51: the routes the breaker keeps out, one line each.
    $trippedRoutes = @((Get-PqBreakerState -Registry $reg -Root $root -Persist).Values | Sort-Object { "$($_.agent)|$($_.model)" })

    $claudeMode = Get-PqClaudeModeVerdict -Record ([pscustomobject]@{ name = 'claude' })

    $stoppedAgents = [string[]]@($targetStops | Where-Object { $_.kind -ceq 'agent' } | ForEach-Object { [string]$_.target })
    $agentLanes = @()
    try { $agentLanes = @(Get-PqStatusAgentLanes -Registry $reg -Tickets $agentLaneTickets -StoppedAgents $stoppedAgents -DisabledRepos $disabled) } catch { Write-Verbose "PqStatusAgentLanes: $($_.Exception.Message)"; $agentLanes = @() }

    if ($statusCache.dirty) { Save-PqStatusCache -Root $root -Cache $statusCache }
    $global:SzaRankMemo = $null

    if ($Json) {
        $res = [ordered]@{
            claudeMode = [ordered]@{ held = $claudeMode.blocked; version = $claudeMode.version; why = $claudeMode.why }
            stop = if ($stopPresent) { @{ present = $true; level = $stopLevel } } else { @{ present = $false } }
            deviceLeases = @($deviceLeases | ForEach-Object { [ordered]@{ id = [string]$_.id; project = [string]$_.project; sessionId = [string]$_.sessionId; reason = [string]$_.reason; ageMinutes = $_.ageMinutes; lastSeenMinutes = $_.lastSeenMinutes; liveness = [string]$_.liveness } })
            targetStops = @($targetStops | ForEach-Object { [ordered]@{ kind = $_.kind; target = $_.target; level = $_.level } })
            paused = $paused
            holds = @($holds)
            trippedRoutes = @($trippedRoutes | ForEach-Object { [ordered]@{ agent = $_.agent; model = $_.model; why = $_.why; until = $_.until.ToString('o'); probeDue = $_.probe } })
            frozen = @($frozen)
            disabled = @($disabled)
            releasePrep = @($releasePrepList)
            workers = $workers
            passesToday = $passesToday
            next = $nextCandidate
            nextRanked = [bool]$Next
            waiting = $waiting
            agentLanes = @($agentLanes)
            heldBlockers = @($heldBlockers)
            inboxSpool = $(if ($null -ne $spool) { $spool } else { @{ present = $false; waiting = 0; processing = 0; stale = 0; duplicates = @() } })
            inboxDrain = $(if ($null -ne $drain) { $drain } else { @{ present = $false; new = 0; filedWaiting = 0; oldestAge = 'none' } })
            lastBuilds = @($lastBuilds)
            closedUnbuilt = @(Get-PqUnbuiltItems $closedUnbuilt)
            ownPrograms = $(if ($null -ne $ownPrograms) { $ownPrograms } else { [ordered]@{ present = $false } })
            crossAudit = [ordered]@{
                enabled           = $caEnabled
                pending           = [int]$caSum.pending
                skipped           = [int]$caSum.skipped
                skippedNoReviewer = [int]$caSum.skippedNoReviewer
                skippedFailed     = [int]$caSum.skippedFailed
                skippedReopened   = [int]$caSum.skippedReopened
                capped            = [int]$caSum.capped
            }
        }
        ConvertTo-Json -InputObject $res -Depth 16
        return 0
    }

    "STOP: $(if ($stopPresent) { "present (level=$stopLevel)" } else { 'none' })"
    foreach ($ts in $targetStops) { "STOP of $($ts.kind) $($ts.target): level=$($ts.level)" }
    if ($paused) { 'Paused: yes (pq resume continues)' }
    foreach ($route in $trippedRoutes) { Format-PqBreakerLine $route }
    if ($claudeMode.blocked) { "claude records held: Claude CLI $($claudeMode.version): $($claudeMode.why)" }
    if ($holds.Count -gt 0) { "Held: $((@($holds) | ForEach-Object { "$($_.repo) hold=$($_.hold)" }) -join ', ')" }
    if ($frozen.Count -gt 0) { "Frozen: $($frozen -join ', ') - the project's own queue stop file exists (an owner stop or a release freeze)" }
    if ($disabled.Count -gt 0) { "Disabled: $($disabled -join ', ') - enabled is false in the registry" }
    if ($releasePrepList.Count -gt 0) {
        'Release preparation:'
        foreach ($rp in $releasePrepList) {
            $warnText = if ($rp.warning) { " - warning: $($rp.warning)" } else { '' }
            if ($rp.open) {
                "  $($rp.repo)  finishing (phase=$($rp.phase))  chain: $($rp.releaseChainCount)  held: release-prep $($rp.heldReleasePrep), after-release $($rp.heldAfterRelease), new-epics $($rp.heldNewEpics)$warnText"
            }
            else {
                "  $($rp.repo)  closed  held: release-prep $($rp.heldReleasePrep), after-release $($rp.heldAfterRelease)$warnText"
            }
        }
    }
    $liveWorkers = @($workers | Where-Object { $_.alive })
    $deadWorkers = @($workers | Where-Object { -not $_.alive })
    if ($liveWorkers.Count -eq 0 -and $deadWorkers.Count -eq 0) {
        "Workers: none active"
    }
    else {
        if ($liveWorkers.Count -eq 0) {
            "Workers: none active"
        }
        else {
            "Workers:"
            foreach ($w in $liveWorkers) {
                $targetStr = if ($w.title) { "$($w.target) ($($w.title))" } else { $w.target }
                $pinPart = ''
                if ($w.pinnedRepo -and $w.workMode -cin @('pinned', 'fallback', 'idle') -and -not ($w.strictRepo -and $w.workMode -ceq 'fallback')) {
                    $modeLabel = if ($w.strictRepo) {
                        if ($w.workMode -ceq 'idle') { 'strict, idle' } else { 'strict, pinned' }
                    }
                    elseif ($w.workMode -ceq 'fallback') {
                        'general fallback'
                    }
                    else {
                        $w.workMode
                    }
                    $pinPart = "  pinned=$($w.pinnedRepo) [$modeLabel]"
                }
                $backendPart = ''
                if ($w.launchBackend -ceq 'filedoHost') {
                    $backendPart = "  backend=filedoHost$(if ($w.sessionId) { "(session=$($w.sessionId))" })"
                }
                elseif ($w.launchBackend) {
                    $backendPart = "  backend=$($w.launchBackend)$(if ($w.fallbackReason) { "(fallback=$($w.fallbackReason))" })"
                }
                $seenPart = if ($null -ne $w.seenMinutes) { "  last seen $($w.seenMinutes) min ago" } else { '' }
                "  slot {0}  pid={1}  alive={2}  target={3}{4}{5}  since={6}{7}" -f $w.slot, $w.pid, $w.alive.ToString().ToLowerInvariant(), $targetStr, $pinPart, $backendPart, $w.since, $seenPart
            }
        }
        if ($deadWorkers.Count -gt 0) {
            $deadParts = foreach ($dw in $deadWorkers) {
                $ageStr = if ($null -ne $dw.seenMinutes) { ", last seen $($dw.seenMinutes) min ago" } else { '' }
                "slot $($dw.slot) (pid=$($dw.pid)$ageStr)"
            }
            "  dead slots: $($deadParts -join '; ')"
        }
    }
    if ($passesToday.Count -eq 0) {
        "Passes today: none"
    }
    else {
        $parts = foreach ($k in $passesToday.Keys) { "$k`: $($passesToday[$k])" }
        "Passes today: $($parts -join ', ')"
    }
    if ($deviceLeases.Count -gt 0) {
        # TASK-FLOW 0.41 section 19 D names the header; a live lease on an emulator holds the emulator resource.
        'Device leases:'
        foreach ($l in $deviceLeases) {
            $seenPart = if ($null -ne $l.lastSeenMinutes) { "seen $($l.lastSeenMinutes) min ago" } else { 'last activity unknown' }
            "  {0}  {1}  {2}  {3}" -f $l.id, $(if ($l.project) { $l.project } else { 'unknown project' }), $seenPart, $l.reason
        }
    }
    if ($Next) {
        if ($null -ne $nextCandidate) {
            "Next: $($nextCandidate.repo):$($nextCandidate.id) ($($nextCandidate.status)) $($nextCandidate.title)"
        }
        else {
            "Next: none"
        }
    }
    else {
        "Next: (not ranked - pq status -Next runs the rank)"
    }
    if ($null -ne $reg) {
        . (Join-Path $PSScriptRoot 'lib' 'night.ps1')
        Get-PqNightLines $reg
    }
    foreach ($line in @(Format-InboxSpoolStatusLines -Spool $spool)) {
        $line
    }
    foreach ($b in @($lastBuilds)) {
        $age = ''
        $ts = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse([string]$b.at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$ts)) {
            $minutes = [int][Math]::Floor(([DateTimeOffset]::UtcNow - $ts).TotalMinutes)
            $age = if ($minutes -lt 60) { "$minutes min ago" } elseif ($minutes -lt 1440) { "$([int][Math]::Floor($minutes / 60)) h ago" } else { "$([int][Math]::Floor($minutes / 1440)) d ago" }
        }
        "delivered: $($b.project) $($b.version)$(if ($age) { " ($age)" }) -> $(Get-PqDeliveryRoot)"
    }
    $unbuiltLine = Format-PqClosedUnbuiltLine $closedUnbuilt
    if ($unbuiltLine) { $unbuiltLine }
    if ($null -ne $ownPrograms -and $ownPrograms.present -and (Test-SzaFunction Format-PqOwnProgramsLines)) {
        foreach ($line in @(Format-PqOwnProgramsLines $ownPrograms)) { $line }
    }
    if ($caEnabled -or [int]$caSum.pending -gt 0 -or [int]$caSum.skipped -gt 0 -or [int]$caSum.capped -gt 0) {
        "Cross-audit: $(if ($caEnabled) { 'on' } else { 'off' }) | pending $($caSum.pending), skipped $($caSum.skipped) (noQualifyingReviewer $($caSum.skippedNoReviewer), auditFailed $($caSum.skippedFailed)), capped $($caSum.capped)"
    }
    $agentLaneLine = Format-PqStatusAgentLanesLine $agentLanes
    if ($agentLaneLine) { $agentLaneLine }
    # CANONR-0641: the machine-wide phone spool (S0047). Only the machine's own portfolio shows it - against an
    # overridden SZA_PORTFOLIO_ROOT the default spool belongs to the real portfolio, not the one on screen -
    # while a caller-set SZA_INBOX_ROOT (tests, drain tooling) is part of the inspected world and stays visible.
    # The '-> pq inbox' pointer stays on the portfolio counts: pq inbox never lists phone-spool tickets.
    $spoolIsCallers = -not [string]::IsNullOrWhiteSpace($env:SZA_INBOX_ROOT)
    $portfolioIsMachinesOwn = [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)
    $inboxFragment = if ($drain -and $drain.present -and ($spoolIsCallers -or $portfolioIsMachinesOwn)) {
        "; phone inbox: $($drain.new) new, $($drain.filedWaiting) filed waiting, oldest $($drain.oldestAge)"
    } else { '' }
    if ($heldBlockers.Count -gt 0) {
        'Held blockers (no robot takes them):'
        foreach ($h in $heldBlockers) { "  $(Format-BlockHeld $h)" }
    }
    $qApprovals = if ($waiting.Contains('approvals')) { [int]$waiting.approvals } else { 0 }
    $qPart = if ($qApprovals -gt 0) {
        $aw = if ($qApprovals -eq 1) { 'pending approval' } else { 'pending approvals' }
        "questions $($waiting.questions) (incl. $qApprovals $aw)"
    } else { "questions $($waiting.questions)" }
    "waiting for you: $qPart, tests $($waiting.tests), outside $($waiting.outside), chain $($waiting.chain), unbuilt $($waiting.unbuilt) -> pq inbox$inboxFragment"
    return 0
}

# S0025: the owner's inbox, read-only over every registered ledger (the quiz-list reader, lib/inbox.ps1).
function Invoke-PqInbox {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $inbox = Get-PqInboxReport -Registry $read.registry -QueuePath (Get-PqQueuePath $read.registry)
    if ($Json) {
        ConvertTo-Json -InputObject $inbox -Depth 12
        return 0
    }
    foreach ($label in $inbox.kinds.Keys) {
        $k = $inbox.kinds[$label]
        $apprPart = ''
        if ($label -ceq 'questions' -and $k.Contains('approvals') -and [int]$k['approvals'] -gt 0) {
            $aw = if ([int]$k['approvals'] -eq 1) { 'pending approval' } else { 'pending approvals' }
            $apprPart = "  (incl. $($k['approvals']) $aw)"
        }
        '{0,-10} {1,4}  oldest {2,-6}{3}  clear: {4}' -f $label, $k['count'], $k.oldestAge, $apprPart, $k.clear
        if ($label -ceq 'chain') {
            foreach ($r in @($k.roots)) {
                $parts = @()
                if ($r.held) { $parts += 'held' }
                if ($r.note) { $parts += (ConvertTo-PqCut $r.note 40) }
                if ($parts.Count -eq 0) { $parts += $(if ($r.status) { $r.status } else { $r.state }) }
                $otherPart = if ($r.otherProjects -gt 0) { ", $($r.otherProjects) in other projects" } else { '' }
                '  {0} ({1}) frees {2}{3}' -f $r.pair, ($parts -join ', '), $r.freesCount, $otherPart
            }
        }
        foreach ($t in @($k.tickets)) {
            $note = if ($t.note) { '  ' + (ConvertTo-PqCut $t.note 100) } else { '' }
            $awaiting = if ($null -ne $t.PSObject.Properties['awaitingNightRun'] -and [bool]$t.awaitingNightRun) { ' [awaiting next night run]' } else { '' }
            '  {0}:{1}  p{2}  age {3}{4}{5}' -f $t.repo, $t.id, $t.priority, $t.age, $note, $awaiting
        }
    }
    $hb = @($inbox['heldBlockers'])
    if ($hb.Count -gt 0) {
        '{0,-10} {1,4}  clear: lift the hold or enable the project (pq release <key>[:<id>]), or drop the Blocker: line' -f 'held', $hb.Count
        foreach ($h in $hb) { "  $(Format-BlockHeld $h)" }
    }
    $st = $inbox['stalled']
    '{0,-10} {1,4}  oldest {2,-6}  clear: {3}' -f 'stalled', $st['count'], $st['oldestAge'], $st['clear']
    foreach ($t in @($st['tickets'])) { '  {0}:{1}  idle {2}, {3}  age {4}' -f $t.repo, $t.id, $t.idle, $t.outcome, $t.age }
    foreach ($s in @($inbox.skipped)) { [Console]::Error.WriteLine("pq inbox: skipped $s") }
    "pq inbox: {0} waiting across {1} project(s)" -f $inbox.total, $inbox.projects
    return 0
}

function Read-PqCliEvents([switch]$Today, [string]$EventName) {
    $root = Get-PqRoot
    $logDir = Join-Path $root 'log'
    $events = [Collections.Generic.List[object]]::new()
    if (-not $Today) {
        # The whole log: the plain day files and the archived ones (TASK-FLOW 0.51 item F).
        foreach ($date in @(Get-PqLogDates -Root $root)) {
            foreach ($f in @(Read-PqDayFiles -Root $root -Date $date -EventName $EventName)) { foreach ($e in $f.day.events) { $events.Add($e) } }
        }
    }
    elseif (Test-SzaFileDoPath -Path $logDir -PathType Container -DotNet) {
        # "Today" is the local day (S0025); the files stay named by their UTC date (rule 54), and a local day can
        # span two of them, so the neighbouring dates are read too and the events are kept by their own ts.
        $now = [DateTimeOffset]::Now
        $localToday = $now.LocalDateTime.Date
        # The local midnight as an envelope ts: yesterday's UTC file holds mostly older events.
        $since = $localToday.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture)
        $dates = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($d in -1, 0, 1) { $null = $dates.Add($now.AddDays($d).UtcDateTime.ToString('yyyy-MM-dd')) }
        foreach ($date in $dates) {
            foreach ($f in (Get-SzaFileDoChildFiles -Path $logDir -Filter ('events-' + $date + '.*.jsonl') -IncludeHidden | ForEach-Object { $_.FullName })) {
                # pass.end is the workers' alone, so the per-process files of the tools are not opened (CANONR-1475).
                if ($EventName -ceq 'pass.end' -and $f -cmatch '\.(cli|imp|an)-[0-9]+\.jsonl$') { continue }
                foreach ($e in (Read-PqDay -Path $f -EventName $EventName -Since $since).events) {
                    $ts = [DateTimeOffset]::MinValue
                    if ([DateTimeOffset]::TryParse([string]$e.ts, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$ts) -and $ts.LocalDateTime.Date -eq $localToday) {
                        $events.Add($e)
                    }
                }
            }
        }
    }
    # Files are grouped by writer. Last N means chronological order across every writer.
    return @($events | Sort-Object ts, wr, seq)
}

function Invoke-PqLog {
    $events = @(Read-PqCliEvents | Where-Object {
        (-not $Repo -or $_.repo -ceq $Repo) -and (-not $Ev -or $_.ev -ceq $Ev)
    })

    $n = if ($Last -gt 0) { $Last } else { 40 }
    $selected = if ($events.Count -gt $n) { $events[($events.Count - $n)..($events.Count - 1)] } else { $events }

    if ($Json) {
        ConvertTo-Json -InputObject @($selected) -Depth 16
        return 0
    }

    foreach ($e in $selected) {
        $target = if ($e.repo) { "$($e.repo):$($e.id) " } else { '' }
        $dStr = if ($null -ne $e.d) { ConvertTo-Json -InputObject $e.d -Compress } else { '{}' }
        '{0}  {1,-15}  wr={2}  {3}{4}' -f $e.ts, $e.ev, $e.wr, $target, $dStr
    }
    return 0
}

# ---- analysis (S0016 R44-R48, METRICS.md): read-only views over runs.jsonl and the event files ----

function Format-PqShare($Stats) {
    if ($Stats.Contains('note')) { return "n=$($Stats.n) - $($Stats.note)" }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'n={0} moved {1}% ok {2}% minutes p50 {3} p90 {4}', [object[]]@($Stats.n, $Stats.movedShare, $Stats.okShare, $Stats.minutesP50, $Stats.minutesP90))
}

function Format-PqFinding($F) {
    $ev = if (@($F.evidence).Count -gt 0) { '  evidence: ' + (@($F.evidence) -join ' ') } else { '' }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} [{1}] -> {2}: {3} (value {4}, threshold {5}){6}', [object[]]@($F.fid, $F.severity, $F.target, $F.text, $F.value, $F.threshold, $ev))
}

function Invoke-PqReport {
    $d = if ($Days -gt 0) { $Days } else { 7 }
    # S0037: each registered repository's own R0 journal (runs-mono.jsonl), reported apart as outside pq.
    $sources = [Collections.Generic.List[object]]::new()
    $reg = Read-PqRegistryIfAny
    if ($null -ne $reg) {
        foreach ($repo in @($reg.repos)) {
            try { $sources.Add(@{ repo = [string]$repo.key; path = (Join-Path (Get-PqRepoPaths -RepoPath ([string]$repo.path)).RunsDir 'runs-mono.jsonl') }) }
            catch { $sources.Add(@{ repo = [string]$repo.key; why = $_.Exception.Message }) }
        }
    }
    $r = Get-PqReport -Root (Get-PqRoot) -Days $d -Standalone @($sources) -Thresholds (Get-PqValue (Get-PqValue $reg 'analysis') 'thresholds')
    $r.queueFlow = Get-PqPortfolioQueueFlow -Registry $reg -Days $d
    # S0135 (TASK-FLOW 0.36): closed without a build is counted from the ticket ledgers and the release ledgers.
    $r.closedUnbuilt = [ordered]@{}
    $closedUnbuiltWhy = ''
    if ($null -ne $reg) {
        try {
            $ledgerRows = Get-PqInboxRows $reg
            $r.closedUnbuilt = Get-PqClosedUnbuilt -Releases (Get-PqReleases $reg) -Tickets $ledgerRows.rows -Skipped $ledgerRows.skipped
        }
        catch { $closedUnbuiltWhy = $_.Exception.Message }
    }
    # CANONR-0679 (TASK-FLOW 0.79 item D): what has shipped, and why the new tickets exist.
    $shipWhy = ''
    if ($null -ne $reg) {
        try { $r.shipping = Get-PqShipFigures -Registry $reg -Runs @(Read-PqRuns -Root (Get-PqRoot) -Since $r.window.since) -Since $r.window.since }
        catch { $shipWhy = $_.Exception.Message }
    }
    if ($Json) { ConvertTo-Json -InputObject $r -Depth 12; return 0 }
    "pq report - last $($r.window.days) day(s), since $($r.window.since)"
    $h = $r.headline
    if ($h.n -eq 0) { 'no passes in the window' }
    else { "passes $($h.n)  moved $($h.moved) ($($h.movedShare)%)  ok $($h.ok) ($($h.okShare)%)  wall $($h.hours) h  minutes p50 $($h.minutesP50) p90 $($h.minutesP90)" }
    if ($r.outcomes.Count -gt 0) { 'outcomes: ' + (@($r.outcomes.Keys | ForEach-Object { "$_ $($r.outcomes[$_])" }) -join ', ') }
    if ($r.statuses.ended.Count -gt 0) {
        'ended in: ' + (@($r.statuses.ended.Keys | ForEach-Object { "$_ $($r.statuses.ended[$_])" }) -join ', ')
        foreach ($agent in $r.statuses.byAgent.Keys) {
            $counts = $r.statuses.byAgent[$agent]
            "  ${agent}: " + (@($counts.Keys | ForEach-Object { "$_ $($counts[$_])" }) -join ', ')
        }
    }
    'entered / left:'
    foreach ($status in $r.statuses.gates.Keys) {
        $counts = $r.statuses.gates[$status]
        $byActor = Get-PqValue $counts 'byActor' $null
        $actorSuffix = ''
        if ($null -ne $byActor -and $byActor.Count -gt 0) {
            $parts = @($byActor.Keys | Sort-Object | ForEach-Object { "$_ $($byActor[$_].entered)/$($byActor[$_].left)" })
            $actorSuffix = "  ($($parts -join ', '))"
        }
        "  ${status}: $($counts.entered) / $($counts.left)$actorSuffix"
    }
    if ($closedUnbuiltWhy) { "closed without a build: not available ($closedUnbuiltWhy)" }
    elseif ($r.closedUnbuilt.Count -gt 0) {
        'closed without a build (tickets at Implemented whose ledger row was written at or after the last build in the release ledger):'
        foreach ($k in $r.closedUnbuilt.Keys) {
            $b = $r.closedUnbuilt[$k]
            if ($b.available) { '  {0,-18} {1} of {2} at Implemented  (last build {3})' -f $k, $b.sinceBuild, $b.implemented, (Format-RlDay $b.lastBuiltAt) }
            else { '  {0,-18} not available ({1})' -f $k, $b.why }
        }
    }
    if ($shipWhy) { "shipping: not available ($shipWhy)" }
    elseif ($null -ne $reg) { Format-PqShipLines $r.shipping }
    $ut = $r.usage.total
    if ($ut.passes -gt 0) {
        # Nothing recorded and nothing priced print as unknown, never as a zero.
        $fmtUsage = { param($t)
            if ($t.withUsage -eq 0) { return "usage unknown (no usage recorded)" }
            $cost = if ($t.priced -gt 0) { [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'list-price estimate ${0:0.00} over {1} priced pass(es)', [object[]]@($t.costUsd, $t.priced)) } else { 'list-price estimate unknown' }
            [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'tokens in {0} out {1} cache read {2} write {3}  {4}; no usage {5}, incomplete {6}, unpriced {7}', [object[]]@($t.input, $t.output, $t.cacheRead, $t.cacheWrite, $cost, ($t.passes - $t.withUsage), $t.incomplete, $t.unpriced)) }
        'usage (an estimate at list price, not an invoice): ' + (& $fmtUsage $ut)
        foreach ($split in @(@('repository', $r.usage.byRepo), @('model', $r.usage.byModel), @('outcome', $r.usage.byOutcome))) {
            "  by $($split[0]):"
            foreach ($k in $split[1].Keys) { "    {0,-18} passes {1}  {2}" -f $k, $split[1][$k].passes, (& $fmtUsage $split[1][$k]) }
        }
    }
    $o = $r.outsidePq
    if ($o.headline.n -gt 0 -or @($o.unreadable).Count -gt 0) {
        "outside pq ($($o.source)): passes $($o.headline.n)  moved $($o.headline.moved)  ok $($o.headline.ok)"
        foreach ($k in $o.byRepo.Keys) { "  {0,-18} {1}" -f $k, (Format-PqShare $o.byRepo[$k]) }
        if ($o.statuses.ended.Count -gt 0) { '  ended in: ' + (@($o.statuses.ended.Keys | ForEach-Object { "$_ $($o.statuses.ended[$_])" }) -join ', ') }
        foreach ($u in @($o.unreadable)) { "  unreadable $($u.repo): $($u.why)" }
    }
    foreach ($field in @('agent', 'model', 'complexity', 'repo')) {
        $split = $r["by_$field"]
        if ($split.Count -eq 0) { continue }
        "by ${field}:"
        foreach ($k in $split.Keys) { "  {0,-18} {1}" -f $k, (Format-PqShare $split[$k]) }
    }
    $w = $r.waiting
    "waiting: $($w.waits) wait(s), $($w.pollChanges) change(s) seen, polls $($w.polls) (reranks $($w.reranks), skipped unchanged $($w.skippedUnchanged))"
    if ($r.occupied.Count -gt 0) { 'occupied by the owner: ' + (@($r.occupied.Keys | ForEach-Object { "$_ x$($r.occupied[$_])" }) -join ', ') }
    "resources: acquired $($r.resources.acquired), waited $($r.resources.waited), device-level tickets skipped $($r.resources.deviceSkipped)"
    if ($r.stops.Count -gt 0) { 'stops: ' + (@($r.stops.Keys | ForEach-Object { "$_ x$($r.stops[$_])" }) -join ', ') }
    "robot-filed tickets: $($r.intake.robotFiled) (capped $($r.intake.capped)) throttled $($r.intake.throttled), critical exempt $($r.intake.criticalExempt)"
    "queue flow (created vs finished, last $d day(s)):"
    $formatFlow = {
        param($name, $row)
        $rate = $row.netPerDay.ToString('+0.00;-0.00;0.00', [Globalization.CultureInfo]::InvariantCulture)
        '  {0,-16} created {1,5}  robot {2,5}  finished {3,5}  net {4,5:+0;-0;0}  net/day {5,7}  [{6}]' -f
            $name, $row.created, $row.robotCreated, $row.finished, $row.net, $rate, $row.state
    }
    foreach ($row in $r.queueFlow.projects) { & $formatFlow $row.repo $row }
    & $formatFlow 'total' $r.queueFlow.total
    foreach ($skip in $r.queueFlow.skipped) { "  $($skip.repo) skipped: $($skip.why)" }
    "limits: pass limits $($r.limits.passLimits), holds $($r.limits.holds), resumes $($r.limits.resumes), fallbacks $($r.limits.fallbacks)"
    "log: $($r.telemetry.events) events, $($r.telemetry.logErrors) log.error, $($r.telemetry.runErrors) run.error, $($r.telemetry.seqGaps) seq gap(s), $($r.telemetry.unparsable) unparsable"
    $ct = Get-PqValue $r 'commandTimings' $null
    if ($null -ne $ct -and [int](Get-PqValue $ct 'totalCalls' 0) -gt 0) {
        $slowest = @($ct.slowest)
        "ticket commands: $($ct.totalCalls) call(s), slowest $($slowest.Count):"
        foreach ($s in $slowest) {
            [string]::Format([Globalization.CultureInfo]::InvariantCulture, '  {0,-22} avg {1} ms  p90 {2} ms  (n={3}, total {4} s)', [object[]]@($s.cmd, $s.avgMs, $s.p90Ms, $s.count, $s.totalSec))
        }
    }
    if (@($r.findings).Count -eq 0) { 'findings: none' }
    else { 'findings:'; foreach ($f in $r.findings) { '  ' + (Format-PqFinding $f) } }
    return 0
}

function Invoke-PqProblems {
    $d = if ($Days -gt 0) { $Days } else { 7 }
    $w = Get-PqWindow $d
    $root = Get-PqRoot
    $runs = @(Read-PqRuns -Root $root -Since $w.since)
    $ev = Read-PqWindowEvents -Root $root -Since $w.since
    $f = @(Get-PqFindings -Runs $runs -Events @($ev.events) -Gaps $ev.gaps -Bad $ev.bad -Thresholds (Get-PqValue (Get-PqValue (Read-PqRegistryIfAny) 'analysis') 'thresholds'))
    # The phone inbox spool (S0046): an unprocessed packet past the threshold is a finding the engine cannot see
    # (the spool is not the ledger), printed the way S0025 surfaced the waiting statuses - only when the inbox
    # root exists, so a machine without the Drive channel reports nothing.
    $spool = $null
    try { $spool = Get-InboxSpoolAge -Root (Resolve-InboxSpoolRoot '') } catch { }
    $spoolLines = @(Format-InboxSpoolProblemLines -Spool $spool)
    if ($spool -and $spool.present) {
        try {
            $registryRead = Read-PqRegistry -Path (Get-PqPath -Kind registry)
            if ($registryRead.ok) {
                $knownKeys = @($registryRead.registry.repos | ForEach-Object { [string]$_.key })
                foreach ($packet in @(Get-InboxDonePackets -Root (Resolve-InboxSpoolRoot ''))) {
                    $unknown = @($packet.named | Where-Object { $knownKeys -notcontains $_ })
                    if ($unknown.Count -gt 0) {
                        $spoolLines += "phone inbox: packet $($packet.packetId) named unknown project(s) $($unknown -join ', '); filed $($packet.tickets -join ', ') for triage"
                    }
                }
            }
        }
        catch { $spoolLines += "phone inbox: could not inspect filed packets for unknown projects: $($_.Exception.Message)" }
    }
    # S0044: a whole-project hold row whose own reason says the project has no ticket queue, while it has one now -
    # the hold outlived its cause. Printed beside the findings like the spool lines; the file is not touched.
    try {
        $regHold = Read-PqRegistryIfAny
        if ($null -ne $regHold) {
            $qpHold = Get-PqQueuePath $regHold
            if (Test-SzaFileDoPath -Path $qpHold -PathType Leaf -DotNet) {
                foreach ($s in @(Get-PqStaleHoldLines -Queue (Read-PqQueueFile -Path $qpHold) -Registry $regHold)) {
                    $spoolLines += "stale hold: $($s.repo) (line $($s.line)) says '$($s.reason)' but $($s.queuePath) exists - pq release $($s.repo) if the hold has no other reason"
                }
            }
        }
    }
    catch { $spoolLines += "stale hold: could not inspect the hold rows: $($_.Exception.Message)" }
    if ($Json) {
        foreach ($l in $spoolLines) { [Console]::Error.WriteLine($l) }
        ConvertTo-Json -InputObject $f -Depth 8; return 0
    }
    if ($f.Count -eq 0) { foreach ($l in $spoolLines) { $l }; if ($spoolLines.Count -eq 0) { "no open findings in the last $d day(s) ($($runs.Count) passes, $(@($ev.events).Count) events)" }; return 0 }
    foreach ($x in $f) { Format-PqFinding $x }
    foreach ($l in $spoolLines) { $l }
    return 0
}

function Invoke-PqTrace {
    $t = ConvertTo-PqQueueTarget $Target
    if ($null -eq $t -or -not $t.id) { Write-PqError 'ArgumentMissing' 'trace needs <repo:id>'; return 2 }
    $events = @(Get-PqTrace -Root (Get-PqRoot) -Repo $t.repo -Id $t.id)
    if ($Json) { ConvertTo-Json -InputObject $events -Depth 12; return 0 }
    if ($events.Count -eq 0) { "no events for $($t.repo):$($t.id)"; return 0 }
    $lastPass = $null
    foreach ($e in $events) {
        if ($e.pass -and $e.pass -cne $lastPass) { "-- pass $($e.pass)$(if ($e.agent) { " ($($e.agent))" })"; $lastPass = $e.pass }
        $dStr = if ($null -ne $e.d) { ConvertTo-Json -InputObject $e.d -Compress } else { '{}' }
        '{0}  {1,-18} {2}' -f $e.ts, $e.ev, $dStr
    }
    return 0
}

function Invoke-PqExport {
    $d = if ($Days -gt 0) { $Days } else { 7 }
    $what = if ($What) { $What } else { 'runs' }
    $w = Get-PqWindow $d
    $root = Get-PqRoot
    if ($what -ceq 'events') {
        if ($Format -ceq 'csv') { Write-PqError 'ArgumentConflict' 'events are exported as jsonl only'; return 2 }
        foreach ($e in @((Read-PqWindowEvents -Root $root -Since $w.since).events)) { ConvertTo-Json -InputObject $e -Depth 12 -Compress }
        return 0
    }
    $runs = @(Read-PqRuns -Root $root -Since $w.since)
    if ($Format -ceq 'csv') { ConvertTo-PqRunCsv $runs }
    else { foreach ($r in $runs) { ConvertTo-Json -InputObject $r -Depth 6 -Compress } }
    return 0
}

function Invoke-PqReleases {
    $read = Get-PqRegistryOrFail
    if ($null -eq $read) { return 2 }
    $r = Get-PqReleases $read.registry
    if ($Repo) { $r.repos = [object[]]@($r.repos | Where-Object { $_.key -ceq $Repo }) }
    $probeFailed = 0
    if ($Probe) {
        # CANONR-0392: the sweep runs each repository's own probe first, then the table below is read again.
        $sweep = Invoke-PqReleasesProbe -Releases $r -DryRun:$DryRun
        $probeFailed = $sweep.failed
        $r = Get-PqReleases $read.registry
        if ($Repo) { $r.repos = [object[]]@($r.repos | Where-Object { $_.key -ceq $Repo }) }
        if ($Json) {
            ConvertTo-Json -InputObject ([ordered]@{ probe = [object[]]$sweep.results; dryRun = [bool]$DryRun; releases = $r }) -Depth 12
            return $(if ($probeFailed) { 1 } else { 0 })
        }
        $sweep.lines
    }
    elseif ($DryRun) { Write-PqError 'ArgumentConflict' '-DryRun belongs to pq releases -Probe'; return 2 }
    if ($Json) { ConvertTo-Json -InputObject $r -Depth 12; return 0 }
    $withLedger = 0
    foreach ($x in $r.repos) {
        if ($x.error) { '{0,-16} error: {1}' -f $x.key, $x.error; continue }
        if (-not $x.hasLedger) { '{0,-16} no ledger ({1})' -f $x.key, $x.dir; continue }
        $withLedger++
        $b = $x.lastBuild
        $bt = if ($null -ne $b) { "last build $(Get-RlProp $b 'package')/$(Get-RlProp $b 'flavor') $(Get-RlProp $b 'kind') $(Get-RlProp $b 'version') ($(Format-RlDay ([string](Get-RlProp $b 'builtAt'))))" } else { 'no build recorded' }
        '{0,-16} {1}' -f $x.key, $bt
        foreach ($c in @($x.channels)) {
            '  {0,-14} {1,-8} {2}' -f $c.key, $c.package, (Format-PqReleaseChannel $c)
            $sup = Format-PqReleaseSuperseded $c
            if ($sup) { '  {0,-14} {1,-8} {2}' -f '', '', $sup }
            foreach ($t in @($x.threads | Where-Object { $_.key -ceq $c.key -and $_.package -ceq $c.package })) {
                $line = Format-PqThreadLine $t
                if ($line) { '  {0,-14} {1,-8} {2}' -f '', '', $line }
            }
        }
        foreach ($u in @($x.unpublished)) { '  built, not published: {0}/{1} {2} ({3})' -f $u.package, $u.flavor, $u.version, (Format-RlDay $u.builtAt) }
        foreach ($w in @($x.warnings)) { '  warning: {0}' -f $w }
    }
    "pq releases: $withLedger of $(@($r.repos).Count) project(s) keep a release ledger"
    return $(if ($probeFailed) { 1 } else { 0 })
}

function Invoke-PqCompare {
    $d = if ($Days -gt 0) { $Days } else { 30 }
    $by = if ($By) { $By } else { 'canon' }
    if ($by -cnotin @('canon', 'plugin', 'registryHash', 'profileHash', 'agent', 'model', 'complexity', 'repo')) { Write-PqError 'ArgumentInvalid' "-By '$by' is not a run-row field to split on"; return 2 }
    $w = Get-PqWindow $d
    $runs = @(Read-PqRuns -Root (Get-PqRoot) -Since $w.since)
    $c = Compare-PqRuns -Runs $runs -By $by
    if ($Json) { ConvertTo-Json -InputObject $c -Depth 8; return 0 }
    "pq compare - $($runs.Count) passes in the last $d day(s), split by $by"
    foreach ($g in $c.groups) { '  {0,-24} n={1}  ok {2}%  moved {3}%  minutes p50 {4}' -f $g.value, $g.n, $g.okShare, $g.movedShare, $g.minutesP50 }
    if ($null -ne $c.from) { "verdict $($c.from) -> $($c.to): $($c.verdict)" } else { "verdict: $($c.verdict) (fewer than two values)" }
    return 0
}

function Invoke-PqCharts {
    $script = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\pq-usage-charts.py'))
    if (-not (Test-SzaFileDoPath -Path $script -PathType Leaf -DotNet)) {
        Write-PqError 'ChartsMissing' "chart generator not found at $script"
        return 2
    }
    $pyCmd = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $pyCmd) {
        Write-PqError 'ChartsMissing' 'python executable not found on PATH'
        return 2
    }
    $pyArgs = @($script, '--portfolio-root', (Get-PqRoot))
    if ($Days -gt 0) { $pyArgs += @('--days', [string]$Days) }
    if ($Since) { $pyArgs += @('--since', $Since) }
    if ($Out) { $pyArgs += @('--out', $Out) }
    if ($Rebuild) { $pyArgs += '--rebuild' }
    if ($Json) { $pyArgs += '--json' }
    if (-not $NoOpen -and -not $Json) { $pyArgs += '--open' }
    & $pyCmd.Source @pyArgs
    return $LASTEXITCODE
}

function Invoke-PqProjectStats {
    $script = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\project-stats.py'))
    if (-not (Test-SzaFileDoPath -Path $script -PathType Leaf -DotNet)) {
        Write-PqError 'ProjectStatsMissing' "statistics collector not found at $script"
        return 2
    }
    $pyCmd = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $pyCmd) {
        Write-PqError 'ProjectStatsMissing' 'python executable not found on PATH'
        return 2
    }
    $root = Get-PqRoot
    $pyArgs = @($script, '--portfolio-root', $root)
    if ($Json) { $pyArgs += '--json' }
    # The router reads the output as the exit code's companion, so the collector's lines are passed through.
    & $pyCmd.Source @pyArgs
    $code = $LASTEXITCODE
    if ($code -eq 0 -and -not $NoOpen -and -not $Json) { Start-Process -FilePath (Join-Path $root 'reports\project-stats.html') }
    return $code
}

# The replay of the route breaker (TASK-FLOW 0.75 section 51), read-only. A day with no time as -Until means its end.
function Invoke-PqBreaker {
    $from = [datetime]::MinValue
    $to = [datetime]::MaxValue
    if ($Since -and -not [datetime]::TryParse($Since, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$from)) { Write-PqError 'ArgumentInvalid' "-Since '$Since' is not a date"; return 2 }
    if ($Until) {
        if (-not [datetime]::TryParse($Until, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$to)) { Write-PqError 'ArgumentInvalid' "-Until '$Until' is not a date"; return 2 }
        if ($Until -notmatch ':') { $to = $to.AddDays(1).AddTicks(-1) }
    }
    $settings = Get-PqBreakerSettings (Read-PqRegistryIfAny)
    $r = Invoke-PqBreakerReplay -Rows (Read-PqBreakerRows (Get-PqRoot)) -Settings $settings -NoProbe:$NoProbe -From $from -To $to
    if ($Json) {
        ConvertTo-Json -InputObject ([ordered]@{ settings = $settings; probe = -not $NoProbe; trips = @($r.trips); heldPasses = $r.held; heldMinutes = $r.heldMinutes }) -Depth 6
        return 0
    }
    foreach ($t in @($r.trips)) { '{0:yyyy-MM-dd HH:mm}  {1} {2} - {3}' -f $t.at, $t.agent, $t.model, $t.why }
    "trips $(@($r.trips).Count), passes held back $($r.held) ($($r.heldMinutes) minutes)"
    return 0
}

# ---- router ----

# Every verb of the INDEX code map; $null marks a verb whose handler a later phase adds.
$verbs = [ordered]@{
    start = { Invoke-PqStart }; stop = { Invoke-PqStop }; status = { Invoke-PqStatus }; inbox = { Invoke-PqInbox }; log = { Invoke-PqLog }
    watch = $null; tail = { Invoke-PqTail }; message = { Invoke-PqMessage }; page = $null; pause = { Invoke-PqPause }; resume = { Invoke-PqResume }
    hold = { Invoke-PqQueueWriter 'hold' }; release = { Invoke-PqQueueWriter 'release' }; pin = { Invoke-PqQueueWriter 'pin' }; unpin = { Invoke-PqQueueWriter 'unpin' }; move = { Invoke-PqMove }
    rank = { Invoke-PqRank }; arrange = { Invoke-PqArrange }; order = { Invoke-PqOrder }; finish = { Invoke-PqFinish }; agents = { Invoke-PqAgents }; reserve = { Invoke-PqReserve }; 'cross-audit' = { Invoke-PqCrossAudit }
    queue = { Invoke-PqQueue }; sync = { Invoke-PqSync }; tickets = { Invoke-PqTickets }; register = { Invoke-PqRegister }; list = { Invoke-PqList }; 'dry-run' = { Invoke-PqDryRun }
    report = { Invoke-PqReport }; charts = { Invoke-PqCharts }; 'project-stats' = { Invoke-PqProjectStats }; trace = { Invoke-PqTrace }; problems = { Invoke-PqProblems }; export = { Invoke-PqExport }; compare = { Invoke-PqCompare }; breaker = { Invoke-PqBreaker }; analyze = $null; improve = $null
    doctor = { . (Join-Path $lib 'doctor.ps1'); $ec = 0; Invoke-PqDoctor -All:$All -ExitCode ([ref]$ec); $script:PqDoctorExitCode = $ec }; releases = { Invoke-PqReleases }
    brief = { . (Join-Path $lib 'brief.ps1'); Invoke-PqBrief }
}

if ($Help -or -not $Verb) {
    # ABOUT-PAGE rule 2: the running version from the tree's own version file; a tree without one prints none.
    $versionFile = Join-Path $PSScriptRoot '..' '..' '..' 'CANON_VERSION'
    if (Test-SzaFileDoPath -Path $versionFile -PathType Leaf) { "pq $((Get-SzaFileDoText -Path $versionFile).Trim())" }
    Get-Help $PSCommandPath -Detailed | Out-String
    if (-not $Help) { exit 2 }
    exit 0
}
if (-not $verbs.Contains($Verb)) {
    [Console]::Error.WriteLine("pq: unknown verb '$Verb'. Verbs: $(@($verbs.Keys) -join ' ')")
    exit 2
}
$handler = $verbs[$Verb]
if ($null -eq $handler) {
    [Console]::Error.WriteLine("pq: verb '$Verb' is not available in this build")
    exit 2
}
$script:PqBound = @($PSBoundParameters.Keys)
$code = 2
try {
    # TASK-FLOW 0.88 section 63: a consistency-sensitive verb drains pending dirty markers first (< 1 ms when clean).
    if ($Verb -cin @('sync', 'arrange', 'pin', 'unpin', 'hold', 'release', 'queue', 'status', 'next', 'dry-run', 'start')) {
        Invoke-SzaDirtyAutoFlush
    }
    if ($Verb -ceq 'doctor') {
        $script:PqDoctorExitCode = 0
        & $handler
        $code = $script:PqDoctorExitCode
    }
    else {
        $output = @(& $handler)
        $code = $output[-1]
        if ($output.Count -gt 1) { $output[0..($output.Count - 2)] }
    }
}
catch {
    $m = $_.Exception.Message
    $name = if ($m -match '^([A-Za-z]+): ') { $Matches[1] } else { 'Failed' }
    Write-PqError $name $m
    $code = 2
}
finally {
    try { foreach ($h in @($script:PqLogs.Values)) { $null = Close-PqLog -Log $h } } catch { }
}
exit ([int]$code)
