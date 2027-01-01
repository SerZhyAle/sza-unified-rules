# The portfolio registry, repos.json (TASK-FLOW rules 41, 42 and 60; S0015 R9, R60, R63).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. State: $script: variables
# named Pq*, in the script scope that loads this file - a script run in-process by a caller does not have them.
# Validation never throws: every problem is an entry @{ name; where; message } of an errors (or warnings) array,
# all of them, not the first. Only I/O throws, and the write path turns its own failures into named errors.
#
#   Read-PqRegistry [-Path <file>] [-ProfileReader <sb>]
#                                   @{ ok; registry; document; errors; warnings; hash; path }. registry is a copy
#                                   with the documented defaults applied; document is the file as parsed (what a
#                                   writer edits and writes back, unknown keys and key order kept). A missing file
#                                   is ok $false with RegistryMissing and creates nothing.
#   Test-PqRegistry -Registry <doc> [-ProfileReader <sb>]
#                                   @{ ok; errors; warnings } for a parsed document (defaults are not applied to it).
#   Write-PqRegistry -Registry <doc> [-Path] [-ExpectedHash <h>]
#                                   @{ ok; error; message; hash }: 2-space JSON, UTF-8 without BOM, LF, a final
#                                   newline, through a temp file in the same directory (<file>.tmp) and a rename.
#                                   With -ExpectedHash the target must still hash to it, else RegistryChangedOnDisk
#                                   and nothing is written. A temp that cannot be written is RegistryWriteFailed.
#   Get-PqRegistryHash [-Path]      lowercase hex SHA-256 of the file bytes, $null when the file is absent.
#   Get-PqEffectiveRepo -Registry -Key
#                                   one repository record with permissionMode inherited, maxWorkers default 1,
#                                   concurrent default false, enabled/hold default false, rank default 100.
#   Get-PqDeclaredLockDomains -RepoPath
#                                   the count of locks.domains entries the repository's .sza-profile.json declares
#                                   as written (never the merged default tree); 0 when absent; a malformed file
#                                   throws 'ProfileUnreadable: <path>'.
#   Get-PqRepoConcurrencyMode, Get-PqRepoWorkerLimit, Test-PqAgentHookEnforced
#                                   the effective concurrency policy of a record (TASK-FLOW 0.89 section 64): every
#                                   consumer asks these, none reads `concurrent` itself.
#   Test-PqConcurrentCapable -RepoPath [-ProfileReader]
#                                   the one place that decides R63: declared lock domains above 0.
#   Add-PqRepo -Path <dir> [-Key] [-Enable] [-PermissionMode <mode>] [-By cli|discovery|edit] [-Log] [-RegistryPath]
#                                   @{ ok; status (registered|already); key; error; message; hash }.
#   Set-PqRepoHold -Key -Hold <bool> [-By] [-Log] [-RegistryPath]
#                                   @{ ok; changed; error; message; hash }.
#   Set-PqRepoRank -Key -Rank <long> [-By] [-Log] [-RegistryPath]
#                                   one repository's rank. @{ ok; changed; error; message; hash }.
#   Set-PqRepoOrder -Keys <string[]> [-By] [-Log] [-RegistryPath]
#                                   the whole project order at once: the listed keys first, in that order, then every
#                                   other repository in its current rank-then-array order; ranks 10, 20, 30, .. are
#                                   written. @{ ok; changed; error; message; hash }.
#   Get-PqRepoOrder -Registry       the repositories in project order: rank ascending, equal ranks in array order
#                                   (rule 45); each @{ key; rank; index }.
#   Get-PqRepoKeyFor -Path          a key from the folder name; throws 'RepoKeyInvalid: ..' when none results.
#   Get-PqRepoPortfolioOverride -RepoPath
#                                   the `portfolio` object of the repository's .sza-profile.json as written (never the
#                                   merged default tree), or $null when the file, the key or a readable object is absent.
#   Resolve-PqConsoleSetting -Name <quietMinutes|stallMinutes|graceSeconds> [-Registry <doc>] [-RepoPath <dir>]
#                                   HARNESS-PROFILE rule 10, value by value: the repository's profile (portfolio.console,
#                                   quietMinutes and stallMinutes only), then the registry's console, then the built-in
#                                   default (5, 15, 30). A value that is not a positive number is skipped, never guessed.
#                                   A name that is not a console setting throws: a typo is not "not configured".
#   Resolve-PqAnalysisThreshold -Name <threshold> [-Registry <doc>] [-RepoPath <dir>]
#                                   the same order for analysis.thresholds: the profile, then the registry, then $null -
#                                   there is no built-in default, so a threshold nobody names is $null. An unknown name
#                                   is ignored, as the registry ignores it (rule 10); a value that is not a number is
#                                   skipped.
#   Get-PqCrossAuditConfig [-Registry <doc>]
#                                   the crossModelAudit block with TASK-FLOW 0.74 section 50 item A defaults applied
#                                   (enabled false, minGrade 50, auditCheckFreeImplemented true,
#                                   allowSameProviderStronger true, allowMetered false, maxBounces 2).

# paths.ps1 keeps no state, so its function says whether it is loaded. events.ps1 keeps $script: state in the script
# scope that loads it (CANONR-0442) and its functions only in the loading scope (CANONR-0574): require both.
. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Get-PqPath)) { . (Join-Path $PSScriptRoot 'paths.ps1') }
if (-not (Test-SzaFunction Get-PqNow) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'events.ps1') }
. (Join-Path $PSScriptRoot '..\..\..\lib\schema-carrier.ps1')

$script:PqPermissionModes = @('acceptEdits', 'auto', 'bypassPermissions', 'manual', 'dontAsk', 'plan')
$script:PqRoles = @('product', 'canon-home', 'portfolio', 'internal')
$script:PqConcurrencyModes = @('serial', 'log-only', 'domain')
$script:PqLevels = @('light', 'medium', 'hard')
$script:PqCostTiers = @('flat', 'subscription', 'metered')
$script:PqKeyPattern = '^[a-z][a-z0-9-]*$'
# The built-in console values (TASK-FLOW rule 41), the one copy: the registry's defaults and Resolve-PqConsoleSetting
# both read it. graceSeconds is the registry's alone - the profile may override only the two below it (rule 10).
$script:PqConsoleDefaults = [ordered]@{ quietMinutes = 5; stallMinutes = 15; graceSeconds = 30 }
$script:PqProfileConsoleNames = @('quietMinutes', 'stallMinutes')
# Cross-model audit defaults (TASK-FLOW 0.74 section 50 item A), the one copy: Get-PqRegistryWithDefaults and
# Get-PqCrossAuditConfig both read it.
$script:PqCrossAuditDefaults = [ordered]@{
    enabled = $false
    minGrade = 50
    auditCheckFreeImplemented = $true
    allowSameProviderStronger = $true
    allowMetered = $false
    maxBounces = 2
}
# Bounded between-passes worker recycle defaults (TASK-FLOW 0.95 section 70 item A), the one copy:
# Get-PqRegistryWithDefaults and Test-PqWorkerRecycleDue both read it. 0 disables either limit.
$script:PqWorkerRecycleDefaults = [ordered]@{
    maxAgeHours = 6
    maxMemoryMb = 1024
}

function Test-PqIntValue($Value) {
    return ($Value -is [int] -or $Value -is [long]) -and $Value -isnot [bool]
}

function Test-PqNumberValue($Value) {
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) -and $Value -isnot [bool]
}

function Test-PqKeyValue($Value) {
    if ($Value -isnot [string]) { return $false }
    if ($Value -cnotmatch $script:PqKeyPattern) { return $false }
    if ($Value.Length -gt 1 -and [char]::IsDigit($Value[1])) { return $false }
    return $true
}

function Test-PqHasKey($Object, [string]$Name) {
    if ($null -eq $Object) { return $false }
    if ($Object -is [Collections.IDictionary]) { return $Object.Contains($Name) }
    return $null -ne $Object.PSObject.Properties[$Name]
}

function Get-PqValue($Object, [string]$Name, $Default = $null) {
    # Test-PqHasKey written out: a rank asks this tens of thousands of times (CANONR-1187).
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object.$Name }
    }
    elseif ($null -ne $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function Test-PqObjectValue($Value) {
    return $null -ne $Value -and ($Value -is [Management.Automation.PSCustomObject] -or $Value -is [Collections.IDictionary])
}

function ConvertTo-PqPathKey([string]$Path) {
    $p = $Path.Replace('/', '\').TrimEnd('\')
    if ($p.Length -eq 2 -and $p[1] -eq ':') { $p += '\' }
    return $p.ToLowerInvariant()
}

function Test-PqAbsolutePath($Value) {
    return $Value -is [string] -and $Value.Length -gt 0 -and [IO.Path]::IsPathFullyQualified($Value)
}

function Get-PqFileHash([byte[]]$Bytes) {
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }

function Get-PqRegistryHash {
    param([string]$Path)
    if (-not $Path) { $Path = Get-PqPath -Kind registry }
    if (-not [IO.File]::Exists($Path)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    return (Get-SzaFileDoSha256 -Path $Path)
}

function New-PqProblem([string]$Name, [string]$Where, [string]$Message) {
    return [ordered]@{ name = $Name; where = $Where; message = $Message }
}

function Get-PqDeclaredLockDomains {
    param([Parameter(Mandatory)][string]$RepoPath)
    $file = Join-Path $RepoPath '.sza-profile.json'
    if (-not [IO.File]::Exists($file)) { return 0 } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    try { $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $file) -DateKind String }
    catch { throw "ProfileUnreadable: $file" }
    if (-not (Test-PqObjectValue $doc)) { throw "ProfileUnreadable: $file" }
    $locks = Get-PqValue $doc 'locks'
    if (-not (Test-PqObjectValue $locks)) { return 0 }
    $domains = Get-PqValue $locks 'domains'
    if ($null -eq $domains) { return 0 }
    return @($domains).Count
}

# R63: the one function that decides whether a repository may run several workers. Tightening the criterion
# (for example also requiring concurrency.maxSessions) is a change here and nowhere else.
function Test-PqConcurrentCapable {
    param([Parameter(Mandatory)][string]$RepoPath, [scriptblock]$ProfileReader)
    $count = if ($ProfileReader) { & $ProfileReader $RepoPath } else { Get-PqDeclaredLockDomains -RepoPath $RepoPath }
    return ([int]$count -gt 0)
}

# TASK-FLOW 0.89 section 64 item A / 0.92 section 67: how a repository runs several workers - the one place that reads
# `concurrent` and `concurrencyMode` together. serial: one worker; log-only: several, a domain conflict is only noted;
# domain: several, a domain conflict refuses the launch. `concurrent: true` without a mode stays log-only (CANONR-1155
# owner decision); repositories opt into `domain` explicitly via `concurrencyMode: 'domain'`.
function Get-PqRepoConcurrencyMode($Repo) {
    $mode = [string](Get-PqValue $Repo 'concurrencyMode' '')
    if ($mode -cin @('domain', 'serial')) { return $mode }
    if ((Get-PqValue $Repo 'concurrent' $false) -eq $true) { return 'log-only' }
    return 'serial'
}

# How many workers the repository takes at once: its maxWorkers, or 1 when it is serial.
function Get-PqRepoWorkerLimit($Repo) {
    if ((Get-PqRepoConcurrencyMode $Repo) -ceq 'serial') { return 1 }
    return [Math]::Max(1, [int](Get-PqValue $Repo 'maxWorkers' 1))
}

# Section 64 item B: whether the agent's runtime runs the PreToolUse guards that hold a pass inside its domains. Without
# the key: the Claude CLI and the Antigravity CLI (agy, the gemini agent) do, under whatever agent name they are run.
function Test-PqAgentHookEnforced($Agent) {
    if ($null -eq $Agent) { return $false }
    $v = Get-PqValue $Agent 'hookEnforced' $null
    if ($v -is [bool]) { return $v }
    if ([string](Get-PqValue $Agent 'name' '') -cin @('claude', 'gemini')) { return $true }
    $leaf = ([string](Get-PqValue $Agent 'command' '') -split '[\\/]')[-1] -replace '\.(exe|cmd|bat|ps1)$', ''
    return ($leaf -in @('claude', 'agy'))
}

function Test-PqRegistry {
    param([Parameter(Mandatory)][AllowNull()]$Registry, [scriptblock]$ProfileReader)
    $errors = [Collections.Generic.List[object]]::new()
    $warnings = [Collections.Generic.List[object]]::new()
    $add = { param($n, $w, $m) $errors.Add((New-PqProblem $n $w $m)) }
    if (-not (Test-PqObjectValue $Registry)) {
        & $add 'RegistryNotObject' '$' 'the registry is not a JSON object'
        return @{ ok = $false; errors = $errors.ToArray(); warnings = $warnings.ToArray() }
    }
    try { Assert-SzaSchemaCarrier $Registry 'schemaVersion' 'TASK-FLOW registry' }
    catch { & $add 'RegistryVersionUnsupported' 'schemaVersion' $_.Exception.Message }

    # TASK-FLOW 0.71 item C (CANONR-0565): the registry scale. Only 100 is valid; without it the old
    # ranges hold and the loader converts in memory (routes max*10+9 with 9 as 100, escalateBy*10).
    $grade100 = $false
    if (Test-PqHasKey $Registry 'gradeScale') {
        $gs = Get-PqValue $Registry 'gradeScale'
        if (-not (Test-PqIntValue $gs) -or [int]$gs -ne 100) { & $add 'GradeScaleInvalid' 'gradeScale' "gradeScale '$gs' is not 100" }
        else { $grade100 = $true }
    }
    $routeMax = if ($grade100) { 100 } else { 9 }
    $routeRange = if ($grade100) { '0-100' } else { '0-9' }
    $escalateMax = if ($grade100) { 100 } else { 9 }
    $escalateRange = if ($grade100) { '0-100' } else { '0-9' }

    if (Test-PqHasKey $Registry 'robotFiling') {
        $filing = $Registry.robotFiling
        if (-not (Test-PqObjectValue $filing)) {
            & $add 'RobotFilingInvalid' 'robotFiling' 'robotFiling must be an object'
        }
        else {
            foreach ($name in (New-PqRobotFilingDefault).PSObject.Properties.Name) {
                if ((Test-PqHasKey $filing $name) -and -not (Test-PqRobotFilingMember $name $filing.$name)) {
                    & $add 'RobotFilingInvalid' "robotFiling.$name" "Invalid robotFiling.$name. Use a finite threshold, a positive integer window and non-negative integer limits."
                }
            }
        }
    }

    $top = 5
    if (Test-PqHasKey $Registry 'maxWorkers') {
        $v = $Registry.maxWorkers
        if (-not (Test-PqIntValue $v) -or $v -lt 1 -or $v -gt 8) { & $add 'MaxWorkersRange' 'maxWorkers' "maxWorkers '$v' is not an integer from 1 to 8" }
        else { $top = [int]$v }
    }
    if (Test-PqHasKey $Registry 'permissionMode') {
        $v = $Registry.permissionMode
        if ($v -isnot [string] -or $v -cnotin $script:PqPermissionModes) { & $add 'PermissionModeInvalid' 'permissionMode' "permissionMode '$v' is not one of $($script:PqPermissionModes -join ' ')" }
    }
    if (Test-PqHasKey $Registry 'fill') {
        $v = $Registry.fill
        if ($v -isnot [string] -or $v -cnotin @('depth', 'breadth')) { & $add 'FillInvalid' 'fill' "fill '$v' is not depth or breadth" }
    }
    # TASK-FLOW 0.68 section 44 item A: the walk follows the registry rank (rank) or the queue file's rows (list).
    if (Test-PqHasKey $Registry 'queueOrder') {
        $v = $Registry.queueOrder
        if ($v -isnot [string] -or $v -cnotin @('rank', 'list')) { & $add 'QueueOrderInvalid' 'queueOrder' "queueOrder '$v' is not rank or list" }
    }
    if (Test-PqHasKey $Registry 'occupiedMinutes') {
        $v = $Registry.occupiedMinutes
        if (-not (Test-PqIntValue $v) -or $v -lt 1) { & $add 'OccupiedMinutesRange' 'occupiedMinutes' "occupiedMinutes '$v' is not an integer of at least 1" }
    }
    if (Test-PqHasKey $Registry 'yieldToOwner') {
        $v = $Registry.yieldToOwner
        if ($v -isnot [bool]) { & $add 'YieldToOwnerInvalid' 'yieldToOwner' "yieldToOwner '$v' is not true or false" }
    }
    if (Test-PqHasKey $Registry 'pollSeconds') {
        $v = $Registry.pollSeconds
        if (-not (Test-PqIntValue $v) -or $v -lt 1) { & $add 'PollSecondsRange' 'pollSeconds' "pollSeconds '$v' is not an integer of at least 1" }
    }
    # TASK-FLOW 0.74 section 50 item A: optional top-level crossModelAudit policy object.
    if (Test-PqHasKey $Registry 'crossModelAudit') {
        $cma = Get-PqValue $Registry 'crossModelAudit'
        if (-not (Test-PqObjectValue $cma)) {
            & $add 'CrossModelAuditInvalid' 'crossModelAudit' 'crossModelAudit is not an object'
        }
        else {
            foreach ($n in @('enabled', 'auditCheckFreeImplemented', 'allowSameProviderStronger', 'allowMetered')) {
                if (Test-PqHasKey $cma $n) {
                    $v = Get-PqValue $cma $n
                    if ($v -isnot [bool]) { & $add 'CrossModelAuditInvalid' "crossModelAudit.$n" "crossModelAudit.$n '$v' is not true or false" }
                }
            }
            if (Test-PqHasKey $cma 'minGrade') {
                $v = Get-PqValue $cma 'minGrade'
                if (-not (Test-PqIntValue $v) -or $v -lt 0 -or $v -gt 100) { & $add 'CrossModelAuditInvalid' 'crossModelAudit.minGrade' "crossModelAudit.minGrade '$v' is not an integer 0-100" }
            }
            if (Test-PqHasKey $cma 'maxBounces') {
                $v = Get-PqValue $cma 'maxBounces'
                if (-not (Test-PqIntValue $v) -or $v -lt 1 -or $v -gt 5) { & $add 'CrossModelAuditInvalid' 'crossModelAudit.maxBounces' "crossModelAudit.maxBounces '$v' is not an integer 1-5" }
            }
        }
    }
    # TASK-FLOW 0.95 section 70 item A: optional top-level workerRecycle policy object.
    if (Test-PqHasKey $Registry 'workerRecycle') {
        $wr = Get-PqValue $Registry 'workerRecycle'
        if (-not (Test-PqObjectValue $wr)) {
            & $add 'WorkerRecycleInvalid' 'workerRecycle' 'workerRecycle is not an object'
        }
        else {
            foreach ($n in @('maxAgeHours', 'maxMemoryMb')) {
                if (Test-PqHasKey $wr $n) {
                    $v = Get-PqValue $wr $n
                    if (-not (Test-PqNumberValue $v) -or -not [double]::IsFinite([double]$v) -or $v -lt 0) {
                        & $add 'WorkerRecycleInvalid' "workerRecycle.$n" "workerRecycle.$n '$v' is not a non-negative number"
                    }
                }
            }
        }
    }
    if (Test-PqHasKey $Registry 'resources') {
        $res = $Registry.resources
        if (-not (Test-PqObjectValue $res)) { & $add 'ResourceCapInvalid' 'resources' 'resources is not an object' }
        else {
            foreach ($n in @('build', 'emulator')) {
                if (Test-PqHasKey $res $n) {
                    $v = $res.$n
                    if (-not (Test-PqIntValue $v) -or $v -lt 1) { & $add 'ResourceCapInvalid' "resources.$n" "resources.$n '$v' is not a positive integer" }
                }
            }
            if (Test-PqHasKey $res 'minFreeMemoryMb') {
                $v = $res.minFreeMemoryMb
                if (-not (Test-PqIntValue $v) -or $v -lt 0) { & $add 'ResourceCapInvalid' 'resources.minFreeMemoryMb' "resources.minFreeMemoryMb '$v' is not a non-negative integer" }
            }
            if (Test-PqHasKey $res 'device') { & $add 'ResourceDeviceNotAllowed' 'resources.device' 'hardware is not a shared token: resources.device is refused' }
        }
    }
    if (Test-PqHasKey $Registry 'timing') {
        $t = $Registry.timing
        if (-not (Test-PqObjectValue $t)) { & $add 'TimingValueInvalid' 'timing' 'timing is not an object' }
        else {
            foreach ($p in $t.PSObject.Properties) {
                if (-not (Test-PqNumberValue $p.Value) -or $p.Value -le 0) { & $add 'TimingValueInvalid' "timing.$($p.Name)" "timing.$($p.Name) '$($p.Value)' is not a positive number" }
            }
        }
    }
    $analysis = Get-PqValue $Registry 'analysis'
    if ((Test-PqObjectValue $analysis) -and (Test-PqHasKey $analysis 'thresholds')) {
        $th = $analysis.thresholds
        if (-not (Test-PqObjectValue $th)) { & $add 'ThresholdValueInvalid' 'analysis.thresholds' 'analysis.thresholds is not an object' }
        else {
            foreach ($p in $th.PSObject.Properties) {
                if (-not (Test-PqNumberValue $p.Value)) { & $add 'ThresholdValueInvalid' "analysis.thresholds.$($p.Name)" "analysis.thresholds.$($p.Name) '$($p.Value)' is not a number" }
            }
        }
    }
    if (Test-PqHasKey $Registry 'discoveryRoots') {
        $i = 0
        foreach ($r in @($Registry.discoveryRoots)) {
            if (-not (Test-PqAbsolutePath $r)) { & $add 'DiscoveryRootNotAbsolute' "discoveryRoots[$i]" "discovery root '$r' is not an absolute path" }
            $i++
        }
    }

    # Agents (rule 42).
    $agentNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $hasAgents = Test-PqHasKey $Registry 'agents'
    if ($hasAgents) {
        $i = 0
        foreach ($a in @($Registry.agents)) {
            $w = "agents[$i]"
            $i++
            if (-not (Test-PqObjectValue $a)) { & $add 'AgentNameInvalid' $w 'an agent record is not an object'; continue }
            $name = Get-PqValue $a 'name'
            if (-not (Test-PqKeyValue $name)) { & $add 'AgentNameInvalid' "$w.name" "agent name '$name' does not match the key pattern of rule 41" }
            elseif (-not $agentNames.Add($name)) { & $add 'AgentNameDuplicate' "$w.name" "agent name '$name' is used twice" }
            $cmd = Get-PqValue $a 'command'
            if ($cmd -isnot [string] -or [string]::IsNullOrWhiteSpace($cmd)) { & $add 'AgentCommandMissing' "$w.command" "agent '$name' has no command" }
            $hasMap = Test-PqHasKey $a 'modelByComplexity'
            if ($name -ceq 'claude') {
                $map = Get-PqValue $a 'modelByComplexity'
                $complete = (Test-PqObjectValue $map)
                if ($complete) { foreach ($l in $script:PqLevels) { if ([string]::IsNullOrWhiteSpace([string](Get-PqValue $map $l))) { $complete = $false } } }
                if (-not $complete) { & $add 'AgentModelMapMissing' "$w.modelByComplexity" "agent 'claude' needs modelByComplexity with light, medium and hard" }
            }
            else {
                if ($hasMap) { & $add 'AgentModelMapNotAllowed' "$w.modelByComplexity" "agent '$name' is not claude and must not carry modelByComplexity" }
                foreach ($n in @('model', 'effort')) {
                    $v = Get-PqValue $a $n
                    if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { & $add 'AgentModelMissing' "$w.$n" "agent '$name' needs a fixed $n" }
                }
            }
            if (Test-PqHasKey $a 'promptForm') {
                $v = $a.promptForm
                if ($v -isnot [string] -or $v -cnotin @('slash', 'file')) { & $add 'AgentPromptFormInvalid' "$w.promptForm" "promptForm '$v' is not slash or file" }
            }
            if (Test-PqHasKey $a 'levels') {
                foreach ($l in @($a.levels)) {
                    if ($l -isnot [string] -or $l -cnotin $script:PqLevels) { & $add 'AgentLevelsInvalid' "$w.levels" "level '$l' is not light, medium or hard" }
                }
            }
            if (Test-PqHasKey $a 'maxParallel') {
                $v = $a.maxParallel
                if (-not (Test-PqIntValue $v) -or $v -lt 1) { & $add 'AgentMaxParallelRange' "$w.maxParallel" "maxParallel '$v' is not an integer of at least 1" }
            }
            if (Test-PqHasKey $a 'limitDetector') {
                $d = $a.limitDetector
                if (-not (Test-PqObjectValue $d)) { & $add 'LimitDetectorInvalid' "$w.limitDetector" 'limitDetector is not an object' }
                else {
                    $kind = Get-PqValue $d 'kind'
                    if ($kind -isnot [string] -or $kind -cnotin @('transcript', 'log', 'exitText')) { & $add 'LimitDetectorInvalid' "$w.limitDetector.kind" "limitDetector.kind '$kind' is not transcript, log or exitText" }
                    if (Test-PqHasKey $d 'status') {
                        $st = $d.status
                        if ($st -isnot [string] -or $st -cnotin @('proven', 'unproven')) { & $add 'LimitDetectorInvalid' "$w.limitDetector.status" "limitDetector.status '$st' is not proven or unproven" }
                    }
                    if (Test-PqHasKey $d 'pattern') {
                        $p = $d.pattern
                        $valid = ($p -is [string]) -and -not [string]::IsNullOrWhiteSpace($p)
                        if ($valid) { try { $null = [regex]::new($p) } catch { $valid = $false } }
                        if (-not $valid) { & $add 'LimitDetectorInvalid' "$w.limitDetector.pattern" 'limitDetector.pattern is not a valid regular expression' }
                    }
                    elseif ($kind -cin @('log', 'exitText')) { & $add 'LimitDetectorInvalid' "$w.limitDetector.pattern" "limitDetector.kind '$kind' needs a pattern" }
                }
            }
            if (Test-PqHasKey $a 'halt') {
                $v = $a.halt
                if ($v -isnot [string] -or $v -cnotin @('ctrlBreak', 'closeMain', 'sessionInterrupt', 'none')) { & $add 'AgentHaltInvalid' "$w.halt" "halt '$v' is not ctrlBreak, closeMain, sessionInterrupt or none" }
            }
            # TASK-FLOW 0.97 section 72 item A / 0.98 section 73 item A: optional sessionHost object for FileDO managed session host.
            if (Test-PqHasKey $a 'sessionHost') {
                $sh = $a.sessionHost
                if (-not (Test-PqObjectValue $sh)) {
                    & $add 'AgentSessionHostInvalid' "$w.sessionHost" 'sessionHost must be an object'
                }
                else {
                    $enabledIsFalse = $false
                    if (-not (Test-PqHasKey $sh 'enabled') -or $sh.enabled -isnot [bool]) {
                        & $add 'AgentSessionHostInvalid' "$w.sessionHost.enabled" 'sessionHost.enabled is required and must be a boolean'
                    }
                    else {
                        $enabledIsFalse = ($sh.enabled -eq $false)
                    }
                    $hasValidReason = $false
                    if (Test-PqHasKey $sh 'reason') {
                        $rsn = Get-PqValue $sh 'reason'
                        if ($rsn -isnot [string] -or [string]::IsNullOrWhiteSpace($rsn)) {
                            & $add 'AgentSessionHostInvalid' "$w.sessionHost.reason" 'sessionHost.reason must be a non-empty string'
                        }
                        else {
                            $hasValidReason = $true
                        }
                    }
                    if (Test-PqHasKey $sh 'profile') {
                        $prof = Get-PqValue $sh 'profile'
                        if ($prof -isnot [string] -or [string]::IsNullOrWhiteSpace($prof)) {
                            & $add 'AgentSessionHostInvalid' "$w.sessionHost.profile" 'sessionHost.profile must be a non-empty string'
                        }
                    }
                    elseif (-not ($enabledIsFalse -and $hasValidReason)) {
                        & $add 'AgentSessionHostInvalid' "$w.sessionHost.profile" 'sessionHost.profile is required and must be a non-empty string unless enabled is false and reason is set'
                    }
                    if (Test-PqHasKey $sh 'graceSeconds') {
                        $gs = $sh.graceSeconds
                        if (-not (Test-PqIntValue $gs) -or $gs -lt 5 -or $gs -gt 300) {
                            & $add 'AgentSessionHostInvalid' "$w.sessionHost.graceSeconds" "sessionHost.graceSeconds '$gs' is not an integer 5-300"
                        }
                    }
                    if (Test-PqHasKey $sh 'filedoPath') {
                        $fp = $sh.filedoPath
                        if ($fp -isnot [string] -or [string]::IsNullOrWhiteSpace($fp)) {
                            & $add 'AgentSessionHostInvalid' "$w.sessionHost.filedoPath" 'sessionHost.filedoPath must be a non-empty string'
                        }
                    }
                }
            }
            if (Test-PqHasKey $a 'limitPollMinutes') {
                $v = $a.limitPollMinutes
                if (-not (Test-PqIntValue $v) -or $v -lt 1) { & $add 'AgentLimitPollRange' "$w.limitPollMinutes" "limitPollMinutes '$v' is not an integer of at least 1" }
            }
            # TASK-FLOW 0.57 item A (CANONR-0362): how the owner pays for the agent, and whether it takes a ticket that a
            # busy agent before it in agentOrder would take.
            if (Test-PqHasKey $a 'costTier') {
                $v = $a.costTier
                if ($v -isnot [string] -or $v -cnotin $script:PqCostTiers) { & $add 'AgentCostTierInvalid' "$w.costTier" "costTier '$v' is not one of $($script:PqCostTiers -join ' ')" }
            }
            if (Test-PqHasKey $a 'spilloverFromMaxParallel') {
                $v = $a.spilloverFromMaxParallel
                if ($v -isnot [bool]) { & $add 'AgentSpilloverInvalid' "$w.spilloverFromMaxParallel" "spilloverFromMaxParallel '$v' is not true or false" }
            }
            # TASK-FLOW 0.89 section 64 item B: whether the runtime enforces a pass's domains by hooks.
            if (Test-PqHasKey $a 'hookEnforced') {
                $v = $a.hookEnforced
                if ($v -isnot [bool]) { & $add 'AgentHookEnforcedInvalid' "$w.hookEnforced" "hookEnforced '$v' is not true or false" }
            }
            # TASK-FLOW 0.70 items A to C (CANONR-0535): the share of the weekly limit kept for the owner, and no opus.
            if (Test-PqHasKey $a 'weeklyReservePercent') {
                $v = $a.weeklyReservePercent
                if (-not (Test-PqIntValue $v) -or $v -lt 0 -or $v -gt 95) { & $add 'AgentWeeklyReserveInvalid' "$w.weeklyReservePercent" "weeklyReservePercent '$v' is not an integer 0-95" }
            }
            if (Test-PqHasKey $a 'noOpus') {
                $v = $a.noOpus
                if ($v -isnot [bool]) { & $add 'AgentNoOpusInvalid' "$w.noOpus" "noOpus '$v' is not true or false" }
            }
            # TASK-FLOW 0.32 item B (S0139), 0.71 item C (CANONR-0565): rows { max, model?, effort? },
            # max 0-100 with gradeScale 100 else 0-9, strictly rising; the last max is the ceiling.
            if (Test-PqHasKey $a 'routes') {
                $rows = $a.routes
                if ($rows -isnot [array] -or @($rows).Count -eq 0) { & $add 'AgentRoutesInvalid' "$w.routes" 'routes is not a non-empty array' }
                else {
                    $prev = -1
                    $j = 0
                    foreach ($row in @($rows)) {
                        $rw = "$w.routes[$j]"
                        $j++
                        if (-not (Test-PqObjectValue $row)) { & $add 'AgentRoutesInvalid' $rw 'a route is not an object'; continue }
                        $max = Get-PqValue $row 'max'
                        if (-not (Test-PqIntValue $max) -or $max -lt 0 -or $max -gt $routeMax) { & $add 'AgentRoutesInvalid' "$rw.max" "max '$max' is not an integer $routeRange" }
                        elseif ($max -le $prev) { & $add 'AgentRoutesInvalid' "$rw.max" "max '$max' does not rise above the row before ($prev)" }
                        else { $prev = [int]$max }
                        foreach ($n in @('model', 'effort')) {
                            if (Test-PqHasKey $row $n) {
                                $v = $row.$n
                                if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { & $add 'AgentRoutesInvalid' "$rw.$n" "$n is not a non-empty string" }
                            }
                        }
                        # S0140: the parallel axis of a route row; the one value is ultracode (a Claude Code workflow).
                        if (Test-PqHasKey $row 'parallel') {
                            $v = $row.parallel
                            if ($v -isnot [string] -or $v -cne 'ultracode') { & $add 'AgentRoutesInvalid' "$rw.parallel" "parallel '$v' is not ultracode" }
                            elseif ([string](Get-PqValue $a 'name' '') -cne 'claude') { & $add 'AgentRoutesInvalid' "$rw.parallel" 'parallel is read for the claude agent only' }
                        }
                    }
                }
            }
        }
    }
    else { $null = $agentNames.Add('claude') }
    if (Test-PqHasKey $Registry 'agentOrder') {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($n in @($Registry.agentOrder)) {
            if (-not $agentNames.Contains([string]$n)) { & $add 'AgentOrderUnknownAgent' 'agentOrder' "agentOrder names '$n', which is not an agent record" }
            if (-not $seen.Add([string]$n)) { & $add 'AgentOrderDuplicate' 'agentOrder' "agentOrder names '$n' twice" }
        }
    }

    # TASK-FLOW 0.32 items D and E (S0139): the raters of rule 71, and the escalation step.
    if (Test-PqHasKey $Registry 'raters') {
        $rs = $Registry.raters
        if ($rs -isnot [array]) { & $add 'RatersInvalid' 'raters' 'raters is not an array' }
        else {
            $rNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $j = 0
            foreach ($rt in @($rs)) {
                $rw = "raters[$j]"
                $j++
                if (-not (Test-PqObjectValue $rt)) { & $add 'RatersInvalid' $rw 'a rater record is not an object'; continue }
                $rn = Get-PqValue $rt 'name'
                if (-not (Test-PqKeyValue $rn)) { & $add 'RatersInvalid' "$rw.name" "rater name '$rn' does not match the key pattern of rule 41" }
                elseif (-not $rNames.Add($rn)) { & $add 'RatersInvalid' "$rw.name" "rater name '$rn' is used twice" }
                foreach ($n in @('command', 'model')) {
                    $v = Get-PqValue $rt $n
                    if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v)) { & $add 'RatersInvalid' "$rw.$n" "rater '$rn' needs a $n" }
                }
                if (Test-PqHasKey $rt 'argsTemplate') {
                    $at = $rt.argsTemplate
                    if ($at -isnot [array] -or @($at | Where-Object { $_ -isnot [string] }).Count -gt 0) { & $add 'RatersInvalid' "$rw.argsTemplate" 'argsTemplate is not an array of strings' }
                }
                if (Test-PqHasKey $rt 'timeoutSeconds') {
                    $v = $rt.timeoutSeconds
                    if (-not (Test-PqIntValue $v) -or $v -lt 10 -or $v -gt 600) { & $add 'RatersInvalid' "$rw.timeoutSeconds" "timeoutSeconds '$v' is not an integer 10-600" }
                }
            }
        }
    }
    # CANONR-1261: how many of the next ungraded tickets are rated in the background; 0 turns it off.
    if (Test-PqHasKey $Registry 'rateAhead') {
        $v = $Registry.rateAhead
        if (-not (Test-PqIntValue $v) -or $v -lt 0 -or $v -gt 20) { & $add 'RateAheadInvalid' 'rateAhead' "rateAhead '$v' is not an integer 0-20" }
    }
    if (Test-PqHasKey $Registry 'escalateBy') {
        $v = $Registry.escalateBy
        if (-not (Test-PqIntValue $v) -or $v -lt 0 -or $v -gt $escalateMax) { & $add 'EscalateByRange' 'escalateBy' "escalateBy '$v' is not an integer $escalateRange" }
    }

    # Repositories (rules 41 and 60).
    if (-not (Test-PqHasKey $Registry 'repos') -or $Registry.repos -isnot [array]) {
        & $add 'ReposMissing' 'repos' 'the registry has no repos array'
    }
    else {
        $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if ($null -eq $ProfileReader -and (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) {
            $concProfiles = @(foreach ($rr in @($Registry.repos)) {
                    if (-not (Test-PqObjectValue $rr)) { continue }
                    $isConc = ((Get-PqValue $rr 'concurrent') -eq $true) -or ([string](Get-PqValue $rr 'concurrencyMode' '') -ceq 'domain') -or ([int](Get-PqValue $rr 'maxWorkers' 1) -gt 1)
                    $rp = Get-PqValue $rr 'path'
                    if ($isConc -and (Test-PqAbsolutePath $rp)) { Join-Path ([string]$rp) '.sza-profile.json' }
                })
            if ($concProfiles.Count -ge 2) { Add-SzaFileDoTextCache -Path ([string[]]$concProfiles) }
        }
        $i = 0
        $prefixes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($r in @($Registry.repos)) {
            $w = "repos[$i]"
            $i++
            if (-not (Test-PqObjectValue $r)) { & $add 'RepoFieldType' $w 'a repository record is not an object'; continue }
            $key = Get-PqValue $r 'key'
            if (-not (Test-PqKeyValue $key)) { & $add 'RepoKeyInvalid' "$w.key" "key '$key' does not match ^[a-z][a-z0-9-]*`$ with a non-digit second character" }
            elseif (-not $keys.Add($key)) { & $add 'RepoKeyDuplicate' "$w.key" "key '$key' is used twice" }
            $where = if (Test-PqKeyValue $key) { "repos[$key]" } else { $w }
            $path = Get-PqValue $r 'path'
            $pathOk = Test-PqAbsolutePath $path
            if (-not $pathOk) { & $add 'RepoPathNotAbsolute' "$where.path" "path '$path' is not an absolute path" }
            elseif (-not $paths.Add((ConvertTo-PqPathKey $path))) { & $add 'RepoPathDuplicate' "$where.path" "path '$path' is registered twice" }
            if (-not (Test-PqHasKey $r 'enabled') -or $r.enabled -isnot [bool]) { & $add 'RepoFieldType' "$where.enabled" 'enabled is required and must be a boolean' }
            foreach ($n in @('hold', 'concurrent')) {
                if ((Test-PqHasKey $r $n) -and $r.$n -isnot [bool]) { & $add 'RepoFieldType' "$where.$n" "$n must be a boolean" }
            }
            # TASK-FLOW 0.104 section 79: the two keys of a ticket project of one row.
            if (Test-PqHasKey $r 'prefix') {
                if ($r.prefix -isnot [string] -or $r.prefix -cnotmatch '^[A-Z][A-Z0-9]{5}$') { & $add 'RepoFieldType' "$where.prefix" 'prefix must be six characters A-Z, 0-9, a letter first' }
                elseif (-not $prefixes.Add($r.prefix)) { & $add 'RepoPrefixDuplicate' "$where.prefix" "prefix '$($r.prefix)' is used twice" }
            }
            if ((Test-PqHasKey $r 'scheme') -and ($r.scheme -isnot [string] -or $r.scheme -cnotmatch '^[a-z][a-z0-9-]*$')) { & $add 'RepoFieldType' "$where.scheme" 'scheme must be a scheme id' }
            if ((Test-PqHasKey $r 'rank') -and -not (Test-PqIntValue $r.rank)) { & $add 'RepoFieldType' "$where.rank" 'rank must be an integer' }
            if ((Test-PqHasKey $r 'permissionMode') -and ($r.permissionMode -isnot [string] -or $r.permissionMode -cnotin $script:PqPermissionModes)) {
                & $add 'PermissionModeInvalid' "$where.permissionMode" "permissionMode '$($r.permissionMode)' is not one of $($script:PqPermissionModes -join ' ')"
            }
            $mw = 1
            if (Test-PqHasKey $r 'maxWorkers') {
                if (-not (Test-PqIntValue $r.maxWorkers)) { & $add 'RepoFieldType' "$where.maxWorkers" 'maxWorkers must be an integer'; $mw = $null }
                elseif ($r.maxWorkers -lt 1 -or $r.maxWorkers -gt $top) { & $add 'RepoMaxWorkersRange' "$where.maxWorkers" "maxWorkers $($r.maxWorkers) is not from 1 to the top-level $top"; $mw = $null }
                else { $mw = [int]$r.maxWorkers }
            }
            $concurrent = (Get-PqValue $r 'concurrent') -eq $true
            # TASK-FLOW 0.89 section 64 item A: domain mode allows several workers without `concurrent`.
            if (Test-PqHasKey $r 'concurrencyMode') {
                $v = $r.concurrencyMode
                if ($v -isnot [string] -or $v -cnotin $script:PqConcurrencyModes) { & $add 'ConcurrencyModeInvalid' "$where.concurrencyMode" "concurrencyMode '$v' is not one of $($script:PqConcurrencyModes -join ' ')" }
                elseif ($v -ceq 'domain') { $concurrent = $true }
            }
            if ($null -ne $mw -and $mw -gt 1 -and -not $concurrent) {
                & $add 'MaxWorkersRequiresConcurrent' "$where.maxWorkers" "maxWorkers $mw needs concurrent true (rule 60) or concurrencyMode domain (section 64)"
            }
            elseif (($concurrent -or ($null -ne $mw -and $mw -gt 1)) -and $pathOk) {
                try {
                    if (-not (Test-PqConcurrentCapable -RepoPath $path -ProfileReader $ProfileReader)) {
                        & $add 'ConcurrentWithoutLockDomains' "$where.concurrent" "the profile of $path declares no locks.domains, so concurrent is refused (rule 60)"
                    }
                }
                catch { & $add 'ConcurrentProfileUnreadable' "$where.concurrent" "the profile of $path cannot be read: $($_.Exception.Message)" }
            }
            if (Test-PqHasKey $r 'role') {
                if ($r.role -isnot [string] -or $r.role -cnotin $script:PqRoles) {
                    $warnings.Add((New-PqProblem 'RoleUnknown' "$where.role" "role '$($r.role)' is unknown and reads as product"))
                }
            }
        }
    }
    return @{ ok = ($errors.Count -eq 0); errors = $errors.ToArray(); warnings = $warnings.ToArray() }
}

# HARNESS-PROFILE rule 10. The profile is read as written, with ConvertFrom-Json and never through _profile.ps1 (that
# script holds one project per process); the declared names live in the shipped default tree, `portfolio`, and
# $script:PqProfileConsoleNames repeats the two a repository may override. An unreadable profile is an absence here:
# the dispatcher must not stop because one repository's file does not parse - pq doctor names that file.
function Get-PqRepoPortfolioOverride {
    param([Parameter(Mandatory)][string]$RepoPath)
    $file = Join-Path $RepoPath '.sza-profile.json'
    if (-not [IO.File]::Exists($file)) { return $null } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
    try { $doc = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $file) -DateKind String } catch { return $null }
    if (-not (Test-PqObjectValue $doc)) { return $null }
    $portfolio = Get-PqValue $doc 'portfolio'
    if (Test-PqObjectValue $portfolio) { return $portfolio }
    return $null
}

function Resolve-PqConsoleSetting {
    param([Parameter(Mandatory)][string]$Name, $Registry = $null, [string]$RepoPath = '')
    if (-not $script:PqConsoleDefaults.Contains($Name)) {
        throw "Resolve-PqConsoleSetting: '$Name' is not a console setting (known: $($script:PqConsoleDefaults.Keys -join ', '))"
    }
    $positive = { param($v) (Test-PqNumberValue $v) -and $v -gt 0 }
    if ($RepoPath -and ($script:PqProfileConsoleNames -contains $Name)) {
        $fromProfile = Get-PqValue (Get-PqValue (Get-PqRepoPortfolioOverride -RepoPath $RepoPath) 'console') $Name
        if (& $positive $fromProfile) { return $fromProfile }
    }
    $fromRegistry = Get-PqValue (Get-PqValue $Registry 'console') $Name
    if (& $positive $fromRegistry) { return $fromRegistry }
    return $script:PqConsoleDefaults[$Name]
}

function Resolve-PqAnalysisThreshold {
    param([Parameter(Mandatory)][string]$Name, $Registry = $null, [string]$RepoPath = '')
    if ($RepoPath) {
        $override = Get-PqRepoPortfolioOverride -RepoPath $RepoPath
        $fromProfile = Get-PqValue (Get-PqValue (Get-PqValue $override 'analysis') 'thresholds') $Name
        if (Test-PqNumberValue $fromProfile) { return $fromProfile }
    }
    $fromRegistry = Get-PqValue (Get-PqValue (Get-PqValue $Registry 'analysis') 'thresholds') $Name
    if (Test-PqNumberValue $fromRegistry) { return $fromRegistry }
    return $null
}

function New-PqRobotFilingDefault {
    [pscustomobject][ordered]@{
        windowDays = 3
        growthThresholdPerDay = 0
        growingMaxPerPass = 0
        shrinkingMaxPerPass = 2
        growingDailyCap = 0
        shrinkingDailyCap = 10
        maxSplitChildrenPerPass = 6
    }
}

function Test-PqRobotFilingMember($Name, $Value) {
    if ($Name -eq 'growthThresholdPerDay') {
        return (Test-PqNumberValue $Value) -and [double]::IsFinite($Value)
    }
    if ($Name -eq 'windowDays') { return (Test-PqIntValue $Value) -and $Value -ge 1 }
    return (Test-PqIntValue $Value) -and $Value -ge 0
}

function Get-PqRobotFilingConfig($Registry = $null) {
    $config = New-PqRobotFilingDefault
    if ((Test-PqHasKey $Registry 'robotFiling') -and (Test-PqObjectValue $Registry.robotFiling)) {
        $raw = $Registry.robotFiling
        foreach ($name in $config.PSObject.Properties.Name) {
            if ((Test-PqHasKey $raw $name) -and (Test-PqRobotFilingMember $name $raw.$name)) {
                $config.$name = $raw.$name
            }
        }
    }
    return $config
}

function Get-PqCrossAuditConfig {
    param($Registry = $null)
    $cfg = [ordered]@{}
    foreach ($name in $script:PqCrossAuditDefaults.Keys) { $cfg[$name] = $script:PqCrossAuditDefaults[$name] }
    $raw = Get-PqValue $Registry 'crossModelAudit'
    if (Test-PqObjectValue $raw) {
        foreach ($n in @('enabled', 'auditCheckFreeImplemented', 'allowSameProviderStronger', 'allowMetered')) {
            if (Test-PqHasKey $raw $n) {
                $v = Get-PqValue $raw $n
                if ($v -is [bool]) { $cfg[$n] = $v }
            }
        }
        if (Test-PqHasKey $raw 'minGrade') {
            $v = Get-PqValue $raw 'minGrade'
            if ((Test-PqIntValue $v) -and [int]$v -ge 0 -and [int]$v -le 100) { $cfg['minGrade'] = [int]$v }
        }
        if (Test-PqHasKey $raw 'maxBounces') {
            $v = Get-PqValue $raw 'maxBounces'
            if ((Test-PqIntValue $v) -and [int]$v -ge 1 -and [int]$v -le 5) { $cfg['maxBounces'] = [int]$v }
        }
    }
    return [pscustomobject]$cfg
}

function Copy-PqJson($Value) {
    return (ConvertFrom-Json -InputObject (ConvertTo-Json -InputObject $Value -Depth 64) -DateKind String)
}

function Add-PqDefault($Object, [string]$Name, $Value) {
    if (-not (Test-PqHasKey $Object $Name)) { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

# A fresh object of the built-in console values: the registry takes its own copy, so changing one never changes the next.
function New-PqConsoleDefault {
    $console = [ordered]@{}
    foreach ($name in $script:PqConsoleDefaults.Keys) { $console[$name] = $script:PqConsoleDefaults[$name] }
    return [pscustomobject]$console
}

# A fresh object of the built-in crossModelAudit values (TASK-FLOW 0.74 section 50 item A).
function New-PqCrossAuditDefault {
    $cfg = [ordered]@{}
    foreach ($name in $script:PqCrossAuditDefaults.Keys) { $cfg[$name] = $script:PqCrossAuditDefaults[$name] }
    return [pscustomobject]$cfg
}

# A fresh object of the built-in workerRecycle values (TASK-FLOW 0.95 section 70 item A).
function New-PqWorkerRecycleDefault {
    $cfg = [ordered]@{}
    foreach ($name in $script:PqWorkerRecycleDefaults.Keys) { $cfg[$name] = $script:PqWorkerRecycleDefaults[$name] }
    return [pscustomobject]$cfg
}

# TASK-FLOW 0.71 item C: the values of a registry without gradeScale, moved to the 0-100 scale in place (routes
# max*10+9 with 9 as 100, escalateBy*10). The key gradeScale itself is the caller's: the loader converts a copy, a
# writer that sets gradeScale converts the document first (CANONR-0568).
function Convert-PqRegistryToGrade100($Registry) {
    foreach ($a in @(Get-PqValue $Registry 'agents' @())) {
        if (-not (Test-PqObjectValue $a)) { continue }
        if (-not (Test-PqHasKey $a 'routes')) { continue }
        foreach ($row in @($a.routes)) {
            if (-not (Test-PqObjectValue $row)) { continue }
            if (-not (Test-PqHasKey $row 'max')) { continue }
            $m = Get-PqValue $row 'max'
            if ((Test-PqIntValue $m) -and $m -ge 0 -and $m -le 9) {
                $nm = if ([int]$m -eq 9) { 100 } else { [int]$m * 10 + 9 }
                $row | Add-Member -NotePropertyName max -NotePropertyValue $nm -Force
            }
        }
    }
    if (Test-PqHasKey $Registry 'escalateBy') {
        $e = Get-PqValue $Registry 'escalateBy'
        if ((Test-PqIntValue $e) -and $e -ge 0 -and $e -le 9) {
            $Registry | Add-Member -NotePropertyName escalateBy -NotePropertyValue ([int]$e * 10) -Force
        }
    }
}

# The registry with the defaults of rules 41 and 42 applied, as a copy; the document itself is never changed.
function Get-PqRegistryWithDefaults($Document, [string]$RawJson = '') {
    $r = if ($RawJson) { ConvertFrom-Json -InputObject $RawJson -DateKind String -NoEnumerate } else { Copy-PqJson $Document }
    Add-PqDefault $r 'schemaVersion' '1.0'
    Add-PqDefault $r 'maxWorkers' 8
    Add-PqDefault $r 'autoEnable' $true
    Add-PqDefault $r 'pollSeconds' 60
    Add-PqDefault $r 'robotDraftCap' 20
    $r | Add-Member -NotePropertyName robotFiling -NotePropertyValue (Get-PqRobotFilingConfig $r) -Force
    Add-PqDefault $r 'fill' 'depth'
    Add-PqDefault $r 'queueOrder' 'rank'
    Add-PqDefault $r 'occupiedMinutes' 10
    if (-not (Test-PqHasKey $r 'resources')) { Add-PqDefault $r 'resources' ([pscustomobject][ordered]@{ build = 3; emulator = 1; minFreeMemoryMb = 0 }) }
    else {
        Add-PqDefault $r.resources 'build' 3
        Add-PqDefault $r.resources 'emulator' 1
        Add-PqDefault $r.resources 'minFreeMemoryMb' 0
    }
    if (-not (Test-PqHasKey $r 'console')) { Add-PqDefault $r 'console' (New-PqConsoleDefault) }
    if (-not (Test-PqHasKey $r 'crossModelAudit')) { Add-PqDefault $r 'crossModelAudit' (New-PqCrossAuditDefault) }
    elseif (Test-PqObjectValue $r.crossModelAudit) {
        foreach ($name in $script:PqCrossAuditDefaults.Keys) { Add-PqDefault $r.crossModelAudit $name $script:PqCrossAuditDefaults[$name] }
    }
    if (-not (Test-PqHasKey $r 'workerRecycle')) { Add-PqDefault $r 'workerRecycle' (New-PqWorkerRecycleDefault) }
    elseif (Test-PqObjectValue $r.workerRecycle) {
        foreach ($name in $script:PqWorkerRecycleDefaults.Keys) { Add-PqDefault $r.workerRecycle $name $script:PqWorkerRecycleDefaults[$name] }
    }
    if (-not (Test-PqHasKey $r 'agents')) {
        $claude = [pscustomobject][ordered]@{
            name = 'claude'; command = 'claude'
            argsTemplate = @('-p', '{prompt}', '--permission-mode', '{permissionMode}', '--model', '{model}', '--effort', '{effort}')
            headlessMatch = '(?i)\bclaude(\.exe)?\s.*(-p|--print)\b'; promptForm = 'slash'
            modelByComplexity = [pscustomobject][ordered]@{ light = 'haiku'; medium = 'sonnet'; hard = 'opus' }
            maxParallel = 5; levels = @('light', 'medium', 'hard'); contractFile = 'CLAUDE.md'; identityVar = 'SZA_AGENT_ID'
            halt = 'none'; limitPollMinutes = 30
        }
        Add-PqDefault $r 'agents' @($claude)
    }
    if (-not (Test-PqHasKey $r 'agentOrder')) { Add-PqDefault $r 'agentOrder' @(@($r.agents) | ForEach-Object { $_.name }) }
    foreach ($agent in @(Get-PqValue $r 'agents' @())) {
        if (-not (Test-PqObjectValue $agent)) { continue }
        if ((Test-PqHasKey $agent 'sessionHost') -and (Test-PqObjectValue $agent.sessionHost)) {
            Add-PqDefault $agent.sessionHost 'graceSeconds' 60
        }
    }
    # TASK-FLOW 0.71 item C (CANONR-0565): a registry without gradeScale holds the old scale. The in-memory
    # copy converts it; the document itself is never changed, so a writer that does not set gradeScale never
    # writes converted values into the registry.
    if (-not (Test-PqHasKey $r 'gradeScale')) { Convert-PqRegistryToGrade100 $r }
    if (-not (Test-PqHasKey $r 'repos') -or $null -eq $r.repos) { $r | Add-Member -NotePropertyName repos -NotePropertyValue @() -Force }
    foreach ($repo in @($r.repos)) {
        if (-not (Test-PqObjectValue $repo)) { continue }
        Add-PqDefault $repo 'enabled' $false
        Add-PqDefault $repo 'rank' 100
        Add-PqDefault $repo 'maxWorkers' 1
        Add-PqDefault $repo 'concurrent' $false
        Add-PqDefault $repo 'hold' $false
        if (-not (Test-PqHasKey $repo 'role') -or $repo.role -cnotin $script:PqRoles) { $repo | Add-Member -NotePropertyName role -NotePropertyValue 'product' -Force }
    }
    return $r
}

function Read-PqRegistry {
    param([string]$Path, [scriptblock]$ProfileReader)
    if (-not $Path) { $Path = Get-PqPath -Kind registry }
    $result = @{ ok = $false; registry = $null; document = $null; errors = @(); warnings = @(); hash = $null; path = $Path }
    if (-not [IO.File]::Exists($Path)) { # native-guard: loop or polled path, the wrapper costs about 21 ms per call
        $result.errors = @(New-PqProblem 'RegistryMissing' '$' "no registry at $Path")
        return $result
    }
    $bytes = Read-SzaFileDoBytes -Path $Path
    $result.hash = Get-PqFileHash $bytes
    $text = [Text.UTF8Encoding]::new($false).GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    try { $doc = ConvertFrom-Json -InputObject $text -DateKind String -NoEnumerate }
    catch {
        $result.errors = @(New-PqProblem 'RegistryNotJson' '$' "the registry is not JSON: $($_.Exception.Message)")
        return $result
    }
    if (-not (Test-PqObjectValue $doc)) {
        $result.errors = @(New-PqProblem 'RegistryNotObject' '$' 'the registry is not a JSON object')
        return $result
    }
    $check = Test-PqRegistry -Registry $doc -ProfileReader $ProfileReader
    $result.document = $doc
    $result.errors = $check.errors
    $result.warnings = $check.warnings
    $result.ok = $check.ok
    $result.registry = Get-PqRegistryWithDefaults -Document $doc -RawJson $text
    return $result
}

function Write-PqRegistry {
    param([Parameter(Mandatory)]$Registry, [string]$Path, [string]$ExpectedHash)
    if (-not $Path) { $Path = Get-PqPath -Kind registry }
    $json = (ConvertTo-Json -InputObject $Registry -Depth 64).Replace("`r`n", "`n") + "`n"
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
    $temp = "$Path.tmp"
    $dir = Split-Path -Parent $Path
    try {
        if ($dir -and -not (Test-SzaFileDoPath -Path $dir -PathType Container -DotNet)) { New-SzaFileDoDirectory -Path $dir -Permanent }
        Set-SzaFileDoText -Path $temp -Content $json -Replace
    }
    catch {
        if (Test-SzaFileDoPath -Path $temp -PathType Leaf -DotNet) { try { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors } catch { } }
        return @{ ok = $false; error = 'RegistryWriteFailed'; message = "cannot write $temp - $($_.Exception.Message)"; hash = (Get-PqRegistryHash -Path $Path) }
    }
    if ($PSBoundParameters.ContainsKey('ExpectedHash')) {
        $now = Get-PqRegistryHash -Path $Path
        if ($now -cne $ExpectedHash) {
            try { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors } catch { }
            return @{ ok = $false; error = 'RegistryChangedOnDisk'; message = "$Path changed on disk since it was read; nothing written"; hash = $now }
        }
    }
    try { Move-SzaFileDoReplace -Source $temp -Destination $Path }
    catch {
        try { Remove-SzaFileDoItem -Path $temp -Permanent -NoUndo -IgnoreErrors } catch { }
        return @{ ok = $false; error = 'RegistryWriteFailed'; message = "cannot replace $Path - $($_.Exception.Message)"; hash = (Get-PqRegistryHash -Path $Path) }
    }
    return @{ ok = $true; error = $null; message = $null; hash = (Get-PqFileHash $bytes) }
}

function Get-PqEffectiveRepo {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Key)
    $repo = @($Registry.repos) | Where-Object { (Get-PqValue $_ 'key') -ceq $Key } | Select-Object -First 1
    if ($null -eq $repo) { return $null }
    $e = Copy-PqJson $repo
    Add-PqDefault $e 'enabled' $false
    Add-PqDefault $e 'hold' $false
    Add-PqDefault $e 'rank' 100
    Add-PqDefault $e 'maxWorkers' 1
    Add-PqDefault $e 'concurrent' $false
    Add-PqDefault $e 'permissionMode' (Get-PqValue $Registry 'permissionMode')
    if (-not (Test-PqHasKey $e 'role') -or $e.role -cnotin $script:PqRoles) { $e | Add-Member -NotePropertyName role -NotePropertyValue 'product' -Force }
    return $e
}

function Get-PqRepoKeyFor {
    param([Parameter(Mandatory)][string]$Path)
    $name = Split-Path -Leaf ($Path.TrimEnd('\', '/'))
    $key = ([regex]::Replace($name.ToLowerInvariant(), '[^a-z0-9]+', '-')).Trim('-')
    if (-not (Test-PqKeyValue $key)) { throw "RepoKeyInvalid: no key can be made from the folder name '$name'; pass -Key" }
    return $key
}

# Opens the cli writer when no log is open, so a library -Log call always has a destination (fail-open).
function Write-PqLibEvent([string]$Ev, $D) {
    if ($null -eq $script:PqDefaultLog) { $null = Open-PqLog -Writer cli }
    return (Write-PqEvent -Ev $Ev -D $D)
}

function Read-PqRegistryForWrite([string]$RegistryPath) {
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) {
        return @{ ok = $true; document = [pscustomobject][ordered]@{ schemaVersion = '1.0'; repos = @() }; hash = $null; fresh = $true }
    }
    $read = Read-PqRegistry -Path $RegistryPath
    if (-not $read.ok) {
        $first = @($read.errors)[0]
        return @{ ok = $false; error = $first.name; message = "the registry is invalid: $($first.where) - $($first.message)" }
    }
    return @{ ok = $true; document = $read.document; hash = $read.hash; fresh = $false }
}

function Add-PqRepo {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Key,
        [switch]$Enable,
        [string]$PermissionMode,
        [ValidateSet('cli', 'discovery', 'edit')][string]$By = 'cli',
        [switch]$Log,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    $fail = { param($n, $m) @{ ok = $false; status = $null; key = $Key; error = $n; message = $m; hash = (Get-PqRegistryHash -Path $RegistryPath) } }
    if ($PermissionMode -and $PermissionMode -cnotin $script:PqPermissionModes) { return (& $fail 'PermissionModeInvalid' "permissionMode '$PermissionMode' is not one of $($script:PqPermissionModes -join ' ')") }
    if (-not [IO.Path]::IsPathFullyQualified($Path)) { return (& $fail 'RepoPathNotAbsolute' "path '$Path' is not absolute") }
    $full = ConvertTo-PqFullPath $Path
    $stampFile = Join-Path $full '.sza-canon.json'
    $stamp = $null
    if (Test-SzaFileDoPath -Path $stampFile -PathType Leaf -DotNet) {
        try { $stamp = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $stampFile) -DateKind String } catch { $stamp = $null }
    }
    if (-not (Test-PqObjectValue $stamp)) { return (& $fail 'StampMissing' "no readable .sza-canon.json in $full") }
    $role = [string](Get-PqValue $stamp 'role' 'product')
    if ($role -cnotin $script:PqRoles) { $role = 'product' }
    if (-not $Key) {
        try { $Key = Get-PqRepoKeyFor -Path $full } catch { return (& $fail 'RepoKeyInvalid' $_.Exception.Message) }
    }
    elseif (-not (Test-PqKeyValue $Key)) { return (& $fail 'RepoKeyInvalid' "key '$Key' does not match the key pattern of rule 41") }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return (& $fail $cur.error $cur.message) }
    $doc = $cur.document
    $pathKey = ConvertTo-PqPathKey $full
    foreach ($r in @($doc.repos)) {
        if ((Test-PqAbsolutePath (Get-PqValue $r 'path')) -and (ConvertTo-PqPathKey $r.path) -ceq $pathKey) {
            return @{ ok = $true; status = 'already'; key = [string]$r.key; error = $null; message = $null; hash = $cur.hash }
        }
    }
    foreach ($r in @($doc.repos)) {
        if ((Get-PqValue $r 'key') -ceq $Key) { return (& $fail 'RepoKeyTaken' "key '$Key' is registered for $($r.path)") }
    }
    # R63: a repository that joins is always one worker and not concurrent, whatever its profile declares.
    $record = [pscustomobject][ordered]@{ key = $Key; path = $full; enabled = [bool]$Enable; maxWorkers = 1; concurrent = $false; role = $role }
    if ($PermissionMode) { $record | Add-Member -NotePropertyName permissionMode -NotePropertyValue $PermissionMode }
    $doc.repos = @(@($doc.repos) + $record)
    $w = if ($cur.fresh) { Write-PqRegistry -Registry $doc -Path $RegistryPath } else { Write-PqRegistry -Registry $doc -Path $RegistryPath -ExpectedHash $cur.hash }
    if (-not $w.ok) { return (& $fail $w.error $w.message) }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = $By; added = @($Key); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; status = 'registered'; key = $Key; error = $null; message = $null; hash = $w.hash }
}

function Set-PqRepoHold {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][bool]$Hold,
        [ValidateSet('cli', 'discovery', 'edit')][string]$By = 'cli',
        [switch]$Log,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'RegistryMissing'; message = "no registry at $RegistryPath"; hash = $null } }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message; hash = (Get-PqRegistryHash -Path $RegistryPath) } }
    $repo = @($cur.document.repos) | Where-Object { (Get-PqValue $_ 'key') -ceq $Key } | Select-Object -First 1
    if ($null -eq $repo) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$Key' in the registry"; hash = $cur.hash } }
    if ((Get-PqValue $repo 'hold' $false) -eq $Hold) { return @{ ok = $true; changed = $false; error = $null; message = $null; hash = $cur.hash } }
    if (Test-PqHasKey $repo 'hold') { $repo.hold = $Hold } else { $repo | Add-Member -NotePropertyName hold -NotePropertyValue $Hold }
    $w = Write-PqRegistry -Registry $cur.document -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message; hash = $w.hash } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = $By; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = $true; error = $null; message = $null; hash = $w.hash }
}

# The order the walk follows (TASK-FLOW 0.68 section 44): 'list' when the registry says so, else 'rank'.
function Get-PqQueueOrder($Registry) {
    $v = [string](Get-PqValue $Registry 'queueOrder' 'rank')
    if ($v -ceq 'list') { return 'list' }
    return 'rank'
}

# pq order rank|list - the owner's switch of section 44 item A. @{ ok; changed; error; message; hash }.
function Set-PqQueueOrder {
    param(
        [Parameter(Mandatory)][ValidateSet('rank', 'list')][string]$Order,
        [ValidateSet('cli', 'discovery', 'edit')][string]$By = 'cli',
        [switch]$Log,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'RegistryMissing'; message = "no registry at $RegistryPath"; hash = $null } }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message; hash = (Get-PqRegistryHash -Path $RegistryPath) } }
    $doc = $cur.document
    if ((Get-PqQueueOrder $doc) -ceq $Order -and (Test-PqHasKey $doc 'queueOrder')) { return @{ ok = $true; changed = $false; error = $null; message = $null; hash = $cur.hash } }
    if (Test-PqHasKey $doc 'queueOrder') { $doc.queueOrder = $Order } else { $doc | Add-Member -NotePropertyName queueOrder -NotePropertyValue $Order }
    $w = Write-PqRegistry -Registry $doc -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message; hash = $w.hash } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = $By; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = $true; error = $null; message = $null; hash = $w.hash }
}

# The small files an all-projects walk opens once or more per repository, read with one FileDO call (CANONR-0818).
# The shipped default paths (PqRepoDefaults of ledger-watch.ps1): a repository that keeps them elsewhere is read
# the single way.
function Add-PqRepoStateCache($Registry) {
    if (-not (Test-Path -LiteralPath 'Function:\Add-SzaFileDoTextCache')) { return }
    $defaults = Get-Variable -Name PqRepoDefaults -ValueOnly -ErrorAction Ignore
    if ($null -eq $defaults) { return }
    $paths = $defaults.paths
    $names = @('.sza-profile.json', '.sza-canon.json', [string]$paths['journal'], [string]$paths['releaseQueue'],
        [string]$paths['skipCache'], [IO.Path]::Combine([string]$paths['specsDir'], 'release-prep.json'),
        [IO.Path]::Combine([string]$paths['tempDir'], 'release-plan-imported.json'))
    Add-SzaFileDoTextCache -Path @(foreach ($repo in @($Registry.repos)) {
            $root = [string]$repo.path
            if (-not $root -or -not [IO.Directory]::Exists($root)) { continue } # native-guard: loop or polled path, the wrapper costs about 21 ms per call
            foreach ($name in $names) { if ($name) { [IO.Path]::Combine($root, $name) } }
        })
}

function Get-PqRepoOrder($Registry) {
    $i = 0
    $all = @(foreach ($r in @($Registry.repos)) {
            [pscustomobject]@{ key = [string](Get-PqValue $r 'key'); rank = [long](Get-PqValue $r 'rank' 100); index = $i }
            $i++
        })
    return @($all | Sort-Object -Stable -Property rank, index)
}

function Set-PqRepoRank {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][long]$Rank,
        [ValidateSet('cli', 'discovery', 'edit')][string]$By = 'cli',
        [switch]$Log,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'RegistryMissing'; message = "no registry at $RegistryPath"; hash = $null } }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message; hash = (Get-PqRegistryHash -Path $RegistryPath) } }
    $repo = @($cur.document.repos) | Where-Object { (Get-PqValue $_ 'key') -ceq $Key } | Select-Object -First 1
    if ($null -eq $repo) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$Key' in the registry"; hash = $cur.hash } }
    if ((Test-PqHasKey $repo 'rank') -and [long]$repo.rank -eq $Rank) { return @{ ok = $true; changed = $false; error = $null; message = $null; hash = $cur.hash } }
    if (Test-PqHasKey $repo 'rank') { $repo.rank = $Rank } else { $repo | Add-Member -NotePropertyName rank -NotePropertyValue $Rank }
    $w = Write-PqRegistry -Registry $cur.document -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message; hash = $w.hash } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = $By; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = $true; error = $null; message = $null; hash = $w.hash }
}

function Set-PqRepoOrder {
    param(
        [Parameter(Mandatory)][string[]]$Keys,
        [ValidateSet('cli', 'discovery', 'edit')][string]$By = 'cli',
        [switch]$Log,
        [string]$RegistryPath
    )
    if (-not $RegistryPath) { $RegistryPath = Get-PqPath -Kind registry }
    if (-not (Test-SzaFileDoPath -Path $RegistryPath -PathType Leaf -DotNet)) { return @{ ok = $false; changed = $false; error = 'RegistryMissing'; message = "no registry at $RegistryPath"; hash = $null } }
    $cur = Read-PqRegistryForWrite $RegistryPath
    if (-not $cur.ok) { return @{ ok = $false; changed = $false; error = $cur.error; message = $cur.message; hash = (Get-PqRegistryHash -Path $RegistryPath) } }
    $records = @($cur.document.repos)
    $byKey = @{}
    foreach ($r in $records) { $byKey[[string](Get-PqValue $r 'key')] = $r }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $order = [Collections.Generic.List[string]]::new()
    foreach ($k in $Keys) {
        if (-not $byKey.ContainsKey($k)) { return @{ ok = $false; changed = $false; error = 'UnknownRepoKey'; message = "no repository '$k' in the registry"; hash = $cur.hash } }
        if ($seen.Add($k)) { $order.Add($k) }
    }
    foreach ($o in (Get-PqRepoOrder $cur.document)) { if ($seen.Add($o.key)) { $order.Add($o.key) } }
    $changed = $false
    for ($i = 0; $i -lt $order.Count; $i++) {
        $repo = $byKey[$order[$i]]
        $rank = [long](($i + 1) * 10)
        if (Test-PqHasKey $repo 'rank') {
            if ([long]$repo.rank -ne $rank) { $repo.rank = $rank; $changed = $true }
        }
        else { $repo | Add-Member -NotePropertyName rank -NotePropertyValue $rank; $changed = $true }
    }
    if (-not $changed) { return @{ ok = $true; changed = $false; error = $null; message = $null; hash = $cur.hash } }
    $w = Write-PqRegistry -Registry $cur.document -Path $RegistryPath -ExpectedHash $cur.hash
    if (-not $w.ok) { return @{ ok = $false; changed = $false; error = $w.error; message = $w.message; hash = $w.hash } }
    if ($Log) { $null = Write-PqLibEvent 'registry.changed' ([ordered]@{ by = $By; added = @(); removed = @(); hash = $w.hash }) }
    return @{ ok = $true; changed = $true; error = $null; message = $null; hash = $w.hash }
}
