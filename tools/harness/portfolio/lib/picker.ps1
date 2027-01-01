# The picker adapter: asks one repository's own authority for its head (TASK-FLOW rules 18, 22, 29 and 43; S0015 R2).
#
# Dot-source this file; it defines functions only, sets no preference and prints nothing. State: $script: variables
# named Pq*, in the script scope that loads this file - a script run in-process by a caller does not have them.
# Everything here is read-only: the shipped picker runs with -NoDrift and never with its claim switch (a dispatcher
# worker claims through the repository's own runner), in a child process whose environment alone carries
# SZA_PROJECT_ROOT and from which every <NAME>_AGENT_ID and the starting agent's session variables are removed
# (Remove-PqAgentSessionEnv; rule 29: a dispatcher started from an agent session must not make that session's leases
# look like its own).
#
#   Invoke-PqPicker -RepoPath <dir> [-Exclude <string[]>] [-TimeoutSeconds <int>] [-HarnessRoot <dir>]
#                   [-ScriptPath <file>]
#       @{ ok; payload; code; error; ms }: error PickerFailed (non-zero exit, nothing parseable; message holds the
#       first 300 characters of stderr) or PickerTimeout (the child and its tree are killed). Never throws.
#   Get-PqPickerHead -RepoPath [-Exclude] [-ForceId <id>] [-HarnessRoot] [-TimeoutSeconds] [-Cache <hashtable>]
#       @{ ok; head; payload; why; detail; lease; error; ms }. Without -ForceId head is payload.selected. With it, head is that
#       ticket when the picker would offer it once the ids ranked above it are excluded, else $null and why is
#       leased, excluded, notRanked, malformed or the picker's auto-skip reason. From a complete-scan payload
#       (scan_complete, Resolve-PqHeadFromPayload) a head that is not the picker's own selected ticket is its ranked
#       entry - id, name, status, priority, updated - not the full preview payload.
#   Get-PqTicketRecord -RepoPath -Id [-HarnessRoot]
#       the ledger record (archive included) through select.ps1, or $null.
#   Get-PqLedgerStatuses -RepoPath [-HarnessRoot] [-TimeoutSeconds]
#       @{ id = status } for the whole ledger (archive included) from one select.ps1 run, or $null when it cannot be read.
#
# The ticket program (pqtickets) is asked before the scripts for a project whose pick mode is `program`; whatever it
# declines or does not answer is asked of the scripts as before (Read-PqTicketProgram).
#
# A rank projection runs the catalog preflight in a fresh script scope. Its complete scan answers later head requests
# about the same repository in one rank without another read. Full previews keep process isolation and their timeout.

. (Join-Path $PSScriptRoot '..\..\lib\function-check.ps1')
if (-not (Test-SzaFunction Stop-SzaFileDoProcess)) { . (Join-Path $PSScriptRoot '..\..\lib\filedo-cli.ps1') }
. (Join-Path $PSScriptRoot 'rank-projection-cache.ps1')
function Get-PqHarnessRoot([string]$HarnessRoot) {
    if ($HarnessRoot) { return $HarnessRoot }
    return [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
}

function Test-PqOwnHarness([string]$HarnessRoot) {
    return [IO.Path]::GetFullPath($HarnessRoot).TrimEnd('\', '/') -ieq (Get-PqHarnessRoot).TrimEnd('\', '/')
}

# Session and runtime variables of the agent that started the dispatcher. A child that inherits them speaks as that
# agent (rule 29): a pass child takes its leases, locks and chat lines, a nested agent CLI takes itself for a
# sub-session, and the read-only picker keeps that agent's own leases in the ranking (spec-next-preflight.ps1 skips
# only leases that are not "mine"), so it offers the ticket the agent is on. The owner's desktop shortcut carries none
# of them, an agent's shell carries all. Credentials and provider settings (CLAUDE_CODE_OAUTH_TOKEN, CLAUDE_CODE_USE_*,
# CLAUDE_CODE_GIT_BASH_PATH, ANTHROPIC_*) are not session state and stay.
$script:PqAgentPrefixEnvPattern = '^[A-Z0-9]+_(AGENT_ID|AGENT_RUNTIME|AGENT_MODEL|QUEUE_INSTANCE)$'
$script:PqAgentSessionEnvPattern = '^(CLAUDECODE|CLAUDE_PID|CLAUDE_AGENT_SDK_[A-Z0-9_]+|CLAUDE_CODE_(SESSION_[A-Z0-9_]+|CHILD_SESSION|ENTRYPOINT|MESSAGING_[A-Z0-9_]+|SSE_PORT|ENABLE_SDK_FILE_CHECKPOINTING|ENABLE_TASKS|EMIT_STARTUP_TIMING|QUESTION_PREVIEW_FORMAT|IDE_[A-Z0-9_]+)|ANTIGRAVITY_[A-Z0-9_]+|MUSE_PLUGIN_ROOT|GEMINI_CLI|COPILOT_[A-Z0-9_]+|CODEX_(?!HOME$)[A-Z0-9_]+)$'

function Remove-PqAgentSessionEnv {
    param([Parameter(Mandatory)]$Environment)
    foreach ($name in @($Environment.Keys)) {
        if ($name -cmatch $script:PqAgentPrefixEnvPattern -or $name -match $script:PqAgentSessionEnvPattern) { [void]$Environment.Remove($name) }
    }
}

# Starts `pwsh -NoProfile -File <Script> @Arguments` for one repository without waiting.
function Start-PqRepoChild {
    param([string]$RepoPath, [string]$Script, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 300, [hashtable]$ExtraEnv = $null)
    $pwsh = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
    $psi = [Diagnostics.ProcessStartInfo]::new($pwsh)
    foreach ($a in (@('-NoProfile', '-File', $Script) + @($Arguments))) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $RepoPath
    $psi.Environment['SZA_PROJECT_ROOT'] = $RepoPath
    [void]$psi.Environment.Remove('SZA_PROFILE_PATH')
    Remove-PqAgentSessionEnv $psi.Environment
    if ($null -ne $ExtraEnv) {
        foreach ($k in $ExtraEnv.Keys) { $psi.Environment[[string]$k] = [string]$ExtraEnv[$k] }
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $proc = [Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync()
    $err = $proc.StandardError.ReadToEndAsync()
    return [pscustomobject]@{ proc = $proc; outTask = $out; errTask = $err; sw = $sw; timeoutMs = $TimeoutSeconds * 1000 }
}

# Stops a child process tree via FileDO first (no-FileDO fallback inside Stop-SzaFileDoProcess; never bypasses refusal).
function Stop-PqRepoChildTree([Diagnostics.Process]$Proc) {
    $procName = ''; try { $procName = "$($Proc.ProcessName).exe" } catch { }
    if (Test-SzaFunction Stop-SzaFileDoProcess) {
        try {
            $null = Stop-SzaFileDoProcess -ProcessId $Proc.Id -Name $procName -Tree -Force
            return
        } catch { }
    }
    $null = & taskkill.exe /PID $Proc.Id /T /F 2>&1
}

# Polls or terminates a handle returned by Start-PqRepoChild. Returns $null while still running, or @{ code; stdout; stderr; timedOut; ms }.
function Complete-PqRepoChild {
    param($Handle, [switch]$Kill)
    if ($Kill) {
        try {
            if (-not $Handle.proc.HasExited) {
                Stop-PqRepoChildTree -Proc $Handle.proc
                $null = $Handle.proc.WaitForExit(10000)
            }
        }
        finally { $Handle.proc.Dispose() }
        return $null
    }
    if (-not $Handle.proc.HasExited -and $Handle.sw.ElapsedMilliseconds -lt $Handle.timeoutMs) {
        return $null
    }
    if (-not $Handle.proc.HasExited) {
        Stop-PqRepoChildTree -Proc $Handle.proc
        $null = $Handle.proc.WaitForExit(10000)
        $Handle.sw.Stop()
        $Handle.proc.Dispose()
        return @{ code = $null; stdout = ''; stderr = ''; timedOut = $true; ms = [int]$Handle.sw.ElapsedMilliseconds }
    }
    $Handle.proc.WaitForExit()
    $Handle.sw.Stop()
    $code = $Handle.proc.ExitCode
    $stdout = $Handle.outTask.Result
    $stderr = $Handle.errTask.Result
    $Handle.proc.Dispose()
    return @{ code = $code; stdout = $stdout; stderr = $stderr; timedOut = $false; ms = [int]$Handle.sw.ElapsedMilliseconds }
}

# Runs `pwsh -NoProfile -File <Script> @Arguments` for one repository. Returns @{ code; stdout; stderr; timedOut; ms }.
function Invoke-PqRepoChild {
    param([string]$RepoPath, [string]$Script, [string[]]$Arguments, [int]$TimeoutSeconds = 300, [hashtable]$ExtraEnv = $null)
    $handle = Start-PqRepoChild -RepoPath $RepoPath -Script $Script -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds -ExtraEnv $ExtraEnv
    try {
        while ($true) {
            if ($handle.proc.WaitForExit(100)) { break }
            if ($handle.sw.ElapsedMilliseconds -ge $handle.timeoutMs) { break }
        }
        return (Complete-PqRepoChild -Handle $handle)
    }
    finally {
        try { $handle.proc.Dispose() } catch { }
    }
}

function ConvertFrom-PqLastJsonLine([string]$Text, [switch]$Array) {
    $start = if ($Array) { '[' } else { '{' }
    $lines = @($Text -split '\r?\n' | Where-Object { $_.Trim().Length -gt 0 })
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $l = $lines[$i].Trim()
        if (-not $l.StartsWith($start)) { continue }
        try { return @{ ok = $true; value = (ConvertFrom-Json -InputObject $l -DateKind String -NoEnumerate) } } catch { }
    }
    return @{ ok = $false; value = $null }
}

$script:PqPreflightModule = $null
$script:PqPreflightModuleRoot = ''
# Single shared entry list loaded once into the in-process preflight module and watched by Get-PqCodeFiles (CANONR-0719).
$script:PqPreflightEntryPaths = @(
    '_profile.ps1'
    'spec_catalog\_lib.ps1'
    # CANONR-1294: _lib.ps1 loads these on a first call, which the dot-source walk cannot see. A worker loads them up front.
    'spec_catalog\_lib-write.ps1'
    'spec_catalog\_research-items.ps1'
    'spec_catalog\_quiz-questions.ps1'
    'spec_catalog\_status-sets.ps1'
    'spec_catalog\_owner-gate.ps1'
    'spec_catalog\_plan-ledger.ps1'
    'spec_catalog\_archive-reason.ps1'
    'spec_catalog\_spec-links.ps1'
    'spec_catalog\_sync-dirty.ps1'
    'lib\tool-failure-journal.ps1'
    'spec_catalog\_auto-skip.ps1'
    'batch\_idle-runs.ps1'
    'spec_catalog\_portfolio-order.ps1'
    'spec_catalog\_rank-projection.ps1'
)
# Per-(file, mtimeTicks, harnessRoot) cache of direct top-level dot-source targets so repeated loop polls skip re-parsing.
$script:PqDotSourceCache = @{}

function Resolve-PqAstPathExpr {
    param(
        $Expr,
        [Parameter(Mandatory)][string]$FileDir,
        [Parameter(Mandatory)][string]$HarnessRoot,
        [Parameter(Mandatory)][hashtable]$Vars
    )
    if ($null -eq $Expr) { return $null }
    if ($Expr -is [System.Management.Automation.Language.PipelineAst]) {
        if ($Expr.PipelineElements.Count -ne 1) { return $null }
        return (Resolve-PqAstPathExpr -Expr $Expr.PipelineElements[0] -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars)
    }
    if ($Expr -is [System.Management.Automation.Language.ParenExpressionAst]) {
        return (Resolve-PqAstPathExpr -Expr $Expr.Pipeline -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars)
    }
    if ($Expr -is [System.Management.Automation.Language.CommandExpressionAst]) {
        return (Resolve-PqAstPathExpr -Expr $Expr.Expression -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars)
    }
    if ($Expr -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        return [string]$Expr.Value
    }
    if ($Expr -is [System.Management.Automation.Language.VariableExpressionAst]) {
        $name = [string]$Expr.VariablePath.UserPath
        if ($Vars.ContainsKey($name)) { return [string]$Vars[$name] }
        return $null
    }
    if ($Expr -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
        $text = [string]$Expr.Extent.Text
        if ($text.Length -lt 2) { return $null }
        $baseOffset = $Expr.Extent.StartOffset + 1
        $inner = $text.Substring(1, $text.Length - 2)
        $nested = @($Expr.NestedExpressions | Sort-Object { $_.Extent.StartOffset } -Descending)
        foreach ($ne in $nested) {
            $val = Resolve-PqAstPathExpr -Expr $ne -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars
            if ($null -eq $val) { return $null }
            $start = $ne.Extent.StartOffset - $baseOffset
            $len = $ne.Extent.EndOffset - $ne.Extent.StartOffset
            if ($start -lt 0 -or ($start + $len) -gt $inner.Length) { return $null }
            $inner = $inner.Substring(0, $start) + $val + $inner.Substring($start + $len)
        }
        return $inner
    }
    if ($Expr -is [System.Management.Automation.Language.CommandAst]) {
        $cmdName = $Expr.GetCommandName()
        if ($cmdName -ieq 'Join-Path') {
            $parts = [Collections.Generic.List[string]]::new()
            for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
                $el = $Expr.CommandElements[$i]
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
                $val = Resolve-PqAstPathExpr -Expr $el -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars
                if ([string]::IsNullOrEmpty($val)) { return $null }
                $parts.Add($val)
            }
            if ($parts.Count -lt 2) { return $null }
            $p = $parts[0]
            for ($i = 1; $i -lt $parts.Count; $i++) { $p = Join-Path $p $parts[$i] }
            return $p
        }
        if ($cmdName -ieq 'Get-SzaHarnessScript') {
            for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
                $el = $Expr.CommandElements[$i]
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) { continue }
                $val = Resolve-PqAstPathExpr -Expr $el -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars
                if (-not [string]::IsNullOrEmpty($val)) { return (Join-Path $HarnessRoot $val) }
                return $null
            }
            return $null
        }
        if ($cmdName -ieq 'Split-Path') {
            $isParent = $true
            $target = $null
            for ($i = 1; $i -lt $Expr.CommandElements.Count; $i++) {
                $el = $Expr.CommandElements[$i]
                if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                    if ($el.ParameterName -ine 'Parent' -and $el.ParameterName -ine 'Path' -and $el.ParameterName -ine 'LiteralPath') { $isParent = $false }
                    continue
                }
                if ($null -eq $target) {
                    $target = Resolve-PqAstPathExpr -Expr $el -FileDir $FileDir -HarnessRoot $HarnessRoot -Vars $Vars
                }
            }
            if ($isParent -and -not [string]::IsNullOrEmpty($target)) { return (Split-Path -Parent $target) }
            return $null
        }
    }
    return $null
}

function Get-PqDirectDotSourcePaths {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$HarnessRoot
    )
    if (-not [IO.File]::Exists($FilePath)) { return [string[]]@() } # native-guard: polled by the worker cycle, the wrapper costs about 21 ms a call
    $full = [IO.Path]::GetFullPath($FilePath)
    $ticks = (Get-SzaFileDoLastWriteTimeUtc $full).Ticks
    $cacheKey = "$full|$HarnessRoot"
    if ($script:PqDotSourceCache.ContainsKey($cacheKey)) {
        $entry = $script:PqDotSourceCache[$cacheKey]
        if ($entry.ticks -eq $ticks) { return [string[]]@($entry.refs) }
    }
    $refs = [Collections.Generic.List[string]]::new()
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$errors)
    if ($null -ne $ast) {
        $fileDir = Split-Path -Parent $full
        $vars = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
        $vars['PSScriptRoot'] = $fileDir
        $vars['SzaHarnessRoot'] = $HarnessRoot
        $vars['Script:SzaHarnessRoot'] = $HarnessRoot
        $vars['Root'] = $HarnessRoot
        $vars['HarnessRoot'] = $HarnessRoot
        $assigns = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $false)
        foreach ($a in $assigns) {
            if ($a.Left -is [System.Management.Automation.Language.VariableExpressionAst]) {
                $resolved = Resolve-PqAstPathExpr -Expr $a.Right -FileDir $fileDir -HarnessRoot $HarnessRoot -Vars $vars
                if (-not [string]::IsNullOrEmpty($resolved)) {
                    $vars[[string]$a.Left.VariablePath.UserPath] = $resolved
                }
            }
        }
        $dots = $ast.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
        }, $false)
        foreach ($cmd in $dots) {
            if ($cmd.CommandElements.Count -lt 1) { continue }
            $resolved = Resolve-PqAstPathExpr -Expr $cmd.CommandElements[0] -FileDir $fileDir -HarnessRoot $HarnessRoot -Vars $vars
            if ([string]::IsNullOrEmpty($resolved)) { continue }
            try {
                $target = if ([IO.Path]::IsPathRooted($resolved)) { [IO.Path]::GetFullPath($resolved) }
                else { [IO.Path]::GetFullPath((Join-Path $fileDir $resolved)) }
                if (-not $refs.Contains($target)) { $refs.Add($target) }
            }
            catch { }
        }
    }
    $refArr = [string[]]@($refs)
    if ($script:PqDotSourceCache.Count -ge 512) { $script:PqDotSourceCache.Clear() }
    $script:PqDotSourceCache[$cacheKey] = @{ ticks = $ticks; refs = $refArr }
    return $refArr
}

# Every file loaded by Get-PqPreflightModule: the shared entry list plus all transitive top-level dot-sources,
# unioned with the live module's loaded function files when initialized for the same harness root (CANONR-0719).
function Get-PqPreflightCodeFiles {
    param([string]$HarnessRoot = '')
    $HarnessRoot = [IO.Path]::GetFullPath((Get-PqHarnessRoot $HarnessRoot)).TrimEnd('\', '/')
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $result = [Collections.Generic.List[string]]::new()
    $queue = [Collections.Generic.Queue[string]]::new()
    foreach ($rel in $script:PqPreflightEntryPaths) {
        $p = [IO.Path]::GetFullPath((Join-Path $HarnessRoot $rel))
        if ([IO.File]::Exists($p) -and $seen.Add($p)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
            $result.Add($p)
            $queue.Enqueue($p)
        }
    }
    while ($queue.Count -gt 0) {
        $cur = $queue.Dequeue()
        foreach ($dep in (Get-PqDirectDotSourcePaths -FilePath $cur -HarnessRoot $HarnessRoot)) {
            if ([IO.File]::Exists($dep) -and $seen.Add($dep)) { # native-guard: loop or wait path, the wrapper costs about 21 ms a call
                $result.Add($dep)
                $queue.Enqueue($dep)
            }
        }
    }
    if ($null -ne $script:PqPreflightModule -and $script:PqPreflightModuleRoot -ieq $HarnessRoot) {
        try {
            $loaded = & $script:PqPreflightModule {
                Get-ChildItem Function:\ | ForEach-Object { $_.ScriptBlock.File } | Where-Object { $_ }
            }
            foreach ($lf in @($loaded)) {
                $p = [IO.Path]::GetFullPath([string]$lf)
                if ([IO.File]::Exists($p) -and $seen.Add($p)) { $result.Add($p) } # native-guard: loop or wait path, the wrapper costs about 21 ms a call
            }
        }
        catch { }
    }
    return [string[]]@($result)
}

function Get-PqPreflightModule([string]$HarnessRoot, [string]$InitRepoPath = '') {
    $normRoot = [IO.Path]::GetFullPath($HarnessRoot).TrimEnd('\', '/')
    if ($null -ne $script:PqPreflightModule -and $script:PqPreflightModuleRoot -ieq $normRoot) {
        return $script:PqPreflightModule
    }
    $prevRoot = [Environment]::GetEnvironmentVariable('SZA_PROJECT_ROOT')
    $prevProfile = [Environment]::GetEnvironmentVariable('SZA_PROFILE_PATH')
    try {
        if ($InitRepoPath) {
            [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $InitRepoPath)
            [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $null)
        }
        $mod = New-Module -ArgumentList @($normRoot, $script:PqPreflightEntryPaths) -ScriptBlock {
            param($Root, $EntryPaths)
            $SzaReuseProfile = $true
            foreach ($rel in $EntryPaths) {
                . (Join-Path $Root $rel)
            }
            Export-ModuleMember -Function Invoke-SpecNextRankProjection
        }
        $script:PqPreflightModule = $mod
        $script:PqPreflightModuleRoot = $normRoot
        return $mod
    }
    finally {
        if ($InitRepoPath) {
            [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $prevRoot)
            [Environment]::SetEnvironmentVariable('SZA_PROFILE_PATH', $prevProfile)
        }
    }
}

function Reset-PqPreflightCache {
    # Resets mutable caches inside the persistent preflight module and picker scope without recreating the dynamic
    # module (re-creating New-Module per pass leaks PowerShell module metadata and adds parse overhead).
    $script:PqDotSourceCache.Clear()
    $jc = $ExecutionContext.SessionState.PSVariable.GetValue('global:SzaSpecCatalogJsonlCache')
    if ($null -ne $jc) {
        try { $jc.Clear() } catch { }
    }
    $global:SzaProfileAppCache = $null
    if ($null -ne $script:PqPreflightModule) {
        try {
            & $script:PqPreflightModule {
                if (Test-Path -LiteralPath 'Function:\Reset-SzaProfileCache') { Reset-SzaProfileCache }
                if (Test-Path -LiteralPath 'Function:\Clear-OwnerGateCache') { Clear-OwnerGateCache }
                if (Test-Path -LiteralPath 'Function:\Clear-IdleRunCache') { Clear-IdleRunCache }
                if (Test-Path -LiteralPath 'Function:\Clear-SzaJsonlCache') { Clear-SzaJsonlCache }
                $script:ReleaseQueueIdleMap = $null
                $script:ReleaseQueueLeaseMap = $null
            }
        }
        catch { }
    }
}

function Invoke-PqPreflightInProcess {
    param([string]$RepoPath, [string]$ScriptPath, [string[]]$Exclude, [switch]$RankProjection)

    # Calling into one isolated module keeps its profile, catalog and idle-run caches out of the dispatcher,
    # while avoiding re-parsing the shared harness libraries for every repository.
    # Match the child process's environment and working directory for code that also serves attended callers.
    $envBefore = [Environment]::GetEnvironmentVariables()
    $changed = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    # The lease reader can also populate the Claude session variable from the Codex session id.
    foreach ($fixed in @('SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PQ_PICKER', 'CLAUDE_CODE_SESSION_ID')) {
        if ($envBefore.Contains($fixed)) { $changed[$fixed] = $envBefore[$fixed] }
    }
    foreach ($name in $envBefore.Keys) {
        $nStr = [string]$name
        if ($nStr -cmatch $script:PqAgentPrefixEnvPattern -or $nStr -match $script:PqAgentSessionEnvPattern) {
            $changed[$nStr] = $envBefore[$name]
        }
    }
    $exitBefore = Get-Variable -Name LASTEXITCODE -Scope Global -ValueOnly -ErrorAction SilentlyContinue
    $root = (Resolve-Path -LiteralPath $RepoPath -ErrorAction Stop).ProviderPath
    Push-Location -LiteralPath $root -ErrorAction Stop
    try {
        foreach ($name in $changed.Keys) { [Environment]::SetEnvironmentVariable($name, $null) }
        [Environment]::SetEnvironmentVariable('SZA_PROJECT_ROOT', $root)
        [Environment]::SetEnvironmentVariable('SZA_PQ_PICKER', '1')
        if ($RankProjection) {
            try {
                $hRoot = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $ScriptPath) '..'))
                # Asked before the library load: a run whose repositories all answer from the store never loads it.
                $slot = Get-PqRankReuseSlot -RepoPath $root -HarnessRoot $hRoot -Exclude $Exclude
                $proj = Read-PqRankReuse -Slot $slot
                if ($null -eq $proj) {
                    $mod = Get-PqPreflightModule -HarnessRoot $hRoot
                    $proj = & $mod {
                        param($ex)
                        Set-StrictMode -Off
                        $ErrorActionPreference = 'Stop'
                        Invoke-SpecNextRankProjection -Exclude $ex -CompleteScan
                    } $Exclude
                    Write-PqRankReuse -Slot $slot -Projection $proj
                }
                return @{
                    code = 0
                    stdout = ''
                    projection = $proj
                    stderr = ''
                    timedOut = $false
                }
            }
            catch {
                return @{
                    code = 1
                    stdout = ''
                    projection = $null
                    stderr = $_.Exception.Message
                    timedOut = $false
                }
            }
        }
        $output = @(& {
            Set-StrictMode -Off
            $ErrorActionPreference = 'Continue'
            $pickerArgs = @{ NoDrift = $true; Format = 'json'; Exclude = $Exclude }
            & $ScriptPath @pickerArgs
        } 2>&1)
        return @{
            code = $LASTEXITCODE
            stdout = @($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] }) -join "`n"
            projection = $null
            stderr = (@($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] }) -join "`n")
            timedOut = $false
        }
    }
    finally {
        foreach ($fixed in @('SZA_PROJECT_ROOT', 'SZA_PROFILE_PATH', 'SZA_PQ_PICKER', 'CLAUDE_CODE_SESSION_ID')) {
            if (-not $changed.ContainsKey($fixed)) { [Environment]::SetEnvironmentVariable($fixed, $null) }
        }
        foreach ($name in $changed.Keys) { [Environment]::SetEnvironmentVariable($name, $changed[$name]) }
        Pop-Location
        if ($null -eq $exitBefore) { Remove-Variable -Name LASTEXITCODE -Scope Global -ErrorAction SilentlyContinue }
        else { Set-Variable -Name LASTEXITCODE -Scope Global -Value $exitBefore }
    }
}

# One answer of the ticket program about a repository, or $null: the scripts answer. $null while the project's pick mode
# is `files` (then the program is not even asked), when the program does not run, when it says supported:false (release
# preparation, a profile key it does not know ..) and on any error. A caller with a picker or a harness of its own does
# not come here. Each new reason is one line of tickets/fallback.jsonl.
$script:PqProgramModes = $null
$script:PqProgramRetryAt = [datetime]::MinValue
$script:PqProgramSaid = @{}
# A ledger, a lease folder or a chat folder named by the environment is one the program does not see.
$script:PqProgramBlindEnvPattern = '_(TICKET_LEASE_ROOT|SPEC_CATALOG_DIR|AGENT_CHAT_ROOT)$'

function Get-PqProgramProject([string]$RepoPath) {
    if ($env:SZA_TICKET_ENGINE -eq 'off') { return '' }
    $root = $env:SZA_PORTFOLIO_ROOT
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.sza/portfolio' }
    $file = [IO.FileInfo]::new((Join-Path $root 'tickets/mode.json'))
    if (-not $file.Exists) { return '' }
    $registry = [IO.FileInfo]::new((Join-Path $root 'repos.json'))
    $stamp = "$($file.FullName)|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)|$($registry.LastWriteTimeUtc.Ticks)"
    if ($null -eq $script:PqProgramModes -or $script:PqProgramModes.stamp -cne $stamp) {
        $map = @{}
        $modes = ([IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json -AsHashtable)['projects']
        $on = @(foreach ($key in $modes.Keys) { if ($modes[$key]['pick'] -ceq 'program') { $key } })
        if ($on.Count -gt 0) {
            foreach ($repo in @(([IO.File]::ReadAllText($registry.FullName) | ConvertFrom-Json).repos)) {
                if ($repo.path -and $on -ccontains [string]$repo.key) { $map[[IO.Path]::GetFullPath([string]$repo.path).TrimEnd('\', '/')] = [string]$repo.key }
            }
        }
        $script:PqProgramModes = @{ stamp = $stamp; map = $map }
    }
    return [string]$script:PqProgramModes.map[[IO.Path]::GetFullPath($RepoPath).TrimEnd('\', '/')]
}

function Read-PqTicketProgram {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Action, [hashtable]$Arguments = @{})
    $own = $false
    try {
        $key = Get-PqProgramProject $RepoPath
        if (-not $key) { return $null }
        # A program that did not answer a moment ago is not waited for again at every project of one rank.
        if ([datetime]::UtcNow -lt $script:PqProgramRetryAt) { return $null }
        foreach ($name in [Environment]::GetEnvironmentVariables().Keys) { if ($name -cmatch $script:PqProgramBlindEnvPattern) { return $null } }
        $own = -not (Test-SzaFunction Invoke-SzaTicketEngine)
        if ($own) { . (Join-Path $PSScriptRoot '..\..\lib\ticket-engine.ps1') }
        $answer = Invoke-SzaTicketEngine -Action $Action -Arguments ($Arguments + @{ project = $key }) -TimeoutMs 3000 -TextDates
        $reason = if ($null -eq $answer) { 'the program does not answer' }
        elseif ($answer.supported -ne $true -or $answer.project -cne $key) { "$($answer.reason) $($answer.detail)".Trim() }
        if (-not $reason) { $script:PqProgramSaid.Remove("$key $Action"); return $answer }
        if ($null -eq $answer) { $script:PqProgramRetryAt = [datetime]::UtcNow.AddSeconds(30) }
        if ($script:PqProgramSaid["$key $Action"] -cne $reason) {
            $script:PqProgramSaid["$key $Action"] = $reason
            Add-SzaTicketFallback "$Action ${key}: $reason"
        }
        return $null
    }
    catch { return $null }
    finally { if ($own -and (Test-SzaFunction Close-SzaTicketEngine)) { Close-SzaTicketEngine } }
}

function Invoke-PqPicker {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [string[]]$Exclude,
        [int]$TimeoutSeconds = 300,
        [string]$HarnessRoot,
        [string]$ScriptPath,
        [switch]$RankProjection
    )
    $HarnessRoot = Get-PqHarnessRoot $HarnessRoot
    $useChild = -not $RankProjection -or [bool]$ScriptPath -or $TimeoutSeconds -ne 300 -or -not (Test-PqOwnHarness $HarnessRoot)
    if (-not $ScriptPath) { $ScriptPath = Join-Path $HarnessRoot 'spec_catalog\spec-next-preflight.ps1' }
    # Read-only: -NoDrift, and never the picker's claim switch (R2).
    $arguments = @('-NoDrift', '-Format', 'json')
    $ids = @(@($Exclude) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($ids.Count -gt 0) { $arguments += @('-Exclude', ($ids -join ',')) }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if (-not $useChild) {
        $said = Read-PqTicketProgram -RepoPath $RepoPath -Action next -Arguments @{ exclude = $ids }
        if ($null -ne $said) { return @{ ok = $true; payload = $said; code = 0; error = $null; message = $null; ms = [int]$watch.ElapsedMilliseconds } }
    }
    try {
        if ($useChild) {
            $r = Invoke-PqRepoChild -RepoPath $RepoPath -Script $ScriptPath -Arguments $arguments -TimeoutSeconds $TimeoutSeconds -ExtraEnv @{ SZA_PQ_PICKER = '1' }
        }
        else { $r = Invoke-PqPreflightInProcess -RepoPath $RepoPath -ScriptPath $ScriptPath -Exclude $ids -RankProjection:$RankProjection }
    }
    catch { return @{ ok = $false; payload = $null; code = $null; error = 'PickerFailed'; message = $_.Exception.Message; ms = 0 } }
    $r.ms = [int]$watch.ElapsedMilliseconds
    if ($r.timedOut) { return @{ ok = $false; payload = $null; code = $null; error = 'PickerTimeout'; message = "the picker outlived $TimeoutSeconds s and was killed"; ms = $r.ms } }
    $stderr = [string]$r.stderr
    if ($stderr.Length -gt 300) { $stderr = $stderr.Substring(0, 300) }
    $parsed = if (-not $useChild -and $RankProjection) { @{ ok = $null -ne $r.projection; value = $r.projection } }
    else { ConvertFrom-PqLastJsonLine $r.stdout }
    if ($r.code -ne 0 -or -not $parsed.ok) {
        return @{ ok = $false; payload = $null; code = $r.code; error = 'PickerFailed'; message = $stderr; ms = $r.ms }
    }
    return @{ ok = $true; payload = $parsed.value; code = $r.code; error = $null; message = $null; ms = $r.ms }
}

function Get-PqPayloadIds($Items) {
    return @(foreach ($x in @($Items)) {
            if ($null -eq $x) { continue }
            if ($x -is [string]) { $x } elseif ($null -ne $x.PSObject.Properties['id']) { [string]$x.id }
        })
}

function Get-PqPayloadProp($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

function Get-PqAutoSkipEntry($Payload, [string]$Id) {
    foreach ($s in @(Get-PqPayloadList $Payload 'auto_skipped')) {
        if ($null -eq $s) { continue }
        if ([string](Get-PqPayloadProp $s 'id' '') -ceq $Id) {
            $detail = [string](Get-PqPayloadProp $s 'detail' '')
            return @{
                reason = [string](Get-PqPayloadProp $s 'reason' '')
                detail = $(if ($detail) { $detail } else { $null })
            }
        }
    }
    return $null
}

function Get-PqAutoSkipReason($Payload, [string]$Id) {
    $entry = Get-PqAutoSkipEntry $Payload $Id
    if ($null -eq $entry) { return $null }
    return $entry.reason
}

function Get-PqLeasedDetail($Payload, [string]$Id) {
    foreach ($l in @(Get-PqPayloadList $Payload 'leased_ids')) {
        if ($null -eq $l -or $l -is [string]) { continue }
        if ([string](Get-PqPayloadProp $l 'id' '') -ceq $Id) {
            $sessionId = [string](Get-PqPayloadProp $l 'sessionId' '')
            $hostName = [string](Get-PqPayloadProp $l 'host' '')
            $reason = [string](Get-PqPayloadProp $l 'reason' '')
            $lastSeen = Get-PqPayloadProp $l 'last_seen_minutes' $null
            if ($null -eq $lastSeen) { $lastSeen = Get-PqPayloadProp $l 'lastSeenMinutes' $null }
            if (-not $sessionId -and -not $hostName -and -not $reason -and $null -eq $lastSeen) { return $null }
            return @{
                sessionId         = $sessionId
                host              = $hostName
                reason            = $reason
                last_seen_minutes = $lastSeen
            }
        }
    }
    return $null
}

function Test-PqStageSkipReason([string]$Reason) {
    return ($Reason -ceq 'stage-release-prep' -or $Reason -ceq 'stage-release-prep-docs' -or $Reason -ceq 'stage-after-release' -or $Reason -ceq 'finishing-new-epic')
}

function Test-PqAllowedSkipReason([string]$Reason, [bool]$AllowStageHeld, [bool]$AllowFinishingNewEpic) {
    if (-not $Reason) { return $false }
    if ($AllowStageHeld -and (Test-PqStageSkipReason $Reason)) { return $true }
    if ($AllowFinishingNewEpic -and $Reason -ceq 'finishing-new-epic') { return $true }
    return $false
}

function Get-PqPayloadList($Payload, [string]$Name) {
    if ($null -eq $Payload) { return @() }
    if ($Payload -is [Collections.IDictionary]) {
        if (-not $Payload.Contains($Name) -or $null -eq $Payload[$Name]) { return @() }
        return @($Payload[$Name])
    }
    $p = $Payload.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return @() }
    return @($p.Value)
}

# True when the picker judged every ranked candidate (spec-next-preflight.ps1 scan_complete, which SZA_PQ_PICKER=1 turns
# on), not only those above its selected ticket. Absent in a payload of an older harness: such a payload answers only
# for the walk down to its head.
function Test-PqPayloadScanComplete($Payload) {
    if ($null -eq $Payload) { return $false }
    $p = $Payload.PSObject.Properties['scan_complete']
    return ($null -ne $p -and $p.Value -eq $true)
}

# The exclusion of a request as the picker normalises it: comma-joined elements split, blanks dropped, ids compared
# without case (the picker's exclude set is a hashtable).
function Get-PqExcludeSet([string[]]$Exclude) {
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($e in @($Exclude)) { foreach ($id in ([string]$e -split ',')) { if ($id.Trim()) { $null = $set.Add($id.Trim()) } } }
    return , $set
}

# Answers a head question from a payload already in hand, without a picker run, when that payload can answer it exactly:
# it must be a complete scan, and it must not have hidden what the question asks about. Returns the Get-PqPickerHead
# shape with ms 0, or $null when the payload cannot answer (the caller then runs the picker).
#
#   -ForceId X: the payload must not have excluded X itself (it then holds X's verdict, which no exclusion changes - an
#   idle hold, an unreleased blocker, an owner gate, a lease are all about X alone). X ranked and in none of auto_skipped,
#   malformed and claim_lost is offered: the picker run with every id above X excluded - what this used to cost - would
#   select it. head is then X's ranked entry (id, name, status, priority: what the rank reads of a head).
#   No -ForceId: the payload's exclusion must be a subset of the question's (an id it excluded has no verdict in it).
#   The head is the first ranked id the question does not exclude and the payload did not refuse - the walk the picker
#   would make - and the payload's own selected ticket when that is the one.
function Resolve-PqHeadFromPayload {
    param($Payload, [string[]]$Exclude, [string]$ForceId, [switch]$AllowStageHeld, [switch]$AllowFinishingNewEpic)
    if (-not (Test-PqPayloadScanComplete $Payload)) { return $null }
    $want = Get-PqExcludeSet $Exclude
    $had = Get-PqExcludeSet ([string[]]@(Get-PqPayloadIds (Get-PqPayloadList $Payload 'excluded_ids')))
    $refused = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in @(Get-PqPayloadIds (Get-PqPayloadList $Payload 'auto_skipped')) + @(Get-PqPayloadIds (Get-PqPayloadList $Payload 'malformed')) +
        @(Get-PqPayloadIds (Get-PqPayloadList $Payload 'claim_lost'))) { $null = $refused.Add([string]$id) }
    $ranked = @(Get-PqPayloadList $Payload 'ranked' | Where-Object { $null -ne $_ })
    $selected = $Payload.selected
    $selectedId = if ($null -ne $selected) { [string]$selected.id } else { '' }

    if ($ForceId) {
        if ($had.Contains($ForceId)) { return $null }
        $answer = { param($head, $why, $detail = $null, $lease = $null) @{ ok = $true; head = $head; payload = $Payload; why = $why; detail = $detail; lease = $lease; error = $null; ms = 0 } }
        if ($want.Contains($ForceId)) { return (& $answer $null 'excluded') }
        if ($selectedId -ceq $ForceId) { return (& $answer $selected $null) }
        if (@(Get-PqPayloadIds (Get-PqPayloadList $Payload 'leased_ids')) -ccontains $ForceId) {
            $lease = Get-PqLeasedDetail $Payload $ForceId
            return (& $answer $null 'leased' $null $lease)
        }
        $entry = $null
        foreach ($r in $ranked) { if ([string](Get-PqPayloadIds @($r)) -ceq $ForceId) { $entry = $r; break } }
        if ($null -eq $entry) {
            $why = if (@(Get-PqPayloadIds (Get-PqPayloadList $Payload 'malformed')) -ccontains $ForceId) { 'malformed' } else { 'notRanked' }
            return (& $answer $null $why)
        }
        $skip = Get-PqAutoSkipEntry $Payload $ForceId
        if ($null -ne $skip -and $skip.reason -and -not (Test-PqAllowedSkipReason $skip.reason ([bool]$AllowStageHeld) ([bool]$AllowFinishingNewEpic))) {
            return (& $answer $null $skip.reason $skip.detail $null)
        }
        if (@(Get-PqPayloadIds (Get-PqPayloadList $Payload 'malformed')) -ccontains $ForceId) { return (& $answer $null 'malformed') }
        if (@(Get-PqPayloadIds (Get-PqPayloadList $Payload 'claim_lost')) -ccontains $ForceId) { return (& $answer $null 'leased') }
        return (& $answer $entry $null)
    }

    foreach ($id in $had) { if (-not $want.Contains($id)) { return $null } }
    $head = $null
    $live = 0
    foreach ($r in $ranked) {
        $id = [string](Get-PqPayloadIds @($r))
        if ($want.Contains($id)) { continue }
        $live++
        if ($null -ne $head -or $refused.Contains($id)) { continue }
        $head = if ($id -ceq $selectedId) { $selected } else { $r }
    }
    $copy = $Payload.PSObject.Copy()
    $copy.selected = $head
    if ($null -ne $copy.PSObject.Properties['selected_none_reason']) {
        $leasedLeft = @(Get-PqPayloadIds (Get-PqPayloadList $Payload 'leased_ids') | Where-Object { -not $want.Contains([string]$_) }).Count
        $lostLeft = @(Get-PqPayloadIds (Get-PqPayloadList $Payload 'claim_lost') | Where-Object { -not $want.Contains([string]$_) }).Count
        $copy.selected_none_reason = if ($null -ne $head) { $null }
        elseif ([int]$Payload.eligible_count -eq 0) { 'queue-exhausted' }
        elseif ($live -eq $lostLeft -and ($leasedLeft + $lostLeft) -gt 0) { 'all-leased' }
        else { 'no-candidate' }
    }
    return @{ ok = $true; head = $head; payload = $copy; why = $null; detail = $null; lease = $null; error = $null; ms = 0 }
}

function Get-PqPickerHead {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [string[]]$Exclude,
        [string]$ForceId,
        [string]$HarnessRoot,
        [int]$TimeoutSeconds = 300,
        [hashtable]$Cache,
        [switch]$RankProjection,
        [switch]$AllowStageHeld,
        [switch]$AllowFinishingNewEpic
    )
    $cacheRepo = if ($RankProjection) { "$RepoPath|<rank>" } else { $RepoPath }
    # -Cache keeps the unforced run per (repository, exclusion) for one rank: every ticket row of a repository asks the
    # same first question, and a queue whose blocked rows pile up above the head paid one child per row (a night of
    # 2026-10-29 spent 15 minutes a pass ranking 58 such rows).
    $ck = "$cacheRepo|$(@($Exclude) -join ',')"
    # A complete-scan payload (Resolve-PqHeadFromPayload) judged every ranked ticket of the repository, so any earlier one
    # of this rank answers a later question - another row's ticket, or the head under a grown exclusion - without a new
    # child. One picker run per repository per rank is then the whole cost; before 2026-11-13 a rank of the portfolio
    # queue made 167-190 of them (100-170 s), most of them a second run per row with every id above the row excluded.
    $completeKey = "$cacheRepo|<complete>"
    if ($null -ne $Cache -and -not $Cache.ContainsKey($ck) -and $Cache.ContainsKey($completeKey)) {
        foreach ($known in @($Cache[$completeKey])) {
            $answer = Resolve-PqHeadFromPayload -Payload $known -Exclude $Exclude -ForceId $ForceId -AllowStageHeld:$AllowStageHeld -AllowFinishingNewEpic:$AllowFinishingNewEpic
            if ($null -ne $answer) { return $answer }
        }
    }
    # A forced row asks whether ONE ticket is offerable. Whether it is ranked at all, auto-skipped (idle hold, unreleased
    # blocker, owner gate), leased or malformed does not depend on what else is excluded, so any earlier run of this
    # repository in the same rank answers a "no" without a new child. Measured 2026-11-13: every refused head grew the
    # exclusion, and each growth re-ran the picker for every later row of that repository (2-5 s a row). This is the
    # path of a payload that is not a complete scan; a complete one has answered above.
    $anyKey = "$cacheRepo|<any>"
    if ($ForceId -and $null -ne $Cache -and -not $Cache.ContainsKey($ck) -and $Cache.ContainsKey($anyKey)) {
        $known = $Cache[$anyKey].payload
        if ($null -ne $known) {
            $kRanked = @(Get-PqPayloadIds (Get-PqPayloadList $known 'ranked'))
            $kWhy = $null
            $kDetail = $null
            $kLease = $null
            if ((Get-PqPayloadIds (Get-PqPayloadList $known 'leased_ids')) -ccontains $ForceId) {
                $kWhy = 'leased'
                $kLease = Get-PqLeasedDetail $known $ForceId
            }
            elseif ($kRanked -cnotcontains $ForceId) {
                $kWhy = if ((Get-PqPayloadIds (Get-PqPayloadList $known 'malformed')) -ccontains $ForceId) { 'malformed' } else { 'notRanked' }
            }
            else {
                $kSkip = Get-PqAutoSkipEntry $known $ForceId
                if ($null -ne $kSkip) { $kWhy = $kSkip.reason; $kDetail = $kSkip.detail }
            }
            if ($kWhy -and -not (Test-PqAllowedSkipReason $kWhy ([bool]$AllowStageHeld) ([bool]$AllowFinishingNewEpic))) {
                return @{ ok = $true; head = $null; payload = $known; why = $kWhy; detail = $kDetail; lease = $kLease; error = $null; ms = 0 }
            }
        }
    }
    if ($null -ne $Cache -and $Cache.ContainsKey($ck)) { $first = $Cache[$ck] }
    else {
        $first = Invoke-PqPicker -RepoPath $RepoPath -Exclude $Exclude -HarnessRoot $HarnessRoot -TimeoutSeconds $TimeoutSeconds -RankProjection:$RankProjection
        if ($null -ne $Cache -and $first.ok) {
            $Cache[$ck] = $first
            $Cache[$anyKey] = $first
            if (Test-PqPayloadScanComplete $first.payload) {
                $Cache[$completeKey] = @(@($Cache[$completeKey]) + @($first.payload) | Where-Object { $null -ne $_ })
            }
        }
    }
    if (-not $first.ok) { return @{ ok = $false; head = $null; payload = $null; why = 'pickerFailed'; detail = $null; lease = $null; error = $first.error; ms = $first.ms } }
    $payload = $first.payload
    if (-not $ForceId) { return @{ ok = $true; head = $payload.selected; payload = $payload; why = $null; detail = $null; lease = $null; error = $null; ms = $first.ms } }
    $ms = $first.ms
    if ($null -ne $payload.selected -and [string]$payload.selected.id -ceq $ForceId) {
        return @{ ok = $true; head = $payload.selected; payload = $payload; why = $null; detail = $null; lease = $null; error = $null; ms = $ms }
    }
    if ((Get-PqPayloadIds (Get-PqPayloadList $payload 'leased_ids')) -ccontains $ForceId) {
        $lease = Get-PqLeasedDetail $payload $ForceId
        return @{ ok = $true; head = $null; payload = $payload; why = 'leased'; detail = $null; lease = $lease; error = $null; ms = $ms }
    }
    if ((Get-PqPayloadIds (Get-PqPayloadList $payload 'excluded_ids')) -ccontains $ForceId) { return @{ ok = $true; head = $null; payload = $payload; why = 'excluded'; detail = $null; lease = $null; error = $null; ms = $ms } }
    $ranked = @(Get-PqPayloadIds (Get-PqPayloadList $payload 'ranked'))
    $at = [array]::IndexOf([string[]]$ranked, $ForceId)
    if ($at -lt 0) {
        $why = if ((Get-PqPayloadIds (Get-PqPayloadList $payload 'malformed')) -ccontains $ForceId) { 'malformed' } else { 'notRanked' }
        return @{ ok = $true; head = $null; payload = $payload; why = $why; detail = $null; lease = $null; error = $null; ms = $ms }
    }
    $skip = Get-PqAutoSkipEntry $payload $ForceId
    if ($null -ne $skip -and $skip.reason) {
        if (Test-PqAllowedSkipReason $skip.reason ([bool]$AllowStageHeld) ([bool]$AllowFinishingNewEpic)) {
            return @{ ok = $true; head = $payload.ranked[$at]; payload = $payload; why = $null; detail = $null; lease = $null; error = $null; ms = $ms }
        }
        return @{ ok = $true; head = $null; payload = $payload; why = $skip.reason; detail = $skip.detail; lease = $null; error = $null; ms = $ms }
    }
    # A complete scan already holds this ticket's verdict: the second run below would only repeat it.
    $answer = Resolve-PqHeadFromPayload -Payload $payload -Exclude $Exclude -ForceId $ForceId -AllowStageHeld:$AllowStageHeld -AllowFinishingNewEpic:$AllowFinishingNewEpic
    if ($null -ne $answer) { $answer.ms = $ms; return $answer }
    $above = if ($at -gt 0) { $ranked[0..($at - 1)] } else { @() }
    $second = Invoke-PqPicker -RepoPath $RepoPath -Exclude (@($Exclude) + @($above)) -HarnessRoot $HarnessRoot -TimeoutSeconds $TimeoutSeconds -RankProjection:$RankProjection
    $ms += $second.ms
    if (-not $second.ok) { return @{ ok = $false; head = $null; payload = $payload; why = 'pickerFailed'; detail = $null; lease = $null; error = $second.error; ms = $ms } }
    $p2 = $second.payload
    if ($null -ne $p2.selected -and [string]$p2.selected.id -ceq $ForceId) {
        return @{ ok = $true; head = $p2.selected; payload = $payload; why = $null; detail = $null; lease = $null; error = $null; ms = $ms }
    }
    $skip2 = Get-PqAutoSkipEntry $p2 $ForceId
    if ($null -eq $skip2 -or -not $skip2.reason) { $skip2 = Get-PqAutoSkipEntry $payload $ForceId }
    $why = if ($null -ne $skip2) { $skip2.reason } else { $null }
    $detail = if ($null -ne $skip2) { $skip2.detail } else { $null }
    if (Test-PqAllowedSkipReason $why ([bool]$AllowStageHeld) ([bool]$AllowFinishingNewEpic)) {
        return @{ ok = $true; head = $payload.ranked[$at]; payload = $payload; why = $null; detail = $null; lease = $null; error = $null; ms = $ms }
    }
    if (-not $why) { $why = if ((Get-PqPayloadIds (Get-PqPayloadList $p2 'malformed')) -ccontains $ForceId) { 'malformed' } else { 'notOffered' }; $detail = $null }
    return @{ ok = $true; head = $null; payload = $payload; why = $why; detail = $detail; lease = $null; error = $null; ms = $ms }
}

# Every ticket of one repository's ledger, archive included: @{ id = status }, ids compared ordinally - read in process
# when ledger-watch.ps1 is loaded, else from a single child process. $null when the ledger cannot be read in bulk
# (timeout, non-zero exit, unparsable output) - the caller then asks ticket by ticket through Get-PqTicketRecord. One
# child per queue row costs minutes on a queue of a hundred rows.
function Get-PqLedgerStatuses {
    param([Parameter(Mandatory)][string]$RepoPath, [string]$HarnessRoot, [int]$TimeoutSeconds = 120,
        [hashtable]$RankSnapshots, [string]$RepoKey, [switch]$SkipArchive)
    # In process first: the ledger snapshot of ledger-watch.ps1 reads the same two files the profile names, in
    # milliseconds, where the child below costs a pwsh start per repository (about 8 s of every rank over 19 of them).
    # Archive rows read as Archived, which is what the queue reader asks (exists, closed). A snapshot that could not
    # read a file, or a process without ledger-watch.ps1, falls back to the child.
    if (Test-SzaFunction Get-PqLedgerSnapshot) {
        try {
            $paths = $null
            $archiveKey = "archive|$RepoKey"
            $snap = if ($null -ne $RankSnapshots -and $RankSnapshots.ContainsKey($RepoKey) -and
                ($SkipArchive -or -not $RankSnapshots.ContainsKey($archiveKey))) { $RankSnapshots[$RepoKey] }
            else {
                $paths = Get-PqRepoPaths -RepoPath $RepoPath
                Get-PqLedgerSnapshot -Paths $paths -SkipArchive:$SkipArchive
            }
            if ($snap.complete -and $snap.ledgerRead) {
                if ($null -ne $paths -and $null -ne $RankSnapshots -and $RepoKey) {
                    $RankSnapshots[$RepoKey] = $snap
                    if ($SkipArchive) { $RankSnapshots[$archiveKey] = $paths.Archive }
                    else { $RankSnapshots.Remove($archiveKey) }
                }
                $map = [hashtable]::new([StringComparer]::Ordinal)
                foreach ($id in @($snap.tickets.Keys)) { $map[[string]$id] = [string]$snap.tickets[$id].status }
                # TASK-FLOW 0.37: a queue row by an old id reads its ticket's status, not unknownTicket (CANONR-0195 G3).
                $al = $snap.PSObject.Properties['aliases']
                # On an active-only lookup, a former id still needs the archive check in case an exact id is there.
                if (-not $SkipArchive -and $al -and $al.Value -is [Collections.IDictionary]) {
                    foreach ($f in @($al.Value.Keys)) {
                        $t = $snap.tickets[[string]$al.Value[$f]]
                        if ($null -ne $t -and -not $map.ContainsKey([string]$f)) { $map[[string]$f] = [string]$t.status }
                    }
                }
                return $map
            }
        }
        catch { }
    }
    $HarnessRoot = Get-PqHarnessRoot $HarnessRoot
    if (Test-PqOwnHarness $HarnessRoot) {
        $said = Read-PqTicketProgram -RepoPath $RepoPath -Action statuses
        if ($null -ne $said) {
            $map = [hashtable]::new([StringComparer]::Ordinal)
            foreach ($p in $said.statuses.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
            return $map
        }
    }
    $script = Join-Path $HarnessRoot 'spec_catalog\select.ps1'
    $savedOrigin = $env:SZA_CMD_TIMING_ORIGIN
    $env:SZA_CMD_TIMING_ORIGIN = 'runner'
    try { $r = Invoke-PqRepoChild -RepoPath $RepoPath -Script $script -Arguments @('-IncludeArchived', '-Format', 'json') -TimeoutSeconds $TimeoutSeconds }
    catch { return $null }
    finally { $env:SZA_CMD_TIMING_ORIGIN = $savedOrigin }
    if ($r.timedOut -or $r.code -ne 0) { return $null }
    $text = ([string]$r.stdout).Trim()
    if ($text.Length -eq 0) { return $null }
    try { $value = ConvertFrom-Json -InputObject $text -DateKind String -NoEnumerate } catch { return $null }
    $map = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($x in @($value)) {
        if ($null -ne $x -and $null -ne $x.PSObject.Properties['id']) { $map[[string]$x.id] = [string]$x.status }
    }
    return $map
}

function Get-PqTicketRecord {
    param([Parameter(Mandatory)][string]$RepoPath, [Parameter(Mandatory)][string]$Id, [string]$HarnessRoot, [int]$TimeoutSeconds = 120)
    $HarnessRoot = Get-PqHarnessRoot $HarnessRoot
    if (Test-PqOwnHarness $HarnessRoot) {
        $said = Read-PqTicketProgram -RepoPath $RepoPath -Action record -Arguments @{ id = $Id }
        if ($null -ne $said -and $null -ne $said.record) { return $said.record }
    }
    $script = Join-Path $HarnessRoot 'spec_catalog\select.ps1'
    $savedOrigin = $env:SZA_CMD_TIMING_ORIGIN
    $env:SZA_CMD_TIMING_ORIGIN = 'runner'
    try { $r = Invoke-PqRepoChild -RepoPath $RepoPath -Script $script -Arguments @('-Id', $Id, '-IncludeArchived', '-Format', 'json') -TimeoutSeconds $TimeoutSeconds }
    catch { return $null }
    finally { $env:SZA_CMD_TIMING_ORIGIN = $savedOrigin }
    if ($r.timedOut -or $r.code -ne 0) { return $null }
    $text = ([string]$r.stdout).Trim()
    if ($text.Length -eq 0) { return $null }
    try { $value = ConvertFrom-Json -InputObject $text -DateKind String -NoEnumerate } catch { return $null }
    foreach ($x in @($value)) { if ($null -ne $x -and [string]$x.id -ceq $Id) { return $x } }
    return $null
}
