# The agent of a pass (TASK-FLOW rules 42 and 48; S0016 R9, R17, R26, R27): the first agent of the owner's agentOrder
# that may take the ticket, and the machine-wide per-agent hold that makes a spent agent wait while the next one works.
#
# Dot-source this file after paths.ps1, registry.ps1, ledger-watch.ps1 and loop.ps1; it defines functions only, sets
# no preference and prints nothing.
#
#   Get-PqTicketLevel -RepoPath <dir> -TicketId <id>
#       light, medium or hard from the spec's `**Complexity:**` line (rule 51, the runner's reader; a grade 0-100
#       answers its band), or '' for none.
#   Get-PqTicketLevelInfo -RepoPath <dir> -TicketId <id>
#       the same one reading of the line, with the answer named: level, why (declared, noLine, noFile or
#       unrecognised) and captureDefault (the recognised 'medium - not assessed at capture' text). The doctor
#       reports on the why; nothing re-derives the regex a second time.
#   Get-PqAgentPrompt -Agent <record> -RepoPath <dir>
#       @{ ok; template; why }. slash: template $null (the repository's own runner.promptTemplate, as today). file: a
#       template that tells the agent to open the pipeline's command file, when the repository's template is a slash
#       command and that file exists (a project or user command or skill, or the plugin's own skill for /sza:<skill>);
#       a command the repository does not have falls back to the shared default, the plugin's lifecycle skill. A
#       template that is plain text is used as it is. why noPipelineForm when no command file is found.
#   Get-PqAgentHold -Name <agent> / Test-PqAgentHeld -Hold <hold> -Agent <record>
#       the hold of rule 48 (or $null), and whether it still keeps the agent out. A hold with until in the future holds;
#       one with until $null holds for limitPollMinutes after it was written, then lets one probe pass through.
#       While that probe pass is in flight (another live worker of the agent), the agent stays held for everyone else.
#   Test-PqAgentProbeDue -Hold <hold> -Agent <record> / Get-PqPassAgentMax -Pick <pick> / Get-PqProbeResult
#       whether the next pass of the agent is the probe of a poll hold; the agent cap of the assignment (1 for a probe,
#       so two workers never probe at once); and the `agent.probe` result (ok, limit, error) of a pass that was one.
#   Set-PqAgentHold -Name -Pass -Source -Detector [-Until] [-ResetSource] [-Record] [-PassThru] / Remove-PqAgentHold -Name
#       write (until only ever moves forward; a guessed until never past six hours) or clear holds\<agent>.json. With
#       -PassThru the write answers @{ until; resetSource; started } (started: the hold was not holding before).
#   Set-PqAgentHoldFromPass -Log -Name -Pass .. / Remove-PqAgentHoldAfterPass -Log -Name ..
#       the same two, with their events: agent.hold and, once per hold, the start of its agent.fallback; agent.resume
#       and the end of that fallback (TASK-FLOW 0.50).
#   Get-PqHoldResetSource -Hold <hold> / Get-PqLogLimitReset -RepoPath -TicketId -Record
#       where a hold's reset time came from (log or guessed; a hold written before 0.50 reads by its until), and the
#       same reading of a pass's own log: @{ until; resetSource } or $null.
#   Select-PqAgent -Registry <registry> -RepoPath <dir> -Level <level>
#       @{ agent; record; template; fallbacks } for the first agent that passes every test, or with agent $null when
#       none does. fallbacks lists @{ from; why } (limit, maxParallel, levelNotAllowed, noPipelineForm) for each passed over.
#       An agent whose spillover flag is false (Get-PqAgentSpillover) is passed over while an agent before it is at its
#       maxParallel and would otherwise take the ticket: why spilloverRefused, with behind naming the busy agents
#       (TASK-FLOW 0.57).
#   Get-PqLiveProviderSnapshot -Registry <reg> [-Skip <stopAgents>] [-Now <time>]
#       read-only snapshot from one scan of run/worker-*.json, holds, claude-mode.json, cached claude-weekly.json (never probes),
#       routeBreaker state, ceilings, and spillover flags. Never mutates state or calls Invoke-PqStateLock.
#   Test-PqProviderAvailableForCandidate -Snapshot <snap> -Registry <reg> -RepoPath <path> -Level <lvl> -Score <int> [-Avoid <agent>] [-RaterDue]
#       evaluates agentOrder against a precomputed snapshot with Select-PqAgent precedence; returns @{ ok; agent; passOver; busyAgents; why; fallbacks }.
#   Get-PqRankingFallbacks -Pick <pick>
#       the pass-overs a ranking records with agent.fallback: every reason but a limit, which is recorded when its
#       hold starts and ends, never per ranking (TASK-FLOW 0.50).
#
# A limit is read only from the provider's own output: Claude's transcript (the repository runner's detector), another
# provider's pass log by its record's limitDetector pattern. A fast failure with no limit text is an ordinary failed
# pass, never a probable limit (owner, 2026-10-29: the next provider only on a spent limit); S0082 proposes the
# contract's fast-failure sentence, source `fastFailure` and `agent.unproven` reserved.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
if (-not (Test-SzaFunction Get-SzaFileDoSessions)) {
    $szaSessionLib = Join-Path $PSScriptRoot '..\..\lib\filedo-session.ps1'
    if ([IO.File]::Exists($szaSessionLib)) { . $szaSessionLib } # native-guard: load-time check for optional session helper
}
$script:PqFastFailureSeconds = 120

# One reading of the `**Complexity:**` line (rule 51), with the answer named. The level is the contract's
# three words (the Russian spellings included), and why says how it was reached: declared, noLine (no
# `**Complexity:**` in the header window), noFile (no record, no file named, the file gone, the ledger
# unreadable) or unrecognised (a value the reader does not accept - a Stage 0 rung such as
# "Complex (..)" reads as no declaration, on purpose). captureDefault is true only for the capture text
# 'medium - not assessed at capture': a recognised level under rule 51 that is still not an assessment,
# which S0041 reports separately rather than redefining the recognition.
#
# TASK-FLOW 0.32 (S0139), 0.71 item C (CANONR-0565): the value is read by the one parser of the line
# (spec_catalog/lib/complexity-grade.ps1), so a grade 0-100 is recognised too; grade is 0-100 (-1 for none; there is
# no old-scale score field, CANONR-0672), numeric says the line
# carries a digit, pinned that the owner marked it, spec the spec file's full path ('' when there is none).
. (Join-Path $PSScriptRoot '..\..\spec_catalog\lib\complexity-grade.ps1')
# Get-LimitLogTail: the lines of a pass log a limit and its reset time are read from (TASK-FLOW 0.50).
. (Join-Path $PSScriptRoot '..\..\batch\_limit-tail.ps1')
# Longest-waiter-first provider slot queue (TASK-FLOW 0.65; CANONR-0441).
. (Join-Path $PSScriptRoot 'slot-wait.ps1')
# The weekly limit of the subscription and the reserve kept for the owner on it (TASK-FLOW 0.70; CANONR-0535).
. (Join-Path $PSScriptRoot 'claude-weekly.ps1')
# The headless mode check of the Claude CLI (CANONR-0681).
. (Join-Path $PSScriptRoot 'claude-mode.ps1')
# The route breaker: a failing agent and model is skipped for a time (TASK-FLOW 0.75; CANONR-0672).
. (Join-Path $PSScriptRoot 'breaker.ps1')
# The owner's window to a provider, which the robots leave alone while it is open (CANONR-1524).
. (Join-Path $PSScriptRoot 'owner-window.ps1')
# The local LLM committed-memory launch guard (CANONR-1612).
. (Join-Path $PSScriptRoot 'local-memory.ps1')
function Get-PqTicketLevelInfo {
    # CANONR-0823: a caller that loops over tickets passes its Get-PqLedgerSnapshot; without it each call reads the
    # whole ledger and archive again.
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Snapshot = $null)
    $info = [pscustomobject]@{ id = $TicketId; level = ''; why = 'noLine'; captureDefault = $false; grade = -1; numeric = $false; pinned = $false; spec = ''; parallel = $false; agentLane = [string[]]@() }
    try {
        $snap = if ($null -ne $Snapshot) { $Snapshot } else { Get-PqLedgerSnapshot -RepoPath $RepoPath }
        # An old id (formerIds) or the owner's short number names the same ticket (TASK-FLOW 0.37).
        $current = Resolve-PqSnapshotTicketId $snap $TicketId
        if (-not $current) { $info.why = 'noFile'; return $info }
        $TicketId = $current
        $info.id = $current
        $file = [string]$snap.tickets[$TicketId].file
        if (-not $file) { $info.why = 'noFile'; return $info }
        $spec = Resolve-PqRepoPathValue $snap.root $file
        if (-not (Test-SzaFileDoPath -Path $spec -PathType Leaf -DotNet)) { $info.why = 'noFile'; return $info }
        $info.spec = $spec
        $raw = ''
        $head = @(Get-SzaFileDoTextLines -Path $spec -Head 40)
        # S0140: the decomposable flag is read whatever the grade line holds.
        $info.parallel = [bool](Get-SzaParallelFlag $head).flagged
        # TASK-FLOW 0.108 (CANONR-1607): strict agent-lane list, read whatever the grade line holds.
        $info.agentLane = [string[]]@(Get-SzaAgentLane $head)
        foreach ($line in $head) {
            if ($line -match '^\*\*Complexity:\*\*\s*(.+?)\s*$') { $raw = $Matches[1]; break }
        }
        if (-not $raw) { $info.why = 'noLine'; return $info }
        $g = ConvertFrom-SzaComplexityValue $raw
        if (-not $g.recognised) { $info.why = 'unrecognised'; return $info }
        $info.level = $g.level
        $info.why = 'declared'
        $info.grade = $g.grade
        $info.numeric = $g.numeric
        $info.pinned = $g.pinned
        if (-not $g.numeric -and $g.level -ceq 'medium' -and $raw -imatch 'not assessed at capture') { $info.captureDefault = $true }
    }
    catch { $info.why = 'noFile' }
    return $info
}

function Get-PqTicketLevel {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId)
    return (Get-PqTicketLevelInfo -RepoPath $RepoPath -TicketId $TicketId).level
}

function Get-PqRulesReminder {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    $contractFile = [string](Get-PqValue $Agent 'contractFile' '')
    $hasClaude = (Test-SzaFileDoPath -Path (Join-Path $RepoPath 'CLAUDE.md') -PathType Leaf -DotNet)
    $hasContract = [bool]($contractFile -and (Test-SzaFileDoPath -Path (Join-Path $RepoPath $contractFile) -PathType Leaf -DotNet))
    $rulesDir = Join-Path $RepoPath '.claude/rules'
    $hasAreaRules = $false
    # An unreadable or vanishing folder costs this sentence at most: it must never abort the agent pick.
    try {
        if ((Test-SzaFileDoPath -Path $rulesDir -PathType Container -DotNet)) {
            $hasAreaRules = (@(Get-SzaFileDoChildFiles -Path $rulesDir -Filter '*.md' -Recurse -IncludeHidden).Count -gt 0)
        }
    }
    catch { $hasAreaRules = $false }
    $head = ''
    if ($hasClaude -and $contractFile -cne 'CLAUDE.md') {
        $head = if ($hasContract) { "Before your first edit or command, read CLAUDE.md (and $contractFile) in full" }
                else { 'Before your first edit or command, read CLAUDE.md in full' }
    }
    elseif ($hasContract -and $hasAreaRules) {
        $head = "Before your first edit or command, read $contractFile in full"
    }
    elseif ($hasAreaRules) {
        $head = 'Before your first edit or command'
    }
    if (-not $head) { return '' }
    if ($hasAreaRules) {
        return " $head; open every .claude/rules/*.md file whose paths: frontmatter matches the area you touch."
    }
    return " $head."
}

function Get-PqCommandForwardTarget([string]$Path) {
    if (-not $Path -or -not (Test-SzaFileDoPath -Path $Path -PathType Leaf -DotNet)) { return $null }
    try {
        $lines = @(Get-SzaFileDoTextLines -Path $Path -Head 40)
        $idx = 0
        $inFrontmatter = $false
        foreach ($line in $lines) {
            if ($idx -eq 0) {
                if ($line.Trim() -cne '---') { return $null }
                $inFrontmatter = $true
                $idx++
                continue
            }
            if ($idx -ge 40 -or ($inFrontmatter -and $line.Trim() -ceq '---')) { break }
            if ($line -match '^\s*forwards_to:\s*(?<target>sza:[A-Za-z0-9_-]+)\s*$') {
                return $Matches['target']
            }
            $idx++
        }
    }
    catch { }
    return $null
}

function Get-PqAgentPrompt {
    param([Parameter(Mandatory)]$Agent, [Parameter(Mandatory)][string]$RepoPath)
    if ((Get-PqValue $Agent 'promptForm' 'slash') -cne 'file') { return @{ ok = $true; template = $null; why = $null } }
    $template = $null
    try {
        $profileFile = Join-Path $RepoPath '.sza-profile.json'
        if ((Test-SzaFileDoPath -Path $profileFile -PathType Leaf -DotNet)) {
            $p = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $profileFile)
            $runner = Get-PqValue $p 'runner'
            $template = [string](Get-PqValue $runner 'promptTemplate' '')
        }
    }
    catch { return @{ ok = $false; template = $null; why = 'noPipelineForm' } }
    $default = [string]$script:PqRepoDefaults.runner.promptTemplate
    if (-not $template) { $template = $default }
    $reminder = Get-PqRulesReminder -Agent $Agent -RepoPath $RepoPath
    if ($template -notmatch '^/') { return @{ ok = $true; template = ($template.Replace('{Id}', '{id}') + $reminder); why = $null } }
    $paths = Get-PqRepoPaths -RepoPath $RepoPath
    $commandFile = Find-PqCommandFile -Template $template -Paths $paths
    # A command the repository does not have falls back to the shared default, as run-spec-queue.ps1 does for Claude.
    if (-not $commandFile -and $template -cne $default) {
        $template = $default
        $commandFile = Find-PqCommandFile -Template $template -Paths $paths
    }
    if (-not $commandFile -or $template.Replace('{Id}', '{id}') -notmatch '^/(?<name>[A-Za-z0-9_:-]+)(?<rest>.*)$') {
        return @{ ok = $false; template = $null; why = 'noPipelineForm' }
    }
    $name = $Matches['name']
    $rest = $Matches['rest'].Trim()
    # Unwrap plugin forwarder stubs (e.g. .claude/commands/spec-all.md with `forwards_to: sza:spec-all`)
    # so non-Claude agents open the actual skill SKILL.md instead of stopping on the missing Skill tool.
    $fwd = Get-PqCommandForwardTarget $commandFile
    if ($fwd) {
        $fwdFile = Find-PqCommandFile -Template "/$fwd" -Paths $paths
        if ($fwdFile) {
            $commandFile = $fwdFile
            $name = $fwd
        }
    }
    $rel = [IO.Path]::GetRelativePath($paths.Root, $commandFile)
    if ([IO.Path]::IsPathRooted($rel) -or $rel.StartsWith('..')) { $rel = $commandFile }
    $rel = $rel.Replace('\', '/')
    # AGENTS.md section 9 of the origin: an agent without slash commands opens the command file and follows it.
    # The argument string ends the prompt: a sentence after it reaches the command as part of its argument (S0140).
    $text = "You have no slash commands.$reminder Open the file $rel and follow its instructions exactly, as the command /$name would, with this argument string: $rest"
    return @{ ok = $true; template = $text; why = $null }
}

# The file behind a /<name> template, or $null: <commandsDir>/<name>.md or .claude/skills/<name>/SKILL.md in the
# repository, then the user's ~/.claude; /sza:<skill> is the plugin's own skills/<skill>/SKILL.md beside this harness.
function Find-PqCommandFile([string]$Template, $Paths) {
    if ($Template -notmatch '^/(?<name>[A-Za-z0-9_:-]+)') { return $null }
    $name = $Matches['name']
    $candidates = if ($name -match '^sza:(?<skill>.+)$') {
        @(Join-Path $PSScriptRoot "..\..\..\..\skills\$($Matches['skill'])\SKILL.md")
    }
    elseif ($name -match ':') { @() }
    else {
        $userDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
        @((Join-Path $Paths.CommandsDir "$name.md"), (Join-Path $Paths.Root ".claude\skills\$name\SKILL.md"),
            (Join-Path $userDir "commands\$name.md"), (Join-Path $userDir "skills\$name\SKILL.md"))
    }
    foreach ($c in $candidates) { if ([IO.File]::Exists($c)) { return [IO.Path]::GetFullPath($c) } } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
    return $null
}

function Get-PqAgentHold([Parameter(Mandatory)][string]$Name) {
    $file = Get-PqPath -Kind hold -Agent $Name
    if (-not [IO.File]::Exists($file)) { return $null } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    return (Read-PqState $file)
}

function Test-PqAgentHeld($Hold, $Agent) {
    if ($null -eq $Hold) { return $false }
    $now = [DateTimeOffset]::UtcNow
    $until = Get-PqValue $Hold 'until'
    if ($until) {
        try { return ([DateTimeOffset]::Parse([string]$until) -gt $now) } catch { return $false }
    }
    $written = $null
    try { $written = [DateTimeOffset]::Parse([string](Get-PqValue $Hold 'writtenAt')) } catch { return $false }
    $poll = [int](Get-PqValue $Agent 'limitPollMinutes' 30)
    if ($written.AddMinutes($poll) -gt $now) { return $true }
    # Rule 48: one probe pass decides. Past the poll, a live pass of the agent on another worker is that probe, and the
    # agent stays held for every other worker until it ends (it clears the hold or writes it again).
    $name = [string](Get-PqValue $Hold 'agent' (Get-PqValue $Agent 'name' ''))
    return ($name -and (Invoke-PqAgentLiveCount -Name $name -AgentRecord $Agent) -gt 0)
}

# True when the hold is a poll hold (until $null) whose limitPollMinutes have run out: the next pass is its probe.
function Test-PqAgentProbeDue($Hold, $Agent, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow) {
    if ($null -eq $Hold -or (Get-PqValue $Hold 'until')) { return $false }
    try { $written = [DateTimeOffset]::Parse([string](Get-PqValue $Hold 'writtenAt')) } catch { return $false }
    return ($written.AddMinutes([int](Get-PqValue $Agent 'limitPollMinutes' 30)) -le $Now)
}

# The agent cap the assignment is checked against: 1 while the pass would be a probe, so the assignment's own lock lets
# exactly one worker take it; otherwise the record's maxParallel.
function Get-PqPassAgentMax($Pick) {
    if (Test-PqAgentProbeDue (Get-PqAgentHold ([string]$Pick.agent)) $Pick.record) { return 1 }
    # The probe of a tripped route is one pass (TASK-FLOW 0.75 section 51 item C).
    if (Get-PqValue $Pick 'routeProbe' $false) { return 1 }
    return [int](Get-PqValue $Pick.record 'maxParallel' 1)
}

# The `agent.probe` result of a pass that was a probe: limit when it ended on one, error when it was killed, failed to
# run or ended in a failure outcome, else ok.
function Get-PqProbeResult([int]$Limits, [bool]$Killed, [bool]$Failed, [string]$Outcome) {
    if ($Limits -gt 0) { return 'limit' }
    if ($Killed -or $Failed -or $Outcome -cin @('child-failed', 'launch-failed', 'timeout', 'provider-error', 'idle-stall')) { return 'error' }
    return 'ok'
}

# The longest a guessed hold runs (TASK-FLOW 0.50): six hours from its own writtenAt.
$script:PqGuessedHoldCapSeconds = 6 * 3600

# Where the reset time of a hold came from (TASK-FLOW 0.50): the record's resetSource, else - a hold written before
# 0.50 - `log` with a timestamp and `guessed` without one, which is what every such hold was.
function Get-PqHoldResetSource($Hold) {
    $source = [string](Get-PqValue $Hold 'resetSource' '')
    if ($source -ceq 'log' -or $source -ceq 'guessed') { return $source }
    if (Get-PqValue $Hold 'until') { return 'log' }
    return 'guessed'
}

function Set-PqAgentHold {
    <#
    .SYNOPSIS
        Write the hold of an agent; with -PassThru answer what was written and whether the hold started here.
    .DESCRIPTION
        -ResetSource says where -Until came from (TASK-FLOW 0.50): `log`, read from the provider's own message, or
        `guessed`, whose until is cut to six hours after the moment of writing. A timestamp already on disk that lies
        further ahead is kept, with its own source. -Record, the agent's record, is read for limitPollMinutes when the
        hold on disk names no time; without it the shipped default stands.
    #>
    param([Parameter(Mandatory)][string]$Name, [string]$Pass, [string]$Source = 'fastFailure', [string]$Detector = 'unproven', [string]$Until,
        [string]$ResetSource = 'log', $Record = $null, [string]$Reason = '', [switch]$PassThru)
    # Resolved before the lock: the lock's body sees Invoke-PqStateLock's own $name, which shadows $Name.
    $file = Get-PqPath -Kind hold -Agent $Name
    $agentName = $Name
    $result = Invoke-PqStateLock {
        $dir = Split-Path -Parent $file
        if (-not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
        $now = [DateTimeOffset]::UtcNow
        $old = Read-PqState $file
        $wasHeld = Test-PqAgentHeld $old $Record
        # Rule 48: until only ever moves forward; $null never replaces a timestamp still in the future.
        $oldUntil = Get-PqValue $old 'until'
        $newUntil = if ($Until) { $Until } else { $null }
        $newSource = if ($ResetSource -ceq 'guessed') { 'guessed' } else { 'log' }
        if ($newSource -ceq 'guessed' -and $newUntil) {
            # A guessed time never runs past six hours (TASK-FLOW 0.50).
            try {
                $cap = $now.AddSeconds($script:PqGuessedHoldCapSeconds)
                if ([DateTimeOffset]::Parse($newUntil) -gt $cap) { $newUntil = $cap.ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }
            }
            catch { }
        }
        if ($oldUntil) {
            try {
                $o = [DateTimeOffset]::Parse([string]$oldUntil)
                if ($o -gt $now -and (-not $newUntil -or [DateTimeOffset]::Parse($newUntil) -lt $o)) { $newUntil = [string]$oldUntil; $newSource = (Get-PqHoldResetSource $old) }
            }
            catch { }
        }
        $obj = [ordered]@{
            agent = $agentName
            until = $newUntil
            source = $Source
            detector = $Detector
            resetSource = $newSource
            writtenAt = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            pass = $Pass
        }
        # CANONR-1598: why the provider is held when it is not a spent quota (`server-down`: its local server does not answer).
        if ($Reason) { $obj.reason = $Reason }
        $tmp = "$file.$PID.tmp"
        Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Replace
        Move-SzaFileDoReplace -Source $tmp -Destination $file
        [pscustomobject]@{ until = $newUntil; resetSource = $newSource; started = (-not $wasHeld) }
    }
    if ($PassThru) { return $result }
}

# A hold written for a pass that ended on a limit, with its events (TASK-FLOW 0.50): agent.hold and - only when the
# hold was not holding before, so two workers meeting one wall write one - the start of its agent.fallback (from the
# agent, why limit, and no `to`: the agent of the next pass is not known yet). Answers what Set-PqAgentHold -PassThru
# answers. A worker or a run may be absent; a log that is absent writes no event.
function Set-PqAgentHoldFromPass {
    param($Log, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Pass, [string]$Detector = 'unproven', [string]$Until,
        [string]$ResetSource = 'guessed', $Record = $null, [string]$Run = '', [string]$Repo = '', [string]$Id = '', $Worker = $null, [string]$Reason = '')
    $hold = Set-PqAgentHold -Name $Name -Pass $Pass -Source 'log' -Detector $Detector -Until $Until -ResetSource $ResetSource -Record $Record -Reason $Reason -PassThru
    $null = Write-PqEvent -Log $Log -Ev 'agent.hold' -Run $Run -Repo $Repo -Id $Id -Pass $Pass -Worker $Worker -Agent $Name -D ([ordered]@{
        agent = $Name; until = $hold.until; source = 'log'; detector = $Detector; resetSource = $hold.resetSource
    })
    if ($hold.started) {
        $start = [ordered]@{ from = $Name; repo = $Repo; id = $Id; why = 'limit'; change = 'start' }
        if ($hold.until) { $start.until = $hold.until }
        $start.resetSource = $hold.resetSource
        $null = Write-PqEvent -Log $Log -Ev 'agent.fallback' -Run $Run -Repo $Repo -Id $Id -Pass $Pass -Worker $Worker -Agent $Name -D $start
    }
    return $hold
}

function Remove-PqAgentHold([Parameter(Mandatory)][string]$Name) {
    $file = Get-PqPath -Kind hold -Agent $Name
    Invoke-PqStateLock {
        if ((Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) { Remove-SzaFileDoItem -Path $file -Permanent -NoUndo -IgnoreErrors; return $true }
        return $false
    }
}

# The hold a finished pass cleared, with its events (TASK-FLOW 0.50): agent.resume and the end of the hold's
# agent.fallback (from and to the agent, why limit). $true when a hold was removed, $false when there was none.
# -By owner is the owner's release of a hold (pq agents -Release): it names no pass, so repo and id are absent.
function Remove-PqAgentHoldAfterPass {
    param($Log, [Parameter(Mandatory)][string]$Name, [string]$Run = '', [string]$Repo = '', [string]$Id = '', [string]$Pass = '', $Worker = $null,
        [string]$By = '')
    $old = Get-PqAgentHold $Name
    if (-not (Remove-PqAgentHold -Name $Name)) { return $false }
    $resume = Get-PqHoldResume $old
    $by = if ($By) { $By } else { [string](Get-PqValue $resume 'by' 'reset') }
    $null = Write-PqEvent -Log $Log -Ev 'agent.resume' -Run $Run -Repo $Repo -Id $Id -Pass $Pass -Worker $Worker -Agent $Name -D ([ordered]@{
        agent = $Name; heldFor = (Get-PqValue $resume 'heldFor' 0); by = $by
    })
    $end = [ordered]@{ from = $Name; to = $Name; why = 'limit'; change = 'end' }
    if ($Repo) { $end.repo = $Repo; $end.id = $Id }
    $null = Write-PqEvent -Log $Log -Ev 'agent.fallback' -Run $Run -Repo $Repo -Id $Id -Pass $Pass -Worker $Worker -Agent $Name -D $end
    return $true
}

# CANONR-1598: `server-down` when the pass that just matched the limit pattern ended on a refused connection - the provider's
# local server is not running - and '' for a real spent limit. Read from the pass's own log tail and, when that log is not
# kept, from the kind the runner wrote into its limit-hold file in the last five minutes.
function Get-PqPassLimitKind {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, [Parameter(Mandatory)][string]$Agent, $Record)
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $file = Join-Path $paths.RunsDir "$TicketId.$Agent.log"
        if (-not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) { $file = Join-Path $paths.RunsDir "$TicketId.log" }
        if ((Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet) -and (Test-LimitServerDownText (Get-LimitLogTail (Get-SzaFileDoText -Path $file)))) { return 'server-down' }
        $hold = Join-Path $paths.RunsDir $(if ($Agent -ceq 'claude') { 'limit-hold.json' } else { "limit-hold.$Agent.json" })
        if ((Test-SzaFileDoPath -Path $hold -PathType Leaf -DotNet) -and ([IO.File]::GetLastWriteTimeUtc($hold) -gt [DateTime]::UtcNow.AddMinutes(-5))) { # native-guard: one read after a pass
            if ([string](Get-PqValue (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $hold)) 'rateLimitType' '') -ceq 'server-down') { return 'server-down' }
        }
    }
    catch { }
    return ''
}

# Where the watcher of the `local` provider lives (it is the owner's own install, outside this repository), and what to run.
function Get-PqLocalServerStarter {
    return (Join-Path $HOME '.sza' 'local-llm' 'local-llm.ps1')
}

# CANONR-1598: the watcher is not started with Windows, so a restart leaves `local` dead at the head of the order. When a pass
# ended on a refused connection, start it (`local-llm.ps1 start` is idempotent: "already running" when the watcher lives) and
# answer the one line that says so. The watcher starts the server only while the committed memory is at or below its gate
# (60 GB by default), so the server may still be waiting for memory; the hold keeps probing until it answers.
function Start-PqLocalServer {
    $starter = Get-PqLocalServerStarter
    if (-not (Test-SzaFileDoPath -Path $starter -PathType Leaf -DotNet)) {
        return "the local server does not answer and $starter is not installed - nothing to start it"
    }
    $out = ''
    try { $out = ((& pwsh -NoProfile -File $starter start 2>&1) | Out-String).Trim() } catch { $out = "start failed: $($_.Exception.Message)" }
    return "the local server does not answer - asked its watcher to start it ($out); the watcher starts the server only while the committed memory is 60 GB or less, so it may wait for memory. Start by hand: pwsh -NoProfile -File $starter start"
}

function Get-PqAgentSessionHostProfile($AgentRecord) {
    if ($null -eq $AgentRecord) { return '' }
    $sh = Get-PqValue $AgentRecord 'sessionHost' $null
    if ($null -eq $sh -or $sh -is [string] -or $sh -is [ValueType] -or $sh -is [array]) { return '' }
    return ([string](Get-PqValue $sh 'profile' '')).Trim()
}

function Get-PqAgentSessionHostFileDoPath($AgentRecord) {
    if ($null -eq $AgentRecord) { return '' }
    $sh = Get-PqValue $AgentRecord 'sessionHost' $null
    if ($null -eq $sh -or $sh -is [string] -or $sh -is [ValueType] -or $sh -is [array]) { return '' }
    return ([string](Get-PqValue $sh 'filedoPath' '')).Trim()
}

function Resolve-PqAgentRecordByName {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$Registry = $null
    )
    if ($null -ne $AgentRecord) { return $AgentRecord }
    if ($null -ne $Registry) {
        foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
            if ($null -ne $a -and [string](Get-PqValue $a 'name' '') -ceq $Name) { return $a }
        }
    }
    try {
        $regPath = Get-PqPath -Kind registry
        if ([IO.File]::Exists($regPath)) { # native-guard: polled fallback when caller did not pass AgentRecord/Registry
            $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $regPath) -DateKind String
            foreach ($a in @(Get-PqValue $doc 'agents' @())) {
                if ($null -ne $a -and [string](Get-PqValue $a 'name' '') -ceq $Name) { return $a }
            }
        }
    }
    catch { }
    return $null
}

function Test-PqHostSessionLive($Session) {
    if ($null -eq $Session) { return $false }
    $id = ([string](Get-PqValue $Session 'id' '')).Trim()
    if (-not $id) { return $false }
    $st = ([string](Get-PqValue $Session 'state' '')).Trim().ToLowerInvariant()
    if ($st -cin @('ended', 'failed', 'stopped', 'cancelled', 'canceled')) { return $false }
    return $true
}

function Test-PqHostSessionMatchesTicket($Session, [string]$TicketId) {
    if ($null -eq $Session -or [string]::IsNullOrWhiteSpace($TicketId)) { return $false }
    $title = ([string](Get-PqValue $Session 'title' '')).Trim()
    if (-not $title) { return $false }
    return ($title -ceq $TicketId) -or $title.StartsWith("$TicketId ", [StringComparison]::Ordinal)
}

function Get-PqLiveHostSessions {
    param([string]$FileDoPath = '')
    if (-not (Test-SzaFunction Get-SzaFileDoSessions)) { return @() }
    try {
        $res = Get-SzaFileDoSessions -FileDoPath $FileDoPath
        if ($null -eq $res -or -not $res.ok) { return @() }
        return @(@($res.sessions) | Where-Object { Test-PqHostSessionLive $_ })
    }
    catch { return @() }
}

# Single-source live pass counts per agent: live run/worker-*.json entries (host-backed and direct)
# unioned and deduplicated by sessionId (plus startup-window ticket-prefix match) against live FileDO
# host sessions for each agent's sessionHost.profile.
function Get-PqUnifiedAgentLiveCounts {
    param(
        [AllowNull()]$Registry = $null,
        [AllowNull()]$HostSessions = $null,
        [switch]$IncludeSelf,
        [string]$SingleAgentName = '',
        [AllowNull()]$SingleAgentRecord = $null
    )
    $counts = [hashtable]::new([StringComparer]::Ordinal)
    $allWorkerSessionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $unmatchedTicketsByAgent = [hashtable]::new([StringComparer]::Ordinal)
    $runDir = Join-Path (Get-PqRoot) 'run'
    if ([IO.Directory]::Exists($runDir)) { # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
        foreach ($wf in @(Get-SzaFileDoChildFiles -Path $runDir -Filter 'worker-*.json' -IncludeHidden | ForEach-Object FullName)) {
            $s = Read-PqState $wf
            if ($null -eq $s) { continue }
            if (-not $IncludeSelf -and (Get-PqValue $s 'pid' 0) -eq $PID) { continue }
            if (-not (Test-PqStateOwner $s)) { continue }
            $ag = [string](Get-PqValue $s 'agent' '')
            $tk = [string](Get-PqValue $s 'ticket' '')
            if (-not $ag -or -not $tk) { continue }
            $counts[$ag] = if ($counts.ContainsKey($ag)) { [int]$counts[$ag] + 1 } else { 1 }
            $sid = ([string](Get-PqValue $s 'sessionId' '')).Trim()
            if ($sid) {
                [void]$allWorkerSessionIds.Add($sid)
            }
            else {
                if (-not $unmatchedTicketsByAgent.ContainsKey($ag)) {
                    $unmatchedTicketsByAgent[$ag] = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                }
                [void]$unmatchedTicketsByAgent[$ag].Add($tk)
            }
        }
    }

    $targetRecords = [ordered]@{}
    if ($SingleAgentName) {
        $rec = Resolve-PqAgentRecordByName -Name $SingleAgentName -AgentRecord $SingleAgentRecord -Registry $Registry
        if ($null -ne $rec) { $targetRecords[$SingleAgentName] = $rec }
    }
    elseif ($null -ne $Registry) {
        foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
            if ($null -eq $a) { continue }
            $an = [string](Get-PqValue $a 'name' '')
            if ($an) { $targetRecords[$an] = $a }
        }
    }

    $profileAgents = [Collections.Generic.List[object]]::new()
    foreach ($agName in $targetRecords.Keys) {
        $rec = $targetRecords[$agName]
        $prof = Get-PqAgentSessionHostProfile $rec
        if ($prof) {
            $profileAgents.Add([pscustomobject]@{
                agent      = [string]$agName
                profile    = $prof
                filedoPath = (Get-PqAgentSessionHostFileDoPath $rec)
            })
        }
    }
    if ($profileAgents.Count -eq 0) { return $counts }

    $hasCallerSessions = $PSBoundParameters.ContainsKey('HostSessions') -and ($null -ne $HostSessions)
    $sessionsByPath = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $sharedSessions = if ($hasCallerSessions) { @(@($HostSessions) | Where-Object { Test-PqHostSessionLive $_ }) } else { $null }

    foreach ($pa in $profileAgents) {
        $hsList = if ($hasCallerSessions) {
            $sharedSessions
        }
        else {
            $pKey = [string]$pa.filedoPath
            if (-not $sessionsByPath.ContainsKey($pKey)) {
                $sessionsByPath[$pKey] = @(Get-PqLiveHostSessions -FileDoPath $pKey)
            }
            $sessionsByPath[$pKey]
        }
        foreach ($hs in @($hsList)) {
            if (-not (Test-PqHostSessionLive $hs)) { continue }
            $hsProfile = ([string](Get-PqValue $hs 'profile' '')).Trim()
            if ($hsProfile -cne $pa.profile) { continue }
            $hsId = ([string](Get-PqValue $hs 'id' '')).Trim()
            if (-not $hsId -or $allWorkerSessionIds.Contains($hsId)) { continue }
            $matchedTicket = ''
            if ($unmatchedTicketsByAgent.ContainsKey($pa.agent)) {
                foreach ($candTk in @($unmatchedTicketsByAgent[$pa.agent])) {
                    if (Test-PqHostSessionMatchesTicket $hs $candTk) {
                        $matchedTicket = $candTk
                        break
                    }
                }
            }
            [void]$allWorkerSessionIds.Add($hsId)
            if ($matchedTicket) {
                [void]$unmatchedTicketsByAgent[$pa.agent].Remove($matchedTicket)
                continue
            }
            $counts[$pa.agent] = if ($counts.ContainsKey($pa.agent)) { [int]$counts[$pa.agent] + 1 } else { 1 }
        }
    }
    return $counts
}

# Calls Get-PqAgentLiveCount while remaining compatible with 1-parameter test mocks.
function Invoke-PqAgentLiveCount {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$Registry = $null,
        [AllowNull()]$HostSessions = $null,
        [switch]$IncludeSelf
    )
    $cmd = Get-Command -Name Get-PqAgentLiveCount -CommandType Function -ErrorAction Ignore
    if ($null -ne $cmd -and $cmd.Parameters.ContainsKey('HostSessions')) {
        $splat = @{ Name = $Name }
        if ($null -ne $AgentRecord) { $splat.AgentRecord = $AgentRecord }
        if ($null -ne $Registry) { $splat.Registry = $Registry }
        if ($PSBoundParameters.ContainsKey('HostSessions') -and $null -ne $HostSessions) { $splat.HostSessions = $HostSessions }
        if ($IncludeSelf) { $splat.IncludeSelf = $true }
        return [int](Get-PqAgentLiveCount @splat)
    }
    return [int](Get-PqAgentLiveCount $Name)
}

# Live passes of one agent, unioned and deduplicated against live FileDO host sessions for its sessionHost.profile.
function Get-PqAgentLiveCount {
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()]$AgentRecord = $null,
        [AllowNull()]$Registry = $null,
        [AllowNull()]$HostSessions = $null,
        [switch]$IncludeSelf
    )
    $splat = @{ SingleAgentName = $Name; SingleAgentRecord = $AgentRecord; Registry = $Registry; IncludeSelf = [bool]$IncludeSelf }
    if ($PSBoundParameters.ContainsKey('HostSessions') -and $null -ne $HostSessions) {
        $splat.HostSessions = $HostSessions
    }
    $map = Get-PqUnifiedAgentLiveCounts @splat
    if ($map.ContainsKey($Name)) { return [int]$map[$Name] }
    return 0
}

# The `why` vocabulary of `agent.fallback` (EVENTS.md). Select-PqAgent also records an agent the owner's
# `STOP-agent__<name>` keeps out (why `stopped`) for the console summary; that is the owner's stop, recorded by the
# stop itself, not a fallback test, so the loop writes no `agent.fallback` for it.
$script:PqFallbackWhys = @('limit', 'maxParallel', 'levelNotAllowed', 'aboveCeiling', 'noPipelineForm', 'launchFailed', 'spilloverRefused', 'routeBreaker', 'yielded')
function Test-PqFallbackWhy([string]$Why) { return $script:PqFallbackWhys -ccontains $Why }

# Whether an agent takes a ticket that a busy agent before it in agentOrder would take (TASK-FLOW 0.57 item A): its
# spilloverFromMaxParallel when the record carries a boolean, else false for costTier `metered` and true otherwise.
function Get-PqAgentSpillover($Agent) {
    if ($null -eq $Agent) { return $true }
    $flag = Get-PqValue $Agent 'spilloverFromMaxParallel'
    if ($flag -is [bool]) { return $flag }
    return ([string](Get-PqValue $Agent 'costTier' '') -cne 'metered')
}

# The pass-overs a ranking records with agent.fallback (TASK-FLOW 0.50): every reason of the vocabulary but `limit`,
# each once per ranking because it describes that one pick. A limit is recorded when its hold starts and when it ends
# (Set-PqAgentHoldFromPass, Remove-PqAgentHoldAfterPass), never per ranking.
function Get-PqRankingFallbacks($Pick) {
    return @(@(Get-PqValue $Pick 'fallbacks' @()) | Where-Object {
        $why = [string](Get-PqValue $_ 'why' '')
        (Test-PqFallbackWhy $why) -and $why -cne 'limit'
    })
}

# The grade a ticket is chosen at (TASK-FLOW 0.32 item C, 0.71 item C): its own grade 0-100, else the
# grade of its level word (light 15, medium 50, hard 80), else 50.
function Get-PqSelectScore([int]$Score, [string]$Level) {
    if ($Score -ge 0 -and $Score -le 100) { return $Score }
    switch ($Level) {
        'light' { return 15 }
        'medium' { return 50 }
        'hard' { return 80 }
    }
    return 50
}

# The route of an agent for a grade (TASK-FLOW 0.32 item B, 0.71 item C): the first row of `routes` whose max is
# at or above the grade, as @{ ok; max; model; effort } (model and effort '' when the row names none). A record
# without routes has the ceiling 100 and a row that changes nothing; a grade above the last row's max answers
# ok $false (aboveCeiling).
function Get-PqAgentRoute($Agent, [int]$Score) {
    $none = @{ ok = $true; max = 100; model = ''; effort = ''; parallel = ''; routed = $false }
    if ($null -eq $Agent -or -not (Test-PqHasKey $Agent 'routes')) { return $none }
    foreach ($row in @(Get-PqAgentRouteRows $Agent)) {
        $max = [int](Get-PqValue $row 'max' -1)
        if ($Score -le $max) {
            return @{ ok = $true; max = $max; model = [string](Get-PqValue $row 'model' ''); effort = [string](Get-PqValue $row 'effort' '')
                parallel = [string](Get-PqValue $row 'parallel' ''); routed = $true }
        }
    }
    return @{ ok = $false; max = -1; model = ''; effort = ''; parallel = ''; routed = $true }
}

# The routes an agent is tested through: its own rows, less the rows that name opus when its noOpus is true
# (TASK-FLOW 0.70 item C), so a grade above the last remaining row is above the ceiling.
function Get-PqAgentRouteRows($Agent) {
    $rows = @($Agent.routes)
    if (Test-PqAgentNoOpus $Agent) { $rows = @($rows | Where-Object { [string](Get-PqValue $_ 'model' '') -notmatch '(?i)opus' }) }
    return $rows
}

# The ceiling of an agent (TASK-FLOW 0.71 item C): the last row's max, 100 without routes. With noOpus the rows
# that name opus are not counted; a record whose every row names opus then has none to take (-1).
function Get-PqAgentCeiling($Agent) {
    if ($null -eq $Agent -or -not (Test-PqHasKey $Agent 'routes')) { return 100 }
    $all = @($Agent.routes)
    if ($all.Count -eq 0) { return 100 }
    $rows = @(Get-PqAgentRouteRows $Agent)
    if ($rows.Count -eq 0) { return -1 }
    return [int](Get-PqValue $rows[-1] 'max' 100)
}

# `agent.resume` data for a hold that just ended (rule 48): heldFor is the whole seconds since the hold was last
# written (0 when its time is unreadable); by is `reset` when the hold carried a reset time that has passed, else
# `probe` - the pass that ended without a limit was the probe of a poll hold.
function Get-PqHoldResume($Hold, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow) {
    $heldFor = 0
    try { $heldFor = [int][Math]::Max(0, [Math]::Floor(($Now - [DateTimeOffset]::Parse([string](Get-PqValue $Hold 'writtenAt'))).TotalSeconds)) } catch { }
    $by = if (Get-PqValue $Hold 'until') { 'reset' } else { 'probe' }
    return [ordered]@{ heldFor = $heldFor; by = $by }
}

# True when an agent of agentOrder other than $Name has the level and a route for the grade, whatever holds it now.
function Test-PqOtherAgentCanTake($Registry, [string]$Name, [string]$Level, [int]$Score, [string[]]$AllowedAgents = @()) {
    $allowed = @($AllowedAgents | ForEach-Object { [string]$_ } | Where-Object { $_ })
    foreach ($a in @($Registry.agents)) {
        $n = [string]$a.name
        if ($n -ceq $Name -or @($Registry.agentOrder) -cnotcontains $n) { continue }
        if ($allowed.Count -gt 0 -and $allowed -cnotcontains $n) { continue }
        if (@(Get-PqValue $a 'levels' @('light', 'medium', 'hard')) -cnotcontains $Level) { continue }
        if ((Get-PqAgentRoute $a $Score).ok) { return $true }
    }
    return $false
}

# The agent of the ticket's newest run row when that row is a self-yield, else ''.
function Get-PqYieldedAgent([string]$Root, [string]$RepoKey, [string]$TicketId) {
    try {
        $line = Get-PqNewestRunLine -Root $Root -RepoKey $RepoKey -TicketId $TicketId
        if (-not $line) { return '' }
        $row = ConvertFrom-Json -InputObject $line -DateKind String
        if ([string](Get-PqValue $row 'outcome' '') -ceq 'self-yield') { return [string](Get-PqValue $row 'agent' '') }
    }
    catch { }
    return ''
}

function Select-PqAgent {
    # -Skip names agents the owner's `STOP-agent__<name>` keeps out of new work while a pass of it is still running (rule 47).
    # -Score (-Grade) is the ticket's grade 0-100 (TASK-FLOW 0.32, 0.71 item C); -1 (the default) tests the grade of
    # -Level's word (light 15, medium 50, hard 80), 50 without one.
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Level, [string[]]$Skip = @(), [Alias('Grade')][int]$Score = -1, [string]$Avoid = '', [string[]]$AllowedAgents = @())
    # TASK-FLOW 0.78 section 54 item D: -Avoid is the agent that yielded this ticket last.
    $score = Get-PqSelectScore $Score $Level
    $allowed = @($AllowedAgents | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $byName = @{}
    foreach ($a in @($Registry.agents)) { $byName[[string]$a.name] = $a }
    $fallbacks = [Collections.Generic.List[object]]::new()
    $order = if ($allowed.Count -gt 0) {
        @(@($Registry.agentOrder) | Where-Object { $allowed -ccontains [string]$_ })
    }
    else {
        @($Registry.agentOrder)
    }
    if ($allowed.Count -gt 0 -and $order.Count -eq 0) {
        foreach ($lane in $allowed) { $fallbacks.Add(@{ from = $lane; why = 'agentNotInOrder' }) }
        return @{ agent = $null; record = $null; template = $null; fallbacks = $fallbacks; route = $null; score = $score; grade = $score }
    }
    # TASK-FLOW 0.57 item B: the agents passed over only for their maxParallel, each of which would take the ticket.
    $busy = [Collections.Generic.List[string]]::new()
    # TASK-FLOW 0.75 section 51: the routes that are tripped or waiting for their probe.
    $breaker = Get-PqBreakerState -Registry $Registry -Root (Get-PqRoot)
    $hostSessionsByPath = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    $getCachedHostSessions = {
        param($Rec)
        $prof = Get-PqAgentSessionHostProfile $Rec
        if (-not $prof) { return $null }
        $pKey = Get-PqAgentSessionHostFileDoPath $Rec
        if (-not $hostSessionsByPath.ContainsKey($pKey)) {
            $hostSessionsByPath[$pKey] = @(Get-PqLiveHostSessions -FileDoPath $pKey)
        }
        return ,$hostSessionsByPath[$pKey]
    }
    foreach ($name in $order) {
        $a = $byName[[string]$name]
        if ($null -eq $a) { continue }
        if ($Avoid -and [string]$name -ceq $Avoid -and (Test-PqOtherAgentCanTake $Registry $Avoid $Level $score $allowed)) { $fallbacks.Add(@{ from = $name; why = 'yielded' }); continue }
        # An open owner window keeps the provider for the owner, as the owner's stop does.
        if (@($Skip) -ccontains [string]$name -or (Test-PqOwnerWindow $name)) { $fallbacks.Add(@{ from = $name; why = 'stopped' }); continue }
        if (Test-PqAgentHeld (Get-PqAgentHold $name) $a) { $fallbacks.Add(@{ from = $name; why = 'limit' }); continue }
        # CANONR-0681: a CLI that did not prove its full mode starts no pass.
        $mode = Get-PqClaudeModeVerdict -Record $a
        if ($mode.blocked) { $fallbacks.Add(@{ from = $name; why = 'claudeMode'; detail = $mode.why; version = $mode.version }); continue }
        # TASK-FLOW 0.70 item B: the share of the weekly limit the owner keeps. Not an agent.fallback reason (the owner's
        # standing order, as a stop is), so it is passed over here and nowhere recorded per ranking.
        $reserve = Get-PqWeeklyReserveVerdict -Agent $a
        if ($reserve.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'weeklyReserve'; until = ([DateTimeOffset]$reserve.until).ToString('o'); used = $reserve.used; reserve = $reserve.reserve; mark = $reserve.mark }); continue
        }
        $lm = Get-PqLocalMemoryVerdict -Record $a
        if ($lm.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'localMemory'; reason = $lm.reason; detail = $lm.detail; commitGb = $lm.commitGb; limitGb = $lm.limitGb; stopAboveGb = $lm.stopAboveGb; mode = $lm.mode }); continue
        }
        $levels = @(Get-PqValue $a 'levels' @('light', 'medium', 'hard'))
        # TASK-FLOW 0.70 item C: a record with no routes takes opus for the level `hard`, so noOpus refuses that level.
        if ((Test-PqAgentNoOpus $a) -and -not (Test-PqHasKey $a 'routes')) { $levels = @($levels | Where-Object { $_ -cne 'hard' }) }
        if ($levels -cnotcontains $Level) { $fallbacks.Add(@{ from = $name; why = 'levelNotAllowed' }); continue }
        $route = Get-PqAgentRoute $a $score
        if (-not $route.ok) { $fallbacks.Add(@{ from = $name; why = 'aboveCeiling' }); continue }
        $routeModel = if ($route.model) { [string]$route.model } else { [string](Get-PqValue $a 'model' '') }
        $tripped = $breaker[(Get-PqBreakerKey ([string]$name) $routeModel)]
        $routeProbe = $false
        if ($null -ne $tripped) {
            if ($tripped.held) { $fallbacks.Add(@{ from = $name; why = 'routeBreaker'; model = $routeModel; until = $tripped.until.ToString('o') }); continue }
            # One probe at a time: while a pass of this agent runs, the probe is not handed out.
            $hsBreaker = & $getCachedHostSessions $a
            if ((Invoke-PqAgentLiveCount -Name $name -AgentRecord $a -Registry $Registry -HostSessions $hsBreaker) -ge 1) { $fallbacks.Add(@{ from = $name; why = 'routeBreaker'; model = $routeModel }); continue }
            $routeProbe = $true
        }
        if ($busy.Count -gt 0 -and -not (Get-PqAgentSpillover $a)) {
            $fallbacks.Add(@{ from = $name; why = 'spilloverRefused'; behind = $busy.ToArray() }); continue
        }
        # The pipeline form is tested before maxParallel, so a busy agent that could never take the ticket here refuses
        # no spillover (TASK-FLOW 0.57 item B).
        $prompt = Get-PqAgentPrompt -Agent $a -RepoPath $RepoPath
        if (-not $prompt.ok) { $fallbacks.Add(@{ from = $name; why = $prompt.why }); continue }
        $max = [int](Get-PqValue $a 'maxParallel' 1)
        $hsCap = & $getCachedHostSessions $a
        if ((Invoke-PqAgentLiveCount -Name $name -AgentRecord $a -Registry $Registry -HostSessions $hsCap) -ge $max) { $fallbacks.Add(@{ from = $name; why = 'maxParallel' }); $busy.Add([string]$name); continue }
        return @{ agent = [string]$name; record = $a; template = $prompt.template; fallbacks = $fallbacks; route = $route; score = $score; grade = $score; routeProbe = $routeProbe }
    }
    return @{ agent = $null; record = $null; template = $null; fallbacks = $fallbacks; route = $null; score = $score; grade = $score }
}

# Read-only snapshot of live provider counts, holds, mode verdicts, cached weekly reserve (never probes),
# routeBreaker state, ceilings, and spillover flags. Performs one scan of run/worker-*.json and never calls Invoke-PqStateLock.
function Get-PqLiveProviderSnapshot {
    param(
        [Parameter(Mandatory)]$Registry,
        [string[]]$Skip = @(),
        [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow,
        [AllowNull()]$HostSessions = $null
    )
    $countArgs = @{ Registry = $Registry }
    if ($PSBoundParameters.ContainsKey('HostSessions') -and $null -ne $HostSessions) {
        $countArgs.HostSessions = $HostSessions
    }
    $liveCounts = Get-PqUnifiedAgentLiveCounts @countArgs
    $runDir = Join-Path (Get-PqRoot) 'run'
    $breaker = Get-PqBreakerState -Registry $Registry -Root (Get-PqRoot) -Now $Now.LocalDateTime
    $weeklyCache = Read-PqWeeklyCache (Join-Path $runDir 'claude-weekly.json')
    $skipSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($sk in @($Skip)) { if ($sk) { [void]$skipSet.Add([string]$sk) } }
    $byName = @{}
    foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
        if ($null -ne $a) {
            $an = [string](Get-PqValue $a 'name' '')
            if ($an) { $byName[$an] = $a }
        }
    }
    $order = @(@(Get-PqValue $Registry 'agentOrder' @()) | ForEach-Object { [string]$_ })
    $seenNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $orderedNames = [Collections.Generic.List[string]]::new()
    foreach ($n in $order) { if ($n -and $seenNames.Add($n)) { $orderedNames.Add($n) } }
    foreach ($n in $byName.Keys) { if ($n -and $seenNames.Add($n)) { $orderedNames.Add([string]$n) } }

    $agents = [ordered]@{}
    foreach ($name in $orderedNames) {
        if (-not $byName.ContainsKey($name)) { continue }
        $a = $byName[$name]
        $live = if ($liveCounts.ContainsKey($name)) { [int]$liveCounts[$name] } else { 0 }
        $max = [int](Get-PqValue $a 'maxParallel' 1)
        $stopped = $skipSet.Contains($name) -or (Test-PqOwnerWindow $name)
        $hold = Get-PqAgentHold $name
        $held = $false
        if ($null -ne $hold) {
            $until = Get-PqValue $hold 'until'
            if ($until) {
                try { $held = ([DateTimeOffset]::Parse([string]$until) -gt $Now) } catch { $held = $false }
            }
            else {
                try {
                    $written = [DateTimeOffset]::Parse([string](Get-PqValue $hold 'writtenAt'))
                    $poll = [int](Get-PqValue $a 'limitPollMinutes' 30)
                    $held = ($written.AddMinutes($poll) -gt $Now) -or ($live -gt 0)
                }
                catch { $held = $false }
            }
        }
        $mode = Get-PqClaudeModeVerdict -Record $a
        $localMem = Get-PqLocalMemoryVerdict -Record $a
        $reserve = [ordered]@{ active = $false; reserve = 0; mark = 100; used = $null; until = $null; blocked = $false; unread = $false; why = '' }
        if ($name -ceq $script:PqWeeklyAgent) {
            $rPct = 0
            if (-not [int]::TryParse([string](Get-PqValue $a 'weeklyReservePercent' 0), [ref]$rPct)) { $rPct = 0 }
            if ($rPct -gt 0) {
                $reserve.active = $true
                $reserve.reserve = [Math]::Max(0, [Math]::Min(95, $rPct))
                $reserve.mark = 100 - $reserve.reserve
                if ($null -ne $weeklyCache -and $weeklyCache.ok) {
                    $reserve.used = $weeklyCache.used
                    $reserve.until = $weeklyCache.resetsAt
                    $reserve.blocked = ($weeklyCache.used -ge $reserve.mark -and $weeklyCache.resetsAt -gt $Now)
                }
                else {
                    $reserve.unread = $true
                    $reserve.why = if ($null -ne $weeklyCache) { [string]$weeklyCache.why } else { 'noCache' }
                }
            }
        }
        $noOpus = Test-PqAgentNoOpus $a
        $hasRoutes = Test-PqHasKey $a 'routes'
        $levels = @(Get-PqValue $a 'levels' @('light', 'medium', 'hard'))
        if ($noOpus -and -not $hasRoutes) { $levels = @($levels | Where-Object { $_ -cne 'hard' }) }
        $ceiling = Get-PqAgentCeiling $a
        $spillover = Get-PqAgentSpillover $a
        $agents[$name] = @{
            name = $name
            record = $a
            live = $live
            maxParallel = $max
            stopped = $stopped
            hold = $hold
            held = $held
            claudeMode = $mode
            localMemory = $localMem
            weeklyReserve = $reserve
            levels = $levels
            noOpus = $noOpus
            hasRoutes = $hasRoutes
            ceiling = $ceiling
            spillover = $spillover
            defaultModel = [string](Get-PqValue $a 'model' '')
        }
    }
    return @{
        at = $Now
        agentOrder = $order
        skip = @($Skip)
        liveCounts = $liveCounts
        breaker = $breaker
        agents = $agents
        promptCache = @{}
    }
}

# Evaluates agentOrder for one candidate using a precomputed Get-PqLiveProviderSnapshot, matching Select-PqAgent precedence.
function Test-PqProviderAvailableForCandidate {
    param(
        [Parameter(Mandatory)]$Snapshot,
        [Parameter(Mandatory)]$Registry,
        [Parameter(Mandatory)][string]$RepoPath,
        [AllowEmptyString()][string]$Level = 'medium',
        [Alias('Grade')][int]$Score = -1,
        [string]$Avoid = '',
        [switch]$RaterDue,
        [string[]]$AllowedAgents = @()
    )
    $effLevel = if ($Level) { $Level } else { 'medium' }
    $score = Get-PqSelectScore $Score $effLevel
    $allowed = @($AllowedAgents | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $fullOrder = @(Get-PqValue $Snapshot 'agentOrder' @($Registry.agentOrder))
    $order = if ($allowed.Count -gt 0) { @($fullOrder | Where-Object { $allowed -ccontains [string]$_ }) } else { $fullOrder }
    $agentMap = Get-PqValue $Snapshot 'agents' @{}
    $breaker = Get-PqValue $Snapshot 'breaker' @{}
    $promptCache = Get-PqValue $Snapshot 'promptCache'

    $getPrompt = {
        param([string]$AgentName, $Record)
        $pcKey = "$AgentName|$RepoPath"
        if ($promptCache -is [Collections.IDictionary] -and $promptCache.Contains($pcKey)) {
            return $promptCache[$pcKey]
        }
        $pr = Get-PqAgentPrompt -Agent $Record -RepoPath $RepoPath
        if ($promptCache -is [Collections.IDictionary]) {
            $promptCache[$pcKey] = $pr
        }
        return $pr
    }

    $fallbacks = [Collections.Generic.List[object]]::new()
    if ($allowed.Count -gt 0 -and $order.Count -eq 0) {
        foreach ($lane in $allowed) { $fallbacks.Add(@{ from = $lane; why = 'agentNotInOrder' }) }
        $otherFree = $false
        foreach ($oNameRaw in $fullOrder) {
            $oName = [string]$oNameRaw
            if ($allowed -ccontains $oName) { continue }
            if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($oName)) { continue }
            $oInfo = $agentMap[$oName]
            if ($null -ne $oInfo -and -not $oInfo.stopped -and -not $oInfo.held -and -not $oInfo.claudeMode.blocked -and -not $oInfo.weeklyReserve.blocked -and -not $oInfo.localMemory.blocked -and $oInfo.live -lt $oInfo.maxParallel) {
                $otherFree = $true; break
            }
        }
        return @{ ok = $false; agent = $null; passOver = $otherFree; busyAgents = [string[]]@(); why = 'agentNotInOrder'; fallbacks = @($fallbacks) }
    }
    $busy = [Collections.Generic.List[string]]::new()
    foreach ($nameRaw in $order) {
        $name = [string]$nameRaw
        if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($name)) { continue }
        $info = $agentMap[$name]
        if ($null -eq $info) { continue }
        if ($Avoid -and $name -ceq $Avoid -and (Test-PqOtherAgentCanTake $Registry $Avoid $effLevel $score $allowed)) {
            $fallbacks.Add(@{ from = $name; why = 'yielded' }); continue
        }
        if ($info.stopped) {
            $fallbacks.Add(@{ from = $name; why = 'stopped' }); continue
        }
        if ($info.held) {
            $fallbacks.Add(@{ from = $name; why = 'limit' }); continue
        }
        if ($info.claudeMode.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'claudeMode'; detail = $info.claudeMode.why; version = $info.claudeMode.version }); continue
        }
        if ($info.weeklyReserve.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'weeklyReserve'; until = $(if ($null -ne $info.weeklyReserve.until) { ([DateTimeOffset]$info.weeklyReserve.until).ToString('o') } else { $null }); used = $info.weeklyReserve.used; reserve = $info.weeklyReserve.reserve; mark = $info.weeklyReserve.mark }); continue
        }
        if ($info.localMemory.blocked) {
            $fallbacks.Add(@{ from = $name; why = 'localMemory'; reason = $info.localMemory.reason; detail = $info.localMemory.detail; commitGb = $info.localMemory.commitGb; limitGb = $info.localMemory.limitGb; stopAboveGb = $info.localMemory.stopAboveGb; mode = $info.localMemory.mode }); continue
        }
        if ($info.levels -cnotcontains $effLevel) {
            $fallbacks.Add(@{ from = $name; why = 'levelNotAllowed' }); continue
        }
        $route = Get-PqAgentRoute $info.record $score
        if (-not $route.ok) {
            $fallbacks.Add(@{ from = $name; why = 'aboveCeiling' }); continue
        }
        $routeModel = if ($route.model) { [string]$route.model } else { [string]$info.defaultModel }
        $bKey = Get-PqBreakerKey $name $routeModel
        if ($breaker -is [Collections.IDictionary] -and $breaker.Contains($bKey)) {
            $tripped = $breaker[$bKey]
            if ($null -ne $tripped) {
                if ($tripped.held) {
                    $fallbacks.Add(@{ from = $name; why = 'routeBreaker'; model = $routeModel; until = $tripped.until.ToString('o') }); continue
                }
                if ($info.live -ge 1) {
                    $fallbacks.Add(@{ from = $name; why = 'routeBreaker'; model = $routeModel }); continue
                }
            }
        }
        if ($busy.Count -gt 0 -and -not $info.spillover) {
            $fallbacks.Add(@{ from = $name; why = 'spilloverRefused'; behind = $busy.ToArray() }); continue
        }
        $prompt = & $getPrompt $name $info.record
        if (-not $prompt.ok) {
            $fallbacks.Add(@{ from = $name; why = $prompt.why }); continue
        }
        if ($info.live -ge $info.maxParallel) {
            $fallbacks.Add(@{ from = $name; why = 'maxParallel' })
            $busy.Add($name)
            continue
        }
        return @{ ok = $true; agent = $name; passOver = $false; busyAgents = [string[]]@(); why = $null; fallbacks = @($fallbacks) }
    }

    if ($RaterDue) {
        $anyGloballyAvailable = $false
        $raterBusy = [Collections.Generic.List[string]]::new()
        foreach ($nameRaw in $order) {
            $name = [string]$nameRaw
            if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($name)) { continue }
            $info = $agentMap[$name]
            if ($null -eq $info -or $info.stopped -or $info.held -or $info.claudeMode.blocked -or $info.weeklyReserve.blocked -or $info.localMemory.blocked) { continue }
            if (-not $info.hasRoutes -and $breaker -is [Collections.IDictionary]) {
                $bKey = Get-PqBreakerKey $name ([string]$info.defaultModel)
                if ($breaker.Contains($bKey)) {
                    $tripped = $breaker[$bKey]
                    if ($null -ne $tripped -and ($tripped.held -or $info.live -ge 1)) { continue }
                }
            }
            $prompt = & $getPrompt $name $info.record
            if (-not $prompt.ok) { continue }
            if ($info.live -ge $info.maxParallel) {
                if (-not $raterBusy.Contains($name)) { $raterBusy.Add($name) }
                continue
            }
            $anyGloballyAvailable = $true
            break
        }
        if ($anyGloballyAvailable) {
            return @{ ok = $true; agent = $null; passOver = $false; busyAgents = [string[]]@(); why = 'raterDue'; fallbacks = @($fallbacks) }
        }
        $mergedBusy = [Collections.Generic.List[string]]::new()
        foreach ($bn in $busy) { if (-not $mergedBusy.Contains($bn)) { $mergedBusy.Add($bn) } }
        foreach ($bn in $raterBusy) { if (-not $mergedBusy.Contains($bn)) { $mergedBusy.Add($bn) } }
        $why = if ($mergedBusy.Count -gt 0) { 'maxParallel' }
               else {
                   $firstNonStop = @($fallbacks | Where-Object { [string](Get-PqValue $_ 'why' '') -cne 'stopped' }) | Select-Object -First 1
                   if ($null -ne $firstNonStop) { [string](Get-PqValue $firstNonStop 'why' 'noAgent') }
                   elseif ($fallbacks.Count -gt 0) { 'stopped' }
                   else { 'noAgent' }
               }
        return @{ ok = $false; agent = $null; passOver = $false; busyAgents = [string[]]@($mergedBusy); why = $why; fallbacks = @($fallbacks) }
    }

    $passOver = $false
    foreach ($fb in $fallbacks) {
        $fbName = [string](Get-PqValue $fb 'from' '')
        if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($fbName)) { continue }
        $fbInfo = $agentMap[$fbName]
        if ($null -eq $fbInfo) { continue }
        $fbWhy = [string](Get-PqValue $fb 'why' '')
        if ($fbWhy -cin @('aboveCeiling', 'levelNotAllowed', 'noPipelineForm') -and $fbInfo.live -lt $fbInfo.maxParallel) {
            $passOver = $true; break
        }
        if ($fbWhy -ceq 'yielded' -and -not $fbInfo.stopped -and -not $fbInfo.held -and -not $fbInfo.claudeMode.blocked -and -not $fbInfo.weeklyReserve.blocked -and -not $fbInfo.localMemory.blocked -and $fbInfo.live -lt $fbInfo.maxParallel) {
            $passOver = $true; break
        }
    }
    if (-not $passOver -and $allowed.Count -gt 0) {
        foreach ($oNameRaw in $fullOrder) {
            $oName = [string]$oNameRaw
            if ($allowed -ccontains $oName) { continue }
            if (-not ($agentMap -is [Collections.IDictionary]) -or -not $agentMap.Contains($oName)) { continue }
            $oInfo = $agentMap[$oName]
            if ($null -ne $oInfo -and -not $oInfo.stopped -and -not $oInfo.held -and -not $oInfo.claudeMode.blocked -and -not $oInfo.weeklyReserve.blocked -and -not $oInfo.localMemory.blocked -and $oInfo.live -lt $oInfo.maxParallel) {
                $passOver = $true; break
            }
        }
    }
    $why = if (@($fallbacks | Where-Object { [string](Get-PqValue $_ 'why' '') -ceq 'spilloverRefused' }).Count -gt 0) { 'spilloverRefused' }
           elseif ($busy.Count -gt 0) { 'maxParallel' }
           else {
               $firstNonStop = @($fallbacks | Where-Object { [string](Get-PqValue $_ 'why' '') -cne 'stopped' }) | Select-Object -First 1
               if ($null -ne $firstNonStop) { [string](Get-PqValue $firstNonStop 'why' 'noAgent') }
               elseif ($fallbacks.Count -gt 0) { 'stopped' }
               else { 'noAgent' }
           }
    return @{ ok = $false; agent = $null; passOver = $passOver; busyAgents = [string[]]@($busy); why = $why; fallbacks = @($fallbacks) }
}

# The launch check of TASK-FLOW 0.75 section 51 item E: the score the router was given is the grade of the spec header.
# A header with no grade (-1) has nothing to differ from.
function Test-PqPickScore($Info, $Pick) {
    $grade = [int](Get-PqValue $Info 'grade' -1)
    return $grade -lt 0 -or [int](Get-PqValue $Pick 'score' -1) -eq $grade
}

# The model, effort, and active routeMax a pick launches with (TASK-FLOW 0.32 item B, 0.73 section 49 item A): the
# route's, else the record's fixed ones (for claude the record names none, so '' - the runner then chooses by the level,
# as before). @{ model; effort; routeMax }.
# -Status: a claude pass on an audit status takes neither model nor effort (Get-PqClaudePassArgs), so both are '' whatever
# the route, while routeMax falls back to the agent ceiling or 100.
# For agy records (gemini, gemini-claude), an audit status caps the route grade at PqAgyAuditMaxScore so audits do
# not spend Orchestrator, Carbon or Opus (TASK-FLOW 0.71 item C: 40, the 0-100 move of the old cap 4).
# -CrossAudit bypasses both cheap-audit caps (TASK-FLOW 0.74 section 50 item C).
$script:PqAgyAuditMaxScore = 40
$script:PqAgyAgents = @('gemini', 'gemini-claude')
function Get-PqPickLaunch($Pick, [string]$Status = '', [switch]$CrossAudit) {
    $model = ''; $effort = ''
    $fallbackCeiling = if ($null -ne $Pick -and $null -ne $Pick.record) {
        $c = [int](Get-PqAgentCeiling $Pick.record)
        if ($c -ge 0 -and $c -le 100) { $c } else { 100 }
    } else { 100 }
    $routeMax = $fallbackCeiling
    if (-not $CrossAudit -and $null -ne $Pick -and [string]$Pick.agent -ceq 'claude' -and $Status -and $script:PqClaudeShapeStatuses -ccontains $Status) {
        return @{ model = $model; effort = $effort; routeMax = $routeMax }
    }
    if ($null -ne $Pick -and $null -ne $Pick.record) {
        $model = [string](Get-PqValue $Pick.record 'model' '')
        $effort = [string](Get-PqValue $Pick.record 'effort' '')
        if ([string]$Pick.agent -ceq 'claude') { $model = ''; $effort = '' }
        $route = Get-PqValue $Pick 'route'
        if (-not $CrossAudit -and $Status -and ($script:PqClaudeShapeStatuses -ccontains $Status) -and ($script:PqAgyAgents -ccontains [string]$Pick.agent) -and (Test-PqHasKey $Pick.record 'routes')) {
            $rawScore = [int](Get-PqValue $Pick 'score' -1)
            $auditScore = if ($rawScore -ge 0) { [Math]::Min($rawScore, $script:PqAgyAuditMaxScore) } else { $script:PqAgyAuditMaxScore }
            $auditRoute = Get-PqAgentRoute $Pick.record $auditScore
            if ($auditRoute.ok) { $route = $auditRoute }
        }
        if ($null -ne $route) {
            if ($route.model) { $model = [string]$route.model }
            if ($route.effort) { $effort = [string]$route.effort }
            $rMax = [int](Get-PqValue $route 'max' -1)
            if ($rMax -ge 0 -and $rMax -le 100) { $routeMax = $rMax }
        }
    }
    return @{ model = $model; effort = $effort; routeMax = $routeMax }
}

# The runner's arguments for a pass of claude (TASK-FLOW 0.32 item B). A route that names neither model nor effort (or
# no route) launches as before: no arguments, so the dispatcher passes -ModelPolicy shape and the runner maps the
# level through the profile. A route model launches -ModelPolicy fixed with it; a route effort goes in a record that
# names only claude and the effort, which the runner takes ahead of the profile's effortByModel (rule 42 precedence).
#
# -Status: a code-complete ticket (Implemented, BlockNeedUserTest) is an audit of code the tree already carries, and the
# runner's shape policy caps it at the cheap model; a fixed route model would lift that cap, so such a pass launches as
# before (shape) whatever the route.
#
# -Flagged (S0140): the ticket's spec carries the `**Parallel:**` flag. With a route row naming `parallel` and a build
# status (Get-PqClaudeParallel), the pass also gets -Parallel for the runner, which appends the workflow opt-in.
$script:PqClaudeShapeStatuses = @('Implemented', 'BlockNeedUserTest')
$script:PqParallelStatuses = @('Approved', 'Tactical', 'In Progress', 'Partial', 'Broken')

# The parallel axis a claude pass launches with (S0140): the route's `parallel` value when the spec carries the flag
# and the status is a build stage; '' otherwise (an audit, a spec pass, an unflagged ticket, no such route key).
function Get-PqClaudeParallel($Pick, [string]$Status = '', [bool]$Flagged = $false) {
    $route = if ($null -ne $Pick) { $Pick.route } else { $null }
    if ($null -eq $route -or -not $Flagged) { return '' }
    $p = [string](Get-PqValue $route 'parallel' '')
    if (-not $p) { return '' }
    if ($script:PqParallelStatuses -cnotcontains $Status) { return '' }
    return $p
}

function Get-PqClaudePassArgs($Pick, [string]$Status = '', [bool]$Flagged = $false, [switch]$CrossAudit) {
    $route = if ($null -ne $Pick) { $Pick.route } else { $null }
    $parallel = Get-PqClaudeParallel $Pick $Status $Flagged
    $sh = if ($null -ne $Pick) { Get-PqValue $Pick.record 'sessionHost' } else { $null }
    $hasSh = Test-PqObjectValue $sh
    if ($parallel -and ($null -eq $route -or (-not $route.model -and -not $route.effort))) {
        $args_ = @('-ModelPolicy', 'shape', '-Parallel', $parallel)
        if ($hasSh) {
            $rec = [ordered]@{ name = 'claude'; sessionHost = $sh }
            $args_ += @('-AgentJson', (ConvertTo-Json -InputObject $rec -Compress -Depth 8))
        }
        if ($Pick.template) { $args_ += @('-PromptTemplate', [string]$Pick.template) }
        return [string[]]$args_
    }
    if ($null -eq $route -or (-not $route.model -and -not $route.effort)) {
        if ($hasSh) {
            $rec = [ordered]@{ name = 'claude'; sessionHost = $sh }
            $args_ = @('-AgentJson', (ConvertTo-Json -InputObject $rec -Compress -Depth 8))
            if ($Pick.template) { $args_ += @('-PromptTemplate', [string]$Pick.template) }
            return [string[]]$args_
        }
        return [string[]]@()
    }
    if (-not $CrossAudit -and $Status -and $script:PqClaudeShapeStatuses -ccontains $Status) {
        if ($hasSh) {
            $rec = [ordered]@{ name = 'claude'; sessionHost = $sh }
            return [string[]]@('-AgentJson', (ConvertTo-Json -InputObject $rec -Compress -Depth 8))
        }
        return [string[]]@()
    }
    $args_ = @()
    if ($parallel) { $args_ += @('-Parallel', $parallel) }
    if ($route.effort -or $hasSh) {
        $rec = [ordered]@{ name = 'claude' }
        if ($route.effort) { $rec.effort = [string]$route.effort }
        if ($hasSh) { $rec.sessionHost = $sh }
        $depth = if ($hasSh) { 8 } else { 2 }
        $args_ += @('-AgentJson', (ConvertTo-Json -InputObject $rec -Compress -Depth $depth))
    }
    if ($route.model) { $args_ += @('-ModelPolicy', 'fixed', '-Model', [string]$route.model) }
    else { $args_ += @('-ModelPolicy', 'shape') }
    if ($Pick.template) { $args_ += @('-PromptTemplate', [string]$Pick.template) }
    return [string[]]$args_
}

# The runner's arguments for a pass of a non-Claude agent: the record (rule 42), its fixed model, and the prompt form.
# The name scopes the runner's own limit hold to this provider, the detector's pattern is how the runner recognises
# this provider's limit in the pass's output (so the output is captured: -Quiet), and env is how a provider reached
# through another CLI's environment (z.ai) is told where to go; a value may name a variable as %NAME%.
function Get-PqAgentPassArgs($Pick, [string]$Status = '', [switch]$CrossAudit) {
    $a = $Pick.record
    # The route of the pick may name another model and a lower effort for this grade (TASK-FLOW 0.32 item B).
    $launch = Get-PqPickLaunch $Pick $Status -CrossAudit:$CrossAudit
    $rec = [ordered]@{ name = [string]$a.name; command = [string]$a.command; argsTemplate = @($a.argsTemplate); effort = $launch.effort }
    if (Test-PqHasKey $a 'headlessMatch') { $rec.headlessMatch = [string]$a.headlessMatch }
    $pattern = [string](Get-PqValue (Get-PqValue $a 'limitDetector') 'pattern' '')
    if ($pattern) { $rec.limitPattern = $pattern }
    $resetOffset = [string](Get-PqValue (Get-PqValue $a 'limitDetector') 'resetOffset' '')
    if ($resetOffset) { $rec.limitResetOffset = $resetOffset }
    $env_ = Get-PqValue $a 'env'
    if ($null -ne $env_) { $rec.env = $env_ }
    $sessionHost = Get-PqValue $a 'sessionHost'
    if (Test-PqObjectValue $sessionHost) { $rec.sessionHost = $sessionHost }
    $args_ = @('-AgentJson', (ConvertTo-Json -InputObject $rec -Compress -Depth 8), '-ModelPolicy', 'fixed', '-Model', $launch.model)
    if ($pattern) { $args_ += '-Quiet' }
    if ($Pick.template) { $args_ += @('-PromptTemplate', [string]$Pick.template) }
    return [string[]]$args_
}

# When a hold stops holding: its `until`, else the time it was written plus limitPollMinutes (then one probe pass).
function Get-PqHoldRelease($Hold, $Agent) {
    if ($null -eq $Hold) { return $null }
    try {
        $until = Get-PqValue $Hold 'until'
        if ($until) { return [DateTimeOffset]::Parse([string]$until) }
        $poll = [int](Get-PqValue $Agent 'limitPollMinutes' 30)
        return [DateTimeOffset]::Parse([string](Get-PqValue $Hold 'writtenAt')).AddMinutes($poll)
    }
    catch { return $null }
}

# The one line that says a provider is kept back by the owner's weekly reserve, with the reset time (TASK-FLOW 0.70).
# -Entry is a pass-over of Select-PqAgent (from, until, used, reserve, mark) or a verdict of Get-PqWeeklyReserveVerdict.
function Format-PqWeeklyReserveLine($Entry) {
    $who = [string](Get-PqValue $Entry 'from' $script:PqWeeklyAgent)
    $until = Get-PqValue $Entry 'until'
    $back = ''
    if ($until) {
        try { $back = ", back at $(([DateTimeOffset]::Parse([string]$until, [Globalization.CultureInfo]::InvariantCulture)).LocalDateTime.ToString('yyyy-MM-dd HH:mm'))" } catch { $back = '' }
    }
    return "$who`: weekly reserve kept for the owner ($(Get-PqValue $Entry 'reserve' 0)% - $(Get-PqValue $Entry 'used' '?')% of the week used, the robots stop at $(Get-PqValue $Entry 'mark' 100)%)$back"
}

# Why no provider of the order may take a ticket now, for the one line the worker prints: each passed-over provider
# with the time its limit lifts, or the other reason (maxParallel, levelNotAllowed, noPipelineForm).
function Get-PqNoAgentSummary {
    param([Parameter(Mandatory)]$Pick, [Parameter(Mandatory)]$Registry)
    $byName = @{}
    foreach ($a in @($Registry.agents)) { $byName[[string]$a.name] = $a }
    $parts = foreach ($fb in @($Pick.fallbacks)) {
        if ($fb.why -ceq 'limit') {
            $rel = Get-PqHoldRelease (Get-PqAgentHold $fb.from) $byName[[string]$fb.from]
            $what = if ((Get-PqValue (Get-PqAgentHold $fb.from) 'reason' '') -ceq 'server-down') { 'server does not answer' } else { 'usage limit' }
            if ($rel) { "$($fb.from): $what, back at $($rel.LocalDateTime.ToString('yyyy-MM-dd HH:mm'))" } else { "$($fb.from): $what" }
        }
        elseif ($fb.why -ceq 'weeklyReserve') { Format-PqWeeklyReserveLine $fb }
        elseif ($fb.why -ceq 'claudeMode') { "$($fb.from): held, Claude CLI $(Get-PqValue $fb 'version' ''): $(Get-PqValue $fb 'detail' '')" }
        elseif ($fb.why -ceq 'localMemory') { "$($fb.from): held, $(Get-PqValue $fb 'detail' 'high committed memory')" }
        elseif ($fb.why -ceq 'aboveCeiling') {
            $ca = $byName[[string]$fb.from]
            "$($fb.from): grade $($Pick.score) above its ceiling $(Get-PqAgentCeiling $ca)$(if (Test-PqAgentNoOpus $ca) { ' (no opus)' })"
        }
        elseif ($fb.why -ceq 'routeBreaker') {
            $until = Get-PqValue $fb 'until'
            "$($fb.from): route $(Get-PqValue $fb 'model' '') tripped$(if ($until) { ", back at $(([DateTimeOffset]::Parse([string]$until, [Globalization.CultureInfo]::InvariantCulture)).LocalDateTime.ToString('yyyy-MM-dd HH:mm'))" } else { ', its probe waits for a free slot' })"
        }
        elseif ($fb.why -ceq 'spilloverRefused') { "$($fb.from): no spillover while $(@(Get-PqValue $fb 'behind' @()) -join ', ') at maxParallel" }
        elseif ($fb.why -ceq 'agentNotInOrder') { "$($fb.from): not in agentOrder" }
        else { "$($fb.from): $($fb.why)" }
    }
    return (@($parts) -join '; ')
}

# What the dispatcher loop does when Select-PqAgent finds no provider for a ticket: pass the ticket over (`passOver`
# $true, with `until` for $transient) when at least one provider of the order is free right now for other work (it was
# passed over for this ticket only because of `aboveCeiling`, `levelNotAllowed` or `noPipelineForm`, and is under its
# `maxParallel`), so a lower-grade ticket or another repository in the queue can run on that free provider instead of
# waiting behind this ticket; or wait in place (`passOver` $false) when every provider of the order is held by a usage
# limit, at `maxParallel`, refused a spillover (`spilloverRefused`, TASK-FLOW 0.57) or stopped.
function Get-PqNoAgentHold {
    param([Parameter(Mandatory)]$Pick, [Parameter(Mandatory)]$Registry, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow, [string[]]$AllowedAgents = @(), [string[]]$Skip = @())
    $allowed = @($AllowedAgents | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $byName = @{}
    foreach ($a in @($Registry.agents)) { $byName[[string]$a.name] = $a }
    $anyFreeForOther = $false
    $earliestRelease = $null
    $hasShortWait = $false
    foreach ($fb in @($Pick.fallbacks)) {
        $name = [string]$fb.from
        $a = $byName[$name]
        if ($null -eq $a) { continue }
        $why = [string]$fb.why
        if ($why -cin @('aboveCeiling', 'levelNotAllowed', 'noPipelineForm')) {
            $max = [int](Get-PqValue $a 'maxParallel' 1)
            if ((Invoke-PqAgentLiveCount -Name $name -AgentRecord $a -Registry $Registry) -lt $max) { $anyFreeForOther = $true }
            else { $hasShortWait = $true }
        }
        elseif ($why -cin @('maxParallel', 'spilloverRefused', 'claudeMode', 'localMemory')) {
            # A refused spillover waits for the busy agent's slot, as a full agent does (TASK-FLOW 0.57 item C).
            $hasShortWait = $true
        }
        elseif ($why -ceq 'limit') {
            $rel = Get-PqHoldRelease (Get-PqAgentHold $name) $a
            if ($null -ne $rel -and $rel -gt $Now) {
                if ($null -eq $earliestRelease -or $rel -lt $earliestRelease) { $earliestRelease = $rel }
            }
            else {
                $hasShortWait = $true
            }
        }
        elseif ($why -cin @('weeklyReserve', 'routeBreaker')) {
            # A tripped route waits the same way, until its hold ends (TASK-FLOW 0.75 section 51 item B).
            # Waits as a limit with a known reset does: until the window's reset time (TASK-FLOW 0.70 item B).
            $rel = $null
            try { $rel = [DateTimeOffset]::Parse([string](Get-PqValue $fb 'until' ''), [Globalization.CultureInfo]::InvariantCulture) } catch { $rel = $null }
            if ($null -ne $rel -and $rel -gt $Now) {
                if ($null -eq $earliestRelease -or $rel -lt $earliestRelease) { $earliestRelease = $rel }
            }
            else {
                $hasShortWait = $true
            }
        }
    }
    if (-not $anyFreeForOther -and $allowed.Count -gt 0) {
        foreach ($otherNameRaw in @($Registry.agentOrder)) {
            $otherName = [string]$otherNameRaw
            if (-not $otherName -or $allowed -ccontains $otherName) { continue }
            $oa = $byName[$otherName]
            if ($null -eq $oa) { continue }
            if (@($Skip) -ccontains $otherName -or (Test-PqOwnerWindow $otherName)) { continue }
            if (Test-PqAgentHeld (Get-PqAgentHold $otherName) $oa) { continue }
            if ((Get-PqClaudeModeVerdict -Record $oa).blocked) { continue }
            if ((Get-PqWeeklyReserveVerdict -Agent $oa).blocked) { continue }
            if ((Get-PqLocalMemoryVerdict -Record $oa).blocked) { continue }
            $omax = [int](Get-PqValue $oa 'maxParallel' 1)
            if ((Invoke-PqAgentLiveCount -Name $otherName -AgentRecord $oa -Registry $Registry) -lt $omax) {
                $anyFreeForOther = $true
                break
            }
        }
    }
    if (-not $anyFreeForOther) {
        return @{ passOver = $false; until = $Now.UtcDateTime.AddSeconds(30) }
    }
    $until = if ($hasShortWait) { $Now.UtcDateTime.AddSeconds(60) }
    elseif ($null -ne $earliestRelease) { $earliestRelease.UtcDateTime }
    else { $Now.UtcDateTime.AddSeconds(300) }
    if ($until -lt $Now.UtcDateTime.AddSeconds(60)) { $until = $Now.UtcDateTime.AddSeconds(60) }
    return @{ passOver = $true; until = $until }
}

# What the runner read of a pass that ended on a usage limit: the reset time it wrote to the repository's
# limit-hold[.<agent>].json, as the ISO time the machine-wide hold takes (a minute's margin past it), or $null when the
# limit named no time (the hold then polls). A time already past carries no information and is $null as well.
function Get-PqRunnerLimitUntil {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Agent)
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $file = Join-Path $paths.RunsDir $(if ($Agent -ceq 'claude') { 'limit-hold.json' } else { "limit-hold.$Agent.json" })
        if (-not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) { return $null }
        $resets = Get-PqValue (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $file)) 'resetsAt'
        if ($null -eq $resets) { return $null }
        $n = [int64]$resets
        if ($n -gt 100000000000) { $n = [int64][Math]::Floor($n / 1000) }
        $at = [DateTimeOffset]::FromUnixTimeSeconds($n).AddSeconds(60)
        if ($at -le [DateTimeOffset]::UtcNow) { return $null }
        return $at.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    }
    catch { return $null }
}

# A provider's UTC offset text (`+08:00`, `-05:30`, `3:00`) as a timespan, the one reading the ISO, the dated and the clock
# forms of a limit text share. An empty or unreadable offset returns $null: the clock time is then this machine's own.
function ConvertTo-PqLimitZone {
    param([string]$Offset = '')
    if ($Offset -match '^\s*([+-]?)(\d{1,2}):(\d{2})\s*$') {
        $zone = [timespan]::new([int]$Matches[2], [int]$Matches[3], 0)
        if ($Matches[1] -ceq '-') { $zone = $zone.Negate() }
        return $zone
    }
    return $null
}

# The dated form of a limit that lifts on another day (Codex's weekly limit): "try again at Nov 19th, 2026 11:35 PM".
# The caller hands over the end of a pass log, and a log quotes limit texts (source lines, test fixtures), so the form counts
# only when it is the LAST limit-shaped text of the log - the real message ends it - and only when the time lies within
# eight days: a quoted fixture from another year must not park a provider. Anything else returns $null, and the clock
# and span forms are tried as before.
function Get-PqDatedLimitTime {
    param([string]$Text, [string]$Offset = '', [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $all =[regex]::Matches($Text, '(?i)(?:try again|retry|resets?)\s+(?:at|on)\s+(?<mon>[a-z]{3,9})\.?\s+(?<day>\d{1,2})(?:st|nd|rd|th)?,?\s+(?<year>\d{4}),?\s+(?:at\s+)?(?<time>\d{1,2}:\d{2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?)')
    if ($all.Count -eq 0) { return $null }
    $m = $all[$all.Count - 1]
    $other = [regex]::Matches($Text, '(?i)(?:try again|retry|resets?)\s+(?:at|on)\s+\d{1,2}:\d{2}|(?:resets?|refresh(?:es)?)\s+in\s+\d')
    if ($other.Count -gt 0 -and $other[$other.Count - 1].Index -gt $m.Index) { return $null }
    $mon = $m.Groups['mon'].Value.Substring(0, 3)
    $timeStr = ((($m.Groups['time'].Value -replace '\.', '') -replace '\s+', '') -replace '(?i)([ap]m)$', ' $1').Trim().ToUpperInvariant()
    $stamp = "$mon $([int]$m.Groups['day'].Value) $($m.Groups['year'].Value) $timeStr"
    $formats = [string[]]@('MMM d yyyy h:mm tt', 'MMM d yyyy h:mm:ss tt', 'MMM d yyyy H:mm', 'MMM d yyyy H:mm:ss')
    $parsed = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($stamp, $formats, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) { return $null }
    $zone = ConvertTo-PqLimitZone $Offset
    $at = if ($null -ne $zone) { [DateTimeOffset]::new($parsed, $zone) } else { [DateTimeOffset]::new($parsed) }
    if ($at -gt $Now.AddDays(8)) { return $null }
    return $at
}

# The span form of a limit text, a time counted from now: agy's quota error ("Resets in 57h10m24s") and the Antigravity
# Models & Usage line ("it will fully refresh in 4 days, 6 hours"). The units are days, hours, minutes and seconds in that
# order, each optional, set apart by spaces, commas or "and". The caller hands over the end of a pass log and a log quotes limit
# texts (source lines, test fixtures, this function's own comment), so the LAST span-shaped text counts - the real message
# ends the log - and a text that names no number ("resets in the morning") is no span at all. A span coarser than the
# minute (days and hours only) is read as given: the hold may lift up to a unit early, and the next real pass that meets
# the limit parks the provider again. Returns the time as a DateTimeOffset, or $null when the text holds no span.
function Get-PqSpanLimitTime {
    param([string]$Text, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $sep = '[\s,]*(?:and\s+)?'
    $spans = @([regex]::Matches($Text, "(?i)(?:resets?|(?:fully\s+)?refresh(?:es)?|try\s+again|retry)\s+in\s+(?:(\d+)\s*d[a-z]*$sep)?(?:(\d+)\s*h[a-z]*$sep)?(?:(\d+)\s*m[a-z]*$sep)?(?:(\d+)\s*s[a-z]*)?") |
        Where-Object { $_.Groups[1].Success -or $_.Groups[2].Success -or $_.Groups[3].Success -or $_.Groups[4].Success })
    if ($spans.Count -eq 0) { return $null }
    $m = $spans[$spans.Count - 1]
    $g = { param($i) if ($m.Groups[$i].Success) { [int]$m.Groups[$i].Value } else { 0 } }
    return $Now.Add([timespan]::new((& $g 1), (& $g 2), (& $g 3), (& $g 4)))
}

# When the limit lifts, read from the text of a limit message (S0016, S0035):
#   `Usage limit reached for 5 hour. Your limit will reset at 2026-11-11 00:34:51`   a clock time, in the provider's zone
#   `You've hit your usage limit. Try again at 2:38 AM.`                             a daily clock time (Codex)
#   `.. or try again at Nov 19th, 2026 11:35 PM.`                                    a dated clock time (Codex, a limit of several days)
#   `Individual quota reached. .. Resets in 57h10m24s.`                              a span from now
#   `.. it will fully refresh in 4 days, 6 hours.`                                   a span from now (Antigravity's usage page)
# -Offset is the provider's UTC offset for the clock form (`+08:00` for z.ai: its reset time reads 1 h 20 min after the
# call, against 7 h 20 min if it were Kyiv time and 9 h 20 min if UTC, for a five hour window); empty reads it as this
# machine's local time. The result is the ISO UTC time the machine-wide hold takes (a minute's margin past it), or $null
# when the text names no time or names one already past.
#
# TASK-FLOW 0.50: ConvertFrom-PqLimitTextSource is the same reading with its provenance, @{ at; source }. `source` is
# `log` when the message names the moment in full - a day with a clock time, a clock time in UTC with its day, or a
# span counted from now - and `guessed` when the reader picked the day of a clock time that names none.
function ConvertFrom-PqLimitTextSource {
    param([string]$Text, [string]$Offset = '', [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $at = $null
    $source = 'log'
    # The caller hands over the end of a pass log, and a log quotes limit texts (source lines, test fixtures): the real
    # message ends it, so within one form the LAST match counts, never the first. Across forms the order stands
    # as it was - ISO time, dated time, clock time, span - and the span form reads its last match too.
    # A time that names its own zone (`2026-12-19T04:13:19Z`, `+08:00`) is read in that zone, whatever -Offset says.
    $isoAll = [regex]::Matches($Text, '(?i)reset(?:s)?\s+(?:(?:at|on)\s+)?(\d{4}-\d{2}-\d{2})[ T](\d{1,2}:\d{2}(?::\d{2})?)(?:(?:\.\d+)?(Z\b|\s?UTC\b|[+-]\d{2}:?\d{2}\b))?')
    # `You will regain access on 2026-12-01 at 00:00 UTC.` (a workspace's monthly spend limit): a clock time in UTC.
    $regainAll = [regex]::Matches($Text, '(?i)regain access on\s+(\d{4}-\d{2}-\d{2})\s+at\s+(\d{1,2}:\d{2})(?::\d{2})?\s*UTC')
    if ($regainAll.Count -gt 0) {
        $m = $regainAll[$regainAll.Count - 1]
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse("$($m.Groups[1].Value)T$($m.Groups[2].Value)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            $at = [DateTimeOffset]::new($parsed, [TimeSpan]::Zero)
        }
    }
    elseif ($isoAll.Count -gt 0) {
        $m = $isoAll[$isoAll.Count - 1]
        $timeStr = $m.Groups[2].Value
        if ($timeStr -match '^\d:') { $timeStr = '0' + $timeStr }
        $stamp = "$($m.Groups[1].Value)T$timeStr"
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse($stamp, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            $named = $m.Groups[3].Value.Trim()
            $zone = if ($named -match '^(?i)(Z|UTC)$') { [TimeSpan]::Zero }
                    elseif ($named) { ConvertTo-PqLimitZone ($named -replace '^([+-]\d{2}):?(\d{2})$', '$1:$2') }
                    else { ConvertTo-PqLimitZone $Offset }
            $at =if ($null -ne $zone) { [DateTimeOffset]::new($parsed, $zone) } else { [DateTimeOffset]::new($parsed) }
        }
    }
    elseif ($null -ne ($datedAt = Get-PqDatedLimitTime -Text $Text -Offset $Offset -Now $Now)) {
        $at = $datedAt
    }
    else {
        # S0035: Codex clock time format without date ("try again at 2:38 AM", "resets at 14:38")
        $clockAll = [regex]::Matches($Text, '(?i)(?:try again|retry|resets?)\s+(?:at|on)\s+(?<time>\d{1,2}:\d{2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?)')
        if ($clockAll.Count -gt 0) {
            $mCodex = $clockAll[$clockAll.Count - 1]
            $timeStr = ($mCodex.Groups['time'].Value -replace '\.', '').Trim()
            $parsed = [datetime]::MinValue
            if ([datetime]::TryParse($timeStr, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                $zone = ConvertTo-PqLimitZone $Offset
                $localNow = if ($null -ne $zone) { $Now.ToOffset($zone) } else { $Now.ToLocalTime() }
                $targetDate = $localNow.Date
                $candidate = [DateTimeOffset]::new($targetDate.Year, $targetDate.Month, $targetDate.Day, $parsed.Hour, $parsed.Minute, $parsed.Second, $localNow.Offset)
                if ($candidate -le $localNow) {
                    $candidate = $candidate.AddDays(1)
                }
                $at = $candidate
                # A clock time without a day: the reader picks the day, so the time is a guess (TASK-FLOW 0.50).
                $source = 'guessed'
            }
        }
        else {
            $at = Get-PqSpanLimitTime -Text $Text -Now $Now
        }
    }
    if ($null -eq $at) { return $null }
    $at = $at.AddSeconds(60)
    if ($at -le $Now) { return $null }
    return @{ at = $at.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ss.fffZ'); source = $source }
}

# The time alone, as the callers before TASK-FLOW 0.50 read it.
function ConvertFrom-PqLimitText {
    param([string]$Text, [string]$Offset = '', [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $read = ConvertFrom-PqLimitTextSource -Text $Text -Offset $Offset -Now $Now
    if ($null -eq $read) { return $null }
    return $read.at
}

# S0035: When the primary provider in agentOrder is held with a reset time <= 15 minutes away,
# an In Progress ticket waits for that reset instead of delegating to secondary fallback providers.
function Get-PqPrimaryResetWait {
    param(
        [Parameter(Mandatory)] $Registry,
        [Parameter(Mandatory)][string] $TicketStatus,
        [Parameter(Mandatory)][string] $PickedAgent,
        [DateTimeOffset] $Now = [DateTimeOffset]::UtcNow
    )
    if ($TicketStatus -ne 'In Progress') { return $null }
    $firstAgentName = if ($Registry.agentOrder -and @($Registry.agentOrder).Count -gt 0) { [string]$Registry.agentOrder[0] } else { $null }
    if (-not $firstAgentName -or -not $PickedAgent -or $PickedAgent -ceq $firstAgentName) { return $null }

    $firstHold = Get-PqAgentHold $firstAgentName
    $firstUntil = Get-PqValue $firstHold 'until'
    if (-not $firstUntil) { return $null }
    try {
        $u = [DateTimeOffset]::Parse([string]$firstUntil)
        $diffMin = ($u - $Now).TotalMinutes
        if ($diffMin -gt 0 -and $diffMin -le 15) {
            return [pscustomobject]@{
                Agent       = $firstAgentName
                Until       = $u.UtcDateTime
                UntilIso    = [string]$firstUntil
                DiffMinutes = $diffMin
            }
        }
    } catch { }
    return $null
}

# The reset time in the pass's own log (<runs folder>\<ticket>.<agent>.log or <ticket>.log, written because a record with a limit pattern runs the
# runner -Quiet): for the providers whose limit the runner could not time (resetsAt null). Only the last 40 lines are
# read, as the detector reads them (TASK-FLOW 0.50). $null when there is none.
function Get-PqLogLimitUntil {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Record)
    $read = Get-PqLogLimitReset -RepoPath $RepoPath -TicketId $TicketId -Record $Record
    if ($null -eq $read) { return $null }
    return (Get-PqValue $read 'until')
}

# The same time with where it came from (TASK-FLOW 0.50): @{ until; resetSource } - resetSource is `log` or `guessed`,
# as ConvertFrom-PqLimitTextSource reads it - or $null when the log is missing or names no time.
function Get-PqLogLimitReset {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Record)
    try {
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $agentName = [string](Get-PqValue $Record 'name' '')
        $file = if ($agentName) { Join-Path $paths.RunsDir "$TicketId.$agentName.log" } else { $null }
        if (-not $file -or -not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) {
            $file = Join-Path $paths.RunsDir "$TicketId.log"
        }
        if (-not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) { return $null }
        $offset = [string](Get-PqValue (Get-PqValue $Record 'limitDetector') 'resetOffset' '')
        $read = ConvertFrom-PqLimitTextSource -Text (Get-LimitLogTail (Get-SzaFileDoText -Path $file)) -Offset $offset
        if ($null -eq $read) { return $null }
        return [ordered]@{ until = $read.at; resetSource = $read.source }
    }
    catch { return $null }
}

# True when the pass's own log tail matches the record's limitDetector pattern (used so a moved child-failed pass
# that hit a quota mid-turn does not falsely escalate the ticket's complexity grade).
function Test-PqPassLogHasLimit {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$TicketId, $Record)
    try {
        $pattern = [string](Get-PqValue (Get-PqValue $Record 'limitDetector') 'pattern' '')
        if (-not $pattern) { return $false }
        $paths = Get-PqRepoPaths -RepoPath $RepoPath
        $agentName = [string](Get-PqValue $Record 'name' '')
        $file = if ($agentName) { Join-Path $paths.RunsDir "$TicketId.$agentName.log" } else { $null }
        if (-not $file -or -not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) {
            $file = Join-Path $paths.RunsDir "$TicketId.log"
        }
        if (-not (Test-SzaFileDoPath -Path $file -PathType Leaf -DotNet)) { return $false }
        $tail = Get-LimitLogTail (Get-SzaFileDoText -Path $file)
        return [bool]($tail -and ($tail -match $pattern))
    }
    catch { return $false }
}

# --- The providers the owner chooses between (pq agents; the PQShell "Providers" dialog) ------------------------------
# A provider is an agent record plus how to find its CLI. The owner picks which providers spend tokens and in what
# order; agentOrder in repos.json is that choice, and the worker takes the first one that is not at its limit.
$script:PqProviders = @(
    @{ id = 'openai'; agent = 'codex'; label = 'OpenAI (Codex)'; aliases = @('openai', 'codex', 'gpt', 'chatgpt') }
    @{ id = 'anthropic'; agent = 'claude'; label = 'Anthropic (Claude)'; aliases = @('anthropic', 'claude') }
    # The monthly API credits of a Max or Ultra plan ($100 or $200, linked to one Console organization) pay `claude -p`
    # only when it runs with an API key of that organization; the signed-in subscription never spends them and never
    # falls back to them (support.claude.com, "Monthly API credits for Max, Ultra, and Team plans"). So the credits are
    # a provider of their own: the same Claude Code, the key set for that pass only, and a balance that ends in a stop.
    @{ id = 'anthropic-api'; agent = 'claude-api'; label = 'Anthropic API credits (Claude)'; aliases = @('anthropicapi', 'claudeapi', 'apicredits', 'credits') }
    # `before` names a quota pool spent ahead of the provider's primary record (owner, 2026-12-11: Antigravity's
    # separate Claude and GPT pool `gemini-claude` runs before the shared Google Gemini 4 pool `gemini`).
    @{ id = 'gemini'; agent = 'gemini'; before = @('gemini-claude'); label = 'Google (Gemini)'; aliases = @('gemini', 'google', 'antigravity', 'agy') }
    @{ id = 'zai'; agent = 'zai'; label = 'z.ai (GLM)'; aliases = @('zai', 'glm', 'zcode', 'zhipu') }
    # Mistral's own subscription (admin.mistral.ai/subscription), used through the Mistral Vibe VS Code extension: the same
    # GLM-5.3 as z.ai, hosted by Mistral, with its own "Vibe budget".
    @{ id = 'mistral'; agent = 'mistral'; label = 'Mistral (Vibe, GLM)'; aliases = @('mistral', 'vibe', 'mistralvibe') }
    # Meta's Muse Code CLI on the owner's Muse Code subscription. Never the Model API key: META_API_KEY takes priority over
    # the account sign-in and bills by the token, so the pass script takes it off its child.
    @{ id = 'meta'; agent = 'muse'; label = 'Meta (Muse Code)'; aliases = @('meta', 'muse', 'musecode') }
    # OpenCode on the owner's Google AI Ultra plan (Google's third-party coding agent pilot): a monthly allowance of its own,
    # separate from Antigravity and the Gemini app. Its own sign-in: Antigravity's credentials must never be used in another
    # program (Antigravity Additional Terms). The requests follow Google's unpaid-services data terms.
    @{ id = 'gemini-plan'; agent = 'gemini-plan'; label = 'Google AI Ultra plan (OpenCode)'; aliases = @('geminiplan', 'googleplan', 'ultraplan', 'opencode') }
    # Models on the owner's own video card behind a llama.cpp server on this computer: free, one pass at a time.
    @{ id = 'local'; agent = 'local'; label = 'Local models (llama.cpp)'; aliases = @('local', 'llamacpp', 'llama', 'qwen') }
)

function Resolve-PqProvider([string]$Name) {
    $n = ($Name.ToLowerInvariant() -replace '[^a-z0-9]', '')
    foreach ($p in $script:PqProviders) { if ($p.aliases -contains $n) { return $p } }
    return $null
}

# The agent records of a provider in the order they take a ticket: any `before` records, then its own, then any `also` records.
function Get-PqProviderAgents($Provider) {
    $names = [Collections.Generic.List[string]]::new()
    if ($Provider.ContainsKey('before')) { foreach ($n in $Provider.before) { $names.Add([string]$n) } }
    $names.Add([string]$Provider.agent)
    if ($Provider.ContainsKey('also')) { foreach ($n in $Provider.also) { $names.Add([string]$n) } }
    return [string[]]$names.ToArray()
}

# The JS entry of a globally installed npm CLI. npm's PATH shims are .ps1/.cmd files a process cannot start as
# itself; node can start the script they wrap.
function Find-PqNpmBin([string]$Package, [string]$Bin) {
    foreach ($root in @($(if ($env:APPDATA) { Join-Path $env:APPDATA 'npm\node_modules' }))) {
        $pj = Join-Path $root "$Package\package.json"
        if (-not $root -or -not [IO.File]::Exists($pj)) { continue } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
        try {
            $b = (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $pj)).bin
            $rel = if ($b -is [string]) { $b } else { [string](Get-PqValue $b $Bin) }
            $full = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $pj) $rel))
            if ($rel -and [IO.File]::Exists($full)) { return $full } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
        }
        catch { }
    }
    return $null
}

function Find-PqApplication([string]$Name) {
    return Find-SzaFileDoProgram -Name $Name
}

# An environment variable by name: this process first, then the owner's user and machine values. A key set with setx
# after the worker or the panel started is in the registry but not in their environment.
function Get-PqEnvValue([string]$Name) {
    foreach ($scope in 'Process', 'User', 'Machine') {
        $v = [Environment]::GetEnvironmentVariable($Name, $scope)
        if ($v) { return $v }
    }
    return $null
}

# @{ found; command; prefix; note }: command and leading arguments that start the provider's CLI, or why it is not usable.
function Find-PqProviderCli([string]$Id) {
    switch ($Id) {
        'anthropic' {
            if (Find-PqApplication 'claude') { return @{ found = $true; command = 'claude'; prefix = @(); note = '' } }
            return @{ found = $false; command = $null; prefix = @(); note = 'claude is not on PATH' }
        }
        'anthropic-api' {
            # The key is a Console API key of the organization the plan's credits are linked to. Without it the pass would
            # fall back to the signed-in subscription and spend the plan while the log said credits, so the provider is
            # not usable until the variable exists.
            if (-not (Find-PqApplication 'claude')) { return @{ found = $false; command = $null; prefix = @(); note = 'claude is not on PATH' } }
            if (-not (Get-PqEnvValue 'ANTHROPIC_CREDITS_API_KEY')) { return @{ found = $false; command = $null; prefix = @(); note = 'set the user environment variable ANTHROPIC_CREDITS_API_KEY to an API key of the Console organization the plan credits are linked to (platform.claude.com/settings/keys)' } }
            return @{ found = $true; command = 'claude'; prefix = @(); note = '' }
        }
        'openai' {
            $js = Find-PqNpmBin '@openai/codex' 'codex'
            if ($js -and (Find-PqApplication 'node')) { return @{ found = $true; command = 'node'; prefix = @($js); note = '' } }
            return @{ found = $false; command = $null; prefix = @(); note = 'Codex CLI not found (npm install -g @openai/codex)' }
        }
        'gemini' {
            # Gemini is Antigravity CLI (agy): Google closed the Gemini CLI to personal Google sign-ins on 2026-06-18
            # ("This client is no longer supported for Gemini Code Assist for individuals").
            $exe = Find-PqApplication 'agy'
            if (-not $exe -and $env:LOCALAPPDATA -and (Test-SzaFileDoPath -Path (Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe') -PathType Leaf -DotNet)) { $exe = Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe' }
            if (-not $exe) { return @{ found = $false; command = $null; prefix = @(); note = 'Antigravity CLI not found (irm https://antigravity.google/cli/install.ps1 | iex)' } }
            # A pass with no sign-in fails at once with no limit text: an ordinary failed pass, and a night of those
            # drops tickets. agy reuses the Antigravity sign-in; its state folder appears once it has run signed in.
            if (-not ($env:USERPROFILE -and (Test-SzaFileDoPath -Path (Join-Path $env:USERPROFILE '.gemini\antigravity-cli') -PathType Container -DotNet))) { return @{ found = $false; command = $null; prefix = @(); note = 'Antigravity CLI is not signed in: run "agy" once and sign in with Google' } }
            return @{ found = $true; command = $exe; prefix = @(); note = '' }
        }
        'zai' {
            # z.ai's coding plan is reached through Claude Code, pointed at z.ai's Anthropic-compatible endpoint with the
            # owner's API key (docs.z.ai, Claude Code). ZCode's own CLI is not used: it needs the desktop app's runtime.
            if (-not (Find-PqApplication 'claude')) { return @{ found = $false; command = $null; prefix = @(); note = 'claude is not on PATH (z.ai runs through Claude Code)' } }
            if (-not (Get-PqEnvValue 'ZAI_API_KEY')) { return @{ found = $false; command = $null; prefix = @(); note = 'set the user environment variable ZAI_API_KEY to a key from z.ai/manage-apikey' } }
            return @{ found = $true; command = 'claude'; prefix = @(); note = '' }
        }
        'local' {
            # Claude Code pointed at the llama.cpp server of this computer. A server that is down is no missing CLI: the pass
            # ends on a refused connection, which the record's detector turns into a hold.
            if (-not (Find-PqApplication 'claude')) { return @{ found = $false; command = $null; prefix = @(); note = 'claude is not on PATH (the local models run through Claude Code)' } }
            return @{ found = $true; command = 'claude'; prefix = @(); note = '' }
        }
        'mistral' {
            # Mistral Vibe ships as a VS Code extension whose only binary is vibe-acp.exe (an ACP server, no `vibe -p`);
            # vibe-acp-pass.ps1 beside this folder is the headless client, run by PowerShell. The sign-in is the extension's
            # own Credential Manager entry, so a pass without it would end in a second with no limit text.
            $pwsh = Find-PqApplication 'pwsh'
            if (-not $pwsh) { return @{ found = $false; command = $null; prefix = @(); note = 'pwsh is not on PATH (the Vibe client is a PowerShell script)' } }
            $acp = $null
            foreach ($root in @('.vscode', '.vscode-insiders')) {
                $ext = Join-Path $HOME "$root\extensions"
                if (-not [IO.Directory]::Exists($ext)) { continue } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                foreach ($dir in @(Get-SzaFileDoChildDirectories -Path $ext -Filter 'mistralai.mistral-vibe-code-*' -IncludeHidden)) {
                    $exe = Join-Path $dir 'bin\vibe-acp.exe'
                    if ([IO.File]::Exists($exe) -and (-not $acp -or (Get-SzaFileDoLastWriteTimeUtc $exe) -gt (Get-SzaFileDoLastWriteTimeUtc $acp))) { $acp = $exe } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                }
            }
            if (-not $acp) { $acp = Find-PqApplication 'vibe-acp' }
            if (-not $acp) { return @{ found = $false; command = $null; prefix = @(); note = 'Mistral Vibe not found (install the "Mistral Vibe" extension in VS Code)' } }
            if (-not ((& cmdkey.exe /list:ai.mistral.vibe 2>$null) -match 'ai\.mistral\.vibe')) { return @{ found = $false; command = $null; prefix = @(); note = 'Mistral Vibe is not signed in: open the extension in VS Code and sign in' } }
            return @{ found = $true; command = $pwsh; prefix = @(); note = '' }
        }
        'meta' {
            # muse-exec-pass.ps1 runs the versioned binary the installer's state file names: the muse.cmd shim goes through
            # cmd.exe and Windows PowerShell, which break the quoting of a prompt.
            $pwsh = Find-PqApplication 'pwsh'
            if (-not $pwsh) { return @{ found = $false; command = $null; prefix = @(); note = 'pwsh is not on PATH (the Muse client is a PowerShell script)' } }
            $home_ = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs\muse' } else { '' }
            if (-not ($home_ -and (Test-SzaFileDoPath -Path (Join-Path $home_ '.muse-version') -PathType Leaf -DotNet))) { return @{ found = $false; command = $null; prefix = @(); note = 'Muse Code not found (irm https://dev.meta.ai/install.ps1 | iex)' } }
            $configHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } else { Join-Path $HOME '.config' }
            if (-not (Test-SzaFileDoPath -Path (Join-Path $configHome 'muse\auth.json') -PathType Leaf -DotNet)) { return @{ found = $false; command = $null; prefix = @(); note = 'Muse Code is not signed in: run "muse login"' } }
            return @{ found = $true; command = $pwsh; prefix = @(); note = '' }
        }
        'gemini-plan' {
            # OpenCode 2 ships as @opencode/cli; the older opencode-ai package has no Google AI Ultra sign-in. The package's
            # bin is the native binary itself. The database exists once OpenCode has run; a missing or expired sign-in shows
            # on the pass as a text the record's detector holds the provider on.
            $exe = Find-PqNpmBin '@opencode/cli' 'opencode'
            if (-not $exe) { return @{ found = $false; command = $null; prefix = @(); note = 'OpenCode 2 not found (npm install -g @opencode/cli)' } }
            $dataHome = if ($env:XDG_DATA_HOME) { $env:XDG_DATA_HOME } else { Join-Path $HOME '.local\share' }
            if (-not (Test-SzaFileDoPath -Path (Join-Path $dataHome 'opencode\opencode.db') -PathType Leaf -DotNet)) { return @{ found = $false; command = $null; prefix = @(); note = 'OpenCode is not signed in: run "opencode auth login google-ai-plan"' } }
            return @{ found = $true; command = $exe; prefix = @(); note = '' }
        }
    }
    return @{ found = $false; command = $null; prefix = @(); note = "no provider '$Id'" }
}

# The shipped record of a provider, built against the CLI found on this machine: @{ ok; record; why }. -Agent names one
# of the provider's `also` records; it is empty for the provider's own.
function New-PqProviderRecord([string]$Id, [string]$Agent = '') {
    $cli = Find-PqProviderCli $Id
    if (-not $cli.found) { return @{ ok = $false; record = $null; why = $cli.note } }
    $common = [ordered]@{ levels = @('light', 'medium', 'hard'); identityVar = 'SZA_AGENT_ID'; halt = 'none'; limitPollMinutes = 30 }
    $rec = $null
    switch ($Id) {
        'anthropic' {
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72 / 0.98 section 73).
            # Stays disabled (sessionHost.enabled: false) by default until the owner enables sessions in cli-settings.json.
            # Expected cli-settings.json claude-stream-json profile shape (zero hardcoded machine paths in this record):
            # ANTHROPIC_API_KEY and ANTHROPIC_AUTH_TOKEN are intentionally omitted from claude-pq envAllow so subscription
            # passes never spend API credits or switch endpoints.
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "claude-pq": {
            #         "program": "<path-to-claude.exe>",
            #         "args": ["--output-format", "stream-json", "--input-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits"],
            #         "protocol": "claude-stream-json",
            #         "model": "sonnet",
            #         "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $rec = [ordered]@{
                name = 'claude'; command = 'claude'
                argsTemplate = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
                headlessMatch = '(?i)\bclaude(\.exe)?\s.*(-p|--print)\b'; promptForm = 'slash'
                modelByComplexity = [ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
                maxParallel = 5; contractFile = 'CLAUDE.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = 'claude-pq'; graceSeconds = 60 }
                limitDetector = [ordered]@{ kind = 'transcript'; status = 'proven' }
            }
        }
        'anthropic-api' {
            # Claude Code with ANTHROPIC_API_KEY set for this pass only, as zai sets its own token: never in the user
            # environment or ~/.claude/settings.json, where the key would override the subscription sign-in of every session
            # (and interactive Claude Code is not covered by the credits). A named model, not modelByComplexity, because the
            # record is not the subscription's `claude` (rule 42); the routes follow the owner's ladder of `claude` (Sonnet
            # to grade 69, Opus above, effort by grade) up to the ceiling 100 - a ceiling of 5 sent every hard ticket past
            # this provider to the next one of the order even when it stood first (owner, 2026-11-23). The workspace's monthly
            # spend limit is what bounds the spend, not the ceiling. Credits do not roll over, so a balance that ends is
            # polled every six hours instead of every thirty minutes: the next credit arrives with the plan's billing date.
            # The limit texts: Anthropic's documented "credit balance is too low", and the one seen live on 2026-11-23 when the
            # workspace's monthly spend limit was reached - `API Error: 400 You have reached your specified workspace API usage
            # limits. You will regain access on 2026-12-01 at 00:00 UTC.` (exit 1, a transcript record that is an API error
            # message with status 400, not 429; Get-LimitSignal reads it through this pattern and times it from the text).
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72 / 0.98 section 73).
            # Stays disabled (sessionHost.enabled: false) by default until the owner enables sessions in cli-settings.json.
            # Expected cli-settings.json claude-stream-json profile shape (zero hardcoded machine paths in this record):
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "claude-api-pq": {
            #         "program": "<path-to-claude.exe>",
            #         "args": ["--output-format", "stream-json", "--input-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits"],
            #         "protocol": "claude-stream-json",
            #         "model": "sonnet",
            #         "envAllow": ["ANTHROPIC_API_KEY", "SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL",
            #           "SZA_QUEUE_INSTANCE", "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE",
            #           "SZA_PASS_COMPILE_LOCK", "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP",
            #           "SZA_HARNESS_ROOT", "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $rec = [ordered]@{
                name = 'claude-api'; command = 'claude'
                argsTemplate = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
                headlessMatch = '(?i)\bclaude(\.exe)?\s.*(-p|--print)\b'; promptForm = 'slash'
                env = [ordered]@{ ANTHROPIC_API_KEY = '%ANTHROPIC_CREDITS_API_KEY%' }
                model = 'sonnet'; effort = 'high'; maxParallel = 2; contractFile = 'CLAUDE.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = 'claude-api-pq'; graceSeconds = 60 }
                limitPollMinutes = 360
                limitDetector = [ordered]@{ kind = 'transcript'; pattern = '(?i)credit balance (is )?too low|insufficient (credit|balance)|reached your specified workspace API usage limits?'; status = 'unproven' }
                routes = @(
                    [ordered]@{ max = 29; model = 'sonnet'; effort = 'low' }
                    [ordered]@{ max = 54; model = 'sonnet'; effort = 'medium' }
                    [ordered]@{ max = 69; model = 'sonnet'; effort = 'high' }
                    [ordered]@{ max = 79; model = 'opus'; effort = 'medium' }
                    [ordered]@{ max = 89; model = 'opus'; effort = 'xhigh' }
                    [ordered]@{ max = 100; model = 'opus'; effort = 'max' }
                )
            }
        }
        'openai' {
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72).
            # Stays disabled (sessionHost.enabled: false) by default until the owner upgrades filedo.exe
            # and sets sessions.enabled: true in cli-settings.json.
            # Expected cli-settings.json profile shape (zero hardcoded machine paths in this record):
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "codex-pq": {
            #         "program": "<path-to-node.exe>",
            #         "args": ["<path-to-@openai/codex/bin/codex.js>", "app-server"],
            #         "protocol": "codex-app-server",
            #         "model": "gpt-6.2-sol",
            #         "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $rec = [ordered]@{
                name = 'codex'; command = $cli.command
                argsTemplate = @($cli.prefix) + @('exec', '--model', '{model}', '--config', 'model_reasoning_effort="{effort}"', '--dangerously-bypass-approvals-and-sandbox', '{prompt}')
                headlessMatch = '(?i)codex\.js"?\s.*\bexec\b'; promptForm = 'file'
                model = 'gpt-6.2-sol'; effort = 'medium'; maxParallel = 1; contractFile = 'AGENTS.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = 'codex-pq'; graceSeconds = 60 }
                # Verified against 43 real Codex limit logs across registered repositories on 2026-12-07 (TASK-FLOW 0.61).
                limitDetector = [ordered]@{ kind = 'exitText'; pattern = '(?i)usage limit|rate limit|quota'; status = 'proven' }
            }
        }
        'gemini' {
            # One agy sign-in, two quota pools (Antigravity "Models & Usage", confirmed on 2026-11-28):
            #   1. `gemini-claude` - the separate Claude and GPT pool (Claude Sonnet 5.5 to 59, Opus 5.5 above), spent first.
            #   2. `gemini` - Google Gemini models (shared quota across Helium, Neon, Argon, Carbon, Orchestrator).
            #      Routes map 0-29 to Helium (from medium effort up), 30-59 to Neon, 60-89 to Orchestrator (Neon), and
            #      90-100 to Orchestrator (Carbon). Helium replaced Hydrogen on 2026-12-19.
            $isClaudePool = ($Agent -ceq 'gemini-claude')
            $recName = if ($isClaudePool) { 'gemini-claude' } else { 'gemini' }
            $model = if ($isClaudePool) { 'claude-sonnet-5-5-high' } else { 'gemini-4-neon-high' }
            $routes = if ($isClaudePool) {
                @(
                    [ordered]@{ max = 29; model = 'claude-sonnet-5-5-low' }
                    [ordered]@{ max = 49; model = 'claude-sonnet-5-5-medium' }
                    [ordered]@{ max = 59; model = 'claude-sonnet-5-5-high' }
                    [ordered]@{ max = 69; model = 'claude-opus-5-5-low' }
                    [ordered]@{ max = 79; model = 'claude-opus-5-5-medium' }
                    [ordered]@{ max = 100; model = 'claude-opus-5-5-high' }
                )
            } else {
                @(
                    [ordered]@{ max = 19; model = 'gemini-helium-medium' }
                    [ordered]@{ max = 29; model = 'gemini-helium-high' }
                    [ordered]@{ max = 39; model = 'gemini-4-neon-low' }
                    [ordered]@{ max = 49; model = 'gemini-4-neon-medium' }
                    [ordered]@{ max = 59; model = 'gemini-4-neon-high' }
                    [ordered]@{ max = 89; model = 'gemini-pro-orchestrator-neon' }
                    [ordered]@{ max = 100; model = 'gemini-pro-orchestrator' }
                )
            }
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72 / 0.98 section 73).
            # Stays disabled (sessionHost.enabled: false) by default per provider so either pool can switch back
            # to direct launch independently until the owner enables sessions.enabled: true in cli-settings.json.
            # Expected cli-settings.json acp-stdio profile shapes (zero hardcoded machine paths in this record):
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "gemini-pq": {
            #         "program": "<path-to-agy.exe>",
            #         "args": ["acp", "--stdio", "--dangerously-skip-permissions"],
            #         "protocol": "acp-stdio",
            #         "model": "gemini-4-neon-high",
            #         "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       },
            #       "gemini-claude-pq": {
            #         "program": "<path-to-agy.exe>",
            #         "args": ["acp", "--stdio", "--dangerously-skip-permissions"],
            #         "protocol": "acp-stdio",
            #         "model": "claude-sonnet-5-5-high",
            #         "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $shProfile = if ($isClaudePool) { 'gemini-claude-pq' } else { 'gemini-pq' }
            $rec = [ordered]@{
                name = $recName; command = $cli.command
                # The model slug carries the effort (agy models).
                argsTemplate = @($cli.prefix) + @('--model', '{model}', '--dangerously-skip-permissions', '--print', '{prompt}')
                headlessMatch = '(?i)agy(\.exe)?"?\s.*(-p|--print|--prompt)\b'; promptForm = 'file'
                model = $model; effort = 'default'; maxParallel = 2; contractFile = 'AGENTS.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = $shProfile; graceSeconds = 60 }
                # Seen on 2026-10-29 and 2026-11-28: "Individual quota reached. .. Resets in 57h10m24s." (RESOURCE_EXHAUSTED, exit 3).
                limitDetector = [ordered]@{ kind = 'exitText'; pattern = '(?i)quota reached|resource_exhausted|usage limit|rate limit|credits? (are )?(exhausted|exceeded)'; status = 'proven' }
                routes = $routes
            }
        }
        'zai' {
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72 / 0.98 section 73).
            # Stays disabled (sessionHost.enabled: false) by default until the owner enables sessions in cli-settings.json.
            # Expected cli-settings.json claude-stream-json profile shape (zero hardcoded machine paths in this record):
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "zai-pq": {
            #         "program": "<path-to-claude.exe>",
            #         "args": ["--output-format", "stream-json", "--input-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits"],
            #         "protocol": "claude-stream-json",
            #         "model": "glm-5.3",
            #         "envAllow": ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "API_TIMEOUT_MS",
            #           "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL",
            #           "SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $rec = [ordered]@{
                name = 'zai'; command = 'claude'
                # --effort reaches GLM as its reasoning depth: glm-5.3 and glm-5.3-flash both accepted low and max through
                # z.ai's Anthropic endpoint on 2026-11-20 (max visibly thought longer). z.ai documents max as its default
                # level and maps xhigh/max/ultra to it. The record's effort is a real CLI value, never 'default', because the template passes it as is when
                # a route names none.
                argsTemplate = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
                headlessMatch = '(?i)\bclaude(\.exe)?\s.*(-p|--print)\b'; promptForm = 'slash'
                # The model is named, never left to z.ai's server-side mapping of Claude Code's `opus`: that mapping is not
                # disclosed, z.ai echoes the requested name back, so the console, the events log and the session transcript
                # all said `opus` while a GLM model ran. The three aliases are pinned too, so a subagent that asks for
                # `sonnet` or `haiku` is a named GLM model as well. Verified on 2026-11-16 against /v1/models and a live call.
                # glm-5.4 held the opus and sonnet slots from 2026-11-23 to 2026-11-27 and was withdrawn by the owner: one or
                # two requests spent the plan's whole 5-hour window.
                env = [ordered]@{
                    ANTHROPIC_BASE_URL = 'https://api.z.ai/api/anthropic'; ANTHROPIC_AUTH_TOKEN = '%ZAI_API_KEY%'; API_TIMEOUT_MS = '3000000'
                    ANTHROPIC_DEFAULT_OPUS_MODEL = 'glm-5.3'; ANTHROPIC_DEFAULT_SONNET_MODEL = 'glm-5.3'; ANTHROPIC_DEFAULT_HAIKU_MODEL = 'glm-5.3-flash'
                }
                model = 'glm-5.3'; effort = 'high'; maxParallel = 2; contractFile = 'CLAUDE.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = 'zai-pq'; graceSeconds = 60 }
                # Seen on 2026-11-10 (a real pass, exit 0, 197 s): "API Error: Request rejected (429) · [1308][Usage limit reached
                # for 5 hour. Your limit will reset at 2026-11-11 00:34:51]". The clock is China time, UTC+8.
                limitDetector = [ordered]@{ kind = 'transcript'; pattern = '(?i)usage limit reached|limit (will )?reset|limit exhausted|rate limit reached|insufficient balance|no resource package|package has expired'; status = 'proven'; resetOffset = '+08:00' }
            }
        }
        'local' {
            # A llama.cpp router (llama-server --models-preset) that keeps one model in memory, so maxParallel is 1: two passes
            # on two models would swap them on every request. The token is a placeholder, the server asks for none. The server
            # is stopped when the computer runs short of memory; the refused connection is read as a spent limit, so the
            # ticket goes to the next provider and the server is probed again ten minutes later.
            $rec = [ordered]@{
                name = 'local'; command = 'claude'
                argsTemplate = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
                headlessMatch = '(?i)\bclaude(\.exe)?\s.*(-p|--print)\b'; promptForm = 'slash'
                env = [ordered]@{
                    ANTHROPIC_BASE_URL = 'http://127.0.0.1:8931'; ANTHROPIC_AUTH_TOKEN = 'local'; API_TIMEOUT_MS = '3000000'
                    ANTHROPIC_DEFAULT_OPUS_MODEL = 'muse-glimmer'; ANTHROPIC_DEFAULT_SONNET_MODEL = 'muse-glimmer'; ANTHROPIC_DEFAULT_HAIKU_MODEL = 'muse-glimmer'
                    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = '1'; CLAUDE_CODE_MAX_OUTPUT_TOKENS = '16000'; CLAUDE_CODE_AUTO_COMPACT_WINDOW = '110000'
                }
                model = 'muse-glimmer'; effort = 'medium'; maxParallel = 1; contractFile = 'CLAUDE.md'; costTier = 'subscription'
                limitPollMinutes = 10
                limitDetector = [ordered]@{ kind = 'transcript'; pattern = '(?i)connection[ ]refused|ECONNREFUSED[)]|unable[ ]to[ ]connect'; status = 'unproven' }
                routes = @(
                    [ordered]@{ max = 14; model = 'qwen4'; effort = 'low' }
                    [ordered]@{ max = 24; model = 'muse-glimmer'; effort = 'medium' }
                )
            }
        }
        'mistral' {
            # {harnessRoot} is resolved by the runner at launch, so the record survives a plugin update. The model is the
            # option value of Vibe's own list (`glm-5-3` is zai-glm-5-3, GLM-5.3 hosted by Mistral); thinking is low or high.
            # The script prints a `[vibe] LIMIT reached:` line when the provider answers 402/429 ("Vibe budget exhausted",
            # seen in ~/.vibe/logs/vibe.log on 2026-09-12 and 2026-09-23); ACP errors also emit billing_vibe_budget_exhausted.
            # Optional FileDO managed session host template (TASK-FLOW 0.97 section 72 / 0.98 section 73).
            # Stays disabled (sessionHost.enabled: false) by default pending the live post-reset check tracked by
            # filedo:FILEDO-1934 (concurrent session/prompt and session/cancel during active tool_call). Flipping
            # sessionHost.enabled back to false switches immediately to the retained vibe-acp-pass.ps1 client.
            # Expected cli-settings.json acp-stdio profile shape (zero hardcoded machine paths in this record):
            #   "sessions": {
            #     "enabled": true,
            #     "profiles": {
            #       "mistral-pq": {
            #         "program": "<path-to-vibe-acp.exe>",
            #         "args": [],
            #         "protocol": "acp-stdio",
            #         "model": "glm-5-3",
            #         "envAllow": ["SZA_AGENT_ID", "SZA_AGENT_RUNTIME", "SZA_AGENT_MODEL", "SZA_QUEUE_INSTANCE",
            #           "SZA_TICKET_SOURCE", "SZA_PASS_TICKET", "SZA_PASS_LEASE", "SZA_PASS_COMPILE_LOCK",
            #           "SZA_PASS_PREAMBLE", "SZA_PASS_RESULT", "SZA_PASS_TEMP", "SZA_HARNESS_ROOT",
            #           "SZA_PROJECT_ROOT", "SZA_PROJECT_KEY", "SZA_PORTFOLIO_ROOT", "SZA_PASS_ALLOWED_DOMAINS",
            #           "SZA_PASS_DOMAIN_MODE", "SZA_PQ_PERMIT_OWNER_PID", "SZA_PQ_PERMIT_REPO",
            #           "SZA_PQ_PERMIT_ID", "SZA_PQ_PERMIT_PASS", "SZA_PQ_CROSS_AUDIT",
            #           "SZA_PQ_IMPL_AGENT", "SZA_PQ_IMPL_MODEL", "SZA_PQ_CROSS_AUDIT_TRIGGER",
            #           "SZA_PQ_CROSS_AUDIT_BOUNCE", "SZA_PQ_CONCURRENT", "SZA_PQ_AGENT",
            #           "SZA_PQ_ROUTE_MAX", "SZA_PQ_AGENT_CEILING", "SZA_PQ_TICKET_GRADE",
            #           "FORCE_PROMPT_CACHING_5M", "TEMP", "TMP"]
            #       }
            #     }
            #   }
            $rec = [ordered]@{
                name = 'mistral'; command = $cli.command
                argsTemplate = @('-NoProfile', '-File', '{harnessRoot}\portfolio\vibe-acp-pass.ps1', '-Model', '{model}', '-Thinking', '{effort}', '-Prompt', '{prompt}')
                headlessMatch = '(?i)vibe-acp-pass\.ps1'; promptForm = 'file'
                model = 'glm-5-3'; effort = 'high'; maxParallel = 2; contractFile = 'AGENTS.md'
                halt = 'sessionInterrupt'
                sessionHost = [ordered]@{ enabled = $false; profile = 'mistral-pq'; graceSeconds = 60 }
                limitDetector = [ordered]@{ kind = 'exitText'; pattern = '(?i)\[vibe\] limit reached|billing_vibe_budget_exhausted|budget exhausted|monthly included vibe usage is used up|model_billing_denied'; status = 'unproven' }
                routes = @([ordered]@{ max = 59 })
            }
        }
        'meta' {
            # The script prints a `[muse] LIMIT reached:` line when the run ends on an allowance or rate limit. The wording
            # of a spent allowance has not been seen on a real pass, so the detector is unproven. The ceiling is 59, a
            # `medium` ticket: heavier work goes to the next provider. Stays direct-only (still counted in unified slots)
            # because no FileDO structured session adapter exists for the versioned muse-exec-pass.ps1 wrapper.
            $rec = [ordered]@{
                name = 'muse'; command = $cli.command
                argsTemplate = @('-NoProfile', '-File', '{harnessRoot}\portfolio\muse-exec-pass.ps1', '-Model', '{model}', '-Effort', '{effort}', '-Prompt', '{prompt}')
                headlessMatch = '(?i)muse-exec-pass\.ps1'; promptForm = 'file'
                model = 'muse-spark-1.3'; effort = 'high'; maxParallel = 1; contractFile = 'AGENTS.md'; costTier = 'subscription'
                sessionHost = [ordered]@{ enabled = $false; reason = 'muse-exec-pass.ps1 versioned installer wrapper; no FileDO structured adapter' }
                limitDetector = [ordered]@{ kind = 'exitText'; pattern = '(?i)\[muse\] limit reached'; status = 'unproven' }
                routes = @(
                    [ordered]@{ max = 29; effort = 'medium' }
                    [ordered]@{ max = 59; effort = 'high' }
                )
            }
        }
        'gemini-plan' {
            # --standalone: a private server per pass, so no background service outlives it. The plan allowance is one monthly
            # pool for all models and larger ones drain it faster, hence Carbon only at 90-100. One pass at a time: Google has a
            # one-minute burst limit, which OpenCode retries by itself. Held, not failed, on: the spent allowance ("It resets
            # in 5d 3h"), the sign-in that Google expires every 7 days, a plan that is not eligible (the pilot ends on
            # 2027-01-09 unless Google extends it) and a model the signed-out program does not list. The bracketed spaces keep
            # the pattern from matching its own source line in a pass log. Stays direct-only (still counted in unified slots)
            # because no FileDO structured session adapter exists for opencode run --standalone.
            $rec = [ordered]@{
                name = 'gemini-plan'; command = $cli.command
                argsTemplate = @('run', '--standalone', '--archived', '--auto', '--title', 'pq-pass', '--model', 'google-ai-plan/{model}#{effort}', '{prompt}')
                headlessMatch = '(?i)opencode(\.exe)?"?\s.*\brun\b'; promptForm = 'file'
                env = [ordered]@{ OPENCODE_DISABLE_AUTOUPDATE = '1' }
                model = 'gemini-4-neon'; effort = 'high'; maxParallel = 1; contractFile = 'AGENTS.md'; costTier = 'subscription'
                sessionHost = [ordered]@{ enabled = $false; reason = 'opencode run --standalone; no FileDO structured adapter' }
                limitPollMinutes = 360
                limitDetector = [ordered]@{ kind = 'exitText'; pattern = '(?i)reached[ ]your[ ]monthly[\w -]{0,40}allowance|sign-in[ ]expired[.][ ]Run|sign[ ]in[ ]again[ ]to[ ]keep[ ]using|doesn''t[ ]have[ ]an[ ]eligible[ ]Google|Model[ ]unavailable:[ ]google-ai-plan/'; status = 'unproven' }
                routes = @(
                    [ordered]@{ max = 9; model = 'gemini-4-hydrogen'; effort = 'low' }
                    [ordered]@{ max = 19; model = 'gemini-4-hydrogen'; effort = 'medium' }
                    [ordered]@{ max = 29; model = 'gemini-4-hydrogen'; effort = 'high' }
                    [ordered]@{ max = 39; model = 'gemini-4-neon'; effort = 'low' }
                    [ordered]@{ max = 49; model = 'gemini-4-neon'; effort = 'medium' }
                    [ordered]@{ max = 79; model = 'gemini-4-neon'; effort = 'high' }
                    [ordered]@{ max = 100; model = 'gemini-4-carbon'; effort = 'high' }
                )
            }
        }
    }
    foreach ($k in $common.Keys) { if (-not $rec.Contains($k)) { $rec[$k] = $common[$k] } }
    return @{ ok = $true; record = ([pscustomobject]$rec); why = '' }
}

# One row per provider for `pq agents`: where it stands in the order, whether its CLI is usable, and its limit hold.
function Get-PqProviderStatus {
    param([Parameter(Mandatory)]$Registry)
    $order = @($Registry.agentOrder | ForEach-Object { [string]$_ })
    $byName = @{}
    foreach ($a in @($Registry.agents)) { $byName[[string]$a.name] = $a }
    # The place counts providers, not records: a provider's records are one entry of the order.
    $providerOrder = [Collections.Generic.List[string]]::new()
    foreach ($name in $order) {
        foreach ($p in $script:PqProviders) {
            if ((@(Get-PqProviderAgents $p) -ccontains $name) -and -not $providerOrder.Contains([string]$p.id)) { $providerOrder.Add([string]$p.id) }
        }
    }
    $agentStops = @{}
    if (Test-SzaFunction Get-PqStopFiles) {
        foreach ($st in @(Get-PqStopFiles | Where-Object { $_.kind -ceq 'agent' })) {
            $agentStops[[string]$st.target] = [string]$st.level
        }
    }
    $weeklyCacheFile = Join-Path (Get-PqPath -Kind run) 'claude-weekly.json'
    foreach ($p in $script:PqProviders) {
        $cli = Find-PqProviderCli $p.id
        $rec = $byName[$p.agent]
        if ($null -eq $rec) {
            foreach ($m in @(Get-PqProviderAgents $p)) {
                if ($byName.ContainsKey($m)) { $rec = $byName[$m]; break }
            }
        }
        # The provider's tokens are spent only when every one of its records is at its limit; it is back when the
        # first of them is, so the row carries the earliest release among them. Every pool is emitted even when an
        # earlier member is ready so multi-pool providers expose individual pool holds and stops.
        $members = @(Get-PqProviderAgents $p | Where-Object { $_ -ceq $p.agent -or $byName.ContainsKey($_) })
        $held = ($members.Count -gt 0)
        $first = $null
        $pools = [Collections.Generic.List[object]]::new()
        foreach ($m in $members) {
            $mRec = $byName[$m]
            $mHold = Get-PqAgentHold $m
            $mHeld = ($null -ne $mHold) -and (Test-PqAgentHeld $mHold $mRec)
            $mRel = if ($mHeld) { Get-PqHoldRelease $mHold $mRec } else { $null }
            if (-not $mHeld) { $held = $false }
            elseif ($null -eq $first -or ($null -ne $mRel -and ($null -eq $first.rel -or $mRel -lt $first.rel))) { $first = @{ rel = $mRel; hold = $mHold } }
            $mStopLevel = if ($agentStops.ContainsKey($m)) { $agentStops[$m] } else { '' }
            $mLocalMem = if ($null -ne $mRec -and $m -ceq 'local') { Get-PqLocalMemoryVerdict -Record $mRec } else { $null }
            $mLocalMemHold = if ($null -ne $mLocalMem -and $mLocalMem.blocked) { [string]$mLocalMem.detail } else { $null }
            $pools.Add([ordered]@{
                agent = $m
                record = ($null -ne $mRec)
                orderPosition = ([array]::IndexOf($order, $m) + 1)
                costTier = $(if ($null -ne $mRec) { [string](Get-PqValue $mRec 'costTier' '') } else { '' })
                maxParallel = $(if ($null -ne $mRec) { [int](Get-PqValue $mRec 'maxParallel' 1) } else { 0 })
                liveWorkers = [int](Invoke-PqAgentLiveCount -Name $m -AgentRecord $mRec -Registry $Registry)
                stopped = ($mStopLevel -ne '')
                stopLevel = $mStopLevel
                held = [bool]$mHeld
                holdUntil = $(if ($mHeld -and $mRel) { $mRel.ToString('o') } else { $null })
                holdKind = $(if (-not $mHeld) { $null } elseif (Get-PqValue $mHold 'until') { 'resets' } else { 'probe' })
                holdReason = $(if ($mHeld) { [string](Get-PqValue $mHold 'reason' '') } else { $null })
                resetSource = $(if ($mHeld) { Get-PqHoldResetSource $mHold } else { $null })
                holdWrittenAt = $(if ($mHeld) { [string](Get-PqValue $mHold 'writtenAt' '') } else { $null })
                holdPass = $(if ($mHeld) { [string](Get-PqValue $mHold 'pass' '') } else { $null })
                limitPollMinutes = $(if ($null -ne $mRec) { [int](Get-PqValue $mRec 'limitPollMinutes' 30) } else { 30 })
                ceiling = $(if ($null -ne $mRec) { [int](Get-PqAgentCeiling $mRec) } else { 100 })
                noOpus = $(if ($null -ne $mRec) { [bool](Test-PqAgentNoOpus $mRec) } else { $false })
                localMemoryHold = $mLocalMemHold
                localMemory = $mLocalMem
            })
        }
        $rel = $(if ($held -and $first) { $first.rel } else { $null })
        # TASK-FLOW 0.70: the weekly reserve of the subscription's own record, $null for every other provider. Reading the
        # figure may start the five-minute probe, so only a record that asks for the reserve pays for it; otherwise only
        # the existing on-disk cache is surfaced so status views see the last recorded reading with zero probe cost.
        $reserveRow = $null
        if ($null -ne $rec -and [string]$p.agent -ceq $script:PqWeeklyAgent -and [string](Get-PqValue $rec 'name' '') -ceq $script:PqWeeklyAgent) {
            $verdict = Get-PqWeeklyReserveVerdict -Agent $rec
            $cachedWeekly = Read-PqWeeklyCache $weeklyCacheFile
            $cacheReadAt = if ($null -ne $cachedWeekly) { ([DateTimeOffset]$cachedWeekly.readAt).ToString('o') } else { $null }
            $reserveUsed = $verdict.used
            $reserveUntil = $verdict.until
            if ($null -eq $reserveUsed -and -not $verdict.unread -and $null -ne $cachedWeekly -and $cachedWeekly.ok) {
                $reserveUsed = $cachedWeekly.used
                $reserveUntil = $cachedWeekly.resetsAt
            }
            $reserveRow = [ordered]@{
                percent = [int](Get-PqValue $rec 'weeklyReservePercent' 0); noOpus = (Test-PqAgentNoOpus $rec)
                mark = $verdict.mark; used = $reserveUsed; blocked = [bool]$verdict.blocked; unread = [bool]$verdict.unread; why = [string]$verdict.why
                until = $(if ($null -ne $reserveUntil) { ([DateTimeOffset]$reserveUntil).ToString('o') } else { $null })
                readAt = $cacheReadAt
            }
        }
        $modeHold = $null
        $localMemRow = $null
        $localMemHold = $null
        if ($null -ne $rec) {
            $mode = Get-PqClaudeModeVerdict -Record $rec
            if ($mode.blocked) { $modeHold = "Claude CLI $($mode.version): $($mode.why)" }
            if ([string](Get-PqValue $rec 'name' '') -ceq 'local') {
                $localMemRow = Get-PqLocalMemoryVerdict -Record $rec
                if ($localMemRow.blocked) { $localMemHold = [string]$localMemRow.detail }
            }
        }
        [ordered]@{
            id = $p.id; agent = $p.agent; label = $p.label
            position = ($providerOrder.IndexOf([string]$p.id) + 1)
            record = ($null -ne $rec)
            cliFound = [bool]$cli.found; cliNote = [string]$cli.note
            held = [bool]$held
            holdUntil = $(if ($held -and $rel) { $rel.ToString('o') } else { $null })
            holdKind = $(if (-not $held) { $null } elseif (Get-PqValue $first.hold 'until') { 'resets' } else { 'probe' })
            holdReason = $(if ($held) { [string](Get-PqValue $first.hold 'reason' '') } else { $null })
            reserve = $reserveRow
            modeHold = $modeHold
            localMemoryHold = $localMemHold
            localMemory = $localMemRow
            pools = @($pools)
        }
    }
}

# Choose which providers spend tokens and in what order: writes agentOrder in repos.json. A provider without a record
# gets the shipped one (built against the CLI found here); a record the owner already has is never touched.
function Set-PqAgentOrder {
    param([Parameter(Mandatory)][string[]]$Names, [switch]$Log, [string]$RegistryPath)
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    $picked = [Collections.Generic.List[object]]::new()
    foreach ($n in $Names) {
        $p = Resolve-PqProvider $n
        if ($null -eq $p) { return @{ ok = $false; changed = $false; error = 'UnknownProvider'; message = "no provider '$n'; choose from: $(@($script:PqProviders | ForEach-Object { $_.id }) -join ', ')" } }
        if (-not $picked.Contains($p)) { $picked.Add($p) }
    }
    if ($picked.Count -eq 0) { return @{ ok = $false; changed = $false; error = 'AgentOrderEmpty'; message = 'choose at least one provider' } }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message } }
    $doc = $cur.document
    $records = [Collections.Generic.List[object]]::new()
    if (Test-PqHasKey $doc 'agents') { foreach ($a in @($doc.agents)) { $records.Add($a) } }
    else {
        # The registry had no agents: its implicit claude record becomes explicit, as the order now names more than one.
        $claude = New-PqProviderRecord 'anthropic'
        if ($claude.ok) { $records.Add($claude.record) }
    }
    $have = @($records | ForEach-Object { [string](Get-PqValue $_ 'name') })
    $isGrade100 = Test-PqHasKey $doc 'gradeScale'
    foreach ($p in $picked) {
        foreach ($agentName in @(Get-PqProviderAgents $p)) {
            if ($have -contains $agentName) { continue }
            $new = New-PqProviderRecord $p.id $(if ($agentName -cne $p.agent) { $agentName } else { '' })
            if (-not $new.ok) { return @{ ok = $false; changed = $false; error = 'ProviderUnavailable'; message = "$($p.label): $($new.why)" } }
            # TASK-FLOW 0.71 item C (CANONR-0565): never write 0-100 route values into a legacy registry without gradeScale.
            if (-not $isGrade100 -and (Test-PqHasKey $new.record 'routes')) {
                foreach ($row in @($new.record.routes)) {
                    if ((Test-PqObjectValue $row) -and (Test-PqHasKey $row 'max')) {
                        $m = Get-PqValue $row 'max'
                        if (Test-PqIntValue $m) {
                            $legacyMax = [Math]::Min(9, [int][Math]::Floor([int]$m / 10))
                            if ($row -is [Collections.IDictionary]) { $row['max'] = $legacyMax }
                            else { $row | Add-Member -NotePropertyName max -NotePropertyValue $legacyMax -Force }
                        }
                    }
                }
            }
            $records.Add($new.record)
            $have += $agentName
        }
    }
    # A provider's records stay together in Get-PqProviderAgents order: the order is chosen per provider, not per record.
    $names = [string[]]@($picked | ForEach-Object { Get-PqProviderAgents $_ })
    $before = if (Test-PqHasKey $doc 'agentOrder') { (@($doc.agentOrder) -join ',') } else { '' }
    $doc | Add-Member -NotePropertyName agents -NotePropertyValue @($records) -Force
    $doc | Add-Member -NotePropertyName agentOrder -NotePropertyValue $names -Force
    $check = Test-PqRegistry -Registry $doc
    if (-not $check.ok) {
        $first = @($check.errors)[0]
        return @{ ok = $false; changed = $false; error = $first.name; message = "the new order would make the registry invalid: $($first.where) - $($first.message)" }
    }
    $w = Write-PqRegistry -Registry $doc -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = 'cli'; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = ($before -cne ($names -join ',')); error = $null; message = $null }
}

# --- Routes, raters and escalateBy (TASK-FLOW 0.32/0.33; pq agents -Settings / -Apply; the PQShell Routes dialog, S0141) --
# The settings the owner edits beside the provider order: each agent record's `routes`, the registry's `raters` and
# `escalateBy`. Read as one object; written by Set-PqAgentSettings, which touches only the keys it is given and keeps
# every other key of a record (rule 41).

# The provider of an agent record (its label), '' when the record belongs to none.
function Get-PqAgentProviderLabel([string]$AgentName) {
    foreach ($p in $script:PqProviders) { if (@(Get-PqProviderAgents $p) -ccontains $AgentName) { return [string]$p.label } }
    return ''
}

function Get-PqAgentSettings {
    param([Parameter(Mandatory)]$Registry)
    $order = @(@(Get-PqValue $Registry 'agentOrder' @()) | ForEach-Object { [string]$_ })
    $agents = foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
        $name = [string](Get-PqValue $a 'name' '')
        $rows = @(foreach ($row in @(Get-PqValue $a 'routes' @())) {
                $r = [ordered]@{ max = [int](Get-PqValue $row 'max' 0) }
                foreach ($k in @('model', 'effort', 'parallel')) { $v = [string](Get-PqValue $row $k ''); if ($v) { $r[$k] = $v } }
                $r
            })
        [ordered]@{
            name = $name; provider = (Get-PqAgentProviderLabel $name)
            position = ([array]::IndexOf($order, $name) + 1)
            model = [string](Get-PqValue $a 'model' ''); effort = [string](Get-PqValue $a 'effort' '')
            ceiling = (Get-PqAgentCeiling $a); routes = $rows
            # TASK-FLOW 0.70: the weekly reserve of the agent `claude` and its noOpus (0 and false when the keys are absent).
            reservePercent = [int](Get-PqValue $a 'weeklyReservePercent' 0); noOpus = ((Get-PqValue $a 'noOpus' $false) -eq $true)
        }
    }
    $raters = @(foreach ($r in @(Get-PqValue $Registry 'raters' @())) {
            $o = [ordered]@{ name = [string](Get-PqValue $r 'name' ''); command = [string](Get-PqValue $r 'command' ''); model = [string](Get-PqValue $r 'model' '') }
            $t = Get-PqValue $r 'timeoutSeconds'
            if ($null -ne $t) { $o.timeoutSeconds = [int]$t }
            $o.extra = @($r.PSObject.Properties.Name | Where-Object { $_ -cnotin @('name', 'command', 'model', 'timeoutSeconds') })
            $o
        })
    return [ordered]@{
        agents = @($agents); raters = $raters
        escalateBy = [int](Get-PqValue $Registry 'escalateBy' 20); escalateBySet = (Test-PqHasKey $Registry 'escalateBy')
    }
}

# Apply edited settings. $Settings may carry `routes` (an object: agent name -> array of rows; an empty array removes
# the agent's `routes`, so it takes every grade as before), `raters` (an array; empty removes the key, so nothing is
# rated), `escalateBy` (an integer, or null to remove the key and keep the default 20) and `gradeScale` (100: a registry
# without it is moved to the 0-100 scale first). A key left out is not touched.
# A route row that keeps the max of an old row keeps that row's other keys; a rater keeps the keys of the old record of
# its name (argsTemplate, env). The result passes Test-PqRegistry or nothing is written. @{ ok; changed; error; message }.
function Set-PqAgentSettings {
    param([Parameter(Mandatory)]$Settings, [switch]$Log, [string]$RegistryPath)
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message } }
    $doc = $cur.document
    $before = ConvertTo-Json -InputObject $doc -Depth 12 -Compress
    # CANONR-0568: the caller that sets gradeScale 100 sends values it read converted, so the document moves to the
    # same scale first: a route row still matches the old row (its other keys are kept) and no legacy max is left to
    # read as 0-100.
    if ((Test-PqHasKey $Settings 'gradeScale') -and "$($Settings.gradeScale)" -ceq '100' -and -not (Test-PqHasKey $doc 'gradeScale')) {
        Convert-PqRegistryToGrade100 $doc
    }
    $byName = @{}
    foreach ($a in @(Get-PqValue $doc 'agents' @())) { $byName[[string](Get-PqValue $a 'name' '')] = $a }
    $known = @('max', 'model', 'effort', 'parallel')
    if (Test-PqHasKey $Settings 'routes') {
        $routeMap = $Settings.routes
        $pairs = if ($routeMap -is [Collections.IDictionary]) { @($routeMap.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $routeMap[$_] } }) }
        else { @($routeMap.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } }) }
        foreach ($prop in $pairs) {
            $name = [string]$prop.Name
            $a = $byName[$name]
            if ($null -eq $a) { return @{ ok = $false; changed = $false; error = 'UnknownAgent'; message = "no agent record '$name' in the registry" } }
            $old = @(Get-PqValue $a 'routes' @())
            $rows = [Collections.Generic.List[object]]::new()
            foreach ($row in @($prop.Value)) {
                if ($null -eq $row) { continue }
                $r = [ordered]@{}
                $max = Get-PqValue $row 'max'
                $r.max = if ($max -is [string] -and $max -match '^\d+$') { [int]$max } else { $max }
                foreach ($k in @('model', 'effort', 'parallel')) { $v = [string](Get-PqValue $row $k ''); if ($v.Trim()) { $r[$k] = $v.Trim() } }
                $match = @($old | Where-Object { "$(Get-PqValue $_ 'max')" -ceq "$($r.max)" }) | Select-Object -First 1
                if ($null -ne $match) { foreach ($p in $match.PSObject.Properties) { if ($p.Name -cnotin $known) { $r[$p.Name] = $p.Value } } }
                $rows.Add([pscustomobject]$r)
            }
            if ($rows.Count -eq 0) { if (Test-PqHasKey $a 'routes') { $a.PSObject.Properties.Remove('routes') } }
            else { $a | Add-Member -NotePropertyName routes -NotePropertyValue @($rows) -Force }
        }
    }
    # TASK-FLOW 0.70 (CANONR-0535): `reserve` is an object, agent name -> { percent, noOpus }. A percent of 0 or null removes
    # weeklyReservePercent, a noOpus that is not true removes noOpus; a key the object leaves out is not touched.
    if (Test-PqHasKey $Settings 'reserve') {
        $reserveMap = $Settings.reserve
        $reservePairs = if ($reserveMap -is [Collections.IDictionary]) { @($reserveMap.Keys | ForEach-Object { [pscustomobject]@{ Name = [string]$_; Value = $reserveMap[$_] } }) }
        else { @($reserveMap.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Value = $_.Value } }) }
        foreach ($prop in $reservePairs) {
            $name = [string]$prop.Name
            $a = $byName[$name]
            if ($null -eq $a) { return @{ ok = $false; changed = $false; error = 'UnknownAgent'; message = "no agent record '$name' in the registry" } }
            if (Test-PqHasKey $prop.Value 'percent') {
                $p = Get-PqValue $prop.Value 'percent'
                $p = if ($p -is [string] -and $p.Trim() -match '^\d+$') { [int]$p.Trim() } else { $p }
                if ($null -eq $p -or ($p -is [int] -and $p -eq 0) -or ($p -is [long] -and $p -eq 0)) { if (Test-PqHasKey $a 'weeklyReservePercent') { $a.PSObject.Properties.Remove('weeklyReservePercent') } }
                else { $a | Add-Member -NotePropertyName weeklyReservePercent -NotePropertyValue $p -Force }
            }
            if (Test-PqHasKey $prop.Value 'noOpus') {
                $o = Get-PqValue $prop.Value 'noOpus'
                if ($null -eq $o -or $o -eq $false) { if (Test-PqHasKey $a 'noOpus') { $a.PSObject.Properties.Remove('noOpus') } }
                else { $a | Add-Member -NotePropertyName noOpus -NotePropertyValue $o -Force }
            }
        }
    }
    if (Test-PqHasKey $Settings 'raters') {
        $oldRaters = @(Get-PqValue $doc 'raters' @())
        $list = [Collections.Generic.List[object]]::new()
        foreach ($r in @($Settings.raters)) {
            if ($null -eq $r) { continue }
            $name = [string](Get-PqValue $r 'name' '')
            $o = [ordered]@{ name = $name; command = [string](Get-PqValue $r 'command' ''); model = [string](Get-PqValue $r 'model' '') }
            $t = Get-PqValue $r 'timeoutSeconds'
            if ($null -ne $t -and "$t" -ne '') { $o.timeoutSeconds = $(if ("$t" -match '^\d+$') { [int]"$t" } else { $t }) }
            $match = @($oldRaters | Where-Object { [string](Get-PqValue $_ 'name' '') -ceq $name }) | Select-Object -First 1
            if ($null -ne $match) { foreach ($p in $match.PSObject.Properties) { if ($p.Name -cnotin @('name', 'command', 'model', 'timeoutSeconds')) { $o[$p.Name] = $p.Value } } }
            $list.Add([pscustomobject]$o)
        }
        if ($list.Count -eq 0) { if (Test-PqHasKey $doc 'raters') { $doc.PSObject.Properties.Remove('raters') } }
        else { $doc | Add-Member -NotePropertyName raters -NotePropertyValue @($list) -Force }
    }
    if (Test-PqHasKey $Settings 'escalateBy') {
        $e = $Settings.escalateBy
        if ($null -eq $e) { if (Test-PqHasKey $doc 'escalateBy') { $doc.PSObject.Properties.Remove('escalateBy') } }
        else { $doc | Add-Member -NotePropertyName escalateBy -NotePropertyValue $(if ("$e" -match '^\d+$') { [int]"$e" } else { $e }) -Force }
    }
    if (Test-PqHasKey $Settings 'gradeScale') {
        $gs = $Settings.gradeScale
        if ($null -eq $gs) { if (Test-PqHasKey $doc 'gradeScale') { $doc.PSObject.Properties.Remove('gradeScale') } }
        else { $doc | Add-Member -NotePropertyName gradeScale -NotePropertyValue $(if ("$gs" -match '^\d+$') { [int]"$gs" } else { $gs }) -Force }
    }
    $check = Test-PqRegistry -Registry $doc
    if (-not $check.ok) {
        $first = @($check.errors)[0]
        return @{ ok = $false; changed = $false; error = $first.name; message = "the settings would make the registry invalid: $($first.where) - $($first.message)" }
    }
    $after = ConvertTo-Json -InputObject $doc -Depth 12 -Compress
    if ($after -ceq $before) { return @{ ok = $true; changed = $false; error = $null; message = $null } }
    $w = Write-PqRegistry -Registry $doc -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = 'cli'; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = $true; error = $null; message = $null }
}
