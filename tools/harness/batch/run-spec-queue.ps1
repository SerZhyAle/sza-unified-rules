<#
.SYNOPSIS
    Drive the release queue one ticket at a time, each in its own fresh Claude Code process.

.DESCRIPTION
    The cheap alternative to /spec-do and /spec-next. Those keep one conversation alive across every
    ticket, so the context only grows and each later ticket is billed against everything the session
    already carries. This script spends one OS process per ticket instead: the child starts with an
    empty context, runs /spec-all for exactly one id, and exits. The process boundary IS the /clear,
    and unlike a /clear nobody can forget to run it.

    Order comes from the same authority the pipeline uses - scripts/spec_catalog/spec-next-preflight.ps1,
    which ranks by PLAN/RELEASE_QUEUE.md (release package ascending, then the owner's line order) and
    applies eligibility, the skip cache and sibling leases. This script never re-derives an order of
    its own; it asks for the next ticket, runs it, and asks again.

    How a run ends does not matter. Verified, still blocked, a hard stop, a timeout, a crashed child -
    each is recorded and the loop moves to the next ticket. A ticket that comes back with the status it
    started with has no autonomous next step left, so it is dropped for the rest of the run rather than
    re-picked forever.

    Two or three instances may run side by side against one working tree, and that is the intended
    way to use it. Each one ranks, takes a ticket and works it alone:

      - The ranking already skips a ticket a live sibling holds, because spec-next-preflight.ps1
        reads the lease store.
      - The pick and the reservation are one step. The session id the next child will run under is
        chosen BEFORE the pick, and the queue ranking runs as spec-next-preflight.ps1 -Claim -ClaimAs
        <that id>: the walk claims each candidate atomically and walks past one a sibling claimed a
        moment earlier, so two instances ranking on the same instant come back with two different
        tickets and the loser never journals the contested one. An explicit or relaunched id is
        claimed the same way before the launch, and a lost claim there is journalled
        claim-lost-before-launch with no child spent. The child is launched with
        <envPrefix>_AGENT_ID set to that id, so its own /spec-all claim answers 'already-mine'.
        Measured 2026-10-18 before this: six pairs of instances started one ticket within a minute
        in fourteen days, every loser journalled as no-progress-or-claim-lost or
        claim-lost-before-launch - outcomes that also count toward the ticket's idle hold.
      - When the runner cannot name the child's session (the template resumes one, or the CLI does
        not list --session-id), or the claim errored rather than lost, the older checks below still
        guard the window. Before the launch, the lease store is re-read: a ticket a sibling now holds
        is journalled claim-lost-before-launch and the loop moves on. After the launch, the child is
        watched for -ClaimGraceSeconds: a lease whose claimedAt predates the child's own start time
        was written by a sibling, so the child is killed with its process tree and the run is
        journalled claim-lost.
      - Until 2026-09-05 this paragraph put the window at seconds and its cost at one CLI startup,
        and nothing enforced either number. Measured that day: instances a and b took S2578 thirty
        seconds apart, the loser ran 16 minutes of Opus, and its journal row claimed the winner's
        Draft -> Approved transition as its own. The two checks above are what the sentence now
        describes.
      - -StartDelaySeconds staggers instances launched from the same keystroke so they do not rank
        on the same instant.
      - Everything heavier is already serialised by the repository's own locks: gradle waits on
        temp/BUILD.LOCK, a multi-file source edit waits on temp/CODE.LOCK.

    Give each instance its own -Instance name so the journal and the per-ticket logs do not collide.

    What each instance LAUNCHES is the profile's, per instance (S2698). runner.instances maps an
    -Instance name onto a record whose `command`, `argsTemplate`, `headlessMatch`, `promptTemplate`,
    `complexityModels` and `effortByModel` each fall back to the shared runner.<field> beside it
    (HARNESS-PROFILE rules 8 and 9), so a project declaring no map launches exactly what it
    launched before. The template's substitutions are {prompt}, {permissionMode}, {model} and
    {effort}, and an element carrying {model} or {effort} is dropped with the flag before it when
    there is no value for it. -AgentJson, the portfolio's agent record for one pass (TASK-FLOW
    rule 42), takes precedence over both levels and is never written to the profile. That
    is what lets one instance of three run a different agent or a different model while the other
    two are untouched - the comparison then needs no new journal field, since the run journal is
    already per instance and already records the model.

    Model: chosen per ticket, from the ticket's own shape, by -ModelPolicy tiered (the default). The
    saving in this script comes from the process boundary, not from a weak model, so the strong tier
    is the default and the cheap tiers have to be earned:

      - Opus   - anything that still needs a decision: Draft, Approved, Tactical, In Progress,
                 Partial, Broken, BlockQuestions, or a spec at tier 4 and above. Designing,
                 planning and writing Kotlin against this architecture is where a weak model
                 produces work that has to be redone, which costs more than it saved, and a
                 BlockQuestions run's whole product is the questions it puts to the owner.
      - Sonnet - the code-complete states, Implemented and BlockNeedUserTest, where the run audits
                 a spec against code the tree already carries and the only thing outstanding is a
                 human on a device; and tier 1-3 tickets, the band below the strong tier's own
                 floor. Status is read before tier: a status names what work is left, a tier only
                 names how big it is.
      - Haiku  - never chosen by status or tier. It is a lookup tier, and a full /spec-all run has
                 to hold a spec, a tactical plan, gate verdicts and a build log at once. A whole
                 ticket reaches it only under -ModelPolicy shape and only when its own spec declares
                 `**Complexity:** light` (below): the declaration is what earns it, and the first
                 pass's research is where a wrong declaration gets corrected. Inside a session it
                 also belongs on the search and doc subagents (CLAUDE.md Rule 31), which is a
                 property of those agent definitions, not of this script.

    -ModelPolicy shape is the same split re-cut by the SHAPE of the work rather than by the status,
    because for a ticket the queue actually offers, the status does not vary. PLAN/RELEASE_QUEUE.md
    holds everything below Implemented and runner.decisionStatuses lists exactly those, so the first
    test above answers "strong" for every queue ticket and the tier test is never reached; the cheap
    statuses describe RELEASE_READY.md, the file the runner does not take work from. Under shape the
    order is

      1. a status in runner.alwaysStrongStatuses  -> strong (BlockQuestions, whose whole product is
         a set of questions put to the owner),
      2. a `**Complexity:**` line in the spec     -> complexityModels[level], the instance's own map or
         else runner.complexityModels - light, medium
         and hard name haiku, sonnet and opus. In a runner.cheapStatuses state the run audits code
         the tree already carries, so the answer never rises above the cheap model there,
      3. a status in runner.cheapStatuses         -> cheap,
      4. anything else                            -> -DefaultModel (sonnet since S0041).

    Step 4 is the owner's decision of 2026-11-11 (S0041), and it replaced what sat there until then -
    the two tier tests (strongTierMin, shapeCheapTierMax) and, past them, the fall-through into the
    tiered order whose decision-status test answered strong: measured over 2026-10-28..11-10, 126 of
    201 opus passes ran on tickets that had declared no level, half the robot's Claude spend routed by
    an author's omission. An ungraded ticket now launches the default model, whose first act (the
    lifecycle skill's stage 0, and the request the runner appends to a Claude child's system prompt)
    is to research and write the `**Complexity:**` line; the NEXT launch of
    the ticket obeys the level it wrote, because the line is re-read at every launch and never cached.
    The tier tests went with the fall-through for the reason the blank-tier floor below the tiered
    order had already stated: a tier is a roadmap label, and routing by an unstated complexity is
    routing by omission. Step 3 stays ahead of step 4 so the code-complete states keep the cheap model
    whatever a -CheapModel override names, and step 1 stays ahead of everything because a
    BlockQuestions run's questions are put to a human, which a cheaper model does not make cheaper.

    The complexity line is read from the spec's own header at every launch, never cached. That is
    the whole revision mechanism: a pass that disagrees with the level after its research rewrites
    the line, and the NEXT launch of the ticket obeys it. The running child is never re-modelled.

    Pass -ModelPolicy fixed with -Model <name> to override the whole run.

    A usage limit is not a failure of the ticket (S4265). Every child is launched with a
    --session-id the runner chose (when the CLI's --help lists the flag), so after it exits - or is
    killed on its timeout - the runner reads that session's transcript: when the LAST assistant
    record is the CLI's synthetic limit record, the run is journalled `limit-hit` ahead of
    `child-failed`; without a transcript only the last 40 lines of the -Quiet log of a child that exited
    non-zero are matched, and a pass that moved the ticket is never `limit-hit` (TASK-FLOW 0.50). Such a
    run is neutral to its ticket: the ticket is not dropped for the rest of the
    run, and the idle series steps over the row, neither growing nor ending. The limit is written to
    one shared file, <runs dir>/limit-hold.json, holding the reset time and only ever raising it.
    Before EVERY launch - a restarted runner's first one included - the runner reads it and, while it
    is in force, launches nothing: it sleeps in short slices, re-reading the stop files and the hold
    on each, and resumes the same ticket afterwards. runner.limitResumeMarginSeconds is the margin past
    the reset time; a limit that reported no reset time is waited out in runner.limitPollMinutes
    steps, after which one child is launched as the probe. There is no cap on the wait and no new
    exit code: a runner that sleeps and resumes exits as it always did.

    -ExitOnLimit is the one exception, for a dispatcher that has another provider to give the ticket to: the
    limit is written to the hold as above, then the run ends (exit 0 after a launch that hit the limit; exit 5
    when the hold was already in force and nothing launched). A pass of another provider (-AgentJson with a
    name other than claude) reads and writes <runs dir>/limit-hold.<name>.json, so one provider's wall never
    holds another's pass, and it recognises its limit by the record's limitDetector.pattern in the last 40
    lines of the -Quiet log.

    Stopping: `.\a.ps1 rs`, or this script with -Stop, writes temp/STOP-SPEC-QUEUE and every instance
    finishes the ticket it is on, then stops cleanly; -Stop -Instance b stops one instance only, and
    -Stop -Kill also terminates the headless children instead of letting them finish. The flag outlives
    the run it stopped, so the next start decides what it is by time (S4464): no newer than the end of
    the last recorded run (<runs dir>/last-run-end.json, else the newest runs-*.jsonl) it is a leftover
    and is cleared; newer, it was set after that run - by the owner, or by a release freeze - and the
    start exits 3 naming it and starts nothing, until the file is deleted. Ctrl+C stops
    it immediately and leaves the child's own work durable - every /spec-all writes its status and
    dev-log rows as it goes.

    Exit codes: 0 = the loop ran to a normal end (queue exhausted, -MaxTickets reached, or the stop file
                    appeared),
                2 = invalid invocation - the Claude CLI or the preflight script could not be found or
                    could not be parsed,
                3 = nothing ran - either nothing was eligible at the very first ranking, or a stop
                    is still draining (children from a previous run are alive and the shared stop
                    flag is set), or the shared stop flag was set after the last recorded run ended
                    (S4464: the owner's stop, or a release freeze's, which a start does not cancel),
                    which is a "not now", not a failure.

.EXAMPLE
    pwsh -NoProfile -File scripts/utils/run-spec-queue.ps1
    Work the queue from the top until it is exhausted.

.EXAMPLE
    pwsh -NoProfile -File scripts/utils/run-spec-queue.ps1 -MaxTickets 5 -TimeoutMinutes 45
    Five tickets, forty-five minutes each at most.

.EXAMPLE
    pwsh -NoProfile -File scripts/utils/run-spec-queue.ps1 -Ids "S2014,S2018" -DryRun
    Show what would run for two named tickets, without launching anything.
#>
[CmdletBinding()]
param(
    # Explicit ticket list, comma-separated, run in the order given. Omit to take them from the queue.
    [string] $Ids = '',

    # Stop after this many finished picks - a ticket that moved and is offered again counts each time
    # (TASK-FLOW rule 24). 0 means "until the queue is exhausted".
    [int] $MaxTickets = 0,

    # Hard ceiling per ticket. The child is killed with its whole process tree when it overruns.
    [double] $TimeoutMinutes = 90,

    # S0031: How long a child may continue running after having advanced its ticket status to Block*,
    # Implemented or Verified, before the runner terminates the process tree (preventing worker hangs).
    [double] $StatusGraceMinutes = 5.0,

    # CANONR-0456 (TASK-FLOW 0.67): How long a redirected child may stay quiet (zero stdout, non-marker stderr,
    # and session transcript growth) after stderr prints `root agent idle; waiting for <N> background task`
    # before the runner kills the process tree early as `idle-stall`. <= 0 disables.
    [double] $IdleStallGraceMinutes = 8.0,

    # S0031: Hard ceiling for deadline extensions when child transcript activity is detected.
    [int] $MaxTimeoutMinutes = 150,

    # How the child's model is chosen. 'tiered' reads it off the ticket (see the description);
    # 'fixed' uses -Model for every ticket; 'default' passes nothing and lets the CLI decide.
    [ValidateSet('tiered', 'shape', 'fixed', 'default')]
    [string] $ModelPolicy = 'tiered',

    # The model used when -ModelPolicy is 'fixed'.
    [string] $Model = 'opus',

    # Overrides for the tiered policy, so the split can be retuned without editing the script.
    [string] $StrongModel = 'opus',
    [string] $CheapModel = 'sonnet',

    # The model an ungraded ticket launches under -ModelPolicy shape: the owner's 2026-11-11 decision
    # (S0041) is sonnet, and the pass's first act is to write the Complexity line, so the NEXT launch
    # of the ticket routes by what it declared instead of by the omission.
    [string] $DefaultModel = 'sonnet',

    # Name for this instance when several run in parallel. Keeps journals and per-ticket logs apart.
    [string] $Instance = 'a',

    # Random stagger before the first ranking, so instances launched together do not rank in lockstep.
    [int] $StartDelaySeconds = 0,

    # How long to watch a freshly started child for its lease claim before letting it run unwatched.
    # A lease that appears in this window carrying a claimedAt EARLIER than the child's start time was
    # written by a sibling, so the child lost the race and is killed. Long enough to cover a cold CLI
    # start plus /spec-all stage 0a; 0 disables the watch entirely.
    [int] $ClaimGraceSeconds = 180,

    # The command each child runs. {id} is replaced with the ticket id. Empty = the profile's
    # promptTemplate: this instance's own, else runner.promptTemplate (HARNESS-PROFILE rule 9).
    [string] $PromptTemplate = '',

    # S0140: the parallel axis of the pass, set by the dispatcher from the agent's route. 'ultracode' puts the
    # workflow opt-in at the head of a Claude child's appended system prompt (--append-system-prompt, proven headless
    # 2026-11-18; a template's own text stays after it) and keeps Workflow out of the S0041 trial's disallowed tools;
    # the prompt itself is untouched, so a slash argument stays a ticket id. Empty = no parallel axis, the pass is
    # what it always was. A non-Claude child ignores it.
    [ValidateSet('', 'ultracode')]
    [string] $Parallel = '',

    # Permission mode for the child session.
    [ValidateSet('acceptEdits', 'auto', 'bypassPermissions', 'manual', 'dontAsk', 'plan')]
    [string] $PermissionMode = 'bypassPermissions',

    # Send the child's output to a per-ticket log file instead of this console. The file is written
    # when the ticket ENDS, not as it runs: the streams are drained into memory so a full pipe can
    # never block the child. For live output, run without -Quiet - it goes straight to this console.
    [switch] $Quiet,

    # Print the plan and exit without launching anything.
    [switch] $DryRun,

    # Ask the running instances to stop after the ticket each is on, then exit. With -Instance it
    # stops that one instance; without it, all of them.
    [switch] $Stop,

    # With -Stop: also kill the running children instead of letting them finish the current ticket.
    # The work already written to disk stays - every /spec-all records status and dev-log rows as it
    # goes - but the ticket in flight is left mid-run and its lease is dropped.
    [switch] $Kill,

    # Skip the skip-cache reset this run normally does at start. The cache accumulates skip verdicts
    # (owner-gate, drift, and transient ones like a held code lock or a dirty tree) from every prior
    # /spec-all child, phone and wear instances alike, and honours the transient reasons unchecked
    # until their TTL - so a lock released or a tree cleaned an hour ago still hides that ticket from
    # today's ranking. Resetting at each run start makes every ticket answer for itself again; anything
    # still genuinely blocked gets re-cached within seconds by the first live preview that finds it.
    [switch] $KeepSkipCache,

    [string] $RepoRoot = '',

    # The portfolio's agent record (TASK-FLOW rule 42) as compact JSON, for one pass. Its command,
    # argsTemplate, headlessMatch and effort take precedence over runner.instances.<instance> and
    # runner.*; the model comes in through -ModelPolicy fixed -Model. Empty = the profile, as before.
    [string] $AgentJson = '',

    # The portfolio dispatcher's mode: a usage limit ends this run instead of being waited out here, so the
    # dispatcher can give the ticket to the next provider of its order. The hold is still written (the limit is
    # real); a run that finds one in force before its first launch exits 5 and launches nothing.
    [switch] $ExitOnLimit,

    # CANONR-1151: suppress repeated configuration banners, summary tables and WindowTitle writes when hosted
    # inside a pq worker window (also enabled by SZA_PQ_COMPACT=1; disabled by SZA_PQ_VERBOSE=1 or -DryRun).
    [switch] $Compact,

    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\_profile.ps1')
. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}
. (Join-Path $PSScriptRoot '_idle-runs.ps1')
. (Join-Path $PSScriptRoot '_limit-hold.ps1')
. (Join-Path $PSScriptRoot '_pass-usage.ps1')
. (Join-Path $PSScriptRoot '_pass-bookkeeping.ps1')
. (Join-Path $PSScriptRoot '_pass-processes.ps1')
. (Join-Path $PSScriptRoot '_long-run-allowance.ps1')
. (Join-Path $PSScriptRoot '_session-host-pass.ps1')
. (Join-Path $PSScriptRoot '..\portfolio\lib\safety-net.ps1')
. (Join-Path $PSScriptRoot '_context-handoff.ps1')
. (Join-Path $PSScriptRoot '_idle-stall.ps1')
. (Join-Path $PSScriptRoot '_instance-settings.ps1')
. (Join-Path $PSScriptRoot '_lean-plugins.ps1')
. (Join-Path $PSScriptRoot '_trial-mcp.ps1')
. (Join-Path $PSScriptRoot '_domain-drift.ps1')
. (Join-Path $PSScriptRoot '..\spec_catalog\lib\complexity-grade.ps1')
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-SzaProjectRoot }
# The portfolio dispatcher sets this in the pass's environment rather than passing the switch, so a runner stand-in
# with a fixed parameter list keeps working.
if ($env:SZA_PQ_EXIT_ON_LIMIT -ceq '1') { $ExitOnLimit = $true }
# S0041's context trial, off by default: a reversible switch the night trial sets in the environment
# the runner itself runs in - never a repository's settings, which the owner's interactive sessions
# share. On it, a Claude child whose CLI names the flags launches with --strict-mcp-config (plus the
# repository's own .mcp.json, so an Android override survives, and `filedo mcp` when `filedo` is on
# PATH, CANONR-0762), --disallowedTools for the three tools whose instructions bloat every session
# start, and FORCE_PROMPT_CACHING_5M=1 in the child's environment alone. Off, or a CLI that names
# none of them, no trial controls are added.
$trialContext = ($env:SZA_PQ_TRIAL_CONTEXT -ceq '1')
# CANONR-0536's lean plugin set, off by default and independent of the trial above: the same kind of switch, set in
# the environment the runner itself runs in. On it, a child started through the Claude Code CLI launches with a
# settings overlay (--settings <file>, written beside its run log) that turns off every installed plugin but the
# canon's, the account's synced skills and the chart skill - the owner's own sessions never read the overlay.
$leanPlugins = ($env:SZA_PQ_LEAN_PLUGINS -ceq '1')
# CANONR-0623 (TASK-FLOW 0.74 section 50 items D-E): read-only independent cross-model audit pass mode, off by default.
$crossAudit = ($env:SZA_PQ_CROSS_AUDIT -ceq '1')
$crossAuditImplAgent = if ($crossAudit -and -not [string]::IsNullOrWhiteSpace($env:SZA_PQ_IMPL_AGENT)) { $env:SZA_PQ_IMPL_AGENT.Trim() } else { '' }
$crossAuditImplModel = if ($crossAudit -and -not [string]::IsNullOrWhiteSpace($env:SZA_PQ_IMPL_MODEL)) { $env:SZA_PQ_IMPL_MODEL.Trim() } else { '' }
$crossAuditTrigger = if ($crossAudit -and -not [string]::IsNullOrWhiteSpace($env:SZA_PQ_CROSS_AUDIT_TRIGGER)) { $env:SZA_PQ_CROSS_AUDIT_TRIGGER.Trim() } else { '' }
$parsedCrossAuditBounce = 0
$crossAuditBounce = if ($crossAudit -and $env:SZA_PQ_CROSS_AUDIT_BOUNCE -and [int]::TryParse($env:SZA_PQ_CROSS_AUDIT_BOUNCE, [ref]$parsedCrossAuditBounce) -and $parsedCrossAuditBounce -ge 0) {
    $parsedCrossAuditBounce
} else { 0 }

if ($Help) {
    Show-SzaHelp $PSCommandPath
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'
Set-Location $RepoRoot

# ---------------------------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------------------------

function Get-InstanceSetting {
    <#
        One field of the child invocation, resolved instance first (S2698). The chain is
        runner.instances.<instance>.<field> -> runner.<field>, and the profile's own defaults sit
        under the second of those - so a project that declares no instances map gets exactly what
        it got before this existed, and an instance absent from a non-empty map does too. The pass's
        agent record, when the portfolio handed one in, outranks both. The chain itself lives in
        _instance-settings.ps1 (HARNESS-PROFILE rules 8 and 9), where a test can call it.
    #>
    param([Parameter(Mandatory)][string] $Field)

    return (Get-SzaInstanceSetting -Field $Field -Instance $Instance -Record $script:AgentRecord)
}

function Expand-ChildArgs {
    <#
        The child's argument vector, from the instance's template (S2698). Substitutions are
        {prompt}, {permissionMode}, {model} and {effort}, applied per element and BEFORE
        ArgumentList, so escaping stays .NET's job - the property that stopped three tickets being
        lost to Start-Process's unquoted join. {harnessRoot} is this harness's own folder (tools/harness),
        for a record that launches a script shipped beside the runner and must survive a plugin update.
    #>
    param(
        [string[]] $Template,
        [string] $Prompt,
        [string] $Mode,
        [string] $Model,
        [string] $Effort
    )

    $out = @()
    foreach ($element in $Template) {
        $text = [string]$element
        if (($text -match '\{model\}' -and [string]::IsNullOrWhiteSpace($Model)) -or
            ($text -match '\{effort\}' -and [string]::IsNullOrWhiteSpace($Effort))) {
            # No model chosen: the placeholder's element goes, and so does the flag in front of it.
            # Passing it through as an empty string is NOT the same thing - ArgumentList hands the
            # child a real empty argument, so `--model ""` would reach a CLI that today sees no
            # --model at all, which is exactly what -ModelPolicy default asks for.
            if ($out.Count -gt 0 -and ([string]$out[-1]).StartsWith('-')) {
                $out = @($out | Select-Object -First ($out.Count - 1))
            }
            continue
        }
        # {harnessRoot} first, so a prompt that happens to contain the word is never rewritten.
        $out += $text.Replace('{harnessRoot}', (Split-Path -Parent $PSScriptRoot)).Replace('{prompt}', $Prompt).Replace('{permissionMode}', $Mode).Replace('{model}', $Model).Replace('{effort}', $Effort)
    }
    # A bare return, not `, $out`: the comma hands the caller a one-element wrapper AROUND the
    # vector, so `@(Expand-ChildArgs ..)` would be one argument holding an array and every child
    # would launch with a single stringified Object[]. Every call site already wraps in @().
    return $out
}

function Resolve-ChildEffort {
    <#
        The reasoning effort one child launches with (S0041, HARNESS-PROFILE rule 12). The pass's
        agent record names its own effort first (rule 42 - every non-Claude record carries one); a
        Claude pass, whose record is absent, takes the model it was given to runner.effortByModel,
        resolved instance first by the same chain Get-InstanceSetting reads. A model the map does
        not name launches with no effort: the template drops the flag and the CLI's own default
        stands, which is exactly what every launch did before the map existed.
    #>
    param([string] $RecordEffort, [string] $Model)
    if (-not [string]::IsNullOrWhiteSpace($RecordEffort)) { return $RecordEffort }
    if ([string]::IsNullOrWhiteSpace($Model)) { return '' }
    try {
        $map = Get-InstanceSetting -Field 'effortByModel'
        if (Test-SzaHasProperty -Object $map -Name $Model) { return [string]$map.$Model }
    } catch {
        # An unreadable map is an absence, not a failure: launch without the flag.
        return ''
    }
    return ''
}

$script:ChildTakesSessionIdAnswer = $null
$script:ChildHelpText = $null

function Get-ChildHelpText {
    <#
        The resolved CLI's own --help text, asked once per process and remembered (S4265). Two
        questions are read from it - whether the CLI lists --session-id, and (S0041) whether it
        lists the trial flags - and they must come from the same fetch, because a CLI that answers
        --help by starting something interactive must not be started twice.
    #>
    if ($null -ne $script:ChildHelpText) { return $script:ChildHelpText }

    $help = ''
    try {
        $probe = [System.Diagnostics.ProcessStartInfo]::new()
        $probe.FileName = $claude
        $probe.ArgumentList.Add('--help')
        $probe.RedirectStandardInput = $true
        $probe.RedirectStandardOutput = $true
        $probe.RedirectStandardError = $true
        $probe.UseShellExecute = $false
        $helpProc = [System.Diagnostics.Process]::Start($probe)
        $helpProc.StandardInput.Close()
        $helpOut = $helpProc.StandardOutput.ReadToEndAsync()
        $helpErr = $helpProc.StandardError.ReadToEndAsync()
        if ($helpProc.WaitForExit(20000)) {
            $help = [string]$helpOut.Result + [string]$helpErr.Result
        } else {
            $helpName = ''; try { $helpName = "$($helpProc.ProcessName).exe" } catch { }
            Stop-ProcessTree -ProcessId $helpProc.Id -Name $helpName
        }
    } catch {
        $help = ''
    }

    $script:ChildHelpText = $help
    return $script:ChildHelpText
}

# S0140: the system-prompt text that opts a headless pass into a workflow. The keyword is the opt-in the Workflow
# tool names; the cap keeps the run inside the session's medium size guideline.
function Get-ParallelOptIn([string]$Axis) {
    return "$Axis - the owner enabled multi-agent orchestration for this ticket (its spec carries the Parallel flag): " +
        'use the Workflow tool for the independent parts the plan names, keep it under 10 agents, pin an explicit light or mid model on every workflow agent for bounded slices (never leave an agent unpinned to inherit the session model), keep each slice narrow enough to finish without compaction, and do the dependent work yourself.'
}

function Add-ChildSystemPrompt {
    <#
        The child's arguments with -Lead before and -Tail after the system prompt they append. A template that already
        carries --append-system-prompt keeps its own text between them: the flag is never given twice and nothing is
        dropped. Joined by spaces, because a .cmd launcher cuts an argument at a newline.
    #>
    param([string[]] $ChildArgs, [string] $Lead = '', [string] $Tail = '')
    if (-not $Lead -and -not $Tail) { return [string[]]$ChildArgs }
    $flag = '--append-system-prompt'
    $out = [System.Collections.Generic.List[string]]::new([string[]]$ChildArgs)
    for ($i = 0; $i -lt $out.Count; $i++) {
        if ($out[$i] -ceq $flag -and $i + 1 -lt $out.Count) {
            $out[$i + 1] = @($Lead, $out[$i + 1], $Tail).Where({ $_ }) -join ' '
            return [string[]]$out
        }
        if ($out[$i].StartsWith("$flag=", [StringComparison]::Ordinal)) {
            $out[$i] = "$flag=" + (@($Lead, $out[$i].Substring($flag.Length + 1), $Tail).Where({ $_ }) -join ' ')
            return [string[]]$out
        }
    }
    $out.AddRange([string[]]@($flag, (@($Lead, $Tail).Where({ $_ }) -join ' ')))
    return [string[]]$out
}

function Test-ChildHelpLists {
    <#
        Whether the resolved CLI's --help lists -Pattern. A flag a CLI does not name is never added:
        an unknown argument would reject EVERY launch, so capability is the CLI's own say-so.
    #>
    param([Parameter(Mandatory)][string] $Pattern)
    return ((Get-ChildHelpText) -match [regex]::Escape($Pattern))
}

function Test-ChildTakesSessionId {
    <#
        Whether this instance's CLI lists --session-id in its own --help (S4265). Asked once per
        process and remembered, from the same fetch the trial flags read (Get-ChildHelpText).

        The runner launches every child under a session id it chose, so that a child which ended on
        the usage limit can be read back from its transcript by name. A CLI that does not know the
        flag would reject EVERY launch, so the flag is added only on the CLI's own say-so, and a CLI
        that cannot be asked gets none: the runner then behaves exactly as it did before the flag
        existed and a limit is recognised from the -Quiet log alone.
    #>
    if ($null -ne $script:ChildTakesSessionIdAnswer) { return $script:ChildTakesSessionIdAnswer }

    $script:ChildTakesSessionIdAnswer = (Test-ChildHelpLists '--session-id')
    if (-not $script:ChildTakesSessionIdAnswer) {
        Write-Host ("run-spec-queue: '{0}' --help does not list --session-id - children run without it, so a usage limit is recognised from the -Quiet log only." -f $runnerCommand) -ForegroundColor DarkYellow
    }
    return $script:ChildTakesSessionIdAnswer
}

$script:AgentRecord = $null
if ($AgentJson.Trim()) {
    try { $script:AgentRecord = ConvertFrom-Json -InputObject $AgentJson }
    catch {
        Write-Host ("run-spec-queue: -AgentJson does not parse: {0}" -f $_.Exception.Message) -ForegroundColor Red
        exit 2
    }
}
$script:SessionHostConfig = Get-SzaSessionHostConfig -AgentRecord $script:AgentRecord
# The pass's own effort (TASK-FLOW rule 42), when a record names one. A Claude pass names none; its
# effort is resolved per ticket from the profile's effortByModel, by Resolve-ChildEffort below.
$recordEffort = if ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'effort')) { [string]$script:AgentRecord.effort } else { '' }
$runnerCommand = [string](Get-InstanceSetting -Field 'command')
$runnerArgsTemplate = @(Get-InstanceSetting -Field 'argsTemplate')
$headlessMatch = [string](Get-InstanceSetting -Field 'headlessMatch')
# The prompt follows the same chain as the command (HARNESS-PROFILE rule 9): the -PromptTemplate parameter, else
# the pass's record, the instance's own promptTemplate, runner.promptTemplate. It is resolved here, after the record
# is parsed, because the chain needs the record and the instance name.
if ([string]::IsNullOrWhiteSpace($PromptTemplate)) {
    $PromptTemplate = [string](Get-InstanceSetting -Field 'promptTemplate')
}
# A slash command this repository does not have reaches the child as plain text; send the lifecycle skill instead.
$promptResolution = Resolve-SzaPromptTemplate -Template $PromptTemplate -Root $RepoRoot
# The profile spells the placeholder {Id}; this script has always accepted {id}. Both work.
$PromptTemplate = ([string]$promptResolution.template).Replace('{Id}', '{id}')
function Resolve-ChildAgentRuntime {
    param([string]$Provider = '', [string]$Command = '')
    $p = $Provider.Trim().ToLowerInvariant()
    switch ($p) {
        { $_ -in @('claude', 'claude-api', 'claude-code', 'zai') } { return 'claude-code' }
        { $_ -in @('codex', 'openai') }                            { return 'codex' }
        { $_ -in @('gemini', 'gemini-claude', 'antigravity', 'agy') } { return 'antigravity' }
        { $_ -in @('muse', 'muse-code', 'meta') }                  { return 'muse-code' }
        { $_ -in @('mistral', 'vibe', 'mistral-vibe') }            { return 'mistral-vibe' }
        { $_ -in @('gemini-plan', 'opencode') }                    { return 'opencode' }
    }
    $leaf = if (-not [string]::IsNullOrWhiteSpace($Command)) { [IO.Path]::GetFileNameWithoutExtension($Command).ToLowerInvariant() } else { '' }
    switch -Regex ($leaf) {
        '^claude$'                   { return 'claude-code' }
        '^codex$'                    { return 'codex' }
        '^(agy|antigravity)$'        { return 'antigravity' }
        '^muse(-bin-[a-z0-9._-]+)?$' { return 'muse-code' }
        '^opencode$'                 { return 'opencode' }
        '^vibe-acp$'                 { return 'mistral-vibe' }
    }
    if (-not [string]::IsNullOrWhiteSpace($p)) { return $p }
    return 'pq-robot'
}

$isClaudeChild = if ($null -ne $script:AgentRecord) {
    (Test-SzaHasProperty -Object $script:AgentRecord -Name 'name') -and [string]$script:AgentRecord.name -ceq 'claude'
} else {
    [IO.Path]::GetFileNameWithoutExtension($runnerCommand) -ieq 'claude'
}
$script:RunnerProviderLabel = if (-not [string]::IsNullOrWhiteSpace($env:SZA_PQ_AGENT)) { $env:SZA_PQ_AGENT }
    elseif ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'name') -and [string]$script:AgentRecord.name) { [string]$script:AgentRecord.name }
    else { [IO.Path]::GetFileNameWithoutExtension($runnerCommand) }
$script:RunnerChildRuntime = Resolve-ChildAgentRuntime -Provider $script:RunnerProviderLabel -Command $runnerCommand
Set-SzaEnv 'AGENT_RUNTIME' 'pq-robot'
$env:SZA_AGENT_RUNTIME = 'pq-robot'
Set-SzaEnv 'AGENT_MODEL' $null
$env:SZA_AGENT_MODEL = $null
Set-SzaEnv 'QUEUE_INSTANCE' $Instance
$env:SZA_QUEUE_INSTANCE = $Instance
$claudeCmd = Get-Command $runnerCommand -ErrorAction SilentlyContinue
$claude = if ($claudeCmd) { $claudeCmd.Source } else { $null }
if (-not $claude -and $runnerCommand -eq 'claude') {
    # The fallback is a fact about ONE command - where the Claude CLI installs itself when it is not
    # on PATH - so it is gated on that command being the one asked for. Ungated, an instance pointed
    # at another agent whose CLI is missing would silently launch claude instead, and its journal
    # rows would attribute a week of runs to a provider that never ran: the exact comparison the
    # per-instance command exists to make.
    $fallback = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
    if (Test-SzaFileDoPath -Path $fallback) { $claude = $fallback }
}
if (-not $claude -and -not $script:SessionHostConfig.Enabled) {
    # Name the instance and its command, not just "the CLI": a watchdog restarts a fallen instance
    # on a timer, so an instance pointed at a command this machine does not have would otherwise
    # fail identically and silently every interval, and the queue would lose that instance's share
    # of the throughput with nothing on screen saying which of the three stopped working.
    $where = if ($runnerCommand -eq 'claude') { 'on PATH or at ~/.local/bin/claude.exe' } else { 'on PATH' }
    Write-Host ("run-spec-queue: instance '{0}' asks for command '{1}', which was not found {2}." -f $Instance, $runnerCommand, $where) -ForegroundColor Red
    Write-Host "  Fix the command in .sza-profile.json (runner.instances.$Instance.command, or runner.command)." -ForegroundColor Yellow
    exit 2
}

$preflight = (Get-SzaHarnessScript 'spec_catalog/spec-next-preflight.ps1')
$select = (Get-SzaHarnessScript 'spec_catalog/select.ps1')
# CANONR-0674: the runner's own status looks are marked in the command timings log.
# CANONR-1525: the ticket program answers with the same row and no process starts; select.ps1 when it cannot say.
function Invoke-RunnerStatusLook([string] $Id) {
    $row = if ($ticketProject) { Get-SzaTicketRow -Project $ticketProject -Id $Id } else { $null }
    if ($row) { return $row }
    $saved = $env:SZA_CMD_TIMING_ORIGIN
    $env:SZA_CMD_TIMING_ORIGIN = 'runner'
    try { & pwsh -NoProfile -File $select -Id $Id -Format json 2>$null | Out-String }
    finally { $env:SZA_CMD_TIMING_ORIGIN = $saved }
}
$update = (Get-SzaHarnessScript 'spec_catalog/update.ps1')
# CANONR-1539: the watch of a pass learns of a change from the resident program; without it, the status looks above.
$ticketEngine = (Get-SzaHarnessScript 'lib/ticket-engine.ps1')
$ticketProject = ''
if ([IO.File]::Exists($ticketEngine)) {
    . $ticketEngine
    $ticketProject = Get-SzaTicketProjectKey $RepoRoot
}
$skipCache = (Get-SzaHarnessScript 'spec_catalog/skip-cache.ps1')
$leaseScript = (Get-SzaHarnessScript 'locks/ticket-lease.ps1')
$requiredScripts = @($preflight, $select, $update)
$requiredExists = @(Test-SzaFileDoPaths -Path $requiredScripts)
for ($i = 0; $i -lt $requiredScripts.Count; $i++) {
    if (-not $requiredExists[$i]) {
        Write-Host "run-spec-queue: required script missing - $($requiredScripts[$i])" -ForegroundColor Red
        exit 2
    }
}

$tempDir = Join-Path $RepoRoot (Get-SzaPath 'tempDir' -Relative)
$stopFileAll = Join-Path $RepoRoot (Get-SzaPath 'queueStopFile' -Relative)
$stopFileMine = "{0}-{1}" -f $stopFileAll, $Instance
$runDir = Join-Path $RepoRoot (Get-SzaPath 'queueRunsDir' -Relative)
$dirExists = @(Test-SzaFileDoPaths -Path @($tempDir, $runDir))
if (-not $dirExists[0]) { New-SzaFileDoDirectory -Path $tempDir -Permanent }
if (-not $dirExists[1]) { New-SzaFileDoDirectory -Path $runDir -Permanent }
$journal = Join-Path $runDir ("runs-{0}.jsonl" -f $Instance)
$activeChildFile = Join-Path $runDir ("child-{0}.json" -f $Instance)
$tempActiveChildFile = Join-Path $tempDir ("active-child.{0}.json" -f $Instance)
$haltMarkerFile = Join-Path $runDir ("halt-{0}.json" -f $Instance)

function Confirm-RunDir {
    <#
        The runs directory sits under the repo's temp\, and a project's own build clean-up is free to
        empty that while a child works: FastMediaSorter_Lite's build.ps1 runs Clean-Build.ps1 -Temp,
        and a child that builds takes the journal, the logs and the leases down with the scratch files.
        Created once at start, the directory is gone by the time the row is written, so every write
        that follows a child asks for it again instead of trusting the start-up check.
    #>
    if (-not (Test-SzaFileDoPath -Path $runDir)) { New-SzaFileDoDirectory -Path $runDir -Permanent }
}

function Stop-ProcessTree {
    param([int] $ProcessId, [string] $Name = '')
    # taskkill /T reaches the node and gradle children the CLI spawns; Stop-Process alone leaves them
    # holding BUILD.LOCK, which would stall every later ticket in the run.
    # Stop-SzaFileDoProcess owns the no-FileDO fallback; a FileDO refusal (exit 12 or exit 1 mismatch/refusal)
    # is never bypassed with taskkill.
    if (Test-SzaFunction Stop-SzaFileDoProcess) {
        try {
            $null = Stop-SzaFileDoProcess -ProcessId $ProcessId -Name $Name -Tree -Force
            return
        } catch { }
    }
    & taskkill.exe /PID $ProcessId /T /F 2>&1 | Out-Null
}

function Get-TicketRecord {
    param([string] $Id)
    try {
        $raw = Invoke-RunnerStatusLook $Id
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Get-TicketTitle {
    param($Ticket, [string]$Id)
    if ($null -ne $Ticket) {
        if ($Ticket.PSObject.Properties['name'] -and $Ticket.name) { return [string]$Ticket.name }
        if ($Ticket.PSObject.Properties['title'] -and $Ticket.title) { return [string]$Ticket.title }
    }
    if ($Id) {
        $rec = Get-TicketRecord -Id $Id
        if ($null -ne $rec) {
            if ($rec.PSObject.Properties['name'] -and $rec.name) { return [string]$rec.name }
            if ($rec.PSObject.Properties['title'] -and $rec.title) { return [string]$rec.title }
        }
        try {
            # S0084 / TASK-FLOW rule 70: a finished ticket's spec file has left paths.specsDir with its status, so the
            # file is resolved from the ledger row's own `file` first, then both
            # directories. Get-SzaSpecTitleFromFile reads with ReadAllLines: leaving a foreach over ReadLines by
            # return keeps the spec open in this long-lived runner, and the agent's write of the same spec is
            # then refused.
            $rowFile = if ($null -ne $rec -and $rec.PSObject.Properties['file']) { [string]$rec.file } else { '' }
            $specTitle = Get-SzaSpecTitleFromFile -Id $Id -FileRef $rowFile -RepoRoot $RepoRoot
            if ($specTitle) { return $specTitle }
        } catch { }
    }
    return ''
}

function Get-ActiveQueueChildren {
    <#
        Live children started by the runner instances of this repository, read from their per-instance
        tracking files in queueRunsDir (child-<instance>.json).

        Ties a child to its repository and to its runner instance (S0019):
        - A stop/kill terminates only the children of the instance(s) it targets.
        - The start-time "a stop is still draining" check counts only this repository's children.
        Stale files left behind by a dead or crashed child are cleaned up.
    #>
    param(
        [string] $TargetInstance = '',
        [switch] $CleanStale
    )
    $results = @()
    if (-not (Test-SzaFileDoPath -Path $runDir)) { return @() }

    $filter = if ($TargetInstance) { "child-$TargetInstance.json" } else { 'child-*.json' }
    $files = @(Get-SzaFileDoChildFiles -Path $runDir -Filter $filter)

    foreach ($f in $files) {
        $data = $null
        try {
            $data = Get-SzaFileDoText -Path $f.FullName | ConvertFrom-Json
        } catch {
            continue
        }
        if (-not $data) {
            if ($CleanStale) { Remove-SzaFileDoItem -Path $f.FullName -Permanent -NoUndo -IgnoreErrors }
            continue
        }
        $isHost = ($data.PSObject.Properties['launchBackend'] -and [string]$data.launchBackend -ceq 'filedoHost' -and
            $data.PSObject.Properties['sessionId'] -and -not [string]::IsNullOrWhiteSpace([string]$data.sessionId))
        if (-not $data.pid -and -not $isHost) {
            if ($CleanStale) { Remove-SzaFileDoItem -Path $f.FullName -Permanent -NoUndo -IgnoreErrors }
            continue
        }

        $alive = $false
        $procId = if ($data.PSObject.Properties['pid'] -and $data.pid) { [int]$data.pid } else { 0 }
        $procStartTicks = if ($data.PSObject.Properties['startTicks'] -and $data.startTicks) { [int64]$data.startTicks } else { [int64]0 }
        if ($isHost) {
            $runnerPid = if ($data.PSObject.Properties['runnerPid'] -and $data.runnerPid) { [int]$data.runnerPid } else { 0 }
            if ($runnerPid -gt 0) {
                try { $alive = ($null -ne (Get-SzaFileDoProcessStart -ProcessId $runnerPid)) } catch { $alive = $false }
            }
        } elseif ($procId -gt 0) {
            $start = $null
            try { $start = Get-SzaFileDoProcessStart -ProcessId $procId } catch { $start = $null }
            if ($null -ne $start) {
                if ($procStartTicks) {
                    $alive = ($start.LocalTicks -eq $procStartTicks)
                } else {
                    $alive = $true
                }
            }
        }

        if ($alive) {
            $inst = if ($data.instance) { [string]$data.instance } else {
                if ($f.BaseName -match '^child-(.+)$') { $Matches[1] } else { '?' }
            }
            $t = [string]$data.ticket
            $title = if ($data.PSObject.Properties['title']) { [string]$data.title } else { Get-TicketTitle -Id $t }
            $results += [pscustomobject]@{
                Instance      = $inst
                ProcessId     = $procId
                Ticket        = $t
                Title         = $title
                StartedAt     = [string]$data.startedAt
                StartTicks    = $procStartTicks
                File          = $f.FullName
                Process       = $proc
                LaunchBackend = $(if ($isHost) { 'filedoHost' } else { 'direct' })
                SessionId     = $(if ($isHost) { [string]$data.sessionId } else { '' })
                FileDoExe     = $(if ($data.PSObject.Properties['filedoExe']) { [string]$data.filedoExe } else { '' })
            }
        } elseif ($CleanStale) {
            Remove-SzaFileDoItem -Path $f.FullName -Permanent -NoUndo -IgnoreErrors
        }
    }
    return $results
}
$agentScope = if ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'name')) { [string]$script:AgentRecord.name } else { '' }
$agentLimitPattern = ''
if ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'limitPattern')) {
    $agentLimitPattern = [string]$script:AgentRecord.limitPattern
} elseif ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'limitDetector') -and $null -ne $script:AgentRecord.limitDetector -and (Test-SzaHasProperty -Object $script:AgentRecord.limitDetector -Name 'pattern')) {
    $agentLimitPattern = [string]$script:AgentRecord.limitDetector.pattern
}
$agentLimitResetOffset = ''
if ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'limitResetOffset')) {
    $agentLimitResetOffset = [string]$script:AgentRecord.limitResetOffset
} elseif ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'limitDetector') -and $null -ne $script:AgentRecord.limitDetector -and (Test-SzaHasProperty -Object $script:AgentRecord.limitDetector -Name 'resetOffset')) {
    $agentLimitResetOffset = [string]$script:AgentRecord.limitDetector.resetOffset
}
$limitHoldPath = Get-LimitHoldPath -RepoRoot $RepoRoot -Agent $agentScope

# ---------------------------------------------------------------------------------------------
# Stop mode - write the flag the running loops read, then leave. Nothing else in this script runs.
# ---------------------------------------------------------------------------------------------

if ($Stop) {
    $target = if ($PSBoundParameters.ContainsKey('Instance')) { $stopFileMine } else { $stopFileAll }
    $scope = if ($PSBoundParameters.ContainsKey('Instance')) { "instance '$Instance'" } else { 'every instance' }
    Set-SzaFileDoText -Path $target -Content ("stop requested {0}{1}" -f (Get-Date -Format 's'), [Environment]::NewLine) -Replace
    Write-Host ("run-spec-queue: stop requested for {0} - {1}" -f $scope, $target) -ForegroundColor Yellow

    # Name what the stop is waiting for. The flag is only read between tickets, so a stop issued
    # during a 40-minute pipeline does nothing visible for 40 minutes - and silence is indistinguishable
    # from a broken command. Whoever asked for the stop is owed the reason it has not happened yet.
    $targetInst = if ($PSBoundParameters.ContainsKey('Instance')) { $Instance } else { '' }
    $inFlight = @(Get-ActiveQueueChildren -TargetInstance $targetInst -CleanStale)
    if ($inFlight.Count -eq 0) {
        Write-Host '  nothing is running - the flag stands, and a start refuses to run until you delete it (S4464).' -ForegroundColor DarkGray
    } else {
        Write-Host ''
        Write-Host ("  {0} ticket(s) still in flight - the stop takes effect when each one ENDS:" -f $inFlight.Count) -ForegroundColor Cyan
        foreach ($c in $inFlight) {
            $age = '?'
            try { $age = '{0:N0}' -f ((Get-Date) - [datetime]::Parse($c.StartedAt)).TotalMinutes } catch { $age = '?' }
            $cTitle = if ($c.PSObject.Properties['Title'] -and $c.Title) { " - $($c.Title)" } else { '' }
            Write-Host ("    pid {0,-7} {1,4} min   ticket {2}{3}" -f $c.ProcessId, $age, $c.Ticket, $cTitle) -ForegroundColor Cyan
        }
        Write-Host ''
        Write-Host '  A full pipeline routinely runs 30-60 minutes, so this is a wait, not a hang.' -ForegroundColor DarkGray
        Write-Host "  Watch it:   $(Get-SzaInvocation 'batch/monitor-spec-queue.ps1')" -ForegroundColor DarkGray
        Write-Host '  Stop now:   .\a.ps1 rs -Kill    (abandons the ticket in flight; what it already wrote stands)' -ForegroundColor DarkGray
    }

    if ($Kill) {
        # Only the children this repository's runs started for the targeted instance(s) (S0019).
        # A claude process serving the operator's own interactive window or children in another
        # repository must not be killed by a queue command.
        $victims = @(Get-ActiveQueueChildren -TargetInstance $targetInst -CleanStale)
        if ($victims.Count -eq 0) {
            Write-Host '  -Kill: no headless claude child is running.' -ForegroundColor DarkGray
        } else {
            $hasLeaseScript = Test-SzaFileDoPath -Path $leaseScript
            foreach ($v in $victims) {
                if ($v.LaunchBackend -ceq 'filedoHost' -and $v.SessionId) {
                    Write-Host ("  -Kill: stopping session {0}" -f $v.SessionId) -ForegroundColor Red
                    try { $null = Stop-SzaFileDoSession -SessionId $v.SessionId -Grace '1s' -FileDoPath $v.FileDoExe } catch { }
                } else {
                    Write-Host ("  -Kill: terminating pid {0}" -f $v.ProcessId) -ForegroundColor Red
                    Stop-ProcessTree -ProcessId $v.ProcessId
                }
                Remove-SzaActiveChildRecord -RunChildPath $v.File -TempChildPath (Join-Path $tempDir ("active-child.{0}.json" -f $v.Instance))
                if ($v.Ticket -and $hasLeaseScript) {
                    & pwsh -NoProfile -File $leaseScript -Verb Release -Id $v.Ticket -Force *> $null
                }
            }
            Write-Host '  the ticket in flight is left mid-run; what it already wrote to disk stands.' -ForegroundColor DarkYellow
        }
    }
    exit 0
}

# A stop file left behind by a previous run would stop this one before it began.
#
# The instance's own file is always cleared - starting this instance is an explicit instruction that
# supersedes an older stop aimed at it.
if (Test-SzaFileDoPath -Path $stopFileMine) {
    Write-Host "run-spec-queue: clearing this instance's leftover stop file - $stopFileMine" -ForegroundColor Yellow
    Remove-SzaFileDoItem -Path $stopFileMine -Permanent -NoUndo
}
[void](Get-ActiveQueueChildren -TargetInstance $Instance -CleanStale)

# The shared file needs the opposite care, and getting it wrong strands the runner in two different
# ways. Nothing deletes it: the loop that reads it must leave it in place so the sibling instances
# see it too, so it outlives the run it stopped - and the NEXT run would then exit at its first check
# having done nothing, which reads exactly like a broken script. But blindly deleting it would let a
# freshly started instance cancel a stop that is still draining the other two.
#
# Live children of this repository are what tells the two apart: a stop still in progress has processes behind it (S0019).
#
# S4464: no live child is not yet proof that the flag is a leftover. A flag the owner (or a release freeze)
# set BEFORE this start, with no run alive to read it, looks identical - and deleting it re-enabled the
# unattended runner against the owner's stop. Get-StopFileVerdict tells them apart by time.
function Get-StopFileVerdict {
    <#
        Is the shared stop flag left over from a run that already finished, or does it stand for its own
        reasons, aimed at a start that has not happened yet?

        A flag a run acted on is never newer than that run's end: the loop reads it and breaks, so it was
        written before the break. A flag newer than the end of the last recorded run was written after it,
        and no run has seen it. The end of a run is the LATER of two traces: last-run-end.json, which the
        loop stamps once it leaves, and the newest runs-*.jsonl, appended to when each ticket finishes -
        the second covers a runner killed before it could stamp the first, and a project whose last run
        predates the stamp. With neither on record no run can have left anything over, so the flag is not
        a leftover.

        Returns Leftover, StopAt, RunEndAt ($null when no run is on record), RunEndSource and Text (the
        first line of the flag itself, which `-Stop` fills with the time it was asked for).
    #>
    param(
        [Parameter(Mandatory)][string]$StopFile,
        [Parameter(Mandatory)][string]$RunDir
    )
    $stopAt = Get-SzaFileDoLastWriteTimeUtc -Path $StopFile
    $traces = [System.Collections.Generic.List[object]]::new()
    $stamp = Join-Path $RunDir 'last-run-end.json'
    $verdictExists = @(Test-SzaFileDoPaths -Path @($stamp, $RunDir))
    if ($verdictExists[0]) {
        $traces.Add([pscustomobject]@{ At = (Get-SzaFileDoLastWriteTimeUtc -Path $stamp); Source = 'last-run-end.json' })
    }
    if ($verdictExists[1]) {
        foreach ($j in @(Get-SzaFileDoChildFiles -Path $RunDir -Filter 'runs-*.jsonl')) {
            $traces.Add([pscustomobject]@{ At = $j.LastWriteTimeUtc; Source = $j.Name })
        }
    }
    $last = $null
    if ($traces.Count -gt 0) { $last = @($traces | Sort-Object At -Descending)[0] }
    $text = ''
    try {
        $headLines = @(Get-SzaFileDoTextLines -Path $StopFile -Head 1)
        $text = if ($headLines.Count -gt 0) { [string]$headLines[0] } else { '' }
    } catch { $text = '' }
    if ($text.Length -gt 120) { $text = $text.Substring(0, 120) }
    return [pscustomobject]@{
        Leftover      = ($null -ne $last -and $stopAt -le $last.At)
        StopAt        = $stopAt.ToLocalTime()
        RunEndAt      = $(if ($null -ne $last) { $last.At.ToLocalTime() } else { $null })
        RunEndSource  = $(if ($null -ne $last) { $last.Source } else { '' })
        Text          = $text.Trim()
    }
}

$liveChildren = @(Get-ActiveQueueChildren -CleanStale)
if (Test-SzaFileDoPath -Path $stopFileAll) {
    if ($liveChildren.Count -gt 0) {
        Write-Host "run-spec-queue: a stop is in progress - $($liveChildren.Count) child process(es) are still finishing." -ForegroundColor Red
        Write-Host "  Wait for them to exit (watch with: $(Get-SzaInvocation 'batch/monitor-spec-queue.ps1'))," -ForegroundColor Red
        Write-Host "  then start again. Starting now would cancel the stop for the instances still draining." -ForegroundColor Red
        exit 3
    }
    $stopVerdict = Get-StopFileVerdict -StopFile $stopFileAll -RunDir $runDir
    if (-not $stopVerdict.Leftover) {
        $flagText = if ($stopVerdict.Text) { " ('$($stopVerdict.Text)')" } else { '' }
        $lastRun = if ($null -ne $stopVerdict.RunEndAt) {
            "the last recorded run ended {0} ({1})" -f $stopVerdict.RunEndAt.ToString('yyyy-MM-dd HH:mm:ss'), $stopVerdict.RunEndSource
        } else { 'no finished run is recorded here' }
        Write-Host 'run-spec-queue: a stop flag stands that no finished run left behind - nothing is started.' -ForegroundColor Red
        Write-Host ("  flag     : {0}{1}, written {2}" -f $stopFileAll, $flagText, $stopVerdict.StopAt.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor Red
        Write-Host ("  last run : {0}" -f $lastRun) -ForegroundColor Red
        Write-Host '  A run only leaves behind a flag it already read, and that is never newer than the run. This one was set after it,' -ForegroundColor Red
        Write-Host '  by the owner or a release freeze, so a start does not cancel it. Delete the file to let the queue run, then start again.' -ForegroundColor Red
        exit 3
    }
    Write-Host "run-spec-queue: clearing a stop flag left over from a finished run - $stopFileAll" -ForegroundColor Yellow
    Remove-SzaFileDoItem -Path $stopFileAll -Permanent -NoUndo
}

# ---------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------

function Get-TicketStatus {
    param([string] $Id)
    try {
        $raw = Invoke-RunnerStatusLook $Id
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json).status
    } catch {
        return $null
    }
}

# The two looks of a pass watch (CANONR-1539): no process while the program answers, the present ones otherwise.
function Get-WatchedTicketStatus([string] $Id) {
    $look = if ($ticketProject) { Get-SzaTicketLook -Project $ticketProject -Id $Id } else { $null }
    if ($look) { return $look.status }
    return Get-TicketStatus -Id $Id
}

function Get-WatchedStepMarkCount([string] $Id) {
    $look = if ($ticketProject) { Get-SzaTicketLook -Project $ticketProject -Id $Id } else { $null }
    if ($look) { return $look.steps }
    return Get-TicketStepMarkCount -Id $Id
}

function Get-NextQueuedTicket {
    param(
        [string[]] $Exclude,
        # The child's planned session id. Given, the ranking also reserves its pick for that identity
        # (spec-next-preflight.ps1 -Claim -ClaimAs) and the returned record carries `lease`. Empty
        # keeps the ranking read-only, which is what -DryRun and a runner that cannot name the
        # child's session get.
        [string] $ClaimAs = ''
    )
    # Never name this $args - PowerShell owns that automatic variable inside every function.
    $pfArgs = @('-NoProfile', '-File', $preflight)
    if ($Exclude.Count -gt 0) { $pfArgs += @('-Exclude', ($Exclude -join ',')) }
    if (-not [string]::IsNullOrWhiteSpace($ClaimAs)) {
        $pfArgs += @('-Claim', '-ClaimAs', $ClaimAs, '-Reason', ("run-spec-queue {0}" -f $Instance))
        $rtVar = Get-SzaEnvName 'AGENT_RUNTIME'
        $priorRt = [System.Environment]::GetEnvironmentVariable($rtVar)
        $priorSzaRt = $env:SZA_AGENT_RUNTIME
        try {
            if (-not [string]::IsNullOrWhiteSpace($script:RunnerChildRuntime)) {
                [System.Environment]::SetEnvironmentVariable($rtVar, $script:RunnerChildRuntime)
                $env:SZA_AGENT_RUNTIME = $script:RunnerChildRuntime
            }
            $raw = & pwsh @pfArgs 2>$null | Out-String
        } finally {
            [System.Environment]::SetEnvironmentVariable($rtVar, $priorRt)
            $env:SZA_AGENT_RUNTIME = $priorSzaRt
        }
    } else {
        $raw = & pwsh @pfArgs 2>$null | Out-String
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try {
        $payload = $raw | ConvertFrom-Json
    } catch {
        Write-Host "run-spec-queue: preflight returned output that is not JSON - stopping." -ForegroundColor Red
        return 'PARSE_ERROR'
    }
    if (-not $payload.selected) { return $null }
    return $payload.selected
}

function Get-TicketComplexity {
    <#
        The level a spec declares for itself: light, medium or hard, or '' when the spec carries no
        `**Complexity:**` line or the line names nothing this function recognises. A grade 0-100 (TASK-FLOW
        0.32, 0.71, S0139) answers its band, so every map keyed by level reads it unchanged.

        Read from the spec's own header rather than from the catalog or the preflight payload. The
        preflight's `frontmatter` carries only Status, Priority, Tier and Date, and an explicit -Ids
        run takes its record from select.ps1, which has no header at all - the file path is the one
        thing both sources share. The read is the first forty lines, which is where every template
        puts its header block, so it costs a single small file open per launch.

        The Russian words are accepted because the owner edits this line by hand and chats in
        Russian; an unrecognised value returns '' on purpose, so a typo never turns into a model.
    #>
    param($Ticket)

    if ($null -eq $Ticket) { return '' }
    $fileProp = $Ticket.PSObject.Properties['file']
    if ($null -eq $fileProp -or [string]::IsNullOrWhiteSpace([string]$fileProp.Value)) { return '' }

    $specPath = Join-Path $RepoRoot ([string]$fileProp.Value)
    if (-not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { return '' }

    $raw = ''
    try {
        foreach ($line in @(Get-SzaFileDoTextLines -Path $specPath -Head 40)) {
            if ($line -match '^\*\*Complexity:\*\*\s*(.+?)\s*$') { $raw = $Matches[1]; break }
        }
    } catch {
        return ''
    }
    if (-not $raw) { return '' }

    # One parser for every reader of the line (spec_catalog/lib/complexity-grade.ps1): the words, the
    # Russian words and the grade 0-100, whose band is the level.
    return [string](ConvertFrom-SzaComplexityValue $raw).level
}

function Get-TicketComplexityGrade {
    param($Ticket)

    if ($null -eq $Ticket) { return -1 }
    $fileProp = $Ticket.PSObject.Properties['file']
    if ($null -eq $fileProp -or [string]::IsNullOrWhiteSpace([string]$fileProp.Value)) { return -1 }

    $specPath = Join-Path $RepoRoot ([string]$fileProp.Value)
    if (-not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { return -1 }

    $raw = ''
    try {
        foreach ($line in @(Get-SzaFileDoTextLines -Path $specPath -Head 40)) {
            if ($line -match '^\*\*Complexity:\*\*\s*(.+?)\s*$') { $raw = $Matches[1]; break }
        }
    } catch {
        return -1
    }
    if (-not $raw) { return -1 }

    $parsed = ConvertFrom-SzaComplexityValue $raw
    if (-not $parsed.recognised) { return -1 }
    return [int]$parsed.grade
}

function Get-TicketComplexityInfo {
    param($Ticket)

    $empty = [pscustomobject]@{ Recognised = $false; Numeric = $false; Pinned = $false; Grade = -1; Level = ''; UnpinnedNumeric = $false }
    if ($null -eq $Ticket) { return $empty }
    $fileProp = $Ticket.PSObject.Properties['file']
    if ($null -eq $fileProp -or [string]::IsNullOrWhiteSpace([string]$fileProp.Value)) { return $empty }

    $specPath = Join-Path $RepoRoot ([string]$fileProp.Value)
    if (-not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { return $empty }

    try {
        $lines = [string[]]@(Get-SzaFileDoTextLines -Path $specPath)
    } catch {
        return $empty
    }
    $hit = Find-SzaComplexityLine -Lines $lines
    if ($hit.index -lt 0) { return $empty }

    $parsed = ConvertFrom-SzaComplexityValue $hit.value
    if (-not $parsed.recognised) { return $empty }
    return [pscustomobject]@{
        Recognised      = $true
        Numeric         = [bool]$parsed.numeric
        Pinned          = [bool]$parsed.pinned
        Grade           = [int]$parsed.grade
        Level           = [string]$parsed.level
        UnpinnedNumeric = ([bool]$parsed.numeric -and -not [bool]$parsed.pinned -and $parsed.grade -ge 0 -and $parsed.grade -le 100)
    }
}

function Test-TicketLastAuditNonEmpty {
    param($Ticket)

    if ($null -eq $Ticket) { return $false }
    $fileProp = $Ticket.PSObject.Properties['file']
    if ($null -eq $fileProp -or [string]::IsNullOrWhiteSpace([string]$fileProp.Value)) { return $false }

    $specPath = Join-Path $RepoRoot ([string]$fileProp.Value)
    if (-not (Test-SzaFileDoPath -Path $specPath -PathType Leaf)) { return $false }

    try {
        $lines = [string[]]@(Get-SzaFileDoTextLines -Path $specPath)
    } catch {
        return $false
    }

    $inSection = $false
    $sectionLevel = 0
    foreach ($line in $lines) {
        if ($line -match '^(#{1,6})\s+(.+)$') {
            $level = $Matches[1].Length
            if ($inSection) {
                if ($level -le $sectionLevel) { break }
                continue
            } elseif ($level -ge 2 -and $Matches[2] -match '(?i)\bLast\s+Audit\b') {
                $inSection = $true
                $sectionLevel = $level
            }
            continue
        }
        if ($inSection) {
            $trimmed = $line.Trim()
            if ($trimmed -and $trimmed -notmatch '^([-*_])\1{2,}$') { return $true }
        }
    }
    return $false
}

function Test-SelfYieldEligible {
    param(
        $ExitCode,
        [string] $StatusAfter,
        $GradeBefore,
        $GradeAfter,
        [bool] $LastAuditPresent
    )

    if ($null -eq $ExitCode -or [int]$ExitCode -ne 0) { return $false }
    if ($StatusAfter -notin @('Partial', 'Broken')) { return $false }
    if (-not $LastAuditPresent) { return $false }
    if ($null -eq $GradeBefore -or $null -eq $GradeAfter) { return $false }
    if (-not $GradeBefore.UnpinnedNumeric -or -not $GradeAfter.UnpinnedNumeric) { return $false }
    if ($GradeAfter.Grade -le $GradeBefore.Grade) { return $false }
    return ($GradeAfter.Grade -ge [Math]::Min(100, $GradeBefore.Grade + 20))
}

function Get-IsConcurrentRepo {
    param([string] $Root)
    if ($env:SZA_PQ_CONCURRENT -ceq '1') { return $true }
    if ($env:SZA_PQ_CONCURRENT -ceq '0') { return $false }
    try {
        $pqRoot = if (-not [string]::IsNullOrWhiteSpace($env:SZA_PORTFOLIO_ROOT)) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $env:USERPROFILE '.sza/portfolio' }
        $regPath = Join-Path $pqRoot 'repos.json'
        if (-not (Test-SzaFileDoPath -Path $regPath -PathType Leaf -DotNet)) { return $false }
        $reg = Get-SzaFileDoText -Path $regPath | ConvertFrom-Json -ErrorAction Stop
        $normRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
        foreach ($r in @($reg.repos)) {
            if ($null -eq $r -or -not $r.PSObject.Properties['path'] -or [string]::IsNullOrWhiteSpace([string]$r.path)) { continue }
            try {
                $normRepo = [IO.Path]::GetFullPath([string]$r.path).TrimEnd('\', '/')
                if ([string]::Equals($normRepo, $normRoot, [StringComparison]::OrdinalIgnoreCase)) {
                    # As Get-PqRepoConcurrencyMode of the portfolio library, which this runner does not load.
                    $mode = if ($r.PSObject.Properties['concurrencyMode']) { [string]$r.concurrencyMode } else { '' }
                    if ($mode -cin @('domain', 'serial')) { return ($mode -ceq 'domain') }
                    return ($r.PSObject.Properties['concurrent'] -and $r.concurrent -eq $true)
                }
            } catch { continue }
        }
    } catch { }
    return $false
}

function Select-ModelFor {
    <#
        The whole decision, in one place. It reads the catalog's status and tier, and - only under
        -ModelPolicy shape - the one header line of the spec that declares its complexity. A ticket
        with no record falls through the same tests as one with an empty status: a missing reading is
        not evidence of size, and under shape it ends at the default like any other ungraded ticket.
    #>
    param($Ticket)

    if ($ModelPolicy -eq 'default') { return '' }
    if ($ModelPolicy -eq 'fixed') { return $Model }

    $status = [string]$Ticket.status

    # SHAPE decides before status, and only under -ModelPolicy shape. The order below is the canon's;
    # the cut lines are the project's (runner.alwaysStrongStatuses and runner.cheapStatuses in the
    # profile). Nothing here consults a tier: since S0041 an ungraded ticket takes the default model,
    # and a declared level outranks every roadmap label the record may carry.
    if ($ModelPolicy -eq 'shape') {
        if (@(Get-SzaProfileValue 'runner.alwaysStrongStatuses') -contains $status) { return $StrongModel }

        # The ticket's own declaration of how hard its work is. It outranks the tier because the tier
        # is a roadmap label and this is the author's - or the previous pass's - statement about the
        # work itself, and it is read at every launch so a pass that revised the level after its
        # research is obeyed by the next one. A level the profile does not map, or a profile that
        # predates the key, is treated as no declaration: the ticket then gets the default below.
        $level = Get-TicketComplexity -Ticket $Ticket
        if ($level) {
            # The map follows the chain of HARNESS-PROFILE rule 9: the instance's own complexityModels, else
            # runner.complexityModels. An unreadable map answers '' - no declaration.
            $mapped = Get-SzaComplexityModel -Level $level -Instance $Instance -Record $script:AgentRecord
            if ($mapped) {
                # Code-complete states are audits of code the tree already carries, and a big change
                # already made is not a big decision still to take (measured below): the declared
                # level may lower the model there but never raise it above the cheap one.
                if (@(Get-SzaProfileValue 'runner.cheapStatuses') -contains $status) {
                    $rank = @('haiku', 'sonnet', 'opus')
                    $mappedRank = [array]::IndexOf($rank, $mapped)
                    $cheapRank = [array]::IndexOf($rank, $CheapModel)
                    if ($mappedRank -ge 0 -and $cheapRank -ge 0 -and $mappedRank -gt $cheapRank) { return $CheapModel }
                }
                return $mapped
            }
        }

        # The code-complete states are tested BEFORE the default, and this order was set by a
        # measurement rather than by taste. Written the other way round - strong tier first - shape
        # upgraded 12 tier-4 tickets sitting in Implemented and BlockNeedUserTest from cheap to
        # strong while moving only 7 down, so the policy whose entire purpose is to reach the cheap
        # model more often cost MORE than the one it replaces. The reason those states are cheap
        # does not weaken with size: the run audits code the tree already carries, and a big change
        # already made is not a big decision still to take.
        if (@(Get-SzaProfileValue 'runner.cheapStatuses') -contains $status) { return $CheapModel }

        # S0041, the owner's decision of 2026-11-11: no recognised level launches the default model,
        # not the strong one. Measured over 2026-10-28..11-10, 126 of 201 opus passes ran on tickets
        # that had declared no level - half the robot's Claude spend routed by an author's omission.
        # The default's first act (the lifecycle skill's stage 0) is to research and write the
        # `**Complexity:**` line, and the NEXT launch obeys the level it wrote. This replaces the
        # tier tests (strongTierMin, shapeCheapTierMax) and the fall-through into the tiered order
        # that sat here until then: a tier is a roadmap label, and an unstated complexity is not a
        # hard one, so neither may route where the declaration is absent. A BlockQuestions run above
        # is the one strong answer that survives without a level.
        return $DefaultModel
    }

    # The two sources spell the tier differently and both are legitimate: select.ps1 returns the
    # integer 2, the preflight ranker returns the label "3 - Moderate (ad-hoc)". A plain TryParse
    # succeeds on the first and fails on the second, leaving tier 0 - so every queue-picked ticket
    # silently missed the cheap tier. Take the leading integer from whichever shape arrives. The
    # tiered policy below is the only reader.
    $tier = 0
    if ($null -ne $Ticket.tier -and ([string]$Ticket.tier) -match '^\s*(\d+)') {
        $tier = [int]$Matches[1]
    }

    # STATUS decides before tier, because a status names what work is left while a tier only names
    # how big it is. These are the states where the run still has to decide something - design a
    # spec, plan it, write Kotlin, diagnose a failure - plus BlockQuestions, whose whole product is
    # a set of questions put to the owner, where a badly framed question costs a round trip with a
    # human in it.
    # S2402: the three cut lines are the project's (runner.decisionStatuses, runner.cheapStatuses,
    # runner.cheapTierMax in the profile); the order of the tests is the canon's.
    $decisionStatuses = @(Get-SzaProfileValue 'runner.decisionStatuses')
    if ($decisionStatuses -contains $status) { return $StrongModel }

    # Code-complete states: the tree already carries the change and the run is an audit of it,
    # reading and comparing rather than deciding. BlockNeedUserTest is Implemented's twin - what is
    # outstanding there is a human on a device, not a decision this run makes - and it is the
    # largest open state in the catalog (76 of 168 open tickets, measured 2026-08-28).
    if (@(Get-SzaProfileValue 'runner.cheapStatuses') -contains $status) { return $CheapModel }

    # Tier is the fallback for whatever the status list did not settle. The strong band starts at
    # tier 4 by the description above ("a spec at tier 4 and above"), so tiers 1-3 are the cheap
    # band. The cut used to sit at 2, which sent the whole of tier 3 - the queue's modal tier, 52 of
    # 76 BlockNeedUserTest tickets alone - to the strong model against this script's own docstring.
    if ($tier -ge 1 -and $tier -le [int](Get-SzaProfileValue 'runner.cheapTierMax')) { return $CheapModel }

    return $StrongModel
}

function Get-TicketStepMarkCount {
    <#
        How many steps of this ticket's tactical plan are ticked done, or $null when it has no
        plan at all. $null and 0 must stay distinguishable: "no plan" means this ticket
        can never produce the signal and keeps the flat deadline, while "a plan with nothing done
        yet" is a child that may still earn an extension.

        Both plan layouts count (TASK-FLOW 0.71 section 47 item E): the tactical folder's
        PHASE_*__*.md files and the strategic spec file itself. The spec is read beside the folder,
        because a compact ticket may have a folder that holds only attachments or evidence.
        The two tick shapes are spec_catalog/plan-tick.ps1's own (the Status line of a phase step, the
        `- [x] **Step N` bullet of a compact plan) - one writer, one reader, so a change to the marker
        cannot silently stop being observed here.
    #>
    param([string] $Id)
    try {
        $record = Get-TicketRecord -Id $Id
        if ($null -eq $record -or [string]::IsNullOrWhiteSpace([string] $record.file)) { return $null }
        $specFile = Join-Path $RepoRoot ([string] $record.file)
        $folder = $specFile -replace '\.md$', ''
        $surfaces = @()
        if (Test-SzaFileDoPath -Path $folder -PathType Container) {
            $surfaces = @(Get-SzaFileDoChildFiles -Path $folder -Filter '*.md' |
                ForEach-Object { $_.FullName })
        }
        if (Test-SzaFileDoPath -Path $specFile -PathType Leaf) { $surfaces += $specFile }
        if ($surfaces.Count -eq 0) { return $null }
        $done = 0
        foreach ($surface in $surfaces) {
            try {
                foreach ($line in @(Get-SzaFileDoTextLines -Path $surface)) {
                    if ($line -match '^\*\*Status:\*\*\s*`\[x\]`|^\s*-\s*\[x\]\s*\*{0,2}Step\s+\d') { $done++ }
                }
            } catch { }
        }
        return $done
    } catch {
        # An unreadable plan is not evidence of a stalled child - fall back to the flat deadline.
        return $null
    }
}

function Get-LeaseStoreDir {
    <#
        The lease directory, resolved exactly the way locks/ticket-lease.ps1 resolves it: the
        TICKET_LEASE_ROOT override first, the repository root as the fallback. Reading it from the
        profile alone would ignore that override, and the runner and the lease library would then be
        watching two different stores while both reported success.
    #>
    $leaseRoot = (Get-SzaEnv 'TICKET_LEASE_ROOT')
    if ([string]::IsNullOrWhiteSpace($leaseRoot)) { $leaseRoot = $RepoRoot }
    return (Join-Path $leaseRoot (Get-SzaPath 'leasesDir' -Relative))
}

function Get-LiveLeaseFor {
    <#
        The live lease record for one ticket, or $null. It goes through ticket-lease.ps1 -Verb Status
        so the sweep, the liveness window and the 'mine' verdict stay the library's - a second opinion
        computed here would have to be kept in step with it for ever.

        An unreadable store returns $null, which launches the child. That is deliberate: "I could not
        read the leases" is not evidence the ticket is free, but stalling the whole queue behind a
        transient is worse than falling back to the child's own claim, which was the only check that
        existed before this one.
    #>
    param([string] $Id)
    if (-not (Test-SzaFileDoPath -Path $leaseScript)) { return $null }
    try {
        $raw = & pwsh -NoProfile -File $leaseScript -Verb Status -Json 2>$null | Out-String
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $leases = @($raw | ConvertFrom-Json)
        return ($leases | Where-Object { [string]$_.id -eq $Id } | Select-Object -First 1)
    } catch {
        return $null
    }
}

function Get-PlannedChildSessionId {
    <#
        The session id the next child will run under, decided BEFORE the pick so the ticket can be
        reserved for that identity in the same step that picks it. $null when the runner cannot name
        the child's session: a Claude template resumes one (the CLI refuses --session-id beside --resume
        or --continue; another CLI's short flags are not read - codex's -c means --config), names a --session-id that is not a guid, or the CLI does not list the flag in
        its --help (S4265). A template naming its own guid is obeyed.
    #>
    param([string[]] $Template, [bool] $IsClaudeCli = $false)
    $elements = @($Template | ForEach-Object { [string]$_ })
    $own = [array]::IndexOf($elements, '--session-id')
    if ($own -ge 0) {
        $given = [guid]::Empty
        if ($own + 1 -lt $elements.Count -and [guid]::TryParse($elements[$own + 1], [ref]$given)) { return $given.ToString() }
        return $null
    }
    if ($IsClaudeCli -and @($elements | Where-Object { $_ -in @('--resume', '-r', '--continue', '-c') }).Count -gt 0) { return $null }
    # S0014: rule 29 requires an agent id of its own even when the CLI does not list --session-id
    return [guid]::NewGuid().ToString()
}

function Invoke-ChildLeaseClaim {
    <#
        Claim one ticket for the child about to be launched under -SessionId, for the picks that do
        not come out of the claiming ranking (an explicit id, a context-handoff relaunch). Returns the
        same shape spec-next-preflight.ps1 -Claim attaches as `lease`: outcome claimed / already-mine
        / claim-lost / claim-error, plus the handoff path a later release can prove ownership with.
    #>
    param([string] $Id, [string] $SessionId, [string] $Runtime = '', [string] $Model = '')
    $envName = Get-SzaEnvName 'AGENT_ID'
    $rtVar = Get-SzaEnvName 'AGENT_RUNTIME'
    $modVar = Get-SzaEnvName 'AGENT_MODEL'
    $prior = [System.Environment]::GetEnvironmentVariable($envName)
    $priorRt = [System.Environment]::GetEnvironmentVariable($rtVar)
    $priorSzaRt = $env:SZA_AGENT_RUNTIME
    $priorMod = [System.Environment]::GetEnvironmentVariable($modVar)
    $priorSzaMod = $env:SZA_AGENT_MODEL
    $raw = @()
    $code = $null
    try {
        # The child pwsh inherits this process's environment at spawn, so the claim speaks as the
        # child; the runner's own identity is restored at once.
        [System.Environment]::SetEnvironmentVariable($envName, $SessionId)
        if (-not [string]::IsNullOrWhiteSpace($Runtime)) {
            [System.Environment]::SetEnvironmentVariable($rtVar, $Runtime)
            $env:SZA_AGENT_RUNTIME = $Runtime
        }
        if (-not [string]::IsNullOrWhiteSpace($Model)) {
            [System.Environment]::SetEnvironmentVariable($modVar, $Model)
            $env:SZA_AGENT_MODEL = $Model
        } else {
            [System.Environment]::SetEnvironmentVariable($modVar, $null)
            $env:SZA_AGENT_MODEL = $null
        }
        $raw = @(& pwsh -NoProfile -File $leaseScript -Verb Claim -Id $Id -Reason ("run-spec-queue {0}" -f $Instance) -Json 2>$null)
        $code = $LASTEXITCODE
    } catch {
        $code = $null
    } finally {
        [System.Environment]::SetEnvironmentVariable($envName, $prior)
        [System.Environment]::SetEnvironmentVariable($rtVar, $priorRt)
        $env:SZA_AGENT_RUNTIME = $priorSzaRt
        [System.Environment]::SetEnvironmentVariable($modVar, $priorMod)
        $env:SZA_AGENT_MODEL = $priorSzaMod
    }
    $payload = $null
    $jsonLine = @($raw | ForEach-Object { [string]$_ } | Where-Object { $_.Trim().StartsWith('{') } | Select-Object -Last 1)
    if ($jsonLine.Count -gt 0) {
        try { $payload = $jsonLine[0] | ConvertFrom-Json } catch { $payload = $null }
    }
    $outcome = if ($code -eq 0) {
        if ($payload -and $payload.outcome) { [string]$payload.outcome } else { 'claimed' }
    } elseif ($code -eq 3) { 'claim-lost' } else { 'claim-error' }
    return [pscustomobject]@{
        outcome      = $outcome
        exit_code    = $code
        session_id   = $SessionId
        handoff_path = $(if ($payload -and $payload.PSObject.Properties.Name -contains 'handoffPath') { [string]$payload.handoffPath } else { $null })
        held_by      = $(if ($payload -and $payload.PSObject.Properties.Name -contains 'heldBy') { [string]$payload.heldBy } else { $null })
    }
}

function Undo-ChildLeaseClaim {
    <#
        Give back a reservation whose child will not be launched now (the usage-limit wait). The
        handoff written by the claim is the ownership proof Release accepts from a caller that is not
        the owner; -Force is the fallback when no handoff came back, and is honest here because the
        owning process has never existed.
    #>
    param([string] $Id, $Lease)
    if (-not (Test-SzaFileDoPath -Path $leaseScript)) { return }
    $relArgs = @('-NoProfile', '-File', $leaseScript, '-Verb', 'Release', '-Id', $Id)
    if ($Lease.session_id) { $relArgs += @('-ExpectedSessionId', [string]$Lease.session_id) }
    if ($Lease.handoff_path) { $relArgs += @('-Handoff', [string]$Lease.handoff_path) } else { $relArgs += '-Force' }
    & pwsh @relArgs *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("  run-spec-queue: could not release the reservation on {0} - it expires on its own." -f $Id) -ForegroundColor DarkYellow
    }
}

function Add-RunRecord {
    <#
        The journal row, written from one place. A run that never launched a child records a row just
        as a finished one does, and a second copy of this shape is how two exits drift into disagreeing
        about what a row means.
    #>
    param(
        [string] $Id,
        [string] $ChildModel,
        [string] $StatusBefore,
        [string] $StatusAfter,
        [bool] $Moved,
        [string] $Outcome,
        $ExitCode,
        [int] $Minutes,
        [string] $Complexity = '',
        $Usage = $null,
        [string] $SpecHash = '',
        [bool] $Progressed = $false,
        $SummarySnapshot = $null,
        [string] $LogFileRel = '',
        $DomainDrift = $null,
        [string] $LaunchBackend = '',
        [string] $FallbackReason = ''
    )
    $record = [pscustomobject][ordered]@{
        id           = $Id
        model        = $ChildModel
        # Beside model, because it explains that field and nothing else. The instance already
        # distinguishes the journals by file name, but that answers "who wrote this", while
        # comparing two rules asks "which rule chose the model". The two answers agree only until
        # an instance is re-pointed or a run is launched by hand, and then they disagree silently.
        policy       = $ModelPolicy
        # The level the spec declared AT LAUNCH, '' when it declared none. Without it a run's model
        # cannot be told apart as "the level said so" or "the old rule said so", and the outcome per
        # level - the only evidence that a cheaper model earned its share - could not be read back.
        complexity   = $Complexity
        statusBefore = $StatusBefore
        statusAfter  = $StatusAfter
        moved        = $Moved
        outcome      = $Outcome
        exitCode     = $ExitCode
        minutes      = $Minutes
        finishedAt   = (Get-Date).ToString('s')
    }
    if ($null -ne $Usage) {
        Add-Member -InputObject $record -NotePropertyName 'usage' -NotePropertyValue ([pscustomobject]$Usage.usage)
        if ($null -ne $Usage.costUsd) {
            Add-Member -InputObject $record -NotePropertyName 'costUsd' -NotePropertyValue $Usage.costUsd
            Add-Member -InputObject $record -NotePropertyName 'priceAsOf' -NotePropertyValue $Usage.priceAsOf
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($SpecHash)) {
        Add-Member -InputObject $record -NotePropertyName 'specHash' -NotePropertyValue $SpecHash
    }
    if ($Progressed) {
        # Written true only (TASK-FLOW 0.71 section 47 item E): rows without the key read as before.
        Add-Member -InputObject $record -NotePropertyName 'progressed' -NotePropertyValue $true
    }
    if ($null -ne $SummarySnapshot) {
        if ($SummarySnapshot.summary) {
            Add-Member -InputObject $record -NotePropertyName 'finalSummary' -NotePropertyValue ([string]$SummarySnapshot.summary)
        }
        if ($SummarySnapshot.checks) {
            Add-Member -InputObject $record -NotePropertyName 'finalChecks' -NotePropertyValue ([string]$SummarySnapshot.checks)
        }
        if ($SummarySnapshot.next) {
            Add-Member -InputObject $record -NotePropertyName 'finalNext' -NotePropertyValue ([string]$SummarySnapshot.next)
        }
        if ($SummarySnapshot.lines -and @($SummarySnapshot.lines).Count -gt 0) {
            Add-Member -InputObject $record -NotePropertyName 'finalLines' -NotePropertyValue ([string[]]@($SummarySnapshot.lines))
        }
        if ([int]$SummarySnapshot.changedFiles -gt 0) {
            Add-Member -InputObject $record -NotePropertyName 'changedFiles' -NotePropertyValue ([int]$SummarySnapshot.changedFiles)
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($LogFileRel)) {
        Add-Member -InputObject $record -NotePropertyName 'logFile' -NotePropertyValue $LogFileRel
    }
    if ($null -ne $DomainDrift) {
        Add-Member -InputObject $record -NotePropertyName 'domainDrift' -NotePropertyValue $DomainDrift
    }
    if (-not [string]::IsNullOrWhiteSpace($LaunchBackend)) {
        Add-Member -InputObject $record -NotePropertyName 'launchBackend' -NotePropertyValue $LaunchBackend
    }
    if (-not [string]::IsNullOrWhiteSpace($FallbackReason)) {
        Add-Member -InputObject $record -NotePropertyName 'fallbackReason' -NotePropertyValue $FallbackReason
    }
    $results.Add($record)
    # A row that cannot be written must not end the loop. This runs after the child is gone, so the
    # work is done and the ticket has moved; $ErrorActionPreference is 'Stop', and an unguarded
    # append here took the whole instance down after a 9-minute child (L0279, 2026-10-29) and
    # left the pass reported as child-failed. The row stays in $results for the summary, and the
    # warning says it is missing from the journal.
    try {
        Confirm-RunDir
        Add-SzaFileDoText -Path $journal -Content (($record | ConvertTo-Json -Compress) + [Environment]::NewLine) -NoBom
    } catch {
        Write-Host ("  run-spec-queue: could not journal {0} - {1}" -f $Id, $_.Exception.Message) -ForegroundColor DarkYellow
    }
    return $record
}

function Test-CompileCheckRepoWide {
    <#
        True when commands.compileCheck invokes a repo-wide compiler or daemon command
        (gradle/gradlew, dotnet build *.sln/.slnx, or tsc) that must serialize under a Build lock
        across disjoint concurrent passes (CANONR-1200).
    #>
    param([string] $Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    return [bool]($Command -match '(?i)(?:^|[\s/\\;&|])(?:gradlew?(?:\.bat|\.cmd)?|tsc(?:\.cmd|\.ps1)?)(?:$|[\s;&|])|\bdotnet(?:\.exe)?\s+build\b[^\r\n;&|]*\.slnx?\b')
}

function Get-CompileCheckBuildLockNames {
    <#
        Returns the Build lock name(s) to acquire around commands.compileCheck during a disjoint
        concurrent pass:
          - @() when DomainMode is not 'disjoint', command is not repo-wide, or BuildDomains is empty
            (e.g. Code.Scripts / Code.Canon only).
          - @('Build') when repo-wide (-RepoWide, dotnet build *.sln/.slnx, bare 'Build', or multiple
            build domains).
          - @('Build.<Name>') when exactly one paired build domain is present.
    #>
    param(
        [string] $Command,
        [string] $DomainMode = '',
        [AllowEmptyCollection()][string[]] $BuildDomains = @(),
        [switch] $RepoWide
    )
    if ($DomainMode -cne 'disjoint') { return [string[]]@() }
    if (-not $RepoWide -and -not (Test-CompileCheckRepoWide -Command $Command)) { return [string[]]@() }
    $cleanBuilds = [string[]]@(@($BuildDomains) | ForEach-Object { [string]$_ } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
    if ($cleanBuilds.Count -eq 0) { return [string[]]@() }
    if ($RepoWide -or $cleanBuilds.Count -gt 1 -or ($cleanBuilds -ccontains 'Build') -or ($Command -match '(?i)\bdotnet(?:\.exe)?\s+build\b[^\r\n;&|]*\.slnx?\b')) {
        return [string[]]@('Build')
    }
    if ($cleanBuilds.Count -eq 1 -and $cleanBuilds[0] -match '^Build\..+') {
        return [string[]]@($cleanBuilds[0])
    }
    return [string[]]@('Build')
}

function Invoke-PassCompileCheckWithLock {
    <#
        Execute commands.compileCheck while holding the paired Build.<Name> or bare Build lock
        when SZA_PASS_DOMAIN_MODE=disjoint and the command requires a Build lock. Skips locking
        when buildDomains is empty (Code.Scripts, Code.Canon) or outside disjoint mode.
    #>
    param(
        [Parameter(Mandatory)][string] $Command,
        [string] $DomainMode,
        [AllowEmptyCollection()][string[]] $BuildDomains = @(),
        [string] $Reason = 'compileCheck',
        [int] $WaitTimeoutSeconds = 900,
        [switch] $RepoWide,
        [string] $AgentLockScript = '',
        [scriptblock] $InvokeScript = $null,
        [scriptblock] $LockAcquire = $null,
        [scriptblock] $LockRelease = $null
    )
    if (-not $PSBoundParameters.ContainsKey('DomainMode')) {
        $DomainMode = [string]$env:SZA_PASS_DOMAIN_MODE
    }
    $lockNames = @(Get-CompileCheckBuildLockNames -Command $Command -DomainMode $DomainMode -BuildDomains $BuildDomains -RepoWide:$RepoWide)
    $lockName = if ($lockNames.Count -gt 0) { [string]$lockNames[0] } else { '' }

    $runCmd = {
        if ($null -ne $InvokeScript) {
            $res = @(& $InvokeScript $Command)
            if ($res.Count -eq 1 -and $res[0] -is [int]) { return [int]$res[0] }
            $last = Get-Variable -Name LASTEXITCODE -Scope Global -ValueOnly -ErrorAction Ignore
            if ($null -ne $last) { return [int]$last }
            return 0
        }
        & pwsh -NoProfile -Command $Command
        $last = Get-Variable -Name LASTEXITCODE -Scope Global -ValueOnly -ErrorAction Ignore
        if ($null -ne $last) { return [int]$last }
        return 0
    }

    if (-not $lockName) {
        $code = [int](& $runCmd)
        return [pscustomobject]@{ Ran = $true; ExitCode = $code; Locked = $false; LockName = ''; Reason = 'no-lock' }
    }

    if ($null -eq $LockAcquire -or $null -eq $LockRelease) {
        $resolvedLockScript = if ($AgentLockScript) { $AgentLockScript } elseif ($PSScriptRoot) { Join-Path $PSScriptRoot '..\locks\agent-lock.ps1' } else { '' }
        if (-not $resolvedLockScript) {
            throw 'Invoke-PassCompileCheckWithLock: agent-lock.ps1 path is unavailable.'
        }
        if (-not (Test-Path -LiteralPath 'Function:\Enter-AgentLock') -or -not (Test-Path -LiteralPath 'Function:\Exit-AgentLock')) {
            . $resolvedLockScript
        }
    }

    $acq = if ($null -ne $LockAcquire) {
        & $LockAcquire $lockName $Reason $WaitTimeoutSeconds
    } else {
        Enter-AgentLock -Name $lockName -Reason $Reason -Wait -WaitTimeoutSeconds $WaitTimeoutSeconds
    }
    if ($null -eq $acq -or -not [bool]$acq.Acquired) {
        return [pscustomobject]@{ Ran = $false; ExitCode = 1; Locked = $false; LockName = $lockName; Reason = 'lock-refused' }
    }

    $exitCode = 1
    try {
        $exitCode = [int](& $runCmd)
    } finally {
        if ($null -ne $LockRelease) {
            & $LockRelease $lockName $exitCode
        } else {
            Exit-AgentLock -Name $lockName -ExitCode $exitCode -Reason $Reason
        }
    }
    return [pscustomobject]@{ Ran = $true; ExitCode = $exitCode; Locked = $true; LockName = $lockName; Reason = 'locked' }
}

function Resolve-RunOutcome {
    <#
        What a finished child actually was, and whether the ticket moved - decided in one place so
        the journal, the summary colour and the idle series cannot read the same run differently.

        S2873. The exit code used to be journalled and never read: $outcome started at 'ok' and only
        three branches ever rewrote it, none of them the ordinary "the child started and failed".
        Such a run fell through to the elapsed-time guess below and was filed as an idle ticket.
        Measured over 985 journal rows on 2026-09-10, 68 of them (6.9%) described a failed child
        under another name - and 10 of those kept 'ok', which IS an idle outcome here, so a run the
        RUNNER failed pushed the ticket towards being passed over by automatic ranking. S1565 was
        held as [idle 2, ok] on the strength of one such row that same morning.

        The order of the rules is the point:

        1. An established verdict is never overwritten. 'timeout', 'ceiling-hit', 'idle-stall', 'claim-lost',
           'claim-lost-before-launch', 'launch-failed' and 'limit-hit' all observed the child itself,
           and a killed process's exit code is a consequence of the kill rather than a diagnosis of it.
        2. A usage limit (-LimitHit, decided by the caller from the child's transcript, S4265) is
           'limit-hit', and it is set BEFORE the exit code is read. A child that ended on the limit
           exits non-zero, so read the other way round it would be filed as a failure of the ticket,
           and two such rows in a row are what took tickets out of automatic ranking. A child the
           runner killed on its timeout takes the same name when its last act was the limit: the
           limit is why it made no more progress.
           When the pass moved the ticket and exited non-zero (CANONR-0455), a detected usage limit
           still classifies as 'limit-hit' (preserving Moved = $true and writing the provider hold)
           instead of 'child-failed'. A moved pass that exited 0 or ended in 'context-handoff' keeps
           its non-limit outcome.
        3. A non-zero exit is 'child-failed', except when the pass closed the ticket (moved is true and
           StatusAfter is 'Implemented' or 'Verified') without a provider limit or provider outage
           (TASK-FLOW 0.61: CLI teardown failures after a closing move stay 'ok', with exitCode preserved).
        4. Otherwise the pre-existing guess: a child that exited quickly having changed nothing
           usually lost its claim to a parallel instance.

        Moved is false on a lost claim (the sibling working the ticket wrote the status this run
        would otherwise report as its own) and also on an EMPTY StatusAfter: two rows in that same
        journal recorded 'Draft -> "", moved: true' for children killed mid-run, because
        Get-TicketStatus could not read the catalog and '' differs from every real status. An
        unreadable status is a missing reading, not a move - and moved outranks the outcome in every
        consumer, so renaming those rows without this would leave them reading as successes.

        A pass that moved the ticket and then met the limit is not a limit hit (TASK-FLOW 0.50): the
        provider served the pass that moved it, the next launch meets the wall and holds it, and the
        move still ends the idle series of that ticket.

        A progressed pass (TASK-FLOW 0.71 section 47 item E) ticked more counted steps than the launch
        found, with the status unchanged: its outcome stays 'ok', never 'no-progress'.

        An honest out-of-lane yield (-SelfYield, TASK-FLOW 0.73 section 49 item C) classifies as
        'self-yield' when the child exited 0, no higher-precedence outcome applies, and StatusAfter
        is Partial or Broken - before the short unmoved no-progress guess.

        A clean domain drift requeue (-DriftRequeue, TASK-FLOW 0.89 section 64 item E) classifies as
        'drift-requeue' after self-yield and before the short unmoved no-progress guess when the
        child exited 0 and StatusAfter is In Progress or Partial.
    #>
    param(
        [string] $Outcome,
        $ExitCode,
        [string] $StatusBefore,
        [string] $StatusAfter,
        [int] $ElapsedSeconds,
        [switch] $LimitHit,
        [switch] $ProviderErrorHit,
        [switch] $Progressed,
        [switch] $SelfYield,
        [switch] $DriftRequeue,
        [switch] $DeviceWait,
        [switch] $CrossAudit,
        [bool] $CrossAuditPass = $false,
        [bool] $CrossAuditBounce = $false,
        [bool] $CrossAuditReadOnlyViolation = $false
    )

    # Moved is decided first: a pass that moved the ticket is never a limit hit (TASK-FLOW 0.50).
    $moved = $true
    if ($Outcome -like 'claim-lost*' -or [string]::IsNullOrWhiteSpace($StatusAfter)) {
        $moved = $false
    } else {
        $moved = ($StatusBefore -ne $StatusAfter)
    }

    $resolved = $Outcome
    $nonZeroExit = ($null -ne $ExitCode -and [int]$ExitCode -ne 0)
    # 'ceiling-hit' is the runner's own stop, as 'timeout' is: a limit or an outage the child's last act shows still
    # names the run (TASK-FLOW 0.47 section 23 item B, kept by 0.56 section 32 item B).
    # CANONR-0455: a mid-pass usage limit after a status move with a non-zero exit also classifies as 'limit-hit'
    # while preserving Moved = $true so the provider hold is written immediately and no false child-failed is logged.
    if ($LimitHit -and (
        (-not $moved -and $resolved -in @('ok', 'timeout', 'child-failed', 'context-handoff', 'ceiling-hit', 'idle-stall')) -or
        ($moved -and $nonZeroExit -and $resolved -in @('ok', 'timeout', 'child-failed', 'ceiling-hit', 'idle-stall'))
    )) {
        $resolved = 'limit-hit'
    }
    if ($ProviderErrorHit -and $resolved -in @('ok', 'timeout', 'child-failed', 'context-handoff', 'ceiling-hit', 'idle-stall')) {
        $resolved = 'provider-error'
    }
    if ($resolved -eq 'ok') {
        if ($CrossAudit) {
            if ($CrossAuditReadOnlyViolation) {
                $resolved = 'readOnlyViolation'
            } elseif ($null -ne $ExitCode -and [int]$ExitCode -ne 0) {
                $resolved = 'child-failed'
            } elseif ($null -ne $ExitCode -and [int]$ExitCode -eq 0) {
                if ($CrossAuditBounce -and $moved -and $StatusAfter -in @('Partial', 'Broken')) {
                    $resolved = 'cross-audit-bounce'
                } elseif (($CrossAuditPass -or ($StatusBefore -eq 'Implemented' -and $StatusAfter -eq 'Verified')) -and $StatusAfter -in @('Implemented', 'Verified', 'BlockNeedUserTest')) {
                    $resolved = 'cross-audit-pass'
                } else {
                    $resolved = 'no-progress'
                }
            } else {
                $resolved = 'no-progress'
            }
        } elseif ($null -ne $ExitCode -and [int]$ExitCode -ne 0) {
            if ($LimitHit -or -not ($moved -and $StatusAfter -in @('Implemented', 'Verified'))) {
                $resolved = 'child-failed'
            }
        } elseif ($DeviceWait -and -not $moved -and -not [string]::IsNullOrWhiteSpace($StatusAfter)) {
            # The emulator slot wait ran out (TASK-FLOW 0.91 section 66 item D): neutral, never 'no-progress'.
            $resolved = 'device-wait'
        } elseif ($SelfYield -and $null -ne $ExitCode -and [int]$ExitCode -eq 0 -and $StatusAfter -in @('Partial', 'Broken')) {
            $resolved = 'self-yield'
        } elseif ($DriftRequeue -and $null -ne $ExitCode -and [int]$ExitCode -eq 0 -and $StatusAfter -in @('In Progress', 'Partial')) {
            $resolved = 'drift-requeue'
        } elseif ($StatusBefore -eq $StatusAfter -and $ElapsedSeconds -lt 120 -and -not $Progressed) {
            $resolved = 'no-progress'
        }
    }

    return [pscustomobject]@{ Outcome = $resolved; Moved = $moved }
}

function Read-ContextHandoff {
    <#
        The context-handoff marker a child left on its way out, or $null (FastMediaSorter S4264).

        A runner child carries its whole pipeline in one context and, unchecked, reached 808k tokens:
        measured over 2026-10-08..15, 37.4% of /spec-all requests ran above 300k and carried 58.6% of
        its cache_read. The child now checks its context at stage and phase boundaries and, past the
        threshold, writes `<tempDir>/<Id>/context-handoff.json` and ends. A phase boundary leaves the
        status unchanged, so without this branch the stop reads as an idle run and two in a row take
        the ticket out of automatic ranking.

        Only a marker written after this child started counts; a consumed marker is moved into the
        run dir so it can never be read twice.

        Reading is not believing: the caller passes the marker through Test-ContextHandoffClaim
        (_context-handoff.ps1), and one without a token figure at or above the minimum is no handoff.
    #>
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][datetime] $Since
    )
    $marker = Join-Path (Join-Path $tempDir $Id) 'context-handoff.json'
    if (-not (Test-SzaFileDoPath -Path $marker)) { return $null }
    $markedAt = (Get-SzaFileDoLastWriteTimeUtc -Path $marker).ToLocalTime()
    $data = $null
    try { $data = Get-SzaFileDoText -Path $marker | ConvertFrom-Json } catch { $data = $null }
    $consumed = Join-Path $runDir ("{0}-context-handoff-{1}.json" -f $Id, (Get-Date).ToString('yyyyMMdd-HHmmss'))
    try { Move-SzaFileDoReplace -Source $marker -Destination $consumed } catch { Remove-SzaFileDoItem -Path $marker -Permanent -NoUndo -IgnoreErrors }
    if ($markedAt -lt $Since) { return $null }
    if ($null -eq $data) { $data = [pscustomobject]@{ id = $Id } }
    return $data
}

function Read-DeviceWait {
    <#
        True when the pass left `<tempDir>/<Id>/device-wait.json` (TASK-FLOW 0.91 section 66 item D): the emulator slot
        wait of `android-device.ps1 boot` ran out. Consumed like the context-handoff marker: only a marker written after
        this child started counts, and it is moved into the run dir so it can never be read twice.
    #>
    param(
        [Parameter(Mandatory)][string] $Id,
        [Parameter(Mandatory)][datetime] $Since
    )
    $marker = Join-Path (Join-Path $tempDir $Id) 'device-wait.json'
    if (-not (Test-SzaFileDoPath -Path $marker)) { return $false }
    $markedAt = (Get-SzaFileDoLastWriteTimeUtc -Path $marker).ToLocalTime()
    $consumed = Join-Path $runDir ("{0}-device-wait-{1}.json" -f $Id, (Get-Date).ToString('yyyyMMdd-HHmmss'))
    try { Move-SzaFileDoReplace -Source $marker -Destination $consumed } catch { Remove-SzaFileDoItem -Path $marker -Permanent -NoUndo -IgnoreErrors }
    return ($markedAt -ge $Since)
}

# ---------------------------------------------------------------------------------------------
# Build the work list
# ---------------------------------------------------------------------------------------------

$explicit = @()
if ($Ids.Trim()) {
    # The @() is load-bearing. A pipeline that yields ONE element returns a scalar string, and
    # indexing a string returns a character - so a single-id run picked "S" out of "S2014" and then
    # looked up a ticket that does not exist. Caught by the smoke test, 2026-08-25.
    $explicit = @($Ids.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

$compactMode = ($Compact -or $env:SZA_PQ_COMPACT -ceq '1') -and -not $DryRun -and ($env:SZA_PQ_VERBOSE -cne '1')
$captureOutput = $Quiet -or $compactMode

if (-not $compactMode) {
    Write-Host ''
    Write-Host 'run-spec-queue' -ForegroundColor Cyan
    Write-Host ("  cli            : {0}" -f $claude)
    Write-Host ("  order          : {0}" -f $(if ($explicit.Count) { "explicit ($($explicit -join ', '))" } else { "$(Get-SzaPath 'releaseQueue' -Relative) via spec-next-preflight.ps1" }))
    Write-Host ("  prompt         : {0}" -f $PromptTemplate)
    if ($promptResolution.replaced) {
        Write-Host ("  prompt note    : /{0} is not a command here (no command or skill file) - sent the lifecycle skill instead; set runner.promptTemplate to change it" -f $promptResolution.command) -ForegroundColor DarkYellow
    }
    Write-Host ("  permission     : {0}" -f $PermissionMode)
    Write-Host ("  model policy   : {0}" -f $(
        switch ($ModelPolicy) {
            'tiered'  { "tiered ($StrongModel, $CheapModel for Implemented and tier 1-2)" }
            'shape'   { "shape (a spec's Complexity light/medium/hard picks haiku/sonnet/opus; without a recognised level $DefaultModel, the cheap statuses $CheapModel, always-strong statuses $StrongModel)" }
            'fixed'   { "fixed ($Model)" }
            'default' { 'CLI default' }
        }))
    Write-Host ("  timeout/ticket : {0} min" -f $TimeoutMinutes)
    Write-Host ("  max tickets    : {0}" -f $(if ($MaxTickets -gt 0) { $MaxTickets } else { 'until the queue is exhausted' }))
    Write-Host ("  instance       : {0}" -f $Instance)
    Write-Host ("  stop files     : {0}  (all instances)" -f $stopFileAll)
    Write-Host ("                   {0}  (this one)" -f $stopFileMine)
    Write-Host ("  limit hold     : {0}" -f $limitHoldPath)
    if ($trialContext) {
        Write-Host '  trial context  : ON (S0041) - Claude only: strict MCP plus the repository .mcp.json and filedo mcp (when on PATH), no Workflow/ScheduleWakeup/ReportFindings, 5-minute caching; flags require CLI support' -ForegroundColor Magenta
    }
    if ($leanPlugins) {
        Write-Host '  lean plugins   : ON (CANONR-0536) - Claude Code CLI children: every plugin but the canon''s, the synced account skills and the chart skill are off; needs --settings in the CLI' -ForegroundColor Magenta
    }
    if ($crossAudit) {
        Write-Host ("  cross-audit    : ON (CANONR-0623) - read-only review pass (author {0}/{1}, trigger {2}, bounce {3})" -f `
                $(if ($crossAuditImplAgent) { $crossAuditImplAgent } else { 'unknown' }),
                $(if ($crossAuditImplModel) { $crossAuditImplModel } else { 'unknown' }),
                $(if ($crossAuditTrigger) { $crossAuditTrigger } else { 'grade' }),
                $crossAuditBounce) -ForegroundColor Cyan
    }
    Write-Host ''
}

if ($DryRun) {
    # The dry run answers "what would this launch", so it runs the same pre-launch lease check the
    # real loop does and says which tickets would be skipped for it. Without this the one thing a
    # dry run cannot show is the one thing that decides whether a child starts at all.
    function Write-DryRunLeaseNote {
        param([string] $Id)
        $held = Get-LiveLeaseFor -Id $Id
        if ($null -eq $held) { return }
        if ($held.mine) {
            Write-Host ("      lease held by THIS instance - would launch anyway ('already-mine')." ) -ForegroundColor DarkGray
            return
        }
        Write-Host ("      HELD by session {0} on {1} - would skip, no child launched." -f `
                $held.sessionId, $held.host) -ForegroundColor Yellow
    }

    if ($explicit.Count) {
        $i = 1
        foreach ($id in $explicit) {
            $rec = Get-TicketRecord -Id $id
            $recComplexity = Get-TicketComplexity -Ticket $rec
            Write-Host ("  {0,2}. {1}  (status: {2}, tier {3}, complexity {4}) -> model {5}" -f `
                    $i, $id, $rec.status, $rec.tier, $(if ($recComplexity) { $recComplexity } else { 'none' }), (Select-ModelFor -Ticket $rec))
            Write-DryRunLeaseNote -Id $id
            $i++
        }
    } else {
        $next = Get-NextQueuedTicket -Exclude @()
        if ($next -and $next -ne 'PARSE_ERROR') {
            $nextComplexity = Get-TicketComplexity -Ticket $next
            Write-Host ("  next up: {0}  (status: {1}, tier {2}, complexity {3}) -> model {4}" -f `
                    $next.id, $next.status, $next.tier, $(if ($nextComplexity) { $nextComplexity } else { 'none' }), (Select-ModelFor -Ticket $next))
            Write-DryRunLeaseNote -Id ([string]$next.id)
            Write-Host '  the rest is re-ranked after every ticket, so only the head is knowable in advance.'
        } else {
            Write-Host '  nothing eligible.'
        }
    }
    # The same read the loop makes before a launch, so a dry run says "this would wait" rather
    # than listing a ticket that would not start.
    $dryHold = Get-LimitHoldState -Path $limitHoldPath
    if ($dryHold.Active) {
        Write-Host ("  usage limit hold: ACTIVE ({0}, set by '{1}') - a real run would launch nothing before {2}." -f `
                $(if ($dryHold.RateLimitType) { $dryHold.RateLimitType } else { 'usage' }), $dryHold.Instance,
                $dryHold.Until.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host 'run-spec-queue: dry run, nothing launched.' -ForegroundColor Yellow
    exit 0
}

# ---------------------------------------------------------------------------------------------
# The loop
# ---------------------------------------------------------------------------------------------

if ($StartDelaySeconds -gt 0) {
    $jitter = Get-Random -Minimum 0 -Maximum ($StartDelaySeconds + 1)
    Write-Host ("run-spec-queue: staggering {0}s before the first ranking." -f $jitter) -ForegroundColor DarkGray
    Wait-SzaFileDoDuration -Duration "${jitter}s"
}

# Reset the shared skip-cache so this run's first ranking answers every ticket for itself instead of
# trusting verdicts a sibling instance or an earlier run cached - see -KeepSkipCache above for why.
# Placed after the stagger so a staggered second instance does not immediately erase what the first
# one just re-derived in its own opening seconds.
if (-not $KeepSkipCache) {
    & pwsh -NoProfile -File $skipCache -Action reset | Out-Null
    if (-not $compactMode) {
        Write-Host "run-spec-queue: skip-cache reset for this run (-KeepSkipCache to skip)." -ForegroundColor DarkGray
    }
}

# $processed is the drop list (TASK-FLOW rule 24): a ticket that came back with the status it started
# with has no autonomous next step left, so the ranking never offers it again this run. A ticket that
# moved is NOT in it - it advanced, so it is ranked again. $handled counts the finished picks instead,
# which is what -MaxTickets and the "ticket N of M" line count: a moved ticket offered again is a pick.
$processed = New-Object System.Collections.Generic.List[string]
$handled = 0
$results = New-Object System.Collections.Generic.List[object]
$explicitIndex = 0
$ranAny = $false
$endedOnLimit = $false
# Context handoffs (Read-ContextHandoff): the ticket to relaunch next, and how many times each
# ticket has been handed back in this process. The cap keeps a child that crosses the threshold
# right after its own start from being relaunched forever. Only a marker that names a context of at least
# $script:ContextHandoffMinTokens counts as a handoff at all (Test-ContextHandoffClaim); the cap is the
# second line of defence behind that one. Only the child's own handoff is relaunched: a reached pass ceiling
# ends the pass (TASK-FLOW 0.56 section 32, ceiling-hit), and the ceiling measures the whole chain - what the
# chain's earlier launches spent is kept in $chainSpend until a launch is not relaunched.
$relaunchId = $null
$handoffCounts = @{}
$chainSpend = @{}
$providerErrorStreaks = @{}
$handoffCap = 2
$passCeiling = Get-SzaProfileValue 'runner.passCeiling'
# How often the running cost of a priced launch is read (TASK-FLOW 0.56 item E: at least every 15 seconds).
$passCostProbeSeconds = 15

while ($true) {

    $stopHits = @(Test-SzaFileDoPaths -Path @($stopFileMine, $stopFileAll))
    if ($stopHits[0]) {
        Write-Host ''
        Write-Host 'run-spec-queue: this instance was asked to stop - finishing here.' -ForegroundColor Yellow
        Remove-SzaFileDoItem -Path $stopFileMine -Permanent -NoUndo -IgnoreErrors
        break
    }
    if ($stopHits[1]) {
        Write-Host ''
        Write-Host 'run-spec-queue: shared stop file found - finishing here.' -ForegroundColor Yellow
        # Deliberately NOT removed: the other instances have to see it too. Whoever wrote it deletes it.
        break
    }

    if ($MaxTickets -gt 0 -and $handled -ge $MaxTickets) {
        Write-Host ''
        Write-Host ("run-spec-queue: reached -MaxTickets {0}." -f $MaxTickets) -ForegroundColor Yellow
        break
    }

    # --- pick the next id, and reserve it for the child in the same step ---------------------
    # The child's session id comes first: the reservation is made in that identity's name, so the
    # child's own /spec-all claim finds the lease already its own instead of racing a sibling for it.
    $plannedSessionId = Get-PlannedChildSessionId -Template $runnerArgsTemplate `
        -IsClaudeCli ($isClaudeChild -or [IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'claude')
    $id = $null
    $ticket = $null
    # The lease this runner took for the child before launching it; $null when it took none, which
    # puts the older pre-launch re-read and post-launch claim watch back in charge of the window.
    $reservation = $null
    # Where this pick came from, so a ticket that is handed back unlaunched goes back the way it
    # came (the usage-limit wait below, and a limit hit after the launch).
    $pickedFrom = 'queue'
    if ($relaunchId) {
        $pickedFrom = 'relaunch'
        $id = $relaunchId
        $relaunchId = $null
        $ticket = Get-TicketRecord -Id $id
    } elseif ($explicit.Count) {
        if ($explicitIndex -ge $explicit.Count) { break }
        $pickedFrom = 'explicit'
        $id = $explicit[$explicitIndex]
        $explicitIndex++
        $ticket = Get-TicketRecord -Id $id
        if ($ticket -and $ticket.id) { $id = [string]$ticket.id }
    } else {
        $ticket = Get-NextQueuedTicket -Exclude $processed.ToArray() -ClaimAs $plannedSessionId
        if ($ticket -eq 'PARSE_ERROR') { break }
        if (-not $ticket) {
            Write-Host ''
            Write-Host 'run-spec-queue: the queue has nothing else this run can pick up.' -ForegroundColor Yellow
            break
        }
        $id = $ticket.id
        if ($plannedSessionId -and ($ticket.PSObject.Properties.Name -contains 'lease')) { $reservation = $ticket.lease }
    }

    if ($plannedSessionId -and $pickedFrom -ne 'queue') {
        $claimModel = if ($ticket) { Select-ModelFor -Ticket $ticket } else { '' }
        $reservation = Invoke-ChildLeaseClaim -Id $id -SessionId $plannedSessionId -Runtime $script:RunnerChildRuntime -Model $claimModel
        if ($reservation.outcome -eq 'claim-lost') {
            Write-Host ''
            Write-Host ("  {0}: held by session {1} - not launching a child." -f $id, $reservation.held_by) -ForegroundColor Yellow
            $lostStatus = if ($ticket) { [string]$ticket.status } else { Get-TicketStatus -Id $id }
            [void](Add-RunRecord -Id $id -ChildModel (Select-ModelFor -Ticket $ticket) -StatusBefore $lostStatus `
                    -StatusAfter $lostStatus -Moved $false -Outcome 'claim-lost-before-launch' `
                    -ExitCode $null -Minutes 0 -Complexity (Get-TicketComplexity -Ticket $ticket))
            $processed.Add($id)
            $handled++
            continue
        }
    }
    if ($reservation -and $reservation.outcome -notin @('claimed', 'already-mine')) {
        # claim-error: the store could not be written. Not evidence the ticket is taken, so the run
        # goes ahead under the older checks rather than stalling the queue behind a transient.
        Write-Host ("  {0}: reservation for the child failed ({1}) - falling back to the pre-launch lease checks." -f $id, $reservation.outcome) -ForegroundColor DarkYellow
        $reservation = $null
    }

    # --- is the account under a usage limit? ----------------------------------------------
    # Read before EVERY launch, a restarted runner's first one included: the hold is the only memory
    # a restarted or parallel runner has of a limit that somebody else's child just hit, and the
    # watchdog restarts a fallen instance into exactly that wall.
    #
    # It sits after the pick and not before it so that an empty queue still ends the run at once
    # instead of sleeping first. The cost is a second ranking after a wait: a wait can be days, and
    # a ranking taken before it is stale - the ticket may have been taken by a sibling or moved. The
    # ticket is therefore handed back untouched, the wait runs, and the loop picks again.
    if ((Get-LimitHoldState -Path $limitHoldPath).Active) {
        # A wait can be days; a reservation held through it would hide the ticket from every
        # sibling for nothing. The next pick reserves afresh.
        if ($reservation) { Undo-ChildLeaseClaim -Id $id -Lease $reservation }
        if ($pickedFrom -eq 'relaunch') { $relaunchId = $id }
        elseif ($pickedFrom -eq 'explicit') { $explicitIndex-- }
        if ($ExitOnLimit) {
            # The dispatcher has another provider for this ticket; sleeping here would only keep it from them.
            $heldState = Get-LimitHoldState -Path $limitHoldPath
            Write-Host ("run-spec-queue: the {0} is in force until {1} - nothing launched, ending the run (-ExitOnLimit)." -f `
                    (Format-LimitKind $heldState.RateLimitType), $heldState.Until.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor Magenta
            $endedOnLimit = $true
            break
        }
        # False means a stop file appeared; the stop checks at the top of the loop act on it.
        [void](Wait-LimitHold -Path $limitHoldPath -StopFile @($stopFileMine, $stopFileAll) -Instance $Instance)
        continue
    }

    $statusBefore = if ($ticket) { [string]$ticket.status } else { Get-TicketStatus -Id $id }
    $ticketTitle = Get-TicketTitle -Ticket $ticket -Id $id
    $titleSuffix = if ($ticketTitle) { " - $ticketTitle" } else { '' }
    $childModel = Select-ModelFor -Ticket $ticket
    $childComplexity = Get-TicketComplexity -Ticket $ticket
    $gradeInfoBefore = Get-TicketComplexityInfo -Ticket $ticket

    # --- is it still free? ----------------------------------------------------------------
    # Only asked when the pick reserved nothing. A reservation IS the answer, and asking anyway
    # would be wrong as well as wasted: the lease names the child, not this runner, so the store
    # would report it as a sibling's and the ticket would be skipped for being ours.
    #
    # Without one, nothing reserves a ticket between the ranking and the launch below, and the gap
    # is a cold CLI start plus /spec-all stage 0a - tens of seconds. Re-read it here, where the
    # answer is one pwsh call old instead of a whole ranking old.
    #
    # A lease this instance already owns must NOT skip: it is usually what a killed child of ours
    # left behind, and skipping on it would hide the ticket from every later run. The child's own
    # claim answers 'already-mine' and carries on.
    $preLaunchLease = if ($reservation) { $null } else { Get-LiveLeaseFor -Id $id }
    if ($null -ne $preLaunchLease -and -not $preLaunchLease.mine) {
        Write-Host ''
        Write-Host ("  {0}: held by session {1} on {2} - not launching a child." -f `
                $id, $preLaunchLease.sessionId, $preLaunchLease.host) -ForegroundColor Yellow
        if ($preLaunchLease.reason) {
            Write-Host ("      holder's reason: {0}" -f $preLaunchLease.reason) -ForegroundColor DarkGray
        }
        [void](Add-RunRecord -Id $id -ChildModel $childModel -StatusBefore $statusBefore `
                -StatusAfter $statusBefore -Moved $false -Outcome 'claim-lost-before-launch' `
                -ExitCode $null -Minutes 0 -Complexity $childComplexity)
        $processed.Add($id)
        $handled++
        continue
    }

    $started = Get-Date

    if (-not $compactMode) {
        Write-Host ''
        Write-Host ('=' * 78) -ForegroundColor DarkGray
        Write-Host ("  {0}  [{1}]{2}   ticket {3} of {4}" -f $id, $statusBefore, $titleSuffix, ($handled + 1), $(if ($MaxTickets -gt 0) { $MaxTickets } else { '?' })) -ForegroundColor Cyan
        # The provider that took the ticket, so a pass of the subscription's claude, of claude-api (the plan's API credits) and of
        # z.ai (which echoes any model name back) is never anonymous: the dispatcher names it (SZA_PQ_AGENT), else the agent record
        # it passed, else the command this runner launches. Pure reads - the launch below is unchanged.
        $providerLabel = if (-not [string]::IsNullOrWhiteSpace($env:SZA_PQ_AGENT)) { $env:SZA_PQ_AGENT }
            elseif ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'name') -and [string]$script:AgentRecord.name) { [string]$script:AgentRecord.name }
            else { [IO.Path]::GetFileNameWithoutExtension($runnerCommand) }
        $bannerEffort = Resolve-ChildEffort -RecordEffort $recordEffort -Model $childModel
        Write-Host ("  started {0}   provider {1}   model {2}{3}{4}   fresh context - this is a new process" -f `
                $started.ToString('HH:mm:ss'), $providerLabel, $(if ($childModel) { $childModel } else { 'CLI default' }),
                $(if ($childComplexity) { " ($childComplexity)" } else { '' }),
                $(if ($bannerEffort) { "   effort $bannerEffort" } else { '' })) -ForegroundColor DarkGray
        Write-Host ('=' * 78) -ForegroundColor DarkGray
        try { $host.UI.RawUI.WindowTitle = "$id$titleSuffix | run-spec-queue ($Instance)" } catch { }
    } else {
        $providerLabel = if (-not [string]::IsNullOrWhiteSpace($env:SZA_PQ_AGENT)) { $env:SZA_PQ_AGENT }
            elseif ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'name') -and [string]$script:AgentRecord.name) { [string]$script:AgentRecord.name }
            else { [IO.Path]::GetFileNameWithoutExtension($runnerCommand) }
    }

    $pass = $null
    $identitySessionId = ''
    $proc = $null
    $passJob = $null
    $adbWatch = $null
    $canRelease = $true
    $exitCode = $null
    $outcome = 'ok'
    $logBody = ''
    $statusAfter = $statusBefore
    $ceilingBoundary = $null
    $idleStallVerdict = $null
    $cliBudget = $null
    $crossAuditConcurrent = $false
    $crossAuditGitBefore = @()
    $crossAuditReadOnlyCheck = $null
    $crossAuditRoViolation = $false
    $crossAuditRoDetail = ''
    $domainDriftState = $null
    $domainDriftAudit = $null
    $domainDriftRow = $null
    $usedSessionHost = $false
    $launchBackend = 'direct'
    $fallbackReason = ''
    $hostSessionId = ''
    $hostSessionLogPath = ''
    $hostFileDoExe = ''
    $hostSessionStopped = $false
    $stepMarks = $null
    $stepMarksAtStart = $null
    # The ceiling of this ticket's level, and what its handoff chain spent before this launch (HARNESS-PROFILE rule 17).
    $launchCeiling = Resolve-PassCeiling -Ceiling $passCeiling -Level $childComplexity
    $chainSpent = if ($chainSpend.ContainsKey($id)) { $chainSpend[$id] } else { $null }
    # The wait for the ticket's own long run is left out of the minutes below (TASK-FLOW 0.101 section 76).
    $longRun = New-LongRunAllowance -Dir (Join-Path (Join-Path $tempDir $id) 'long-run')
    try {
        # --- run it in its own process --------------------------------------------------------
        $ticketRec = if ($ticket -and $ticket.file) { $ticket } else { Get-TicketRecord -Id $id }
        $specPath = if ($ticketRec -and $ticketRec.file) { [string]$ticketRec.file } else { '' }
        $updateRel = if (-not [string]::IsNullOrWhiteSpace($update)) {
            if ($update.StartsWith($RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
                $update.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
            } else {
                $update.Replace('\', '/')
            }
        } else {
            'tools/harness/spec_catalog/update.ps1'
        }
        $prompt = $PromptTemplate
        $prompt = $prompt.Replace('{id}', $id).Replace('{Id}', $id).Replace('<id>', $id)
        $prompt = $prompt.Replace('{specPath}', $specPath).Replace('{specpath}', $specPath).Replace('<spec path>', $specPath)
        $prompt = $prompt.Replace('{repoRoot}', $RepoRoot).Replace('{reporoot}', $RepoRoot).Replace('<repo root>', $RepoRoot)
        $prompt = $prompt.Replace('{updatePath}', $updateRel).Replace('{updatepath}', $updateRel).Replace('<update.ps1 path>', $updateRel)
        if (-not $reservation) {
            Write-UnreservedLaunch -Id $id -Instance $Instance -RunDir $runDir `
                -Reason $(if ($plannedSessionId) { 'no-claim' } else { 'no-session-id' })
        }
        $managedSkill = Get-ManagedPassSkill -Prompt $PromptTemplate
        if ($managedSkill -and $reservation) {
            $pass = Initialize-PassBookkeeping -Id $id -Root $RepoRoot -TempDir $tempDir -SpecPath $specPath -NonClaude:(-not $isClaudeChild)
            $prompt = Add-PassBookkeepingPrompt -Prompt $prompt -Skill $managedSkill -Pass $pass
        }
        $identitySessionId = if ($reservation -and $reservation.session_id) { [string]$reservation.session_id } else { [string]$plannedSessionId }
        $prompt = Add-PassIdentityPrompt -Prompt $prompt -IsClaudeChild $isClaudeChild -TicketId $id `
                -SessionId $identitySessionId -AgentIdVar (Get-SzaEnvName 'AGENT_ID') -HasReservation ([bool]($reservation -and $reservation.session_id))
        # CANONR-0390: after a ceiling-hit the next pass is told to split, whatever the project's prompt template is.
        $splitLine = Get-CeilingSplitLine -TicketId $id -PreviousOutcome (Get-PreviousRunOutcome -Id $id)
        $prompt = Add-CeilingSplitPrompt -Prompt $prompt -Line $splitLine
        $splitAsk = if ($splitLine -and -not (Test-CeilingSplitInPrompt $prompt)) { $splitLine } else { '' }
        # CANONR-0619 (TASK-FLOW 0.73 section 49 item A): active launch lane context and brief honest-yield line.
        $parsedLaneInt = 0
        $laneRouteMax = if ($env:SZA_PQ_ROUTE_MAX -and [int]::TryParse($env:SZA_PQ_ROUTE_MAX, [ref]$parsedLaneInt) -and $parsedLaneInt -ge 0 -and $parsedLaneInt -le 100) {
            $parsedLaneInt
        } else {
            switch ($childComplexity) {
                'light'  { 39 }
                'medium' { 69 }
                default  { 100 }
            }
        }
        $laneAgentCeiling = if ($env:SZA_PQ_AGENT_CEILING -and [int]::TryParse($env:SZA_PQ_AGENT_CEILING, [ref]$parsedLaneInt) -and $parsedLaneInt -ge 0 -and $parsedLaneInt -le 100) {
            $parsedLaneInt
        } else { -1 }
        $laneTicketGrade = if ($env:SZA_PQ_TICKET_GRADE -and [int]::TryParse($env:SZA_PQ_TICKET_GRADE, [ref]$parsedLaneInt) -and $parsedLaneInt -ge 0 -and $parsedLaneInt -le 100) {
            $parsedLaneInt
        } else {
            $specGrade = Get-TicketComplexityGrade -Ticket $ticket
            if ($specGrade -ge 0 -and $specGrade -le 100) { $specGrade } else { 50 }
        }
        $laneLine = Get-PassLaneLine -Provider $providerLabel -Model $childModel -RouteMax $laneRouteMax -TicketGrade $laneTicketGrade -AgentCeiling $laneAgentCeiling
        $prompt = Add-PassLanePrompt -Prompt $prompt -Line $laneLine
        $laneAsk = if ($laneLine -and -not (Test-CeilingSplitInPrompt $prompt)) { $laneLine } else { '' }
        # CANONR-1264: in a managed Claude CLI pass the ticket grade goes to the preamble, not the system prompt.
        $isClaudeCli = $isClaudeChild -or ([IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'claude')
        $stablePrefix = $isClaudeCli -and (Test-PassStablePrefix)
        if ($stablePrefix -and $pass -and $laneAsk) {
            Add-PassPreambleLane -Pass $pass -Root $RepoRoot -TicketGrade $laneTicketGrade -RouteMax $laneRouteMax
            $laneAsk = Get-PassLaneLine -Provider $providerLabel -Model $childModel -RouteMax $laneRouteMax -TicketGrade $laneTicketGrade -AgentCeiling $laneAgentCeiling -GradeInPreamble
        }
        # CANONR-0623 (TASK-FLOW 0.74 section 50 item D): read-only cross-model audit prompt injection.
        $crossAuditLine = if ($crossAudit) {
            Get-CrossAuditLine -TicketId $id -ImplAgent $crossAuditImplAgent -ImplModel $crossAuditImplModel -Trigger $crossAuditTrigger -Bounce $crossAuditBounce
        } else { '' }
        $prompt = Add-CrossAuditPrompt -Prompt $prompt -Line $crossAuditLine
        $crossAuditAsk = if ($crossAuditLine -and -not (Test-CeilingSplitInPrompt $prompt)) { $crossAuditLine } else { '' }
        # CANONR-1151: stage milestone and concise 3-5 line final summary directive for all providers.
        $consoleDirective = Get-PassConsoleDirective
        $prompt = Add-PassConsolePrompt -Prompt $prompt -Line $consoleDirective
        $sessionId = $plannedSessionId

        $passDomainMode = [string]$env:SZA_PASS_DOMAIN_MODE
        $compileLockName = ''
        if ($passDomainMode -ceq 'disjoint') {
            $passCompileCheck = try { [string](Get-SzaProfileValue 'commands.compileCheck') } catch { '' }
            if (-not [string]::IsNullOrWhiteSpace($passCompileCheck) -and (Test-CompileCheckRepoWide -Command $passCompileCheck)) {
                $passBuildDomains = @()
                try {
                    $resolvedDomainClaim = Resolve-SzaTicketLockDomains -RepoPath $RepoRoot -SpecPath $specPath
                    if ($resolvedDomainClaim.exclusive) {
                        $passBuildDomains = [string[]]@('Build')
                    } else {
                        $passBuildDomains = [string[]]@($resolvedDomainClaim.buildDomains)
                    }
                } catch {
                    $passBuildDomains = [string[]]@('Build')
                }
                $compileLockNames = @(Get-CompileCheckBuildLockNames -Command $passCompileCheck -DomainMode $passDomainMode -BuildDomains $passBuildDomains)
                if ($compileLockNames.Count -gt 0) { $compileLockName = [string]$compileLockNames[0] }
            }
        }

        # Prepare shared pass environment (for both FileDO session host and direct ProcessStartInfo).
        $childRuntime = Resolve-ChildAgentRuntime -Provider $providerLabel -Command $runnerCommand
        $rtVar = Get-SzaEnvName 'AGENT_RUNTIME'
        $modVar = Get-SzaEnvName 'AGENT_MODEL'
        $instVar = Get-SzaEnvName 'QUEUE_INSTANCE'
        $enablePromptCaching5m = ($trialContext -and $isClaudeChild -and ($script:SessionHostConfig.Enabled -or (Test-ChildHelpLists '--strict-mcp-config')))
        <# SZA_PASS_TEMP: the child's TEMP and TMP, for a machine that keeps build scratch on a volume the antivirus scans
           asynchronously (a Windows Dev Drive). Read from this process first, then the owner's user value, so a worker
           started before the owner set it still honours it. Unset: the child inherits this runner's TEMP. #>
        $passTemp = [Environment]::GetEnvironmentVariable('SZA_PASS_TEMP')
        if (-not $passTemp) { $passTemp = [Environment]::GetEnvironmentVariable('SZA_PASS_TEMP', 'User') }
        $usablePassTemp = ''
        if ($passTemp) {
            try {
                New-SzaFileDoDirectory -Path $passTemp -Permanent
                $usablePassTemp = $passTemp
            } catch {
                Write-Host ("  temp           : SZA_PASS_TEMP '{0}' is not usable ({1}); the child keeps the runner's TEMP" -f $passTemp, $_.Exception.Message) -ForegroundColor Yellow
            }
        }
        $passEnvBundle = Build-SzaPassEnvironment `
            -AgentRecord $script:AgentRecord `
            -SessionId $sessionId `
            -AgentIdVar (Get-SzaEnvName 'AGENT_ID') `
            -RuntimeVar $rtVar `
            -ModelVar $modVar `
            -InstanceVar $instVar `
            -ChildRuntime $childRuntime `
            -ChildModel $childModel `
            -Instance $Instance `
            -TicketId $id `
            -Reservation $reservation `
            -CompileLockName $compileLockName `
            -Pass $pass `
            -EnablePromptCaching5m $enablePromptCaching5m `
            -PassTemp $usablePassTemp

        $logFile = $null
        $logFileRel = ''
        $rawResultSummary = ''
        $rawResultFilesCount = -1
        if ($captureOutput) {
            $logFile = Join-Path $runDir $(if ($agentScope) { "{0}.{1}.log" -f $id, $agentScope } else { "{0}.log" -f $id })
            $logFileRel = if ($logFile.StartsWith($RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
                $logFile.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
            } else { $logFile.Replace('\', '/') }
            if (-not $compactMode) {
                Write-Host ("  output -> {0}" -f $logFile) -ForegroundColor DarkGray
            }
        }

        if ($crossAudit) {
            $crossAuditConcurrent = Get-IsConcurrentRepo -Root $RepoRoot
            if (-not $crossAuditConcurrent) { $crossAuditGitBefore = @(Get-GitDirtyPaths -RepoRoot $RepoRoot) }
        }
        if (@(Get-PassAllowedDomains).Count -gt 0) {
            try {
                $domainDriftState = Start-DomainDriftWatch -RepoRoot $RepoRoot -Id $id -SpecPath $specPath
            } catch {
                $domainDriftState = $null
                Write-Host ("  run-spec-queue: domain drift watch failed to start for {0} - {1}" -f $id, $_.Exception.Message) -ForegroundColor DarkYellow
            }
        }
        <# Agent CLIs write UTF-8. A worker window opens in the OEM code page (cp866), where an inherited console shows
           their final message garbled, and .NET decodes a redirected stream with that same code page. Set just before the
           launch. A process without a console refuses the setting. #>
        try { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { }
        # CANONR-1268: before the launch, so the adb server is never a member of this pass's job.
        $adbWatch = Start-SzaPassAdbServer -RepoPath $RepoRoot -Ticket $id

        if ($script:SessionHostConfig.Enabled) {
            if (Test-SzaFileDoPath -Path $haltMarkerFile) {
                Remove-SzaFileDoItem -Path $haltMarkerFile -Permanent -NoUndo -IgnoreErrors
            }
            $hostStart = Start-SzaSessionHostPass `
                -SessionHostConfig $script:SessionHostConfig `
                -RepoRoot $RepoRoot `
                -Prompt $prompt `
                -TicketId $id `
                -TicketTitle $ticketTitle `
                -Model $childModel `
                -Env $passEnvBundle.Env `
                -SecretValues $passEnvBundle.SecretValues `
                -Sender ("pq-$Instance")
            if ($hostStart.ok) {
                $usedSessionHost = $true
                $launchBackend = 'filedoHost'
                $hostSessionId = $hostStart.sessionId
                $hostSessionLogPath = $hostStart.sessionLogPath
                $hostFileDoExe = $hostStart.exe
                Write-Host ("  launch backend: filedoHost (session={0}, profile={1})" -f $hostSessionId, $script:SessionHostConfig.Profile) -ForegroundColor Cyan
                $childRecord = [ordered]@{
                    schema         = 1
                    pid            = 0
                    startTicks     = 0
                    instance       = $Instance
                    ticket         = $id
                    title          = $ticketTitle
                    runnerPid      = $PID
                    startedAt      = (Get-Date).ToString('s')
                    launchBackend  = 'filedoHost'
                    sessionId      = $hostSessionId
                    sessionLogPath = $hostSessionLogPath
                    filedoExe      = $hostFileDoExe
                }
                Confirm-RunDir
                Write-SzaActiveChildRecord -RunChildPath $activeChildFile -TempChildPath $tempActiveChildFile -Record $childRecord
                $waitHost = Wait-SzaSessionHostPass `
                    -SessionId $hostSessionId `
                    -FileDoExe $hostFileDoExe `
                    -InitialState $hostStart.state `
                    -SessionLogPath $hostSessionLogPath `
                    -LogFile ([string]$logFile) `
                    -CaptureOutput ([bool]$captureOutput) `
                    -CompactMode ([bool]$compactMode) `
                    -TicketId $id `
                    -TitleSuffix $titleSuffix `
                    -StatusBefore $statusBefore `
                    -Started $started `
                    -TimeoutMinutes $TimeoutMinutes `
                    -StatusGraceMinutes $StatusGraceMinutes `
                    -LaunchCeiling $launchCeiling `
                    -ChainSpent $chainSpent `
                    -LongRun $longRun `
                    -Reservation $reservation `
                    -LeaseScript $leaseScript `
                    -LeaseDir (Get-LeaseStoreDir) `
                    -HaltMarkerPath $haltMarkerFile `
                    -SecretValues $passEnvBundle.SecretValues `
                    -GetTicketStatusCallback { param($tid) Get-WatchedTicketStatus -Id $tid } `
                    -GetStepMarkCountCallback { param($tid) Get-WatchedStepMarkCount -Id $tid } `
                    -UpdateLeaseHeartbeatCallback { param($tid, $ls, $ld, $res) Update-PassLeaseHeartbeat -Id $tid -LeaseScript $ls -LeaseDir $ld -Reservation $res } `
                    -OnLogPathChanged {
                        param($newLogPath)
                        $hostSessionLogPath = $newLogPath
                        $childRecord.sessionLogPath = $newLogPath
                        try { Write-SzaActiveChildRecord -RunChildPath $activeChildFile -TempChildPath $tempActiveChildFile -Record $childRecord } catch { }
                    }
                $outcome = $waitHost.Outcome
                $exitCode = $waitHost.ExitCode
                $logBody = $waitHost.LogBody
                $hostSessionStopped = $waitHost.SessionStopped
                $hostSessionLogPath = $waitHost.SessionLogPath
                $ceilingBoundary = $waitHost.CeilingBoundary
                $stepMarks = $waitHost.StepMarks
                $stepMarksAtStart = $waitHost.StepMarksAtStart
            } else {
                $launchBackend = 'direct'
                $fallbackReason = $hostStart.fallbackReason
                Write-Host ("  launch backend: direct (fallback: {0})" -f $fallbackReason) -ForegroundColor DarkYellow
            }
        }

        if (-not $usedSessionHost) {
        if (-not $claude) {
            throw "instance '$Instance' fallback CLI '$runnerCommand' was not found on PATH."
        }
        $childArgs = @(Expand-ChildArgs -Template $runnerArgsTemplate -Prompt $prompt `
                -Mode $PermissionMode -Model $childModel -Effort (Resolve-ChildEffort -RecordEffort $recordEffort -Model $childModel))

        # S4265: the child runs under a session id the runner chose, so that if it ends on the usage
        # limit its transcript is found by that name and never by guessing the CLI's project directory.
        # Appended AFTER the template is expanded, so every runner.instances.*.argsTemplate stays as its
        # owner wrote it. Not added when the template already names a session, or resumes one (the CLI
        # refuses --session-id beside --resume), or when the CLI does not list the flag in its --help.
        # The id itself was chosen before the pick (Get-PlannedChildSessionId), because the reservation
        # above was made in its name.
        if ($sessionId -and (Test-ChildTakesSessionId) -and [array]::IndexOf($childArgs, '--session-id') -lt 0) {
            $childArgs += @('--session-id', $sessionId)
        }

        # Claude in Chrome: an interactive session turns it on from the user's claudeInChromeDefaultEnabled setting,
        # but a print-mode child (-p) never does - measured 2026-11-20 on CLI 2.1.329: 0 chrome tools without the flag,
        # 20 and the claude-in-chrome server connected with it. A robot gets what the owner's session has, so every child
        # started through the Claude Code CLI (Claude itself, or a provider reached through it) asks for it, unless its
        # template already names --chrome or --no-chrome, or the CLI's --help does not list the flag.
        if ($isClaudeCli -and [array]::IndexOf($childArgs, '--chrome') -lt 0 -and [array]::IndexOf($childArgs, '--no-chrome') -lt 0 -and (Test-ChildHelpLists '--chrome')) {
            $childArgs += '--chrome'
        }

        # CANONR-1264: working folder, environment, memory paths and git status move out of the system prompt.
        if ($isClaudeCli) {
            $childArgs = @(Add-PassStablePrefixFlag -ChildArgs $childArgs -HelpLists (Test-ChildHelpLists '--exclude-dynamic-system-prompt-sections'))
        }

        # CANONR-1505: a Codex pass hears the messages of other agents only when its FileDO server knows the pass.
        if ([IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'codex' -or @($childArgs) -match '(?i)[\\/]codex\.js$') {
            $childArgs = @(Add-PassCodexMessageIdentity -ChildArgs $childArgs)
        }

        # The cost ceiling judges a Claude launch whose running cost the runner can compute (HARNESS-PROFILE rule 17), and
        # the CLI enforces it too: --max-budget-usd with what is left of it for the chain (TASK-FLOW 0.56 item E), so a
        # launch stops at the line even between two probes. Not for z.ai and the like, which the CLI would price as Claude.
        $priceLaunch = $null -ne $launchCeiling -and $null -ne $launchCeiling.usd -and $providerLabel -in @('claude', 'claude-api') -and $sessionId
        if ($priceLaunch -and $isClaudeCli -and [array]::IndexOf($childArgs, '--max-budget-usd') -lt 0 -and (Test-ChildHelpLists '--max-budget-usd')) {
            $cliBudget = Get-PassCeilingBudget -Ceiling $launchCeiling -Spent $chainSpent
            if ($null -ne $cliBudget) {
                $childArgs += @('--max-budget-usd', $cliBudget.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture))
            }
        }

        # S0041's context trial, appended after the template like the session id above, and only on a
        # Claude child whose own --help names the flag. --strict-mcp-config drops bulky user-scope
        # servers, keeping the repository's .mcp.json (if any) and adding `filedo mcp` when `filedo` is
        # on PATH and not already declared in .mcp.json (CANONR-0762); a missing `filedo` or write error
        # fails soft so the pass still starts normally. The disallowed tools are the three whose
        # instructions the study measured at 12.4k of every session start.
        if ($trialContext -and $isClaudeChild) {
            if (Test-ChildHelpLists '--strict-mcp-config') {
                $childArgs += '--strict-mcp-config'
                $templateHasMcpConfig = ([array]::IndexOf($childArgs, '--mcp-config') -ge 0) -or (@($childArgs -cmatch '^--mcp-config=').Count -gt 0)
                if (-not $templateHasMcpConfig) {
                    $trialMcp = Resolve-TrialMcpConfigs -RepoRoot $RepoRoot -RunDir $runDir -TicketId $id
                    $mcpList = @($trialMcp.configs)
                    if ($mcpList.Count -gt 0) {
                        $childArgs += @('--mcp-config') + $mcpList
                    }
                    if ($trialMcp.reason -like 'write-failed:*') {
                        Write-Host ("  trial mcp      : filedo MCP config could not be written ({0}); continuing without it" -f $trialMcp.reason) -ForegroundColor Yellow
                    }
                }
            }
            if (Test-ChildHelpLists '--disallowedTools') {
                $denied = if ($Parallel) { @('ScheduleWakeup', 'ReportFindings') } else { @('Workflow', 'ScheduleWakeup', 'ReportFindings') }
                $childArgs += @('--disallowedTools') + $denied
            }
        }

        # CANONR-0536: the lean plugin set. Every Claude Code CLI child (the provider is not asked: claude, claude-api
        # and zai all re-read the same plugin list on each request) starts with an overlay that turns the owner's
        # other plugins and skills off. Added only on the CLI's own say-so (--help lists --settings), never beside a
        # --settings the template already names (the CLI takes the flag once, and the template's owner wins), and
        # fail-soft: no overlay, no change to the launch. The overlay is a file in the run folder, named by ticket, so
        # a pass's log folder shows exactly what the child was told.
        if ($leanPlugins -and $isClaudeCli) {
            $leanTemplateHasSettings = ([array]::IndexOf($childArgs, '--settings') -ge 0) -or (@($childArgs -cmatch '^--settings=').Count -gt 0)
            if ($leanTemplateHasSettings) {
                Write-Host "  lean plugins   : the argument template already names --settings; the child keeps the owner's plugins" -ForegroundColor Yellow
            }
            elseif (-not (Test-ChildHelpLists '--settings')) {
                Write-Host "  lean plugins   : the CLI's --help does not list --settings; the child keeps the owner's plugins" -ForegroundColor Yellow
            }
            else {
                $lean = New-LeanPassSettings -ClaudePath $claude -WorkingDirectory $RepoRoot
                if ($null -eq $lean) {
                    Write-Host "  lean plugins   : the CLI listed no plugin to turn off (or could not list them); the child keeps the owner's plugins" -ForegroundColor Yellow
                }
                else {
                    try {
                        New-SzaFileDoDirectory -Path $runDir -Permanent
                        $leanFile = Join-Path $runDir ("{0}.lean-settings.json" -f $id)
                        Set-SzaFileDoText -Path $leanFile -Content ([string]$lean.json) -Replace
                        $childArgs += @('--settings', $leanFile)
                        if (-not $compactMode) {
                            Write-Host ("  lean plugins   : {0} plugin(s) and {1} skill(s) off for {2} -> {3}" -f $lean.plugins, $lean.skills, $id, $leanFile) -ForegroundColor DarkGray
                        }
                    } catch {
                        Write-Host ("  lean plugins   : the overlay could not be written ({0}); the child keeps the owner's plugins" -f $_.Exception.Message) -ForegroundColor Yellow
                    }
                }
            }
        }

        # S0140: what the runner adds to a child - the opt-in of a parallel pass, the request to grade an ungraded
        # ticket, and the request for a short final message - rides in the system prompt, never in the prompt: words
        # after `/spec-all <id>` reach the command as part of its argument and the resolver reads them as an idea
        # (proof run 2026-11-18, canon:S0140 section 3.5).
        $optIn = if ($Parallel -and $isClaudeChild) { Get-ParallelOptIn $Parallel } else { '' }
        $gradeAsk = if ($isClaudeChild -and $ModelPolicy -eq 'shape' -and -not $childComplexity) {
            'Before other ticket work, research the ticket and write its **Complexity:** line as a grade 0-100 (0-39 light, 40-69 medium, 70-100 hard) with the reason for your assessment.'
        } else { '' }
        $finalAsk = 'Decisions: when one researched reversible option is clearly optimal (including routine minSdk, variant, default, or existing-config choices), take it silently under ### Assumed and continue instead of parking in BlockQuestions; never emit weak filler alternatives or rubber-stamp Q: lines. ' + $consoleDirective
        $tailAsk = @($gradeAsk, $splitAsk, $laneAsk, $finalAsk).Where({ $_ }) -join ' '
        if ($crossAuditAsk) { $tailAsk = @($crossAuditAsk, $tailAsk).Where({ $_ }) -join ' ' }
        if ($compileLockName) {
            $compileLockWhich = if ($stablePrefix -and $pass) { 'lock named in SZA_PASS_COMPILE_LOCK' } else { "lock '$compileLockName' (exported in SZA_PASS_COMPILE_LOCK)" }
            $compileLockAsk = "Disjoint pass compile lock: wrap commands.compileCheck with agent-lock $compileLockWhich so concurrent passes do not collide."
            $tailAsk = @($tailAsk, $compileLockAsk).Where({ $_ }) -join ' '
        }
        if ($env:SZA_PQ_PERMIT_ID) {
            $permitAsk = 'Build permit: run every build and compile command, the compile gate included, as `pwsh -NoProfile -File "$env:SZA_HARNESS_ROOT/portfolio/with-build-permit.ps1" -- <command> <args>` (PowerShell); exit 3 means the permit stayed busy, which is a wait and not a blocker.'
            $tailAsk = @($tailAsk, $permitAsk).Where({ $_ }) -join ' '
        }
        if ($optIn -or $tailAsk) {
            # A template that names the flag says the CLI takes it; otherwise the CLI's own --help does.
            if (@($childArgs -cmatch '^--append-system-prompt(=|$)').Count -gt 0 -or (Test-ChildHelpLists '--append-system-prompt')) {
                $childArgs = @(Add-ChildSystemPrompt -ChildArgs $childArgs -Lead $optIn -Tail $tailAsk)
            }
            else {
                if ($optIn) { Write-Host "  parallel       : $Parallel asked, but the CLI's --help does not list --append-system-prompt; the pass runs single" -ForegroundColor Yellow }
                if ($gradeAsk) { Write-Host "  complexity     : no grade declared, and the CLI's --help does not list --append-system-prompt; the pass is not asked for one" -ForegroundColor Yellow }
                if ($splitAsk) { Write-Host "  ceiling split  : the previous pass hit the ceiling, but the CLI's --help does not list --append-system-prompt and the prompt is a slash command; the pass is not told to split" -ForegroundColor Yellow }
                if ($laneAsk) { Write-Host "  active lane    : lane ceiling is $laneRouteMax, but the CLI's --help does not list --append-system-prompt and the prompt is a slash command; the pass is not told its lane" -ForegroundColor Yellow }
                if ($crossAuditAsk) { Write-Host "  cross-audit    : read-only cross-audit asked, but the CLI's --help does not list --append-system-prompt and the prompt is a slash command; the pass is not given the cross-audit directive" -ForegroundColor Yellow }
                if (-not $compactMode) {
                    Write-Host "  final message  : not asked, and the CLI's --help does not list --append-system-prompt; the pass runs with the CLI's default length"
                }
            }
        }
        # ProcessStartInfo.ArgumentList, never Start-Process -ArgumentList. Start-Process joins the array
        # into one command line WITHOUT quoting, so an element containing a space is split at the space:
        # '/spec-all S1949' reached the CLI as '-p /spec-all' plus a stray 'S1949', and every child then
        # aborted with "no argument" after a minute of Opus. .NET's ArgumentList escapes each element.
        # Measured 2026-08-25, three tickets in a row lost this way.
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        Set-PassChildCommand -StartInfo $psi -Path $claude -ChildArgs $childArgs
        $psi.WorkingDirectory = $RepoRoot
        $psi.UseShellExecute = $false
        # A provider that is reached through another CLI's environment (z.ai through Claude Code: base URL and token)
        # declares it in its record. A value may name a variable as %NAME%, so the secret stays in the owner's
        # environment and never reaches the registry or an argument list.
        if ($null -ne $script:AgentRecord -and (Test-SzaHasProperty -Object $script:AgentRecord -Name 'env') -and $null -ne $script:AgentRecord.env) {
            foreach ($pair in $script:AgentRecord.env.PSObject.Properties) {
                $psi.Environment[[string]$pair.Name] = Expand-SzaAgentEnvValue -Value ([string]$pair.Value)
            }
        }
        if ($sessionId) {
            # The identity chain reads <envPrefix>_AGENT_ID before the runtime's own session id, so this
            # pins the child - and every subagent it starts - to the id the reservation was made for.
            # It also stops an id leaked into this runner's environment from making every child one
            # agent.
            $psi.Environment[(Get-SzaEnvName 'AGENT_ID')] = $sessionId
            # The unprefixed name too: FileDO and the message hooks know no project prefix (idEnv), as in the session host.
            $psi.Environment['SZA_AGENT_ID'] = $sessionId
        } else {
            [void]$psi.Environment.Remove((Get-SzaEnvName 'AGENT_ID'))
            [void]$psi.Environment.Remove('SZA_AGENT_ID')
        }
        $psi.Environment[$rtVar] = $childRuntime
        $psi.Environment['SZA_AGENT_RUNTIME'] = $childRuntime
        if (-not [string]::IsNullOrWhiteSpace($childModel)) {
            $psi.Environment[$modVar] = $childModel
            $psi.Environment['SZA_AGENT_MODEL'] = $childModel
        } else {
            [void]$psi.Environment.Remove($modVar)
            [void]$psi.Environment.Remove('SZA_AGENT_MODEL')
        }
        if (-not [string]::IsNullOrWhiteSpace($Instance)) {
            $psi.Environment[$instVar] = $Instance
            $psi.Environment['SZA_QUEUE_INSTANCE'] = $Instance
        } else {
            [void]$psi.Environment.Remove($instVar)
            [void]$psi.Environment.Remove('SZA_QUEUE_INSTANCE')
        }
        <# TASK-FLOW rule 3: a ticket this child files is born inside an unattended pass, and insert.ps1 writes
           source `robot` for it. Set for the child alone - never in this runner's own environment. #>
        $psi.Environment['SZA_TICKET_SOURCE'] = 'robot'
        $psi.Environment['SZA_PASS_TICKET'] = $id   # TASK-FLOW 0.79: the `origin` of a ticket this child files
        [void]$psi.Environment.Remove('SZA_PASS_PREAMBLE')
        [void]$psi.Environment.Remove('SZA_PASS_RESULT')
        Set-PassLeaseVariable -Environment $psi.Environment -Id $id -Reservation $reservation
        if ($compileLockName) {
            $psi.Environment['SZA_PASS_COMPILE_LOCK'] = $compileLockName
        } else {
            [void]$psi.Environment.Remove('SZA_PASS_COMPILE_LOCK')
        }
        if ($pass) {
            $psi.Environment['SZA_PASS_PREAMBLE'] = $pass.preamble
            $psi.Environment['SZA_PASS_RESULT'] = $pass.result
        }
        if ($enablePromptCaching5m) {
            # The third trial control, and the only one that is an environment variable: five-minute
            # prompt caching, set into the CHILD's environment alone - never a repository's settings
            # file, which the owner's interactive sessions share. Gated on the same probe as the flag,
            # because it is a Claude Code variable and no other CLI reads it.
            $psi.Environment['FORCE_PROMPT_CACHING_5M'] = '1'
        }
        if ($usablePassTemp) {
            $psi.Environment['TEMP'] = $usablePassTemp
            $psi.Environment['TMP'] = $usablePassTemp
        }
        if ($captureOutput) {
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
        }
        # CANONR-0874: the job is made before the launch and takes the child at once, so everything the child
        # starts is a member - capped, and swept when the pass ends.
        try { $passJob = New-SzaPassJob }
        catch { Write-Host ("  processes      : no job for this pass ({0}); nothing is capped or swept" -f $_.Exception.Message) -ForegroundColor Yellow }
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($passJob) {
            try { Add-SzaPassJobProcess -Job $passJob -Process $proc }
            catch { Write-Host ("  processes      : the child did not enter the pass job ({0}); nothing is capped or swept" -f $_.Exception.Message) -ForegroundColor Yellow }
        }
        <# The pass runs below normal priority, so its builds and tests never take the desk from the owner's own work.
           A process created by a BelowNormal one inherits that class, so the CLI's tools, Gradle and test runners follow.
           Most of a pass waits on the model, so the pass loses next to nothing. SZA_PASS_PRIORITY (process, then user)
           names another ProcessPriorityClass; 'Normal' turns this off. #>
        $passPriority = [Environment]::GetEnvironmentVariable('SZA_PASS_PRIORITY')
        if (-not $passPriority) { $passPriority = [Environment]::GetEnvironmentVariable('SZA_PASS_PRIORITY', 'User') }
        if (-not $passPriority) { $passPriority = 'BelowNormal' }
        try { $proc.PriorityClass = [System.Diagnostics.ProcessPriorityClass]$passPriority }
        catch { Write-Host ("  priority       : could not set '{0}' ({1}); the child runs at the runner's priority" -f $passPriority, $_.Exception.Message) -ForegroundColor Yellow }
        $childStartTicks = 0
        try { $childStartTicks = $proc.StartTime.Ticks } catch { $childStartTicks = 0 }
        $childRecord = [ordered]@{
            schema        = 1
            pid           = $proc.Id
            startTicks    = $childStartTicks
            instance      = $Instance
            ticket        = $id
            title         = $ticketTitle
            runnerPid     = $PID
            startedAt     = (Get-Date).ToString('s')
            launchBackend = 'direct'
        }
        if (-not [string]::IsNullOrWhiteSpace($fallbackReason)) {
            $childRecord.fallbackReason = $fallbackReason
        }
        # The previous child may have cleaned temp\ away; a throw here lands in the catch below as
        # 'launch-failed' while this child is already running untracked.
        Confirm-RunDir
        Write-SzaActiveChildRecord -RunChildPath $activeChildFile -TempChildPath $tempActiveChildFile -Record $childRecord

        # Start draining before waiting. A redirected pipe that fills while nobody reads it blocks
        # the child forever, and the timeout below would then report a hang this script caused.
        # Live capture (CANONR-0456) drains continuously into memory and tees stdout to $logFile for live tailing (CANONR-1151).
        $outCap = $null
        $errCap = $null
        if ($captureOutput) {
            $outCap = Start-LiveStreamCapture -Reader $proc.StandardOutput -LivePath $logFile
            $errCap = Start-LiveStreamCapture -Reader $proc.StandardError
        }

        # --- did this child win the claim? ------------------------------------------------
        # The pre-launch check narrows the race but cannot close it: the child claims its lease tens
        # of seconds after it starts, so a sibling can still take the ticket inside that window. The
        # test is the lease's own claimedAt against this process's start time - a lease claimed
        # BEFORE the child existed cannot be the child's. It needs no knowledge of identity, which is
        # what makes it hold whether or not FMS_AGENT_ID happens to be exported.
        #
        # It is skipped when the pre-launch check already found a lease of our own: that lease was
        # claimed long before this child started and would read as foreign, and the child's claim
        # returns 'already-mine' without rewriting claimedAt, so there is nothing here to observe.
        $claimVerdict = 'none'
        $childExited = $false
        # A reservation was claimed before the child started, so it would read as 'foreign' here
        # and kill the child that owns it.
        if ($ClaimGraceSeconds -gt 0 -and $null -eq $preLaunchLease -and -not $reservation) {
            # The process's own start time, not $started: the gap between them is where a sibling's
            # claim would land, and attributing it to the wrong side of the test is the whole bug.
            $childStart = $started
            try { $childStart = $proc.StartTime } catch { $childStart = $started }
            $leasePath = Join-Path (Get-LeaseStoreDir) ("{0}.json" -f $id)
            $pollDeadline = (Get-Date).AddSeconds($ClaimGraceSeconds)
            while ((Get-Date) -lt $pollDeadline) {
                # WaitForExit is the sleep, so a child that exits inside the window is noticed here
                # instead of after the whole grace has been slept away.
                if ($proc.WaitForExit(2000)) { $childExited = $true; break }
                $leaseNow = $null
                try {
                    if (Test-SzaFileDoPath -Path $leasePath) {
                        $leaseNow = Get-SzaFileDoText -Path $leasePath | ConvertFrom-Json
                    }
                } catch {
                    # Mid-write, most likely. The next poll reads it whole.
                    $leaseNow = $null
                }
                if ($null -eq $leaseNow -or -not $leaseNow.claimedAt) { continue }
                $claimedAt = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$leaseNow.claimedAt).LocalDateTime
                $claimVerdict = if ($claimedAt -ge $childStart) { 'own' } else { 'foreign' }
                break
            }
        }

        if ($claimVerdict -eq 'foreign') {
            $outcome = 'claim-lost'
            Write-Host ''
            Write-Host ("  run-spec-queue: {0} was claimed before this child started - a sibling owns it. Killing the process tree." -f $id) -ForegroundColor Red
            Stop-ProcessTree -ProcessId $proc.Id
        } elseif ($childExited) {
            $exitCode = $proc.ExitCode
        } else {
            # The grace window came out of the ticket's own budget, so spend what is left of it,
            # never a fresh full timeout.
            #
            # S2695: the deadline follows the PLAN, not the clock alone. A child that ticks another
            # step off its tactical plan has demonstrably done a unit of work, so its deadline moves
            # to a full -TimeoutMinutes from that moment. The step mark is the only signal used, and
            # deliberately so: the agent chat is written by the lock, lease and status scripts as a
            # side effect, so a spinning child would renew itself on it for ever, and a dev-log row
            # arrives once at the end when there is nothing left to extend. The extension can only
            # ADD time, so a ticket with no plan - or a child that ticks nothing - dies exactly when
            # it did before this.
            $deadline = $started.AddMinutes($TimeoutMinutes)
            $transcriptCapDeadline = $started.AddMinutes($MaxTimeoutMinutes)
            $stepMarks = Get-WatchedStepMarkCount -Id $id
            $stepMarksAtStart = $stepMarks
            $watchSince = $null
            $extensions = 0
            $timedOut = $false
            $childTranscriptPath = $null
            $statusMovedAt = $null
            $stoppedAfterStatus = $false
            $idleStallState = New-IdleStallMonitor
            $idleStallReadOffset = 0
            $agyTranscriptPath = $null
            $isAgyChild = ([IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'agy')
            $launchStart = if ($childStartTicks) { [datetime]::new($childStartTicks) } else { $started }
            $costProbeAt = $launchStart
            # A third of the lease's liveness window (SpecTicket.SessionStaleMinutes), so one missed renewal costs nothing.
            $leaseBeatAt = $launchStart.AddMinutes(15)
            $runningUsd = $null

            while ($true) {
                $longRunAdded = Update-LongRunAllowance -State $longRun
                if ($longRunAdded -gt 0) {
                    $deadline = $deadline.AddMinutes($longRunAdded)
                    $transcriptCapDeadline = $transcriptCapDeadline.AddMinutes($longRunAdded)
                }
                $remainingMs = [int](($deadline - (Get-Date)).TotalMilliseconds)
                if ($remainingMs -le 0) {
                    # S0031: check if child transcript was active in the last 15 minutes before declaring timeout
                    if ($sessionId -and (Get-Date) -lt $transcriptCapDeadline) {
                        if ($null -eq $childTranscriptPath) {
                            try { $childTranscriptPath = Find-ChildTranscript -SessionId $sessionId } catch { }
                        }
                        if ($childTranscriptPath -and (Test-SzaFileDoPath -Path $childTranscriptPath)) {
                            try {
                                $tInfo = Get-SzaFileDoFileInfo -Path $childTranscriptPath
                                if ($null -ne $tInfo -and $null -ne $tInfo.ModTimeUtc) {
                                    $lastWrite = $tInfo.ModTimeUtc
                                    $ageMin = ([datetime]::UtcNow - $lastWrite).TotalMinutes
                                    if ($ageMin -lt 15) {
                                        $candidate = (Get-Date).AddMinutes(15)
                                        $newDeadline = if ($candidate -lt $transcriptCapDeadline) { $candidate } else { $transcriptCapDeadline }
                                        if ($newDeadline -gt $deadline) {
                                            $deadline = $newDeadline
                                            $extensions++
                                            if (-not $compactMode) {
                                                Write-Host ("  {0}{2}: child transcript active ({1:N1} min ago) - deadline extended to {3} (cap {4} min)." -f `
                                                        $id, $ageMin, $titleSuffix, $deadline.ToString('HH:mm:ss'), $MaxTimeoutMinutes) -ForegroundColor DarkGray
                                            }
                                            continue
                                        }
                                    }
                                }
                            } catch { }
                        }
                    }
                    $timedOut = -not $proc.HasExited
                    break
                }

                $observedAt = Get-Date
                if ($priceLaunch -and $observedAt -ge $costProbeAt) {
                    $costProbeAt = $observedAt.AddSeconds($passCostProbeSeconds)
                    $runningUsd = $null
                    try {
                        if (-not $childTranscriptPath) { $childTranscriptPath = Find-ChildTranscript -SessionId $sessionId }
                        $usage = Get-PassUsage -TranscriptPath $childTranscriptPath -SessionId $sessionId
                        if ($null -ne $usage -and $usage.priceAsOf) { $runningUsd = $usage.costUsd }
                    } catch {
                        $runningUsd = $null
                    }
                }
                $launchMinutes = ($observedAt - $launchStart).TotalMinutes - $longRun.minutes
                # The chain is measured, not the launch alone (TASK-FLOW 0.56 item D).
                $chainNow = Get-PassCeilingSpend -Spent $chainSpent -Minutes $launchMinutes -Usd $runningUsd
                $reached = Test-PassCeiling -Minutes $chainNow.minutes -Usd $chainNow.usd -Ceiling $launchCeiling
                if ($proc.HasExited) { break }
                if ($reservation -and $observedAt -ge $leaseBeatAt) {
                    $leaseBeatAt = $observedAt.AddMinutes(15)
                    Update-PassLeaseHeartbeat -Id $id -LeaseScript $leaseScript -LeaseDir (Get-LeaseStoreDir) -Reservation $reservation
                }
                if ($reached) {
                    # TASK-FLOW 0.56 item B: no handoff marker - the pass ends here and nothing is relaunched.
                    $costText = if ($null -eq $chainNow.usd) { 'unknown' } else { '{0:0.0000}' -f $chainNow.usd }
                    $ceilingBoundary = '{0} ceiling reached at {1:0.00} minutes, USD {2} over the pass{3}' -f $reached, $chainNow.minutes, $costText, (Get-LongRunAllowanceText $longRun)
                    Write-Host ("  {0}: {1}. Waiting up to 60 seconds for the child to exit; the pass then ends without a relaunch." -f $id, $ceilingBoundary)
                    if (-not $proc.WaitForExit(60000)) {
                        Stop-ProcessTree -ProcessId $proc.Id
                        if ($proc -and -not $proc.WaitForExit(5000)) { throw "Child process $($proc.Id) is still running." }
                    }
                    $exitCode = $proc.ExitCode
                    break
                }

                # S0031: Wake every 60 s also when the ticket has no tactical folder, to poll ledger status.
                # When StatusGraceMinutes or IdleStallGraceMinutes is configured shorter (e.g. in targeted tests), poll at that interval.
                $pollIntervalMs = [Math]::Min(60000, [Math]::Max(1000, [int]([TimeSpan]::FromMinutes($StatusGraceMinutes).TotalMilliseconds)))
                if ($Quiet -and $IdleStallGraceMinutes -gt 0) {
                    $stallPollMs = [Math]::Max(250, [int]([TimeSpan]::FromMinutes($IdleStallGraceMinutes).TotalMilliseconds / 2))
                    $pollIntervalMs = [Math]::Min($pollIntervalMs, $stallPollMs)
                }
                $sliceMs = [Math]::Min($remainingMs, $pollIntervalMs)
                if ($null -ne $launchCeiling -and $null -ne $launchCeiling.minutes) {
                    $ceilingRemainingMs = ($launchCeiling.minutes - $chainNow.minutes) * 60000
                    $sliceMs = [Math]::Max(1, [Math]::Min($sliceMs, [Math]::Ceiling($ceilingRemainingMs)))
                }
                if ($priceLaunch) {
                    $sliceMs = [Math]::Max(1, [Math]::Min($sliceMs, $passCostProbeSeconds * 1000))
                }
                if ($null -ne $statusMovedAt) {
                    $statusRemainingMs = [int](([TimeSpan]::FromMinutes($StatusGraceMinutes) - ((Get-Date) - $statusMovedAt)).TotalMilliseconds)
                    if ($statusRemainingMs -gt 0) {
                        $sliceMs = [Math]::Max(500, [Math]::Min($sliceMs, $statusRemainingMs))
                    }
                } elseif ($Quiet -and $IdleStallGraceMinutes -gt 0 -and $idleStallState.markerActive -and $null -ne $idleStallState.quietSinceUtc) {
                    $stallRemainingMs = [int](([TimeSpan]::FromMinutes($IdleStallGraceMinutes) - ([datetime]::UtcNow - [datetime]$idleStallState.quietSinceUtc)).TotalMilliseconds)
                    if ($stallRemainingMs -gt 0) {
                        $sliceMs = [Math]::Max(200, [Math]::Min($sliceMs, $stallRemainingMs))
                    } else {
                        $sliceMs = [Math]::Min($sliceMs, 200)
                    }
                }
                if ($longRun.running) {
                    # A limit that stands still while the run is alive must not turn the last slice into a busy loop.
                    $sliceMs = [Math]::Max($sliceMs, [Math]::Min($pollIntervalMs, 15000))
                }
                # The wait ends at the slice, the child's exit or a move of the ticket; a $null look was slept as before.
                $look = $null
                if ($ticketProject) { $look = Wait-SzaTicketPass -Project $ticketProject -Id $id -Process $proc -SliceMs ([int]$sliceMs) -Since ([ref]$watchSince) }
                else { $null = $proc.WaitForExit($sliceMs) }
                if ($proc.HasExited) { break }

                # S0031: When the ticket has left statusBefore for a Block*, Implemented or Verified status
                # and StatusGraceMinutes have passed, stop the process tree and record the pass as ok.
                $currentStatus = if ($look) { $look.status } else { Get-TicketStatus -Id $id }
                if ($currentStatus -and $currentStatus -ne $statusBefore) {
                    $isTerminalOrBlocked = ($currentStatus -like 'Block*') -or ($currentStatus -eq 'Implemented') -or ($currentStatus -eq 'Verified')
                    if ($isTerminalOrBlocked) {
                        if ($null -eq $statusMovedAt) {
                            $statusMovedAt = Get-Date
                        } elseif (((Get-Date) - $statusMovedAt).TotalMinutes -ge $StatusGraceMinutes) {
                            Write-Host ''
                            Write-Host ("  run-spec-queue: {0}{2} moved to {1} and remained running for {3} min - stopping the process tree (recorded ok)." -f $id, $currentStatus, $titleSuffix, $StatusGraceMinutes) -ForegroundColor DarkCyan
                            Stop-ProcessTree -ProcessId $proc.Id
                            $stoppedAfterStatus = $true
                            $outcome = 'ok'
                            $exitCode = 0
                            break
                        }
                    } else {
                        $statusMovedAt = $null
                    }
                } else {
                    $statusMovedAt = $null
                }

                # CANONR-0456 (TASK-FLOW 0.67): Detect agy.exe idle background-task stall (stderr waiting marker +
                # zero stdout, non-marker stderr, and session transcript growth for IdleStallGraceMinutes).
                # Yield to S0031 status-grace whenever the ticket already reached a terminal or blocked status.
                if ($captureOutput -and $null -ne $errCap -and $IdleStallGraceMinutes -gt 0 -and $null -eq $statusMovedAt) {
                    $outCharsNow = if ($outCap) { $outCap.GetChars() } else { [long]0 }
                    $outLastUtc = if ($outCap) { $outCap.GetLastWriteUtc() } else { [datetime]::MinValue }
                    $errSlice = $errCap.GetSlice($idleStallReadOffset)
                    $idleStallReadOffset += $errSlice.Length
                    $errCharsNow = [long]$idleStallReadOffset
                    $errLastUtc = $errCap.GetLastWriteUtc()

                    $tLen = [long]-1
                    $tWriteUtc = $null
                    if (-not $agyTranscriptPath -and ($isAgyChild -or -not [string]::IsNullOrWhiteSpace($env:SZA_AGY_BRAIN_ROOT) -or $idleStallState.markerActive -or ($errSlice -match $script:AgyIdleStallPattern))) {
                        $agySid = if ($identitySessionId) { $identitySessionId } else { [string]$sessionId }
                        $agyTranscriptPath = Find-AgySessionTranscript -TicketId $id -RepoRoot $RepoRoot -Since $started -SessionId $agySid
                    }
                    if ($agyTranscriptPath) {
                        $tStamp = Get-FileGrowthStamp -Path $agyTranscriptPath
                        if ($tStamp.Exists) {
                            $tLen = $tStamp.Length
                            $tWriteUtc = $tStamp.LastWriteUtc
                        }
                    }
                    $taskStamp = Get-AgyTaskLogStamp -TranscriptPath $agyTranscriptPath

                    $stallEval = Update-IdleStallMonitor -State $idleStallState -NowUtc ([datetime]::UtcNow) `
                        -StdoutChars $outCharsNow -StdoutLastWriteUtc $outLastUtc `
                        -StderrChars $errCharsNow -StderrNewText $errSlice -StderrLastWriteUtc $errLastUtc `
                        -TranscriptLength $tLen -TranscriptLastWriteUtc $tWriteUtc `
                        -TaskLogLength $taskStamp.Length -TaskLogLastWriteUtc $taskStamp.LastWriteUtc `
                        -GraceMinutes $IdleStallGraceMinutes
                    if ($longRun.running) {
                        # The background task it waits for is the ticket's long run: the quiet clock starts after it.
                        if ($idleStallState.markerActive) { $idleStallState.quietSinceUtc = [datetime]::UtcNow }
                    } elseif ($stallEval.Stalled) {
                        $idleStallVerdict = $stallEval
                        Write-Host ''
                        Write-Host ("  run-spec-queue: {0}{1} stalled in agy idle-waiting state (`"{2}`") with no stdout/stderr/transcript/task-log growth for {3:N1} min - killing the process tree (recorded idle-stall)." -f `
                                $id, $titleSuffix, $stallEval.MatchedLine, $stallEval.QuietMinutes) -ForegroundColor DarkYellow
                        Stop-ProcessTree -ProcessId $proc.Id
                        break
                    }
                }

                if ($null -ne $stepMarks) {
                    $now = if ($look) { $look.steps } else { Get-TicketStepMarkCount -Id $id }
                    if ($null -ne $now -and $now -gt $stepMarks) {
                        $stepMarks = $now
                        $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
                        $extensions++
                        if (-not $compactMode) {
                            Write-Host ("  {0}{3}: step {1} of its plan ticked - deadline moved to {2}." -f `
                                    $id, $now, $deadline.ToString('HH:mm:ss'), $titleSuffix) -ForegroundColor DarkGray
                        }
                    }
                }

                # S0031: Proactive transcript deadline extension if approaching deadline
                if ($remainingMs -le 60000 -and $sessionId -and (Get-Date) -lt $transcriptCapDeadline) {
                    if ($null -eq $childTranscriptPath) {
                        try { $childTranscriptPath = Find-ChildTranscript -SessionId $sessionId } catch { }
                    }
                    if ($childTranscriptPath -and (Test-SzaFileDoPath -Path $childTranscriptPath)) {
                        try {
                            $tInfo = Get-SzaFileDoFileInfo -Path $childTranscriptPath
                            if ($null -ne $tInfo -and $null -ne $tInfo.ModTimeUtc) {
                                $lastWrite = $tInfo.ModTimeUtc
                                $ageMin = ([datetime]::UtcNow - $lastWrite).TotalMinutes
                                if ($ageMin -lt 15) {
                                    $candidate = (Get-Date).AddMinutes(15)
                                    $newDeadline = if ($candidate -lt $transcriptCapDeadline) { $candidate } else { $transcriptCapDeadline }
                                    if ($newDeadline -gt $deadline) {
                                        $deadline = $newDeadline
                                        $extensions++
                                        if (-not $compactMode) {
                                            Write-Host ("  {0}{2}: child transcript active ({1:N1} min ago) - deadline extended to {3} (cap {4} min)." -f `
                                                    $id, $ageMin, $titleSuffix, $deadline.ToString('HH:mm:ss'), $MaxTimeoutMinutes) -ForegroundColor DarkGray
                                        }
                                    }
                                }
                            }
                        } catch { }
                    }
                }
            }
            if ($timedOut) {
                $outcome = 'timeout'
                $progress = if ($null -eq $stepMarksAtStart) {
                    'no tactical plan - flat deadline'
                } elseif ($extensions -eq 0) {
                    "no step marked in the whole window (plan at $stepMarksAtStart done)"
                } else {
                    "$extensions extension(s), plan went $stepMarksAtStart -> $stepMarks done"
                }
                Write-Host ''
                Write-Host ("  run-spec-queue: {0}{3} exceeded {1} min - killing the process tree. {2}." -f $id, $TimeoutMinutes, $progress, $titleSuffix) -ForegroundColor Red
                Stop-ProcessTree -ProcessId $proc.Id
            } elseif ($null -ne $idleStallVerdict) {
                $outcome = 'idle-stall'
                try { if ($proc.WaitForExit(5000)) { $exitCode = $proc.ExitCode } } catch { }
            } elseif ($ceilingBoundary) {
                # The final transcript or a stop request can take precedence over the ceiling (Resolve-RunOutcome).
                $outcome = 'ceiling-hit'
            } elseif ($stoppedAfterStatus) {
                $outcome = 'ok'
                $exitCode = 0
            } else {
                $exitCode = $proc.ExitCode
            }
        }

        if ($captureOutput -and $logFile) {
            try {
                if ($outCap) { [void]$outCap.Completion.Wait(5000) }
                if ($errCap) { [void]$errCap.Completion.Wait(5000) }
                $body = ''
                if ($outCap) { $body += $outCap.GetText() }
                if ($errCap) {
                    $errText = $errCap.GetText()
                    if ($errText) { $body += "`n--- stderr ---`n" + $errText }
                }
                if ($passEnvBundle -and $passEnvBundle.SecretValues.Count -gt 0) {
                    $body = Protect-SzaFileDoSessionText -Text $body -Secrets $passEnvBundle.SecretValues
                }
                $logBody = $body
                Confirm-RunDir
                Set-SzaFileDoText -Path $logFile -Content $body -Replace -Bom
            } catch {
                Write-Host ("  run-spec-queue: could not write {0} - {1}" -f $logFile, $_.Exception.Message) -ForegroundColor DarkYellow
            }
        }
        } # end if (-not $usedSessionHost)

        # TASK-FLOW 0.56 item E: a child the CLI ended at the --max-budget-usd it was given reached the cost ceiling.
        # Its exit is non-zero; the CLI's message in the output's tail says so, else the measured cost does.
        if ($outcome -eq 'ok' -and $null -ne $cliBudget -and $null -ne $exitCode -and [int]$exitCode -ne 0) {
            $budgetUsd = $null
            try {
                if ($usedSessionHost) {
                    $budgetUsage = Get-ClaudeStreamJsonPassUsage -LogBody $logBody -Model $childModel -SessionId $sessionId
                } else {
                    $budgetTranscript = Find-ChildTranscript -SessionId $sessionId
                    $budgetUsage = Get-PassUsage -TranscriptPath $budgetTranscript -SessionId $sessionId
                }
                if ($null -ne $budgetUsage -and $budgetUsage.priceAsOf) { $budgetUsd = $budgetUsage.costUsd }
            } catch {
                $budgetUsd = $null
            }
            if (Test-BudgetStop -Budget $cliBudget -ExitCode $exitCode -LogBody $logBody -MeasuredUsd $budgetUsd) {
                $ceilingBoundary = 'usd ceiling reached: the CLI stopped the child at its budget of USD {0:0.00}' -f $cliBudget
                $outcome = 'ceiling-hit'
            }
        }

        # TASK-FLOW 0.90 section 65 C: the next pass overwrites $logFile, so keep a copy that can prove this one.
        if ($captureOutput -and $logBody) {
            $null = Save-IdleStallPassLog -LogFile $logFile -Outcome $outcome -Body $logBody
        }

        # S0031: On a timeout the runner writes the status note "killed at N min, work left in the tree, see <log>"
        # through update.ps1, so the next pass reads it first.
        if ($outcome -eq 'timeout') {
            $timeoutElapsed = [int][Math]::Round(((Get-Date) - $started).TotalMinutes)
            if ($timeoutElapsed -le 0) { $timeoutElapsed = [int][Math]::Max(1, [Math]::Ceiling($TimeoutMinutes)) }
            $logRef = if (-not [string]::IsNullOrWhiteSpace($logFile)) {
                if ($logFile.StartsWith($RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
                    $logFile.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
                } else {
                    $logFile.Replace('\', '/')
                }
            } elseif ($usedSessionHost) {
                if (-not [string]::IsNullOrWhiteSpace($hostSessionLogPath)) { $hostSessionLogPath.Replace('\', '/') } else { "session $hostSessionId" }
            } elseif ($sessionId) {
                $transcript = if ($sessionId) { Find-ChildTranscript -SessionId $sessionId } else { $null }
                if ($transcript) {
                    if ($transcript.StartsWith($RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
                        $transcript.Substring($RepoRoot.Length).TrimStart('\', '/').Replace('\', '/')
                    } else {
                        $transcript.Replace('\', '/')
                    }
                } else {
                    "session $sessionId"
                }
            } else {
                "queue log"
            }
            $timeoutNote = "killed at {0} min, work left in the tree, see {1}" -f $timeoutElapsed, $logRef
            try {
                & pwsh -NoProfile -File $update -Id $id -StatusNote $timeoutNote 2>&1 | Out-Null
                Write-Host ("  run-spec-queue: {0} status note updated on timeout -> `"{1}`"" -f $id, $timeoutNote) -ForegroundColor DarkYellow
            } catch {
                Write-Host ("  run-spec-queue: could not set timeout status note for {0} - {1}" -f $id, $_.Exception.Message) -ForegroundColor DarkYellow
            }
        }
        if ($proc -and -not $proc.WaitForExit(5000)) { throw "Child process $($proc.Id) is still running." }

        $recAfter = Get-TicketRecord -Id $id
        $statusAfter = [string]$recAfter.status

        # S0029, turned round by TASK-FLOW 0.52: the spec header is written from the ledger and never read back
        # into it. When the header's first **Status:** differs from the ledger, call update.ps1 with the ledger's
        # own status - the catalog tool rewrites the header - and, when the ticket did not move in this pass,
        # record the outcome status-drift, not no-progress: the child edited the line instead of calling the tool.
        if ($null -ne $recAfter -and -not [string]::IsNullOrWhiteSpace([string]$recAfter.file)) {
            $specFileAfter = Join-Path $RepoRoot ([string]$recAfter.file)
            if (Test-SzaFileDoPath -Path $specFileAfter -PathType Leaf) {
                $specText = Get-SzaFileDoText -Path $specFileAfter
                $rxStatus = [regex]'(?m)^\*\*Status:\*\*\s*(?<status>[^\r\n]+)'
                $mStatus = $rxStatus.Match($specText)
                if ($mStatus.Success) {
                    $rawHeaderStatus = $mStatus.Groups['status'].Value.Trim()
                    $vocab = @(Get-SzaProfileValue 'grammar.statusVocabulary') | Sort-Object { $_.Length } -Descending
                    $headerStatus = $null
                    foreach ($w in $vocab) {
                        if ($rawHeaderStatus -ceq $w -or $rawHeaderStatus.StartsWith("$w ", [StringComparison]::Ordinal)) {
                            $headerStatus = $w
                            break
                        }
                    }
                    if ($null -ne $headerStatus -and $headerStatus -ne $statusAfter) {
                        $updateOutput = & pwsh -NoProfile -File $update -Id $id -Status $statusAfter 2>&1
                        if ($LASTEXITCODE -eq 0) {
                            Write-Host ("  run-spec-queue: {0} spec header rewritten from the ledger ({1} -> {2})" -f $id, $headerStatus, $statusAfter) -ForegroundColor DarkYellow
                        } else {
                            Write-Host ("  run-spec-queue: {0} spec header differs from the ledger and was not rewritten: {1}" -f $id, ($updateOutput | Out-String).Trim()) -ForegroundColor DarkYellow
                        }
                        if ($statusAfter -eq $statusBefore) { $outcome = 'status-drift' }
                    }
                }
            }
        }
        if ($crossAudit) {
            $caResultPath = if ($pass) { Join-Path $RepoRoot $pass.result } else { '' }
            $caGitAfter = if (-not $crossAuditConcurrent) { @(Get-GitDirtyPaths -RepoRoot $RepoRoot) } else { @() }
            $caAllowed = @()
            foreach ($pk in @('journal', 'journalArchive', 'burnedIds', 'releaseQueue', 'releaseReady', 'releaseQueueDone')) {
                try {
                    $pv = Get-SzaPath $pk -Relative
                    if (-not [string]::IsNullOrWhiteSpace($pv)) { $caAllowed += $pv }
                } catch { }
            }
            $caSpecsDir = try { Get-SzaPath 'specsDir' -Relative } catch { '' }
            $caSpecArchiveDir = try { Get-SzaPath 'specArchiveDir' -Relative } catch { '' }
            $caSpecRef = if ($specPath) { $specPath } elseif ($null -ne $recAfter -and $recAfter.file) { [string]$recAfter.file } else { '' }
            $crossAuditReadOnlyCheck = Test-CrossAuditReadOnlyClean -ResultPath $caResultPath `
                    -GitDirtyBefore $crossAuditGitBefore -GitDirtyAfter $caGitAfter `
                    -Concurrent $crossAuditConcurrent -SpecFile $caSpecRef `
                    -SpecsDir $caSpecsDir -SpecArchiveDir $caSpecArchiveDir -AllowedFiles $caAllowed
            if (-not $crossAuditReadOnlyCheck.Clean) {
                $crossAuditRoViolation = $true
                $crossAuditRoDetail = [string]$crossAuditReadOnlyCheck.Reason
            }
        }
        # CANONR-1224 (TASK-FLOW 0.89 section 64 item E): run domain drift audit before bookkeeping touches or removes result.json.
        if ($null -ne $domainDriftState) {
            try {
                $driftSpecAfter = if ($null -ne $recAfter -and -not [string]::IsNullOrWhiteSpace([string]$recAfter.file)) { [string]$recAfter.file } elseif ($specPath) { $specPath } else { '' }
                $driftResultPath = if ($pass) { Join-Path $RepoRoot $pass.result } else { '' }
                $domainDriftAudit = Complete-DomainDriftAudit -State $domainDriftState -Id $id -RepoRoot $RepoRoot `
                    -SpecPathAfter $driftSpecAfter -ResultPath $driftResultPath -TempDir $tempDir -RunDir $runDir
            } catch {
                $domainDriftAudit = $null
                Write-Host ("  run-spec-queue: domain drift audit failed for {0} - {1}" -f $id, $_.Exception.Message) -ForegroundColor DarkYellow
            }
        }
        # CANONR-0682: one snapshot named after the pass, so two snapshots differ by what the ticket did. A
        # result file says the pass changed files; without one the snapshot is taken only if the tree differs.
        if ($pass -and -not $crossAudit) { Save-PassSnapshot -Root $RepoRoot -Id $id -Pass $pass }
        if ($pass -and $statusAfter) {
            $resultPath = Join-Path $RepoRoot $pass.result
            if (Test-SzaFileDoPath -Path $resultPath -PathType Leaf -DotNet) {
                try {
                    $rawSnap = Get-SzaFileDoText -Path $resultPath | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
                    if ($rawSnap -is [Collections.IDictionary]) {
                        if ($rawSnap.Contains('summary') -and $rawSnap['summary'] -is [string]) { $rawResultSummary = $rawSnap['summary'].Trim() }
                        if ($rawSnap.Contains('files') -and $rawSnap['files'] -is [array]) { $rawResultFilesCount = @($rawSnap['files']).Count }
                    }
                } catch { }
            }
            $closed = Complete-PassBookkeeping -Id $id -StatusBefore $statusBefore -Record $recAfter -ResultPath $resultPath
            if ($closed -ne 0) {
                Write-Warning "run-spec-queue: post-status bookkeeping failed for $id (exit $closed). Result path: $resultPath"
            } elseif ($outcome -eq 'ok' -and $exitCode -eq 0 -and -not $crossAuditRoViolation) {
                Clear-PassBookkeeping -Root $RepoRoot -Pass $pass
            }
        }
    } catch {
        $outcome = 'launch-failed'
        Write-Host ("  run-spec-queue: could not complete the pass for {0}{2} - {1}" -f $id, $_.Exception.Message, $titleSuffix) -ForegroundColor Red
    } finally {
        if ($hostSessionId -and -not $hostSessionStopped) {
            $canRelease = $false
            try {
                $stopHostRes = Stop-SzaFileDoSession -SessionId $hostSessionId -Grace '5s' -FileDoPath $hostFileDoExe
                if ($stopHostRes.ok -or $stopHostRes.reason -cin @('not-found', 'ended')) {
                    $hostSessionStopped = $true
                    $canRelease = $true
                } else {
                    Write-Warning "run-spec-queue: could not stop session ${hostSessionId}: $($stopHostRes.error)"
                }
            } catch {
                Write-Warning "run-spec-queue: could not stop session ${hostSessionId}: $($_.Exception.Message)"
            }
        }
        if ($proc -and -not $proc.HasExited) {
            $canRelease = $false
            try {
                Stop-ProcessTree -ProcessId $proc.Id
                $canRelease = $proc.WaitForExit(5000)
            } catch {
                Write-Warning "run-spec-queue: could not stop child $($proc.Id): $($_.Exception.Message)"
            }
        }
        # CANONR-0874: before the ticket lease goes, stop what the pass left running. A child that could not be
        # stopped keeps its job, which takes it down when this runner exits.
        if ($canRelease -and $passJob) { Complete-SzaPassJob -Job $passJob -Ticket $id }
        if ($adbWatch) { Write-SzaPassAdbServerEnd -Watch $adbWatch -Ticket $id }
        $passStarted = ($null -ne $proc) -or (-not [string]::IsNullOrWhiteSpace($hostSessionId))
        if ($canRelease -and $passStarted) {
            Remove-SzaActiveChildRecord -RunChildPath $activeChildFile -TempChildPath $tempActiveChildFile
            if (Test-SzaFileDoPath -Path $haltMarkerFile) {
                Remove-SzaFileDoItem -Path $haltMarkerFile -Permanent -NoUndo -IgnoreErrors
            }
        }
        if ($canRelease -and ($reservation -or ($passStarted -and $outcome -ne 'claim-lost'))) {
            Release-PassLease -Id $id -LeaseScript $leaseScript -Reservation $reservation
        }
        # CANONR-0643: the child is gone here (exited on its own, or stopped above with a successful wait),
        # so every device lease its session still holds would otherwise orphan until the Device wall clock.
        # Skipped exactly when the child may still run ($canRelease is false) or never started ($passStarted is false).
        $deviceOwnerSession = if (-not [string]::IsNullOrWhiteSpace($identitySessionId)) { $identitySessionId } elseif (-not [string]::IsNullOrWhiteSpace($sessionId)) { $sessionId } else { '' }
        if ($canRelease -and $passStarted -and -not [string]::IsNullOrWhiteSpace($deviceOwnerSession)) {
            try {
                $deviceLeaseScript = Get-SzaHarnessScript 'devices/device-lease.ps1'
                if (Test-SzaFileDoPath -Path $deviceLeaseScript) {
                    $deviceReleased = @(& pwsh -NoProfile -File $deviceLeaseScript -Verb Release -All -OwnerSessionId $deviceOwnerSession -Reason ("run-spec-queue {0}" -f $id) 2>&1)
                    if ($LASTEXITCODE -eq 0 -and ($deviceReleased -join '') -match 'released .+ of the finished session') {
                        if (-not $compactMode) {
                            Write-Host ("  run-spec-queue: {0} device lease(s) of the finished session released" -f $id) -ForegroundColor DarkGray
                        }
                    }
                }
            }
            catch {
                Write-Host ("  run-spec-queue: {0} device leases of the finished session were not released - {1}" -f $id, $_.Exception.Message) -ForegroundColor DarkYellow
            }
        }
    }
    $elapsedSeconds = [int]((Get-Date) - $started).TotalSeconds
    $elapsed = [int]((Get-Date) - $started).TotalMinutes

    # --- did the child end on the account's usage limit? (S4265) ---------------------------------
    # Asked of a child that exited and of one the runner killed on its timeout, and of no other: a
    # lost claim was killed for a different reason and a launch that failed never ran. The answer
    # comes from the child's transcript, found by the session id it was given; the -Quiet log is the
    # fallback when no transcript exists. A failure to ask is no answer, never a failed runner.
    $limitSignal = $null
    if ($outcome -in @('ok', 'timeout', 'child-failed', 'context-handoff', 'ceiling-hit', 'idle-stall')) {
        try {
            if ($usedSessionHost) {
                $limitSignal = Get-SzaSessionHostLimitSignal -LogBody $logBody -ExitCode $exitCode -Pattern $agentLimitPattern -ResetOffset $agentLimitResetOffset
            } else {
                $transcript = if ($sessionId) { Find-ChildTranscript -SessionId $sessionId } else { $null }
                $limitSignal = Get-LimitSignal -TranscriptPath $transcript -LogBody $logBody -ExitCode $exitCode -Pattern $agentLimitPattern
            }
        } catch {
            $limitSignal = $null
        }
    }

    $providerErrorSignal = $null
    if ($outcome -in @('ok', 'timeout', 'context-handoff', 'ceiling-hit', 'idle-stall') -or ($null -ne $exitCode -and [int]$exitCode -ne 0)) {
        try {
            if ($usedSessionHost) {
                $providerErrorSignal = Get-SzaSessionHostProviderErrorSignal -LogBody $logBody -ExitCode $exitCode
            } else {
                $transcript = if ($sessionId) { Find-ChildTranscript -SessionId $sessionId } else { $null }
                $providerErrorSignal = Get-ProviderErrorSignal -TranscriptPath $transcript -LogBody $logBody -ExitCode $exitCode
            }
        } catch {
            $providerErrorSignal = $null
        }
    }

    # Consume either marker so it cannot leak into the next launch. Only a successful child can
    # initiate a handoff through a marker. Supervisor handoffs use the observed ceiling.
    $handoff = Read-ContextHandoff -Id $id -Since $started
    $deviceWait = Read-DeviceWait -Id $id -Since $started
    # A marker is a claim that the child's context is large. Without a token figure at or above the minimum
    # it is no handoff: the pass is judged like any other that ended with the status unchanged (an idle
    # outcome, dropped for the rest of this run), not relaunched. One ticket handed back five times in six
    # minutes at `tokens: 0` (2026-11-20), each pass ~50k tokens and ending at a planning phase boundary.
    $handoffRejected = $null
    if ($null -ne $handoff -and -not $ceilingBoundary) {
        $handoffClaim = Test-ContextHandoffClaim -Handoff $handoff
        if (-not $handoffClaim.Valid) {
            $handoffRejected = $handoffClaim.Reason
            $handoff = $null
        }
    }
    if (-not $ceilingBoundary -and $null -ne $handoff -and $outcome -eq 'ok' -and ($null -eq $exitCode -or [int]$exitCode -eq 0)) {
        $outcome = 'context-handoff'
    }

    # What the child's session used (S0037). Read once, after the child is gone; a failure to read is no
    # answer, never a failed runner. Read before the relaunch is decided: a relaunch inherits the cost of
    # its chain (TASK-FLOW 0.56 item D).
    $passUsage = $null
    if ($outcome -notin @('launch-failed', 'claim-lost-before-launch')) {
        try {
            if ($usedSessionHost) {
                $passUsage = Get-ClaudeStreamJsonPassUsage -LogBody $logBody -Model $childModel -SessionId $sessionId
                if ($null -eq $passUsage) { $passUsage = Get-CodexJsonRpcPassUsage -LogBody $logBody -Model $childModel }
                if ($null -eq $passUsage) { $passUsage = Get-AcpJsonRpcPassUsage -LogBody $logBody -Model $childModel }
            } else {
                $passTranscript = if ($sessionId) { Find-ChildTranscript -SessionId $sessionId } else { $null }
                $passUsage = Get-PassUsage -TranscriptPath $passTranscript -SessionId $sessionId
                # No Claude transcript: a codex child is known by the banner in its captured output (or JSON-RPC host log).
                if ($null -eq $passUsage) { $passUsage = Get-CodexPassUsage -LogBody $logBody -Model $childModel }
                # A Mistral Vibe ACP child prints a [vibe] USAGE footer in its captured output (or JSON-RPC host log).
                if ($null -eq $passUsage) { $passUsage = Get-MistralPassUsage -LogBody $logBody -Model $childModel }
                # An ACP stdio host session (gemini, gemini-claude, mistral) reports usage_update / session/prompt result.usage.
                if ($null -eq $passUsage) { $passUsage = Get-AcpJsonRpcPassUsage -LogBody $logBody -Model $childModel }
                # An agy child prints no totals: they are in the transcript of the session it opened.
                if ($null -eq $passUsage -and [IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'agy') {
                    $geminiSessionId = if ($identitySessionId) { $identitySessionId } else { [string]$sessionId }
                    $passUsage = Get-GeminiPassUsage -TicketId $id -RepoRoot $RepoRoot -Since $started -SessionId $geminiSessionId
                }
                # OpenCode (gemini-plan) and Muse Code keep the counts in their own session store only.
                if ($null -eq $passUsage) {
                    $store = if ([IO.Path]::GetFileNameWithoutExtension([string]$claude) -ieq 'opencode') { 'opencode' }
                    elseif ([string]$logBody -match '(?m)^\[muse\] ') { 'muse' }
                    else { '' }
                    if ($store) {
                        $storeSessionId = if ($identitySessionId) { $identitySessionId } else { [string]$sessionId }
                        $passUsage = Get-StorePassUsage -Store $store -TicketId $id -RepoRoot $RepoRoot -Since $started -SessionId $storeSessionId
                    }
                }
            }
        } catch {
            $passUsage = $null
        }
    }

    # What the run was, and whether the ticket moved. Both answers come from one function so the
    # journal row, the summary colour and the idle series cannot disagree - see Resolve-RunOutcome
    # for the rules and the measurements behind each of them (S2873).
    #
    # A progressed pass (TASK-FLOW 0.71 section 47 item E): the child exited 0, the status is readable
    # and unchanged, and the counted steps after the pass are above the count at launch. Decided here,
    # once, from a fresh count - the in-watch $stepMarks may predate the child's last tick.
    $progressed = $false
    if ($null -ne $exitCode -and [int]$exitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($statusAfter) `
            -and $statusAfter -eq $statusBefore) {
        $stepMarksAfter = Get-TicketStepMarkCount -Id $id
        if ($null -ne $stepMarksAfter) { $stepMarks = $stepMarksAfter }
        $progressed = ($null -ne $stepMarksAtStart -and $null -ne $stepMarks -and $stepMarks -gt $stepMarksAtStart)
    }
    #
    # An honest out-of-lane yield (TASK-FLOW 0.73 section 49 item C): exit 0, Partial/Broken, unpinned
    # numeric grade strictly raised by >= +20 (or to 100), and a non-empty ## Last Audit block.
    $gradeInfoAfter = $null
    $selfYield = $false
    if (-not $crossAudit -and $null -ne $exitCode -and [int]$exitCode -eq 0 `
            -and $statusAfter -in @('Partial', 'Broken') `
            -and $null -ne $gradeInfoBefore -and $gradeInfoBefore.UnpinnedNumeric) {
        $gradeInfoAfter = Get-TicketComplexityInfo -Ticket $recAfter
        $lastAuditPresent = Test-TicketLastAuditNonEmpty -Ticket $recAfter
        $selfYield = Test-SelfYieldEligible -ExitCode $exitCode -StatusAfter $statusAfter `
                -GradeBefore $gradeInfoBefore -GradeAfter $gradeInfoAfter -LastAuditPresent $lastAuditPresent
    }
    $crossAuditPass = $false
    $crossAuditBounce = $false
    if ($crossAudit -and -not $crossAuditRoViolation -and $null -ne $exitCode -and [int]$exitCode -eq 0) {
        if ($statusAfter -in @('Partial', 'Broken') -and $statusBefore -ne $statusAfter) {
            $crossAuditBounce = (Test-TicketLastAuditNonEmpty -Ticket $recAfter)
        } elseif ($statusAfter -in @('Implemented', 'Verified', 'BlockNeedUserTest')) {
            $specPathAfter = if ($null -ne $recAfter -and -not [string]::IsNullOrWhiteSpace([string]$recAfter.file)) { Join-Path $RepoRoot ([string]$recAfter.file) } else { '' }
            $stampOk = if ($specPathAfter) {
                Test-CrossAuditPassStamp -SpecPath $specPathAfter -ImplAgent $crossAuditImplAgent -ImplModel $crossAuditImplModel -ReviewerAgent $providerLabel
            } else { $false }
            $crossAuditPass = ($stampOk -or ($statusBefore -eq 'Implemented' -and $statusAfter -eq 'Verified'))
        }
    }
    $driftRequeue = $false
    if ($null -ne $domainDriftAudit) {
        try {
            $driftRequeue = Test-DriftRequeueEligible -ExitCode $exitCode -StatusAfter $statusAfter `
                -DomainsBefore $domainDriftAudit.DomainsBefore -DomainsAfter $domainDriftAudit.DomainsAfter `
                -Marker $domainDriftAudit.Marker -CrossAudit:$crossAudit
        } catch {
            $driftRequeue = $false
        }
    }
    #
    # A ticket handed back with the status it started with has no autonomous next step; it goes into
    # $processed, so the re-ranking below never offers it again this run. A ticket that moved - whatever
    # way the child ended - is left out of it and ranked again, because it advanced (TASK-FLOW rule 24).
    # A progressed run advanced the ticket without moving its status and reads as moved here too.
    # A context handoff under the cap is relaunched: the child stopped on purpose with work left.
    $verdict = Resolve-RunOutcome -Outcome $outcome -ExitCode $exitCode `
            -StatusBefore $statusBefore -StatusAfter $statusAfter -ElapsedSeconds $elapsedSeconds `
            -LimitHit:($null -ne $limitSignal) `
            -ProviderErrorHit:($null -ne $providerErrorSignal) `
            -Progressed:$progressed `
            -SelfYield:$selfYield `
            -DriftRequeue:$driftRequeue `
            -DeviceWait:$deviceWait `
            -CrossAudit:$crossAudit `
            -CrossAuditPass:$crossAuditPass `
            -CrossAuditBounce:$crossAuditBounce `
            -CrossAuditReadOnlyViolation:$crossAuditRoViolation
    $outcome = $verdict.Outcome
    $moved = $verdict.Moved
    if ($null -ne $domainDriftAudit) {
        try {
            $domainDriftRow = New-DomainDriftRecord -AuditResult $domainDriftAudit -Requeued:($outcome -eq 'drift-requeue')
        } catch {
            $domainDriftRow = $null
        }
    }
    $ranAny = $true
    $relaunch = $false
    $handoffClosed = $moved -and ($statusAfter -in @('Implemented', 'Verified', 'Archived') -or $statusAfter -like 'Block*')
    if ($outcome -eq 'context-handoff') {
        $handoffCounts[$id] = 1 + [int]$handoffCounts[$id]
        $relaunch = $handoffCounts[$id] -le $handoffCap -and -not $handoffClosed
    }
    if ($relaunch) {
        # The next launch starts with what its chain has spent (TASK-FLOW 0.56 item D); a chain already at its
        # ceiling is not relaunched - its next launch would be stopped at once - and the pass ends as ceiling-hit.
        $launchUsd = if ($null -ne $passUsage -and $null -ne $passUsage.costUsd) { $passUsage.costUsd } else { $null }
        $chainSpend[$id] = Get-PassCeilingSpend -Spent $chainSpent -Minutes ([Math]::Max(0.0, $elapsedSeconds / 60.0 - $longRun.minutes)) -Usd $launchUsd
        $chainReached = Test-PassCeiling -Minutes $chainSpend[$id].minutes -Usd $chainSpend[$id].usd -Ceiling $launchCeiling
        if ($chainReached) {
            $relaunch = $false
            $outcome = 'ceiling-hit'
            $costText = if ($null -eq $chainSpend[$id].usd) { 'unknown' } else { '{0:0.0000}' -f $chainSpend[$id].usd }
            $ceilingBoundary = '{0} ceiling reached at {1:0.00} minutes, USD {2} over the pass, at a handoff' -f $chainReached, $chainSpend[$id].minutes, $costText
        }
    }
    if (-not $relaunch) { $chainSpend.Remove($id) }
    $limitHold = $null
    if ($outcome -eq 'limit-hit') {
        # A limit is nothing the ticket did. It is not added to $processed, so the ranking offers it
        # again - after the wait below, or ranked afresh if its status moved before the limit. A
        # ticket that has no ranking to return to (an explicit list, or a handoff relaunch) is handed
        # back by name instead. Nothing here counts against it: the idle series steps over the row.
        if ($pickedFrom -ne 'queue') { $relaunchId = $id }

        # A reset time that has already passed (plus the margin) carries no information - the same
        # wall would be hit again at once - so it is treated as no reset time and the poll wait
        # applies. Without this a stale value would relaunch children as fast as they fail.
        $resetsAt = $limitSignal.ResetsAt
        if ($null -ne $resetsAt -and
            [DateTimeOffset]::FromUnixTimeSeconds([int64]$resetsAt).AddSeconds((Get-LimitPolicy).MarginSeconds) -le [DateTimeOffset]::UtcNow) {
            $resetsAt = $null
        }
        $limitHold = Write-LimitHold -Path $limitHoldPath -ResetsAt $resetsAt `
                -RateLimitType $limitSignal.RateLimitType -Instance $Instance -Ticket $id
    } elseif ($outcome -eq 'provider-error') {
        # A provider error is an infrastructure outage, not a ticket failure.
        # It is not added to $processed, so it is offered again.
        if ($pickedFrom -ne 'queue') { $relaunchId = $id }
        $providerStreak = 1 + [int]$providerErrorStreaks[$id]
        $providerErrorStreaks[$id] = $providerStreak
        $sleepSec = [Math]::Min(600, 120 * $providerStreak)
        Write-Host ("  {0} hit provider outage ({1}) - ticket not dropped, sleeping {2}s before retry (streak {3})." -f `
            $id, $(if ($providerErrorSignal) { $providerErrorSignal.Error } else { 'transient API error' }), $sleepSec, $providerStreak) -ForegroundColor DarkYellow
        Wait-SzaFileDoDuration -Duration "${sleepSec}s"
    } elseif ($relaunch) {
        $relaunchId = $id
    } else {
        $handled++
        # A reached ceiling drops the ticket for the rest of the run even when it moved (TASK-FLOW 0.56 item C):
        # ranked again, it would start the same scope from nothing - the relaunch the ceiling exists to stop.
        # A self-yield ticket stays out of $processed so it can re-rank cleanly at its raised grade (TASK-FLOW 0.73).
        if ($outcome -ne 'self-yield' -and $outcome -notin @('cross-audit-pass', 'cross-audit-bounce') -and $outcome -ne 'drift-requeue' -and ((-not $moved -and -not $progressed) -or $outcome -in @('context-handoff', 'ceiling-hit'))) { $processed.Add($id) }
        # Progressed or not, the same run does not take a device-wait ticket again.
        elseif ($outcome -eq 'device-wait') { $processed.Add($id) }
    }

    $specHashAfter = ''
    if ($null -ne $recAfter -and -not [string]::IsNullOrWhiteSpace([string]$recAfter.file)) {
        $specHashAfter = Get-IdleRunSpecHash -SpecPath (Join-Path $RepoRoot ([string]$recAfter.file))
    }
    $passResultSnap = $null
    try {
        $snapTranscript = if (-not $usedSessionHost -and $sessionId) { Find-ChildTranscript -SessionId $sessionId } else { '' }
        $passResultSnap = Get-PassResultSnapshot -ResultSummary $rawResultSummary -ResultFilesCount $rawResultFilesCount -LogBody $logBody -TranscriptPath ([string]$snapTranscript) -CommandName ([IO.Path]::GetFileNameWithoutExtension([string]$claude))
    } catch { $passResultSnap = $null }
    $runRecord = Add-RunRecord -Id $id -ChildModel $childModel -StatusBefore $statusBefore `
            -StatusAfter $statusAfter -Moved $moved -Outcome $outcome -ExitCode $exitCode `
            -Minutes $elapsed -Complexity $childComplexity -Usage $passUsage -SpecHash $specHashAfter `
            -Progressed $progressed -SummarySnapshot $passResultSnap -LogFileRel $logFileRel `
            -DomainDrift $domainDriftRow -LaunchBackend $launchBackend -FallbackReason $fallbackReason

    # Read AFTER the row is written, and forced fresh, so the series includes the run that just
    # ended. The count is attached to the in-memory record only - the journal is the input to this
    # number, so writing it back into the journal would make the series feed on itself.
    $series = Get-IdleRunSeries -Id $id -Refresh
    Add-Member -InputObject $runRecord -NotePropertyName 'idle' -NotePropertyValue $series.Count -Force

    $colour = if ($outcome -in @('self-yield', 'drift-requeue', 'device-wait', 'cross-audit-pass', 'cross-audit-bounce')) { 'Cyan' } elseif ($moved -or $progressed) { 'Green' } elseif ($outcome -eq 'context-handoff') { 'Cyan' } elseif ($outcome -eq 'limit-hit') { 'Magenta' } elseif ($outcome -in @('provider-error', 'idle-stall')) { 'DarkYellow' } elseif ($outcome -ne 'ok') { 'Red' } else { 'Yellow' }
    if (-not $compactMode) {
        Write-Host ''
        Write-Host ("  {0}{5}: {1} -> {2}   ({3}, {4} min)" -f $id, $statusBefore, $statusAfter, $outcome, $elapsed, $titleSuffix) -ForegroundColor $colour
    }
    if ($null -ne $handoffRejected) {
        Write-Host ("  {0} left a context-handoff marker, but {1} - not a handoff: no relaunch, the pass counts as it ended." -f $id, $handoffRejected) -ForegroundColor DarkYellow
    }
    if ($relaunch) {
        $boundary = '{0} tokens ({1})' -f $handoff.tokens, $handoff.boundary
        Write-Host ("  {0} handed back at {1} - relaunching with a fresh context, handoff {2} of {3}." -f `
                $id, $boundary, $handoffCounts[$id], $handoffCap) -ForegroundColor DarkCyan
    } elseif ($outcome -eq 'ceiling-hit') {
        Write-Host ("  {0} reached its pass ceiling ({1}) - the pass ends here, nothing is relaunched, and the ticket is dropped for the rest of this run." -f `
                $id, $(if ($ceilingBoundary) { $ceilingBoundary } else { 'runner.passCeiling' })) -ForegroundColor DarkYellow
    } elseif ($outcome -eq 'context-handoff' -and $handoffClosed) {
        Write-Host ("  {0} handed back after moving to {1}." -f $id, $statusAfter) -ForegroundColor DarkCyan
    } elseif ($outcome -eq 'context-handoff') {
        Write-Host ("  {0} handed back {1} times in this run - dropped for the rest of it." -f $id, $handoffCounts[$id]) -ForegroundColor DarkYellow
    } elseif ($outcome -eq 'limit-hit') {
        $until = if ($null -ne $limitHold.Until) { $limitHold.Until.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss') } else { 'unknown' }
        if ($limitSignal.RateLimitType -ceq 'server-down') {
            # CANONR-1598: a refused connection is a provider whose server is not running, not a spent quota.
            Write-Host ("  {0} ended because the provider's server does not answer (connection refused, read from the {1}) - not counted against the ticket, and no child starts before {2}. Start the server; the hold is probed again then." -f `
                    $id, $limitSignal.Source, $until) -ForegroundColor Magenta
        } else {
            Write-Host ("  {0} ended on the {1} (read from the {2}) - not counted against the ticket, and no child starts before {3}." -f `
                    $id, (Format-LimitKind $limitSignal.RateLimitType), $limitSignal.Source, $until) -ForegroundColor Magenta
        }
    } elseif ($outcome -eq 'provider-error') {
        Write-Host ("  {0} ended on a provider outage ({1}) - not counted against the ticket." -f $id, $(if ($providerErrorSignal) { $providerErrorSignal.Error } else { 'transient API error' })) -ForegroundColor DarkYellow
    } elseif ($outcome -eq 'idle-stall') {
        $stallDetail = if ($null -ne $idleStallVerdict) { '{0} quiet for {1:N1} min' -f $idleStallVerdict.MatchedLine, $idleStallVerdict.QuietMinutes } else { 'idle background-task stall' }
        Write-Host ("  {0} ended on an agy idle background-task stall ({1}) - terminated early; not counted toward idle hold, thrash quarantine, or complexity escalation." -f $id, $stallDetail) -ForegroundColor DarkYellow
    } elseif ($outcome -eq 'self-yield') {
        $gradeDetail = if ($null -ne $gradeInfoBefore -and $null -ne $gradeInfoAfter) { '{0} -> {1}' -f $gradeInfoBefore.Grade, $gradeInfoAfter.Grade } else { 'raised' }
        Write-Host ("  {0} self-yielded (grade {1}, status {2}) - not dropped; ranked again at its raised grade, neutral for idle/thrash/escalation." -f $id, $gradeDetail, $statusAfter) -ForegroundColor Cyan
    } elseif ($outcome -eq 'drift-requeue') {
        $driftDetail = if ($null -ne $domainDriftRow -and @($domainDriftRow.touchedDomains).Count -gt 0) { (@($domainDriftRow.touchedDomains) -join ', ') } else { 'widened' }
        Write-Host ("  {0} drift-requeued (domains {1}, status {2}) - not dropped; ranked again at its widened **Domains:** header, neutral for idle/thrash/escalation." -f $id, $driftDetail, $statusAfter) -ForegroundColor Cyan
    } elseif ($outcome -eq 'device-wait') {
        Write-Host ("  {0} device-wait: no emulator slot was free (status {1}) - neutral for idle/thrash/escalation; offered again when a slot frees." -f $id, $statusAfter) -ForegroundColor Cyan
    } elseif ($outcome -eq 'cross-audit-pass') {
        Write-Host ("  {0} passed read-only cross-model audit ({1} -> {2}) - neutral for idle/thrash/escalation." -f $id, $statusBefore, $statusAfter) -ForegroundColor Cyan
    } elseif ($outcome -eq 'cross-audit-bounce') {
        Write-Host ("  {0} bounced back from cross-model audit ({1} -> {2}) - neutral for idle/thrash/escalation." -f $id, $statusBefore, $statusAfter) -ForegroundColor Cyan
    } elseif ($outcome -eq 'readOnlyViolation') {
        Write-Host ("  {0} failed cross-model audit read-only guard ({1})." -f $id, $crossAuditRoDetail) -ForegroundColor Red
    } elseif ($progressed) {
        if (-not $compactMode) { Write-Host ("  {0} progressed - ranked again." -f $id) -ForegroundColor Green }
    } elseif (-not $moved) {
        if (-not $compactMode) { Write-Host ("  {0} did not move - dropped for the rest of this run." -f $id) -ForegroundColor DarkYellow }
    }
    if ($null -ne $domainDriftRow -and $domainDriftRow.mode -ceq 'postPassAudit') {
        Write-Host ("  run-spec-queue: WARNING {0} domain drift audit - touched [{1}] outside allowed [{2}] (paths: {3}; unattributed: {4})" -f `
                $id, (@($domainDriftRow.touchedDomains) -join ', '), (@($domainDriftRow.allowedDomains) -join ', '),
                (@($domainDriftRow.paths) -join ', '), [int]$domainDriftRow.unattributed) -ForegroundColor Yellow
    }
    if ($series.Count -ge (Get-IdleRunPolicy).Threshold) {
        Write-Host ("  {0}: {1} run(s) in a row without a status move, last '{2}' - automatic ranking will pass it over until its spec file is edited or a run moves the status." -f `
                $id, $series.Count, $series.LastOutcome) -ForegroundColor DarkYellow
        Write-Host ("  it is marked [idle {0}, {1}] in {2}; run it by name to override." -f `
                $series.Count, $series.LastOutcome, (Get-SzaPath 'releaseQueue' -Relative)) -ForegroundColor DarkGray
    }
    if ($ExitOnLimit -and $outcome -eq 'limit-hit') { $endedOnLimit = $true; break }
}

# S4464: the end of this run, stamped for the next start. A shared stop flag this run read is older than
# this moment; one set after it is not - that is how Get-StopFileVerdict tells a leftover from a stop
# that stands. Every normal exit of the loop passes here; Ctrl+C and a kill do not, and the runs journal
# stands in for the stamp then.
try {
    Confirm-RunDir
    $endStamp = [ordered]@{ instance = $Instance; endedAt = (Get-Date).ToString('s'); pid = $PID }
    Set-SzaFileDoText -Path (Join-Path $runDir 'last-run-end.json') -Content (($endStamp | ConvertTo-Json -Compress) + [Environment]::NewLine) -Replace
} catch {
    Write-Host ("run-spec-queue: could not stamp the end of the run - {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
}

# ---------------------------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------------------------

if (-not $compactMode) {
    Write-Host ''
    Write-Host ('=' * 78) -ForegroundColor DarkGray
    Write-Host '  run-spec-queue summary' -ForegroundColor Cyan
    Write-Host ('=' * 78) -ForegroundColor DarkGray

    if ($results.Count -eq 0) {
        Write-Host '  nothing ran.'
    } else {
        $results | Format-Table -AutoSize id, statusBefore, statusAfter, outcome, minutes, idle | Out-String | Write-Host
        $movedCount = ($results | Where-Object { $_.moved }).Count
        Write-Host ("  {0} ticket(s) run, {1} moved, {2} stayed put." -f $results.Count, $movedCount, ($results.Count - $movedCount))
        $limitHits = @($results | Where-Object { $_.outcome -eq 'limit-hit' }).Count
        if ($limitHits -gt 0) {
            Write-Host ("  {0} run(s) ended on the usage limit - not counted against their tickets." -f $limitHits) -ForegroundColor Magenta
        }
        Write-Host ("  journal: {0}" -f $journal)
    }

    # Said in the summary because a stopped run that is waiting for the limit and one that has run out of
    # tickets look the same from the table above, and they call for opposite responses (S4265).
    $summaryHold = Get-LimitHoldState -Path $limitHoldPath
    if ($summaryHold.Active) {
        Write-Host ''
        Write-Host ("  WAITING FOR THE USAGE LIMIT: {0}, set by instance '{1}' on {2} - nothing launches before {3}." -f `
                $(if ($summaryHold.RateLimitType) { $summaryHold.RateLimitType } else { 'usage' }), $summaryHold.Instance,
                $(if ($summaryHold.Ticket) { $summaryHold.Ticket } else { 'a ticket' }),
                $summaryHold.Until.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss')) -ForegroundColor Magenta
        Write-Host ("  The queue is not empty or idle. Delete {0} to end the wait early." -f $limitHoldPath) -ForegroundColor DarkGray
    }
    Write-Host ''
    try { $host.UI.RawUI.WindowTitle = "run-spec-queue ($Instance) - done" } catch { }
}

# 5: the usage limit was already in force and -ExitOnLimit launched nothing; a launch that hit the limit exits 0
# and says so in its journal row (limit-hit).
if (-not $ranAny -and $endedOnLimit) { exit 5 }
if (-not $ranAny) { exit 3 }
exit 0
