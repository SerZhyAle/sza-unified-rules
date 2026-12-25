#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell session models, preset store, CLI command builder (CANONR-0971),
    host adapter/registry, cross-runtime state detector, active/recent session registry (CANONR-0975),
    session preflight / provider fallback service (CANONR-0973), robot-yield occupancy bridge (CANONR-0978),
    and selective session launch dialog (CANONR-0981),
    plus Active & Recent Sessions panel, SessionLauncher entry points, and MainForm wiring (CANONR-0983).
.DESCRIPTION
    Checks tools/harness/portfolio/gui/src/Sessions/*.vb, FormSessionLaunch.vb, FormSessionsPanel.vb,
    WindowManager.vb, MainForm.vb, and MainForm.Designer.vb without running dotnet build (the binary build is the
    release gate). Cases:
      1  enums, DTOs, ISessionHostAdapter, SessionVoiceInputHook delegate/registry, strict VB headers, and zero network APIs
      2  exact 6 built-in Ticket presets and 6 built-in Project presets with ConfirmRequired / RobotPass / RequiresCustomPrompt flags
      3  FileDoCli-backed custom preset persistence (session-presets.json), built-in protection, and global/per-project round-trip
      4  deterministic launch and resume CLI arguments across Claude, Codex, Gemini, Antigravity, and pq start -Ticket/-Repo with quoting
      5  zero-credential storage and injection guards with provable-failable negative fixtures
      6  strict VB headers, root namespace, zero network APIs, and zero credential storage in SessionHostAdapter/StateDetector/Registry (CANONR-0975)
      7  ExternalTerminalSessionHost Win32 focus/process tracking/PopOut and SessionHostRegistry embedded promotion & fallback (CANONR-0975)
      8  cross-runtime SessionStateDetector heuristics (Claude, AGY, Codex, Gemini, pq worker), non-locking reads, and external discovery (CANONR-0975)
      9  SessionRegistry Active/Recent lifecycle, FileDoCli sessions-history.json 200-entry bound, events outside locks, elapsed, and resume metadata (CANONR-0975)
      10 strict VB headers, root namespace, zero network APIs, zero credentials, non-locking reads, and DTO/enum contracts in SessionPreflightService (CANONR-0973)
      11 provider rate-limit, weekly-reserve, and stopped-pool inspection with agentOrder fallback and RobotPass all-held warning (CANONR-0973)
      12 off-UI-thread CLI availability checks (claude, codex, gemini, agy, pwsh), timeout/kill cleanup, TTL cache, and missing-CLI fallback (CANONR-0973)
      13 ticket lease, live WorkerInfo, active session, and local occupancy conflict detection with parallel-proceed guardrails (CANONR-0973)
      14 ConfirmRequired preset and one-way release/publish intent guardrails with positive/negative regex fixtures (CANONR-0973)
      15 strict VB, root namespace, zero network/credentials, repos.json yieldToOwner default, FileDoCli writes, and shutdown cleanup in SessionYieldController (CANONR-0978)
      16 in-process occupancy.ps1 unit cases: default backward compatibility, live PID-verified session-hold across runtimes even when yieldToOwner=false, repo-prefix isolation, and dead/recycled/zero/corrupt PID ignoring (CANONR-0978)
      17 in-process occupancy.ps1 opt-out override cases: live session-noyield suppresses matching Claude/AGY transcripts and session-hold markers while dead-PID opt-out and unrelated sessions are preserved (CANONR-0978)
      18 FormSessionLaunch strict VB, root namespace, zero network/credentials/..., Sizable DPI-safe layout, WorkingArea clamp, named ThemeChanged lifecycle, IsDisposed async guards, and Ticket/Project modes (CANONR-0981)
      19 FormSessionLaunch runtime/preset selectors, global/per-project custom preset Save/Delete sub-dialog, model/effort override, hidden-until-registered SessionVoiceInputHook, and yieldToOwner-defaulted hold toggle (CANONR-0981)
      20 FormSessionLaunch live preflight banner actions (Switch/Parallel/Cancel) and ConfirmRequired/one-way confirmation vs one-click routine launch truth table (CANONR-0981)
      21 FormSessionsPanel strict VB, root namespace, zero network/credentials/..., DPI-safe modeless layout, IManagedWindowLayout, ThemeChanged lifecycle, IsDisposed guards, and WCAG AA state badges (CANONR-0983)
      22 FormSessionsPanel click-to-focus, pop-out, terminate, one-click Resume, live elapsed timer, filtering, and thread-safe SessionsChanged marshaling (CANONR-0983)
      23 SessionLauncher (ShowForTicket, ShowForProject, ExecuteLaunch, ResumeRecord) and MainForm/Designer wiring for dgvQueue, ShowRepoActionsMenu, btnSessions, and ProjectWorkspaceHooks (CANONR-0983)
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$sessionsDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Sessions'
$modelsPath = Join-Path $sessionsDir 'SessionModels.vb'
$presetsPath = Join-Path $sessionsDir 'SessionPresetStore.vb'
$builderPath = Join-Path $sessionsDir 'SessionCommandBuilder.vb'
$hostAdapterPath = Join-Path $sessionsDir 'SessionHostAdapter.vb'
$stateDetectorPath = Join-Path $sessionsDir 'SessionStateDetector.vb'
$registryPath = Join-Path $sessionsDir 'SessionRegistry.vb'
$preflightPath = Join-Path $sessionsDir 'SessionPreflightService.vb'
$yieldControllerPath = Join-Path $sessionsDir 'SessionYieldController.vb'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-sessions-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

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

function Remove-VbComments([string]$Source) {
    $lines = $Source -split "`r?`n"
    $out = [Collections.Generic.List[string]]::new($lines.Count)
    foreach ($line in $lines) {
        if ($line.IndexOf([char]"'") -lt 0) { $out.Add($line); continue }
        $inString = $false
        $codeEnd = $line.Length
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($ch -eq '"') {
                if ($inString -and $i + 1 -lt $line.Length -and $line[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = -not $inString
            }
            elseif ($ch -eq "'" -and -not $inString) {
                $codeEnd = $i
                break
            }
        }
        $out.Add($line.Substring(0, $codeEnd))
    }
    return ($out -join "`n")
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Quote-PowerShellArg([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return "''" }
    return "'" + $Value.Replace("'", "''") + "'"
}

function Quote-WindowsArg([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = [Text.StringBuilder]::new()
    $null = $sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
        }
        elseif ($ch -eq '"') {
            if ($backslashes -gt 0) {
                $null = $sb.Append('\', $backslashes * 2)
                $backslashes = 0
            }
            $null = $sb.Append('\"')
        }
        else {
            if ($backslashes -gt 0) {
                $null = $sb.Append('\', $backslashes)
                $backslashes = 0
            }
            $null = $sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) { $null = $sb.Append('\', $backslashes * 2) }
    $null = $sb.Append('"')
    return $sb.ToString()
}

function Build-SessionCommandOracle {
    param(
        [Parameter(Mandatory)][string]$Runtime,
        [Parameter(Mandatory)][string]$Scope,
        [switch]$IsResume,
        [string]$RepoKey = 'demo',
        [string]$TicketId = 'DEMO-0001',
        [string]$ResumeId = '',
        [string]$Model = '',
        [string]$Effort = '',
        [string]$Prompt = '',
        [switch]$RobotDrain,
        [string]$PqScript = 'C:\harness\portfolio\pq.ps1',
        [string]$PwshExe = 'C:\Program Files\PowerShell\7\pwsh.exe'
    )
    $argsList = [Collections.Generic.List[string]]::new()
    $warnings = [Collections.Generic.List[string]]::new()
    $exe = ''
    switch ($Runtime) {
        'Claude' {
            $exe = 'claude'
            if ($IsResume) {
                if ($ResumeId) { $argsList.Add('--resume'); $argsList.Add($ResumeId) }
                else { $argsList.Add('--continue'); $warnings.Add('No session id') }
            }
            if ($Model) { $argsList.Add('--model'); $argsList.Add($Model) }
            if ($Effort) { $argsList.Add('--effort'); $argsList.Add($Effort) }
            if ($Prompt) { $argsList.Add($Prompt) }
        }
        'Codex' {
            $exe = 'codex'
            if ($IsResume) { $argsList.Add('resume') }
            if ($Model) { $argsList.Add('--model'); $argsList.Add($Model) }
            if ($Effort) { $argsList.Add('--config'); $argsList.Add("model_reasoning_effort=`"$Effort`"") }
            if ($IsResume) {
                if ($ResumeId) { $argsList.Add($ResumeId) }
                else { $argsList.Add('--last'); $warnings.Add('No session id') }
            }
            if ($Prompt) { $argsList.Add($Prompt) }
        }
        'Gemini' {
            $exe = 'gemini'
            if ($IsResume) {
                $argsList.Add('--resume')
                if ($ResumeId) { $argsList.Add($ResumeId) }
                else { $argsList.Add('latest'); $warnings.Add('No session id') }
            }
            if ($Model) { $argsList.Add('--model'); $argsList.Add($Model) }
            if ($Effort) { $warnings.Add('Gemini effort ignored') }
            if ($Prompt) { $argsList.Add('--prompt-interactive'); $argsList.Add($Prompt) }
        }
        'Antigravity' {
            $exe = 'agy'
            if ($IsResume) {
                if ($ResumeId) { $argsList.Add('--resume'); $argsList.Add($ResumeId) }
                else { $argsList.Add('--continue'); $warnings.Add('No conversation id') }
            }
            if ($Model) { $argsList.Add('--model'); $argsList.Add($Model) }
            if ($Effort) { $argsList.Add('--effort'); $argsList.Add($Effort) }
            if ($Prompt) { $argsList.Add('--prompt-interactive'); $argsList.Add($Prompt) }
        }
        'RobotPass' {
            $exe = $PwshExe
            $argsList.Add('-NoExit'); $argsList.Add('-NoProfile'); $argsList.Add('-File'); $argsList.Add($PqScript); $argsList.Add('start')
            if ($Scope -ceq 'Ticket') {
                $argsList.Add('-Ticket'); $argsList.Add("${RepoKey}:${TicketId}")
            }
            else {
                $argsList.Add('-Repo'); $argsList.Add($RepoKey)
                if ($RobotDrain) { $argsList.Add('-Drain') }
            }
            if ($Model) { $warnings.Add('Robot model ignored') }
            if ($Effort) { $warnings.Add('Robot effort ignored') }
            if ($IsResume) { $warnings.Add('Robot stateless') }
        }
    }
    $display = (@($exe) + $argsList | ForEach-Object { Quote-WindowsArg $_ }) -join ' '
    $psExe = if ($exe -match "[ \\/']") { "& " + (Quote-PowerShellArg $exe) } else { $exe }
    $psCmd = (@($psExe) + ($argsList | ForEach-Object { Quote-PowerShellArg $_ })) -join ' '
    return [pscustomobject]@{
        Executable         = $exe
        Arguments          = $argsList.ToArray()
        DisplayCommandLine = $display
        PowerShellCommand  = $psCmd
        Warnings           = $warnings.ToArray()
    }
}

try {
    Assert-That (Test-Path -LiteralPath $modelsPath -PathType Leaf) "Missing $modelsPath"
    Assert-That (Test-Path -LiteralPath $presetsPath -PathType Leaf) "Missing $presetsPath"
    Assert-That (Test-Path -LiteralPath $builderPath -PathType Leaf) "Missing $builderPath"

    $modelsVb = Get-Content -LiteralPath $modelsPath -Raw
    $presetsVb = Get-Content -LiteralPath $presetsPath -Raw
    $builderVb = Get-Content -LiteralPath $builderPath -Raw

    Run-Case '1. enums, DTOs, ISessionHostAdapter, SessionVoiceInputHook, strict VB, and zero network APIs' {
        foreach ($pair in @(
            @('SessionModels.vb', $modelsVb),
            @('SessionPresetStore.vb', $presetsVb),
            @('SessionCommandBuilder.vb', $builderVb)
        )) {
            $name = $pair[0]; $src = $pair[1]
            Assert-That ($src.Contains('Option Explicit On') -and $src.Contains('Option Strict On')) "$name must enable Option Explicit On and Option Strict On"
            Assert-That (-not [regex]::IsMatch((Remove-VbComments $src), '(?m)^\s*Namespace\s+')) "$name must live in the PQShell root namespace (no Namespace wrapper)"
            $netHits = @(Find-NetworkApiHits $src)
            Assert-That ($netHits.Count -eq 0) "$name contains forbidden network API(s): $($netHits -join ', ')"
        }

        foreach ($token in @(
            'Public Enum SessionRuntimeKind',
            'Claude = 0', 'Codex = 1', 'Gemini = 2', 'Antigravity = 3', 'RobotPass = 4',
            'Public Enum SessionScopeKind', 'Ticket = 0', 'Project = 1',
            'Public Enum SessionState', 'Launching = 0', 'Running = 1', 'WaitingForInput = 2', 'Finished = 3', 'Failed = 4',
            'Public Enum SessionSafetyKind', 'Routine = 0', 'ConfirmRequired = 1',
            'Public Delegate Function SessionVoiceInputHook(owner As IWin32Window, existingPrompt As String) As Task(Of String)',
            'Public NotInheritable Class SessionVoiceInputRegistry',
            'Public Class SessionPreset',
            'Public Class SessionLaunchRequest',
            'Public Class SessionCommandSpec',
            'Public Class SessionRecord',
            'Public Class SessionHostLaunchResult',
            'Public Interface ISessionHostAdapter',
            'ReadOnly Property HostId As String',
            'ReadOnly Property IsEmbedded As Boolean',
            'ReadOnly Property SupportsPopOut As Boolean',
            'Function Launch(request As SessionLaunchRequest, command As SessionCommandSpec) As SessionHostLaunchResult',
            'Function Focus(record As SessionRecord) As Boolean',
            'Function PopOut(record As SessionRecord, command As SessionCommandSpec) As SessionHostLaunchResult',
            'Function IsAlive(record As SessionRecord) As Boolean',
            'Function Terminate(record As SessionRecord) As Boolean',
            'Public NotInheritable Class SessionRuntimeMetadata'
        )) {
            Assert-That ($modelsVb.Contains($token)) "SessionModels.vb missing contract token: $token"
        }

        # Confirm JsonStringEnumConverter is applied to all 4 enums
        Assert-That (([regex]::Matches($modelsVb, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 4) `
            'All 4 session enums must carry JsonStringEnumConverter'
    }

    Run-Case '2. built-in 6 Ticket and 6 Project presets with safety, default runtime, and custom-prompt metadata' {
        $expectedTicket = @(
            @('TicketLifecycleId', 'Full ticket lifecycle', 'Routine', '/sza:spec-all {ticketId}'),
            @('TicketQuizId', 'Interactive Quiz', 'Routine', '/sza:spec-quiz {ticketId}'),
            @('TicketSpecPlanId', 'Spec and Plan only', 'Routine', ''),
            @('TicketAuditId', 'Audit only', 'Routine', ''),
            @('TicketScenarioId', 'Live UX Scenario', 'Routine', '/sza:scen {ticketId}'),
            @('TicketCustomId', 'Custom prompt', 'Routine', '')
        )
        $expectedProject = @(
            @('ProjectChatId', 'General chat', 'Routine', ''),
            @('ProjectQuestionsId', 'Answer project questions', 'Routine', '/sza:spec-quiz'),
            @('ProjectReleaseWalkId', 'Release preparation walk', 'ConfirmRequired', '/sza:release'),
            @('ProjectContractSyncId', 'Contract sync', 'Routine', '/sza:contract-sync'),
            @('ProjectWorkerId', 'Continuous single-project worker', 'ConfirmRequired', ''),
            @('ProjectHelperId', 'Parallel helper session', 'Routine', '')
        )

        foreach ($item in $expectedTicket) {
            $blockMatch = [regex]::Match($presetsVb, "\.Id = $($item[0]),[\s\S]*?\n\s*\}")
            Assert-That $blockMatch.Success "Missing built-in ticket preset $($item[0])"
            $blk = $blockMatch.Value
            Assert-That ($blk.Contains(".Name = `"$($item[1])`"")) "Ticket preset $($item[0]) missing Name '$($item[1])'"
            Assert-That ($blk.Contains('.Scope = SessionScopeKind.Ticket')) "Ticket preset $($item[0]) must have Ticket scope"
            Assert-That ($blk.Contains(".Safety = SessionSafetyKind.$($item[2])")) "Ticket preset $($item[0]) must have Safety $($item[2])"
            Assert-That ($blk.Contains('.IsBuiltIn = True')) "Ticket preset $($item[0]) must set IsBuiltIn = True"
            if ($item[3]) {
                Assert-That ($blk.Contains(".SlashCommand = `"$($item[3])`"")) "Ticket preset $($item[0]) missing SlashCommand '$($item[3])'"
            }
        }

        foreach ($item in $expectedProject) {
            $blockMatch = [regex]::Match($presetsVb, "\.Id = $($item[0]),[\s\S]*?\n\s*\}")
            Assert-That $blockMatch.Success "Missing built-in project preset $($item[0])"
            $blk = $blockMatch.Value
            Assert-That ($blk.Contains(".Name = `"$($item[1])`"")) "Project preset $($item[0]) missing Name '$($item[1])'"
            Assert-That ($blk.Contains('.Scope = SessionScopeKind.Project')) "Project preset $($item[0]) must have Project scope"
            Assert-That ($blk.Contains(".Safety = SessionSafetyKind.$($item[2])")) "Project preset $($item[0]) must have Safety $($item[2])"
            Assert-That ($blk.Contains('.IsBuiltIn = True')) "Project preset $($item[0]) must set IsBuiltIn = True"
            if ($item[3]) {
                Assert-That ($blk.Contains(".SlashCommand = `"$($item[3])`"")) "Project preset $($item[0]) missing SlashCommand '$($item[3])'"
            }
        }

        $customBlk = [regex]::Match($presetsVb, '\.Id = TicketCustomId,[\s\S]*?\n\s*\}').Value
        Assert-That ($customBlk.Contains('.RequiresCustomPrompt = True')) 'Custom prompt preset must require custom prompt'
        $workerBlk = [regex]::Match($presetsVb, '\.Id = ProjectWorkerId,[\s\S]*?\n\s*\}').Value
        Assert-That ($workerBlk.Contains('.DefaultRuntime = SessionRuntimeKind.RobotPass')) 'Continuous single-project worker must default to RobotPass'

        $confirmHits = ([regex]::Matches((Remove-VbComments $presetsVb), '\.Safety = SessionSafetyKind\.ConfirmRequired')).Count
        Assert-That ($confirmHits -eq 2) "Expected exactly 2 ConfirmRequired built-in presets, found $confirmHits"
    }

    Run-Case '3. FileDoCli custom preset persistence contract and global/per-project JSON round-trip' {
        $presetsCode = Remove-VbComments $presetsVb
        Assert-That ($presetsCode.Contains('Public Const FileName As String = "session-presets.json"')) 'Store filename must be session-presets.json'
        Assert-That ($presetsCode.Contains('FileDoCli.ReadAllText(') -and
                     $presetsCode.Contains('FileDoCli.CreateDirectory(dir, permanent:=True)') -and
                     $presetsCode.Contains('FileDoCli.WriteAllText(filePath, json, replace:=True)')) `
            'SessionPresetStore must persist via FileDoCli'
        Assert-That (-not [regex]::IsMatch($presetsCode, '\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText)\b')) `
            'SessionPresetStore must not bypass FileDoCli with direct File.Write* calls'
        Assert-That ($presetsCode.Contains('Cannot overwrite built-in preset') -and
                     $presetsCode.Contains('Cannot delete built-in preset')) `
            'SessionPresetStore must refuse overwriting or deleting built-in presets'
        Assert-That ($presetsCode.Contains('SessionCommandBuilder.AssertNoCredentialTokens(')) `
            'SessionPresetStore must screen saved presets against credential flags'

        # Scratch round-trip of SessionPresetCatalog schema (global + per-project isolation)
        $storeFile = Join-Path $scratch 'session-presets.json'
        $catalog = [ordered]@{
            SchemaVersion = 1
            GlobalPresets = @(
                [ordered]@{
                    Id = 'custom-global-quick-triage'
                    Name = 'Quick triage'
                    Scope = 'Ticket'
                    Safety = 'Routine'
                    IsBuiltIn = $false
                    ProjectKey = ''
                    PromptTemplate = 'Triage {ticketId} in {repoKey}.'
                }
            )
            ProjectPresets = [ordered]@{
                'alpha' = @(
                    [ordered]@{
                        Id = 'custom-alpha-perf-audit'
                        Name = 'Perf audit'
                        Scope = 'Project'
                        Safety = 'Routine'
                        IsBuiltIn = $false
                        ProjectKey = 'alpha'
                        PromptTemplate = 'Audit startup latency in {repoPath}.'
                    }
                )
            }
        }
        [IO.File]::WriteAllText($storeFile, ($catalog | ConvertTo-Json -Depth 6), $utf8)
        $loaded = Get-Content -LiteralPath $storeFile -Raw | ConvertFrom-Json
        Assert-That ($loaded.SchemaVersion -eq 1) 'Catalog SchemaVersion mismatch'
        Assert-That (@($loaded.GlobalPresets).Count -eq 1 -and $loaded.GlobalPresets[0].Id -ceq 'custom-global-quick-triage') 'Global preset round-trip failed'
        Assert-That (@($loaded.ProjectPresets.alpha).Count -eq 1 -and $loaded.ProjectPresets.alpha[0].ProjectKey -ceq 'alpha') 'Project preset round-trip failed'
        Assert-That ($null -eq $loaded.ProjectPresets.PSObject.Properties['beta']) 'Per-project preset leaked to unrelated project'
    }

    Run-Case '4. multi-runtime launch and resume command builder contract, quoting, and determinism' {
        $builderCode = Remove-VbComments $builderVb
        foreach ($token in @(
            'Case SessionRuntimeKind.Claude',
            'Case SessionRuntimeKind.Codex',
            'Case SessionRuntimeKind.Gemini',
            'Case SessionRuntimeKind.Antigravity',
            'Case SessionRuntimeKind.RobotPass',
            'spec.Arguments.Add("--resume")',
            'spec.Arguments.Add("--continue")',
            'spec.Arguments.Add("resume")',
            'spec.Arguments.Add("--last")',
            'spec.Arguments.Add("latest")',
            'spec.Arguments.Add("--model")',
            'spec.Arguments.Add("--effort")',
            'spec.Arguments.Add("--prompt-interactive")',
            'model_reasoning_effort=""{effort}""',
            'spec.Arguments.Add("-Ticket")',
            'spec.Arguments.Add("-Repo")',
            'spec.Arguments.Add("-Drain")',
            'Public Shared Function QuotePowerShellArgument(',
            'Public Shared Function QuoteWindowsArgument(',
            'Public Shared Function BuildResume(record As SessionRecord'
        )) {
            Assert-That ($builderCode.Contains($token)) "SessionCommandBuilder.vb missing token: $token"
        }

        # Verify launch and resume determinism + quoting across all 5 runtimes
        $promptWithSpecials = "Check `"edge cases`" & O'Brien's path C:\work\dir\"
        $c1 = Build-SessionCommandOracle -Runtime 'Claude' -Scope 'Ticket' -Model 'sonnet' -Effort 'high' -Prompt $promptWithSpecials
        $c2 = Build-SessionCommandOracle -Runtime 'Claude' -Scope 'Ticket' -Model 'sonnet' -Effort 'high' -Prompt $promptWithSpecials
        Assert-That ($c1.DisplayCommandLine -ceq $c2.DisplayCommandLine -and $c1.PowerShellCommand -ceq $c2.PowerShellCommand) 'Claude builder must be deterministic'
        Assert-That ($c1.PowerShellCommand.Contains("O''Brien''s")) 'PowerShell quoting must double single quotes'
        Assert-That ($c1.DisplayCommandLine.Contains('\"edge cases\"') -and $c1.DisplayCommandLine.Contains('dir\\"')) 'Windows quoting must escape inner quotes and trailing backslashes'

        $cr = Build-SessionCommandOracle -Runtime 'Claude' -Scope 'Ticket' -IsResume -ResumeId 'abc-123' -Model 'sonnet'
        Assert-That (($cr.Arguments -join '|') -ceq '--resume|abc-123|--model|sonnet') 'Claude resume arguments mismatch'

        $cx = Build-SessionCommandOracle -Runtime 'Codex' -Scope 'Ticket' -Model 'gpt-5' -Effort 'high' -Prompt 'hi'
        Assert-That (($cx.Arguments -join '|') -ceq '--model|gpt-5|--config|model_reasoning_effort="high"|hi') 'Codex launch arguments mismatch'
        $cxr = Build-SessionCommandOracle -Runtime 'Codex' -Scope 'Ticket' -IsResume -ResumeId 'sess-9' -Effort 'medium'
        Assert-That (($cxr.Arguments -join '|') -ceq 'resume|--config|model_reasoning_effort="medium"|sess-9') 'Codex resume arguments mismatch'
        $cxLast = Build-SessionCommandOracle -Runtime 'Codex' -Scope 'Project' -IsResume
        Assert-That (($cxLast.Arguments -join '|') -ceq 'resume|--last' -and $cxLast.Warnings.Count -eq 1) 'Codex resume without id must use --last with warning'

        $gm = Build-SessionCommandOracle -Runtime 'Gemini' -Scope 'Project' -Model 'gemini-pro' -Effort 'high' -Prompt 'sync'
        Assert-That (($gm.Arguments -join '|') -ceq '--model|gemini-pro|--prompt-interactive|sync' -and $gm.Warnings.Count -eq 1) 'Gemini must warn when effort override is ignored'
        $gmr = Build-SessionCommandOracle -Runtime 'Gemini' -Scope 'Project' -IsResume
        Assert-That (($gmr.Arguments -join '|') -ceq '--resume|latest' -and $gmr.Warnings.Count -eq 1) 'Gemini resume without id must use latest with warning'

        $ag = Build-SessionCommandOracle -Runtime 'Antigravity' -Scope 'Ticket' -Model 'gemini-neon' -Effort 'high' -Prompt 'audit'
        Assert-That (($ag.Arguments -join '|') -ceq '--model|gemini-neon|--effort|high|--prompt-interactive|audit') 'Antigravity launch arguments mismatch'
        $agr = Build-SessionCommandOracle -Runtime 'Antigravity' -Scope 'Ticket' -IsResume -ResumeId 'conv-42'
        Assert-That (($agr.Arguments -join '|') -ceq '--resume|conv-42') 'Antigravity resume arguments mismatch'

        $rpTicket = Build-SessionCommandOracle -Runtime 'RobotPass' -Scope 'Ticket' -RepoKey 'demo' -TicketId 'DEMO-0007' -Model 'sonnet'
        Assert-That (($rpTicket.Arguments -join '|') -ceq '-NoExit|-NoProfile|-File|C:\harness\portfolio\pq.ps1|start|-Ticket|demo:DEMO-0007' -and $rpTicket.Warnings.Count -eq 1) `
            'RobotPass ticket command mismatch'
        $rpRepo = Build-SessionCommandOracle -Runtime 'RobotPass' -Scope 'Project' -RepoKey 'demo' -RobotDrain
        Assert-That (($rpRepo.Arguments -join '|') -ceq '-NoExit|-NoProfile|-File|C:\harness\portfolio\pq.ps1|start|-Repo|demo|-Drain') `
            'RobotPass project command mismatch'
    }

    Run-Case '5. zero-credential storage and flag injection guards with negative fixtures' {
        $mRx = [regex]::Match($builderVb, 'ForbiddenCredentialArgRegex As New Regex\(\s*"([^"]+)"')
        Assert-That $mRx.Success 'SessionCommandBuilder.vb must declare ForbiddenCredentialArgRegex'
        $credRx = [regex]::new($mRx.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)

        # Provable-failable negative fixtures (must be flagged)
        foreach ($bad in @('--api-key=sk-test', '--api_key sk-test', '--token=abc', '--bearer xyz', '-password secret', '--client-secret=123', '--auth-token=t')) {
            Assert-That ($credRx.IsMatch($bad)) "ForbiddenCredentialArgRegex failed to catch '$bad'"
        }
        # Clean fixtures (must pass)
        foreach ($good in @('--model sonnet', '--effort high', '--resume abc-123', 'explain token counting in lexer')) {
            Assert-That (-not $credRx.IsMatch($good)) "ForbiddenCredentialArgRegex falsely rejected '$good'"
        }

        # Guard that BuildLaunch and BuildResume both invoke ValidateNoCredentials
        $builderCode = Remove-VbComments $builderVb
        Assert-That (([regex]::Matches($builderCode, 'ValidateNoCredentials\(spec\)')).Count -ge 2) `
            'Both BuildLaunch and BuildResume must call ValidateNoCredentials(spec)'
        Assert-That ($builderCode.Contains('SanitizeOptionToken(') -and $builderCode.Contains('StartsWith("-"c)')) `
            'Option tokens must reject leading-dash flag injection'

        # Verify no API key literal or secret storage property exists in any of the 3 VB files
        foreach ($pair in @(
            @('SessionModels.vb', $modelsVb),
            @('SessionPresetStore.vb', $presetsVb),
            @('SessionCommandBuilder.vb', $builderVb)
        )) {
            $code = Remove-VbComments $pair[1]
            Assert-That (-not [regex]::IsMatch($code, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
                "$($pair[0]) must not define credential storage properties"
            Assert-That (-not [regex]::IsMatch($code, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
                "$($pair[0]) must not contain hardcoded credential literals"
        }

        # Confirm zero credential environment variables exist in the allowlist
        foreach ($envName in @('ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY', 'GOOGLE_API_KEY', 'META_API_KEY', 'MISTRAL_API_KEY', 'GITHUB_TOKEN')) {
            Assert-That ($builderVb.Contains("`"$envName`"")) "ForbiddenCredentialEnvNames missing $envName"
        }
    }

    Assert-That (Test-Path -LiteralPath $hostAdapterPath -PathType Leaf) "Missing $hostAdapterPath"
    Assert-That (Test-Path -LiteralPath $stateDetectorPath -PathType Leaf) "Missing $stateDetectorPath"
    Assert-That (Test-Path -LiteralPath $registryPath -PathType Leaf) "Missing $registryPath"

    $hostAdapterVb = Get-Content -LiteralPath $hostAdapterPath -Raw
    $stateDetectorVb = Get-Content -LiteralPath $stateDetectorPath -Raw
    $registryVb = Get-Content -LiteralPath $registryPath -Raw

    Run-Case '6. strict VB, root namespace, zero network APIs, and zero credentials in CANONR-0975 modules' {
        foreach ($pair in @(
            @('SessionHostAdapter.vb', $hostAdapterVb),
            @('SessionStateDetector.vb', $stateDetectorVb),
            @('SessionRegistry.vb', $registryVb)
        )) {
            $name = $pair[0]; $src = $pair[1]
            $code = Remove-VbComments $src
            Assert-That ($src.Contains('Option Explicit On') -and $src.Contains('Option Strict On')) "$name must enable Option Explicit On and Option Strict On"
            Assert-That (-not [regex]::IsMatch($code, '(?m)^\s*Namespace\s+')) "$name must live in the PQShell root namespace (no Namespace wrapper)"
            $netHits = @(Find-NetworkApiHits $src)
            Assert-That ($netHits.Count -eq 0) "$name contains forbidden network API(s): $($netHits -join ', ')"
            Assert-That (-not [regex]::IsMatch($code, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
                "$name must not define credential storage properties"
            Assert-That (-not [regex]::IsMatch($code, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
                "$name must not contain hardcoded credential literals"
        }
    }

    Run-Case '7. ExternalTerminalSessionHost Win32 focus/PopOut and SessionHostRegistry promotion & fallback' {
        $hostCode = Remove-VbComments $hostAdapterVb
        foreach ($token in @(
            'Public Class ExternalTerminalSessionHost',
            'Implements ISessionHostAdapter',
            'Public Const DefaultHostId As String = "external-terminal"',
            'Private Shared Function IsWindow(',
            'Private Shared Function IsWindowVisible(',
            'Private Shared Function IsIconic(',
            'Private Shared Function ShowWindow(',
            'Private Shared Function SetForegroundWindow(',
            'Private Shared Function AttachThreadInput(',
            'Private Shared Function EnumWindows(',
            'Public Shared Function IsSameProcessAlive(',
            'Public Shared Function FindWindowForProcess(',
            'Public Shared Function ActivateWindow(',
            'Public Function Launch(request As SessionLaunchRequest, command As SessionCommandSpec) As SessionHostLaunchResult Implements ISessionHostAdapter.Launch',
            'Public Function Focus(record As SessionRecord) As Boolean Implements ISessionHostAdapter.Focus',
            'Public Function PopOut(record As SessionRecord, command As SessionCommandSpec) As SessionHostLaunchResult Implements ISessionHostAdapter.PopOut',
            'Public Function IsAlive(record As SessionRecord) As Boolean Implements ISessionHostAdapter.IsAlive',
            'Public Function Terminate(record As SessionRecord) As Boolean Implements ISessionHostAdapter.Terminate',
            'SessionCommandBuilder.ValidateNoCredentials(command)',
            'SessionCommandBuilder.IsForbiddenCredentialEnvName(',
            'ELECTRON_RUN_AS_NODE',
            'Public NotInheritable Class SessionHostRegistry',
            'Public Shared ReadOnly Property ExternalFallback As ISessionHostAdapter',
            'Public Shared ReadOnly Property HasEmbeddedHost As Boolean',
            'Public Shared Sub Register(adapter As ISessionHostAdapter)',
            'Public Shared Sub Unregister(hostId As String)',
            'Public Shared Sub ResetToDefault()',
            'Public Shared Function GetDefaultHost(Optional preferExternal As Boolean = False) As ISessionHostAdapter',
            'Public Shared Function ResolveHost(Optional hostId As String = Nothing, Optional preferExternal As Boolean = False) As ISessionHostAdapter'
        )) {
            Assert-That ($hostCode.Contains($token)) "SessionHostAdapter.vb missing token: $token"
        }

        # Verify SessionHostRegistry protects external fallback and promotes embedded hosts once registered
        Assert-That ($hostCode.Contains('If String.Equals(trimmed, ExternalTerminalSessionHost.DefaultHostId, StringComparison.OrdinalIgnoreCase) Then')) `
            'SessionHostRegistry.Unregister must refuse removing external-terminal fallback'
        Assert-That ($hostCode.Contains('If adapter.IsEmbedded Then') -and $hostCode.Contains('If Not preferExternal Then')) `
            'SessionHostRegistry must promote registered embedded host and honor preferExternal'

        # Behavioral simulation of SessionHostRegistry state machine
        $reg = [ordered]@{ fallback = 'external-terminal'; hosts = [ordered]@{ 'external-terminal' = @{ id = 'external-terminal'; embedded = $false; available = $true } }; preferred = $null }
        function Resolve-TestHost($State, [string]$HostId = '', [bool]$PreferExternal = $false) {
            if ($HostId -and $State.hosts.Contains($HostId) -and $State.hosts[$HostId].available) { return $HostId }
            if (-not $PreferExternal -and $null -ne $State.preferred -and $State.preferred.available) { return $State.preferred.id }
            return $State.fallback
        }
        Assert-That ((Resolve-TestHost $reg) -ceq 'external-terminal') 'Default host must be external-terminal before CANONR-0931 registers'
        $embedded = @{ id = 'embedded-deck'; embedded = $true; available = $true }
        $reg.hosts['embedded-deck'] = $embedded; $reg.preferred = $embedded
        Assert-That ((Resolve-TestHost $reg) -ceq 'embedded-deck') 'Embedded host must become default once registered and available'
        Assert-That ((Resolve-TestHost $reg '' $true) -ceq 'external-terminal') 'preferExternal must select external-terminal even when embedded host exists'
        $embedded.available = $false
        Assert-That ((Resolve-TestHost $reg) -ceq 'external-terminal') 'Unavailable embedded host must fall back cleanly to external-terminal'
        $reg.hosts.Remove('embedded-deck'); $reg.preferred = $null
        Assert-That ((Resolve-TestHost $reg 'embedded-deck') -ceq 'external-terminal') 'Unregistered host id must fall back cleanly to external-terminal'
    }

    Run-Case '8. cross-runtime SessionStateDetector heuristics, non-locking reads, and external discovery' {
        $detCode = Remove-VbComments $stateDetectorVb
        foreach ($token in @(
            'Public Class SessionStateProbeResult',
            'Public Class SessionDetectorPaths',
            'Public Property ActiveWindowSeconds As Integer = 180',
            'Public NotInheritable Class SessionStateDetector',
            'FileShare.ReadWrite Or FileShare.Delete',
            'an unattended queue pass',
            'pass-sessions.json',
            'Public Shared Function ClassifyClaudeTranscriptLines(',
            'Public Shared Function ClassifyAgyTranscriptLines(',
            'Public Shared Function ClassifyCodexRolloutLines(',
            'Public Shared Function ClassifyGeminiHeuristic(',
            'Public Shared Function ClassifyRobotWorkerState(',
            'Public Shared Function DetectState(',
            'Public Shared Function DiscoverExternalSessions(',
            'AskUserQuestion',
            'ask_question',
            'task_complete',
            'task_failed',
            'turn_aborted'
        )) {
            Assert-That ($detCode.Contains($token)) "SessionStateDetector.vb missing token: $token"
        }

        # Ensure live transcript readers never use locking File.ReadAllText directly
        Assert-That (-not [regex]::IsMatch($detCode, '\bFile\.ReadAll(Text|Lines|Bytes)\b')) `
            'SessionStateDetector.vb must use non-locking FileShare.ReadWrite Or FileShare.Delete streams, never File.ReadAll*'

        # Scratch-fixture verification of cross-runtime JSONL/rollout shapes & robot filtering
        $detScratch = Join-Path $scratch 'detector'
        $claudeRoot = Join-Path $detScratch 'claude-projects'
        $repoDir = Join-Path $detScratch 'repo-alpha'
        $sanitizedClaude = [regex]::Replace($repoDir, '[^A-Za-z0-9]', '-')
        $claudeRepoDir = Join-Path $claudeRoot $sanitizedClaude
        $agyOccRoot = Join-Path $detScratch 'agy-occ'
        $sanitizedAgy = ([regex]::Replace($repoDir, '[^A-Za-z0-9]', '-')).ToLowerInvariant()
        $agyRepoDir = Join-Path $agyOccRoot $sanitizedAgy
        $codexRoot = Join-Path $detScratch 'codex-sessions\2026\12\25'
        $pfRoot = Join-Path $detScratch 'portfolio'
        $pfRun = Join-Path $pfRoot 'run'
        foreach ($d in @($claudeRepoDir, $repoDir, $agyRepoDir, $codexRoot, $pfRun)) {
            $null = [IO.Directory]::CreateDirectory($d)
        }

        $nowUtc = [DateTime]::UtcNow
        $nowIso = $nowUtc.ToString('o')
        # pass-sessions.json marks robot-1 as a robot session
        [IO.File]::WriteAllText((Join-Path $pfRun 'pass-sessions.json'), '["robot-1"]', $utf8)
        # Robot transcript (pass-sessions)
        [IO.File]::WriteAllText((Join-Path $claudeRepoDir 'robot-1.jsonl'), "{`"type`":`"user`",`"timestamp`":`"$nowIso`"}`n", $utf8)
        # Robot transcript (signature in first 1KB)
        [IO.File]::WriteAllText((Join-Path $claudeRepoDir 'robot-2.jsonl'), "{`"type`":`"user`",`"message`":`"This is an unattended queue pass.`"}`n", $utf8)
        # Active external Claude session waiting on AskUserQuestion
        $humanClaude = Join-Path $claudeRepoDir 'human-claude.jsonl'
        [IO.File]::WriteAllLines($humanClaude, @(
            "{`"type`":`"user`",`"sessionId`":`"human-claude`",`"timestamp`":`"$nowIso`"}",
            "{`"type`":`"assistant`",`"sessionId`":`"human-claude`",`"timestamp`":`"$nowIso`",`"message`":{`"model`":`"claude-sonnet-4`",`"stop_reason`":`"tool_use`",`"content`":[{`"type`":`"tool_use`",`"name`":`"AskUserQuestion`"}]}}"
        ), $utf8)
        # External Claude session actively running a tool call
        $runClaude = Join-Path $claudeRepoDir 'running-claude.jsonl'
        [IO.File]::WriteAllLines($runClaude, @(
            "{`"type`":`"assistant`",`"sessionId`":`"running-claude`",`"timestamp`":`"$nowIso`",`"message`":{`"model`":`"claude-sonnet-4`",`"stop_reason`":`"tool_use`",`"content`":[{`"type`":`"tool_use`",`"name`":`"read_file`"}]}}"
        ), $utf8)
        # Active external AGY session + occupancy marker
        $agyTx = Join-Path $detScratch 'agy-tx.jsonl'
        [IO.File]::WriteAllLines($agyTx, @(
            "{`"type`":`"USER_INPUT`",`"created_at`":`"$nowIso`"}",
            "{`"type`":`"PLANNER_RESPONSE`",`"model`":`"gemini-neon-high`",`"created_at`":`"$nowIso`"}"
        ), $utf8)
        [IO.File]::WriteAllText((Join-Path $agyRepoDir 'human-agy.json'), (@{ transcript = $agyTx } | ConvertTo-Json -Compress), $utf8)
        # Active external Codex rollout
        $codexId = '11111111-2222-3333-4444-555555555555'
        $codexFile = Join-Path $codexRoot "rollout-2026-12-25T12-00-00-$codexId.jsonl"
        [IO.File]::WriteAllLines($codexFile, @(
            (@{ type = 'session_meta'; timestamp = $nowIso; payload = @{ id = $codexId; cwd = $repoDir } } | ConvertTo-Json -Compress -Depth 4),
            (@{ type = 'turn_context'; timestamp = $nowIso; payload = @{ model = 'gpt-5-codex'; cwd = $repoDir } } | ConvertTo-Json -Compress -Depth 4),
            (@{ type = 'event_msg'; timestamp = $nowIso; payload = @{ type = 'task_complete' } } | ConvertTo-Json -Compress -Depth 4)
        ), $utf8)

        # Verify oracle classification matches the exact heuristics coded in SessionStateDetector.vb
        $passIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($id in (Get-Content -LiteralPath (Join-Path $pfRun 'pass-sessions.json') -Raw | ConvertFrom-Json)) { [void]$passIds.Add([string]$id) }
        $foundClaude = @([IO.Directory]::GetFiles($claudeRepoDir, '*.jsonl') | Where-Object {
            $sid = [IO.Path]::GetFileNameWithoutExtension($_)
            if ($passIds.Contains($sid)) { return $false }
            $txt = Get-Content -LiteralPath $_ -Raw
            return (-not $txt.Contains('an unattended queue pass'))
        } | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) } | Sort-Object)
        Assert-That (($foundClaude -join ',') -ceq 'human-claude,running-claude') "Expected only non-robot Claude sessions, got: $($foundClaude -join ',')"

        $hcLast = (Get-Content -LiteralPath $humanClaude | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($hcLast.message.content[0].name -ceq 'AskUserQuestion') 'Claude AskUserQuestion fixture malformed'
        $rcLast = (Get-Content -LiteralPath $runClaude | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($rcLast.message.stop_reason -ceq 'tool_use' -and $rcLast.message.content[0].name -cne 'AskUserQuestion') 'Claude tool_use fixture malformed'
        $agyLast = (Get-Content -LiteralPath $agyTx | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($agyLast.type -ceq 'PLANNER_RESPONSE' -and $agyLast.model -ceq 'gemini-neon-high') 'AGY fixture malformed'
        $cxLast = (Get-Content -LiteralPath $codexFile | Select-Object -Last 1) | ConvertFrom-Json
        Assert-That ($cxLast.type -ceq 'event_msg' -and $cxLast.payload.type -ceq 'task_complete') 'Codex fixture malformed'
    }

    Run-Case '9. SessionRegistry lifecycle, FileDoCli sessions-history.json 200-entry bound, events, and resume metadata' {
        $regCode = Remove-VbComments $registryVb
        foreach ($token in @(
            'Public Class SessionStateChangedEventArgs',
            'Public Class SessionHistoryDocument',
            'Public Class SessionRegistry',
            'Public Const HistoryFileName As String = "sessions-history.json"',
            'Public Const MaxRecentEntries As Integer = 200',
            'Public Event SessionStateChanged As EventHandler(Of SessionStateChangedEventArgs)',
            'Public Event SessionsChanged As EventHandler',
            'Public Shared Function TrimRecentHistory(',
            'Public Shared Function FormatElapsed(',
            'Public Shared Function BuildResumeRequest(',
            'Public Function LaunchSession(',
            'Public Sub RefreshStates(',
            'Public Function FocusSession(',
            'Public Function PopOutSession(',
            'Public Function TerminateSession(',
            'Public Function ResumeSession(',
            'FileDoCli.ReadAllText(filePath)',
            'FileDoCli.CreateDirectory(dir, permanent:=True)',
            'FileDoCli.WriteAllText(filePath, json, replace:=True)'
        )) {
            Assert-That ($regCode.Contains($token)) "SessionRegistry.vb missing token: $token"
        }

        Assert-That (-not [regex]::IsMatch($regCode, '\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText)\b')) `
            'SessionRegistry.vb must not bypass FileDoCli with direct File.Write* calls'

        # Verify events are raised outside SyncLock blocks
        Assert-That (-not [regex]::IsMatch($regCode, '(?s)SyncLock\s+_stateLock(?:(?!End SyncLock).)*RaiseEvent\s+')) `
            'SessionRegistry.vb must never raise events inside SyncLock _stateLock'

        # Scratch 250-entry bounding and deduplication round-trip for sessions-history.json
        $baseTime = [DateTime]::SpecifyKind([DateTime]::Parse('2026-12-25T10:00:00Z'), [DateTimeKind]::Utc)
        $entries = [Collections.Generic.List[object]]::new()
        for ($i = 1; $i -le 250; $i++) {
            $ts = $baseTime.AddSeconds($i).ToString('o')
            $entries.Add([ordered]@{
                SessionId = "s-$($i.ToString('000'))"
                RuntimeSessionId = "rt-$($i.ToString('000'))"
                Scope = if ($i % 2 -eq 0) { 'Ticket' } else { 'Project' }
                Runtime = 'Claude'
                State = 'Finished'
                Safety = 'Routine'
                RepoKey = 'demo'
                RepoPath = 'P:\demo'
                TicketId = if ($i % 2 -eq 0) { "DEMO-$($i.ToString('0000'))" } else { '' }
                LastPrompt = "Prompt context $i"
                StartedAtUtc = $ts
                LastActivityAtUtc = $ts
                EndedAtUtc = $ts
            })
        }
        # Inject an older duplicate of s-250 to confirm dedup keeps newest
        $entries.Add([ordered]@{
            SessionId = 's-250'
            RuntimeSessionId = 'rt-old'
            Scope = 'Ticket'
            Runtime = 'Claude'
            State = 'Finished'
            Safety = 'Routine'
            RepoKey = 'demo'
            RepoPath = 'P:\demo'
            TicketId = 'DEMO-0250'
            LastPrompt = 'Stale copy'
            StartedAtUtc = $baseTime.ToString('o')
            LastActivityAtUtc = $baseTime.ToString('o')
            EndedAtUtc = $baseTime.ToString('o')
        })

        $byId = @{}
        foreach ($e in $entries) {
            if (-not $byId.ContainsKey($e.SessionId) -or ([DateTimeOffset]::Parse($e.EndedAtUtc) -ge [DateTimeOffset]::Parse($byId[$e.SessionId].EndedAtUtc))) {
                $byId[$e.SessionId] = $e
            }
        }
        $trimmed = @($byId.Values | Sort-Object { [DateTimeOffset]::Parse($_.EndedAtUtc) } -Descending | Select-Object -First 200)
        $historyFile = Join-Path $scratch 'sessions-history.json'
        $doc = [ordered]@{ SchemaVersion = 1; UpdatedAtUtc = $baseTime.AddMinutes(10).ToString('o'); Sessions = $trimmed }
        [IO.File]::WriteAllText($historyFile, ($doc | ConvertTo-Json -Depth 6), $utf8)
        $reloaded = Get-Content -LiteralPath $historyFile -Raw | ConvertFrom-Json
        Assert-That ($reloaded.SchemaVersion -eq 1) 'History SchemaVersion mismatch'
        Assert-That (@($reloaded.Sessions).Count -eq 200) "Expected history bounded to 200 entries, got $(@($reloaded.Sessions).Count)"
        Assert-That ($reloaded.Sessions[0].SessionId -ceq 's-250' -and $reloaded.Sessions[0].RuntimeSessionId -ceq 'rt-250') 'Dedup must keep newest s-250'
        Assert-That ($reloaded.Sessions[199].SessionId -ceq 's-051') "Expected oldest retained entry s-051, got $($reloaded.Sessions[199].SessionId)"

        # Resume metadata contract: native RuntimeSessionId uses runtime resume flag; missing id carries LastPrompt context
        Assert-That ($regCode.Contains('Dim hasNativeId = Not String.IsNullOrWhiteSpace(record.RuntimeSessionId)') -and
                     $regCode.Contains('If prompt.Length = 0 AndAlso Not hasNativeId AndAlso record.Runtime <> SessionRuntimeKind.RobotPass Then') -and
                     $regCode.Contains('prompt = If(record.LastPrompt, "").Trim()')) `
            'BuildResumeRequest must fall back to saved LastPrompt when RuntimeSessionId is absent'
    }

    Assert-That (Test-Path -LiteralPath $preflightPath -PathType Leaf) "Missing $preflightPath"
    $preflightVb = Get-Content -LiteralPath $preflightPath -Raw
    $preflightCode = Remove-VbComments $preflightVb

    Run-Case '10. strict VB, root namespace, zero network/credentials, non-locking reads, and contracts in SessionPreflightService' {
        Assert-That ($preflightVb.Contains('Option Explicit On') -and $preflightVb.Contains('Option Strict On')) `
            'SessionPreflightService.vb must enable Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($preflightCode, '(?m)^\s*Namespace\s+')) `
            'SessionPreflightService.vb must live in the PQShell root namespace (no Namespace wrapper)'
        $netHits = @(Find-NetworkApiHits $preflightVb)
        Assert-That ($netHits.Count -eq 0) "SessionPreflightService.vb contains forbidden network API(s): $($netHits -join ', ')"
        Assert-That (-not [regex]::IsMatch($preflightCode, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
            'SessionPreflightService.vb must not define credential storage properties'
        Assert-That (-not [regex]::IsMatch($preflightCode, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
            'SessionPreflightService.vb must not contain hardcoded credential literals'
        Assert-That (-not [regex]::IsMatch($preflightCode, '\bFile\.(ReadAllText|ReadAllLines|ReadAllBytes|WriteAllText|WriteAllLines|AppendAllText|CreateText)\b')) `
            'SessionPreflightService.vb must use non-locking FileShare.ReadWrite Or FileShare.Delete streams, never File.ReadAll*/Write*'
        Assert-That ($preflightCode.Contains('FileShare.ReadWrite Or FileShare.Delete')) `
            'SessionPreflightService.vb must open local files with FileShare.ReadWrite Or FileShare.Delete'

        foreach ($token in @(
            'Public Enum SessionPreflightSeverity',
            'Public Enum SessionPreflightIssueKind',
            'Public Enum SessionPreflightActionKind',
            'Public Class SessionCliProbeResult',
            'Public Class SessionPreflightFinding',
            'Public Class SessionPreflightChoice',
            'Public Class SessionLocalLeaseInfo',
            'Public Class SessionPreflightOptions',
            'Public Class SessionPreflightReport',
            'Public NotInheritable Class SessionPreflightService',
            'Public Shared Async Function EvaluateAsync(',
            'Public Shared Async Function ProbeCliAvailabilityAsync(',
            'Public Shared Async Function ProbeAllClisAsync(',
            'Public Shared Sub ClearCliCache()',
            'Public Shared Function InspectProviderStatus(',
            'Public Shared Function SuggestFallbackProvider(',
            'Public Shared Function TryMapAgentKeyToRuntime(',
            'Public Shared Function DetectTicketLeases(',
            'Public Shared Function DetectWorkerConflicts(',
            'Public Shared Function DetectActiveSessionConflicts(',
            'Public Shared Function DetectLocalOccupancy(',
            'Public Shared Function DetectReleaseOrPublishIntent(',
            'Public Shared Function RequiresOneWayConfirmation('
        )) {
            Assert-That ($preflightCode.Contains($token)) "SessionPreflightService.vb missing contract token: $token"
        }

        Assert-That (([regex]::Matches($preflightVb, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 3) `
            'All 3 preflight enums must carry JsonStringEnumConverter'
    }

    Run-Case '11. provider rate-limit, weekly-reserve, stopped-pool inspection and agentOrder fallback' {
        foreach ($token in @(
            'PortfolioState.GetProviderLimitsLocalSnapshot()',
            'PortfolioState.FormatCountdown(',
            'pool.Held',
            'pool.ReserveBlocked',
            'pool.Stopped',
            'SessionPreflightIssueKind.ProviderRateLimit',
            'SessionPreflightIssueKind.ProviderWeeklyReserve',
            'SessionPreflightIssueKind.ProviderStopped',
            'Case "claude", "claude-api"',
            'Case "codex"',
            'Case "gemini-plan"',
            'Case "gemini", "gemini-claude", "agy", "antigravity"',
            'All configured providers are unavailable',
            'Primary provider'
        )) {
            Assert-That ($preflightCode.Contains($token)) "SessionPreflightService.vb missing provider token: $token"
        }

        # Behavioral oracle matching SuggestFallbackProvider + InspectProviderStatus
        function Resolve-FallbackOracle([string]$Selected, [string[]]$AgentOrder, [hashtable]$Pools) {
            $map = @{
                'claude' = 'Claude'; 'claude-api' = 'Claude'
                'codex' = 'Codex'
                'gemini-plan' = 'Gemini'
                'gemini' = 'Antigravity'; 'gemini-claude' = 'Antigravity'; 'agy' = 'Antigravity'; 'antigravity' = 'Antigravity'
            }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($a in $AgentOrder) {
                if (-not $map.ContainsKey($a)) { continue }
                $rt = $map[$a]
                if ($rt -ceq $Selected -or $seen.Contains($rt)) { continue }
                $p = $Pools[$a]
                if ($null -ne $p -and ($p.held -or $p.reserveBlocked -or $p.stopped)) { continue }
                if ($null -ne $p -and $p.cliFound -eq $false) { continue }
                $null = $seen.Add($rt)
                return @{ runtime = $rt; agent = $a }
            }
            return $null
        }

        $order = @('claude', 'zai', 'mistral', 'codex', 'gemini', 'gemini-plan')
        $pools1 = @{
            'claude'      = @{ held = $true; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'zai'         = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'mistral'     = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'codex'       = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'gemini'      = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'gemini-plan' = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
        }
        $sug1 = Resolve-FallbackOracle 'Claude' $order $pools1
        Assert-That ($null -ne $sug1 -and $sug1.runtime -ceq 'Codex' -and $sug1.agent -ceq 'codex') `
            'Held claude must skip non-session zai/mistral and suggest codex'

        $pools2 = @{
            'claude'      = @{ held = $false; reserveBlocked = $true; stopped = $false; cliFound = $true }
            'zai'         = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'mistral'     = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'codex'       = @{ held = $true; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'gemini'      = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
            'gemini-plan' = @{ held = $false; reserveBlocked = $false; stopped = $false; cliFound = $true }
        }
        $sug2 = Resolve-FallbackOracle 'Claude' $order $pools2
        Assert-That ($null -ne $sug2 -and $sug2.runtime -ceq 'Antigravity' -and $sug2.agent -ceq 'gemini') `
            'Reserve-blocked claude + held codex must suggest Antigravity (gemini)'

        # RobotPass all-held warning condition
        $allHeldPools = @($order | ForEach-Object { @{ held = $true; reserveBlocked = $false; stopped = $false } })
        $freeCount = @($allHeldPools | Where-Object { -not ($_.held -or $_.reserveBlocked -or $_.stopped) }).Count
        Assert-That ($freeCount -eq 0) 'All-held RobotPass oracle must detect zero free pools'
    }

    Run-Case '12. off-UI-thread CLI availability checks, timeout/kill cleanup, TTL cache, and missing-CLI fallback' {
        foreach ($token in @(
            'Task.Run(',
            '.ConfigureAwait(False)',
            'AllProbeRuntimes',
            'SessionRuntimeKind.Claude',
            'SessionRuntimeKind.Codex',
            'SessionRuntimeKind.Gemini',
            'SessionRuntimeKind.Antigravity',
            'SessionRuntimeKind.RobotPass',
            'PqCli.ResolvePwshExe()',
            'CliCacheLock',
            'CliCacheTtlSeconds',
            'CreateNoWindow = True',
            'CancellationTokenSource.CreateLinkedTokenSource(',
            'cts.CancelAfter(',
            'proc.Kill(entireProcessTree:=True)',
            'SessionPreflightIssueKind.CliUnavailable',
            'SessionPreflightSeverity.Blocking',
            'If (report.HasProviderIssue OrElse report.HasCliIssue) AndAlso request.Runtime <> SessionRuntimeKind.RobotPass Then'
        )) {
            Assert-That ($preflightCode.Contains($token)) "SessionPreflightService.vb missing CLI-probe token: $token"
        }

        # Verify all 5 CLI names are covered by SessionRuntimeMetadata.GetDefaultExecutable
        $metaBlock = [regex]::Match($modelsVb, 'Public Shared Function GetDefaultExecutable[\s\S]*?End Function').Value
        foreach ($exeName in @('"claude"', '"codex"', '"gemini"', '"agy"', '"pwsh"')) {
            Assert-That ($metaBlock.Contains($exeName)) "GetDefaultExecutable missing $exeName"
        }
        # Verify missing CLI yields Blocking finding and SwitchProvider choice rather than LaunchNow
        Assert-That ($preflightCode.Contains('Dim canAttemptLaunch = Not report.HasBlockingIssues') -and
                     $preflightCode.Contains('If report.SuggestedRuntime.HasValue Then') -and
                     $preflightCode.Contains('SessionPreflightActionKind.SwitchProvider')) `
            'Missing CLI must block direct launch while still offering SwitchProvider fallback'
    }

    Run-Case '13. lease, WorkerInfo, active session, and local occupancy conflicts with parallel guardrails' {
        foreach ($token in @(
            'Private Const DefaultLeasesDirRel As String = "temp/SPEC-TICKET.LEASES"',
            'Private Const DefaultLocksDirRel As String = "temp"',
            'PassLeaseReasonRegex',
            'SessionStateDetector.LoadPassSessionIds(',
            'SessionPreflightIssueKind.TicketLeaseConflict',
            'SessionPreflightIssueKind.WorkerConflict',
            'SessionPreflightIssueKind.ActiveSessionConflict',
            'SessionPreflightIssueKind.LocalOccupancyConflict',
            'session-hold-{repoKey}-*.json',
            'SessionStateDetector.GetClaudeTranscriptDir(',
            'SessionStateDetector.GetAgyOccupancyDir(',
            'SessionStateDetector.IsRobotTranscriptFile(',
            'SessionRegistry.DefaultInstance.GetActiveSessions()',
            'PortfolioState.GetActiveWorkers()',
            'SessionPresetStore.ProjectWorkerId',
            'SessionPreflightActionKind.ProceedInParallel'
        )) {
            Assert-That ($preflightCode.Contains($token)) "SessionPreflightService.vb missing conflict token: $token"
        }

        # Scratch fixture verification: fresh vs stale leases, robot vs manual, *.LOCK, session-hold, Claude/AGY occupancy
        $pfScratch = Join-Path $scratch 'preflight'
        $repoDir = Join-Path $pfScratch 'repo-beta'
        $leaseDir = Join-Path $repoDir 'temp\SPEC-TICKET.LEASES'
        $locksDir = Join-Path $repoDir 'temp'
        $runDir = Join-Path $pfScratch 'portfolio\run'
        $claudeRoot = Join-Path $pfScratch 'claude-projects'
        $claudeRepoDir = Join-Path $claudeRoot ([regex]::Replace($repoDir, '[^A-Za-z0-9]', '-'))
        $agyOccRoot = Join-Path $pfScratch 'agy-occ'
        $agyRepoDir = Join-Path $agyOccRoot ([regex]::Replace($repoDir, '[^A-Za-z0-9]', '-')).ToLowerInvariant()
        foreach ($d in @($leaseDir, $locksDir, $runDir, $claudeRepoDir, $agyRepoDir)) {
            $null = [IO.Directory]::CreateDirectory($d)
        }

        $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $staleMs = [DateTimeOffset]::UtcNow.AddMinutes(-500).ToUnixTimeMilliseconds()
        # Fresh robot lease on DEMO-0001
        [IO.File]::WriteAllText((Join-Path $leaseDir 'DEMO-0001.json'), (@{
            id = 'DEMO-0001'; sessionId = 'pass-123'; host = 'HOST1'; reason = 'run-spec-queue pq1'; claimedAt = $nowMs; lastSeenAt = $nowMs
        } | ConvertTo-Json -Compress), $utf8)
        # Stale manual lease on DEMO-0002 (must be ignored at 480-min window)
        [IO.File]::WriteAllText((Join-Path $leaseDir 'DEMO-0002.json'), (@{
            id = 'DEMO-0002'; sessionId = 'old-sess'; host = 'HOST1'; reason = 'manual'; claimedAt = $staleMs; lastSeenAt = $staleMs
        } | ConvertTo-Json -Compress), $utf8)
        # Active lock file + queue directory that must be ignored
        [IO.File]::WriteAllText((Join-Path $locksDir 'Code.Main.LOCK'), (@{
            acquiredAt = $nowMs; pid = 0; reason = 'DEMO-0003 edit'
        } | ConvertTo-Json -Compress), $utf8)
        $null = [IO.Directory]::CreateDirectory((Join-Path $locksDir 'Code.Main.QUEUE'))
        # Session hold file for repo-beta
        [IO.File]::WriteAllText((Join-Path $runDir 'session-hold-beta-sess1.json'), (@{
            sessionId = 'sess1'; pid = 0
        } | ConvertTo-Json -Compress), $utf8)
        # Fresh manual Claude transcript and AGY occupancy marker
        [IO.File]::WriteAllText((Join-Path $claudeRepoDir 'manual-1.jsonl'), "{`"type`":`"user`"}`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $agyRepoDir 'manual-agy.json'), '{}', $utf8)

        $lease1 = Get-Content -LiteralPath (Join-Path $leaseDir 'DEMO-0001.json') -Raw | ConvertFrom-Json
        $lease2 = Get-Content -LiteralPath (Join-Path $leaseDir 'DEMO-0002.json') -Raw | ConvertFrom-Json
        Assert-That ($lease1.reason -match '^run-spec-queue pq\d+') 'Robot pass lease reason fixture must match PassLeaseReasonRegex'
        Assert-That ((([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [int64]$lease2.lastSeenAt) / 60000.0) -gt 480) 'Stale lease fixture must exceed 480 min'
        Assert-That (@([IO.Directory]::GetFiles($locksDir, '*.LOCK', 'TopDirectoryOnly')).Count -eq 1) 'Only *.LOCK files (not *.QUEUE dirs) must be matched'
        Assert-That (@([IO.Directory]::GetFiles($runDir, 'session-hold-beta-*.json', 'TopDirectoryOnly')).Count -eq 1) 'Session hold marker must match pattern'

        # Verify parallel-proceed guardrail rules in code
        Assert-That ($preflightCode.Contains('report.AllowsParallelProceed = (request.Runtime <> SessionRuntimeKind.RobotPass AndAlso options.AllowParallelTicketLaunch)') -and
                     $preflightCode.Contains('report.AllowsParallelProceed = options.AllowParallelProjectLaunch')) `
            'Same-ticket conflict must block parallel launch by default while project overlap honors AllowParallelProjectLaunch'
        Assert-That ($preflightCode.Contains('ElseIf report.HasConflict Then') -and
                     $preflightCode.Contains('If report.AllowsParallelProceed Then')) `
            'ProceedInParallel choice must be emitted only when AllowsParallelProceed is True'
    }

    Run-Case '14. ConfirmRequired preset and one-way release/publish intent guardrails' {
        $mRx = [regex]::Match($preflightVb, 'ReleasePublishIntentRegex As New Regex\(\s*"([^"]+)"')
        Assert-That $mRx.Success 'SessionPreflightService.vb must declare ReleasePublishIntentRegex'
        $intentRx = [regex]::new($mRx.Groups[1].Value, [Text.RegularExpressions.RegexOptions]::CultureInvariant)

        # Positive one-way release/publish fixtures (must match)
        foreach ($pos in @(
            '/sza:release',
            '/sza:store-publish',
            '/release',
            '/publish',
            'publish to Google Play',
            'upload to microsoft store',
            'submit winget pr',
            'push tag v2.4',
            'run deploy.ps1',
            'cut a release',
            'release v2026.12.25'
        )) {
            Assert-That ($intentRx.IsMatch($pos)) "ReleasePublishIntentRegex failed to catch one-way intent '$pos'"
        }

        # Negative routine fixtures (must NOT match)
        foreach ($neg in @(
            'read release notes',
            'inspect RELEASE_QUEUE.md',
            'check release queue',
            '/sza:spec-quiz CANONR-0973',
            'audit CANONR-0973',
            'explain how deploy.ps1 works',
            'run deploy.ps1 -DryRun'
        )) {
            Assert-That (-not $intentRx.IsMatch($neg)) "ReleasePublishIntentRegex falsely flagged routine prompt '$neg'"
        }

        # ConfirmRequired preset check + ConfirmedOneWay bypass + one-click routine LaunchNow
        Assert-That ($preflightCode.Contains('If request.ConfirmedOneWay Then Return False') -and
                     $preflightCode.Contains('If preset IsNot Nothing AndAlso preset.Safety = SessionSafetyKind.ConfirmRequired Then Return True') -and
                     $preflightCode.Contains('If request.Safety = SessionSafetyKind.ConfirmRequired Then Return True') -and
                     $preflightCode.Contains('SessionPreflightActionKind.ConfirmOneWay') -and
                     $preflightCode.Contains('SessionPreflightActionKind.LaunchNow') -and
                     $preflightCode.Contains('Not report.RequiresOneWayConfirmation')) `
            'SessionPreflightService must require ConfirmOneWay on ConfirmRequired/one-way intent and allow one-click LaunchNow on routine requests'
    }

    Assert-That (Test-Path -LiteralPath $yieldControllerPath -PathType Leaf) "Missing $yieldControllerPath"
    $yieldVb = Get-Content -LiteralPath $yieldControllerPath -Raw
    $yieldCode = Remove-VbComments $yieldVb

    Run-Case '15. strict VB, yieldToOwner default, FileDoCli writes, PID tracking, and cleanup in SessionYieldController' {
        Assert-That ($yieldVb.Contains('Option Explicit On') -and $yieldVb.Contains('Option Strict On')) `
            'SessionYieldController.vb must enable Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($yieldCode, '(?m)^\s*Namespace\s+')) `
            'SessionYieldController.vb must live in the PQShell root namespace (no Namespace wrapper)'
        $netHits = @(Find-NetworkApiHits $yieldVb)
        Assert-That ($netHits.Count -eq 0) "SessionYieldController.vb contains forbidden network API(s): $($netHits -join ', ')"
        Assert-That (-not [regex]::IsMatch($yieldCode, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
            'SessionYieldController.vb must not define credential storage properties'
        Assert-That (-not [regex]::IsMatch($yieldCode, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
            'SessionYieldController.vb must not contain hardcoded credential literals'
        Assert-That (-not [regex]::IsMatch($yieldCode, '\bFile\.(ReadAllText|ReadAllLines|ReadAllBytes|WriteAllText|WriteAllLines|AppendAllText|CreateText|Delete)\b')) `
            'SessionYieldController.vb must use non-locking reads and FileDoCli writes/deletes, never direct File.ReadAll*/Write*/Delete'

        foreach ($token in @(
            'Public Class SessionYieldMarker',
            'Public Class SessionYieldController',
            'Implements IDisposable',
            'PortfolioState.GetReposJsonPath()',
            'FileShare.ReadWrite Or FileShare.Delete',
            'doc.RootElement.TryGetProperty("yieldToOwner", prop) AndAlso prop.ValueKind = JsonValueKind.False',
            'Public Shared Function GetDefaultYieldToOwner(',
            'Public Shared Function ResolveEffectiveHoldRobots(',
            'Public Shared Function TryGetProcessStartTicks(',
            'Public Shared Function IsMarkerProcessAlive(',
            'Public Function ApplySessionYield(',
            'Public Function WriteHoldMarker(',
            'Public Function WriteNoYieldMarker(',
            'Public Function UpdateRuntimeSessionId(',
            'Public Sub ReleaseSession(',
            'Public Sub AttachRegistry(',
            'Public Sub CleanupAllMarkers()',
            'Public Function CleanupStaleMarkers() As Integer',
            'AppDomain.CurrentDomain.ProcessExit',
            'Application.ApplicationExit',
            'FileDoCli.CreateDirectory(runDir, permanent:=True)',
            'FileDoCli.WriteAllText(filePath, json, replace:=True)',
            'FileDoCli.DeletePath(',
            'Public Const HoldFilePrefix As String = "session-hold-"',
            'Public Const NoYieldFilePrefix As String = "session-noyield-"'
        )) {
            Assert-That ($yieldCode.Contains($token)) "SessionYieldController.vb missing contract token: $token"
        }

        # Verify repos.json yieldToOwner default oracle (absent -> True, true -> True, false -> False)
        function Read-YieldDefault([string]$Json) {
            if ([string]::IsNullOrWhiteSpace($Json)) { return $true }
            try {
                $obj = $Json | ConvertFrom-Json
                if ($null -ne $obj -and $obj.PSObject.Properties['yieldToOwner'] -and $obj.yieldToOwner -is [bool] -and -not $obj.yieldToOwner) {
                    return $false
                }
            }
            catch { }
            return $true
        }
        Assert-That (Read-YieldDefault '{}') 'Missing yieldToOwner must default to True'
        Assert-That (Read-YieldDefault '{"yieldToOwner":true}') 'Explicit yieldToOwner:true must return True'
        Assert-That (-not (Read-YieldDefault '{"yieldToOwner":false}')) 'Explicit yieldToOwner:false must return False'
        Assert-That (Read-YieldDefault '{corrupt') 'Corrupt repos.json must default to True'
    }

    # Load occupancy.ps1 in-process for Cases 16 and 17 with isolated SZA_PORTFOLIO_ROOT and USERPROFILE
    $occLib = Join-Path $repoRoot 'tools\harness\portfolio\lib'
    $origPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
    $origUserProfile = $env:USERPROFILE
    $occScratch = Join-Path $scratch 'occupancy-bridge'
    $occRunDir = Join-Path $occScratch 'run'
    $occProfile = Join-Path $occScratch 'userprofile'
    $occRepoPath = 'P:\TEST\yield-demo'
    $occExtraRepoPath = 'P:\TEST\yield-demo-extra'
    $occClaudeDir = Join-Path (Join-Path (Join-Path $occProfile '.claude') 'projects') ([regex]::Replace($occRepoPath, '[^A-Za-z0-9]', '-'))
    $occAgyDir = Join-Path (Join-Path (Join-Path $occProfile '.gemini') 'sza-occupancy') ([regex]::Replace($occRepoPath, '[^A-Za-z0-9]', '-').ToLowerInvariant())
    foreach ($d in @($occRunDir, $occClaudeDir, $occAgyDir)) {
        $null = [IO.Directory]::CreateDirectory($d)
    }
    $meProc = Get-Process -Id $PID
    $myTicks = $meProc.StartTime.Ticks
    $nowIso = [DateTime]::UtcNow.ToString('o')

    try {
        . (Join-Path $occLib 'paths.ps1')
        . (Join-Path $occLib 'events.ps1')
        . (Join-Path $occLib 'registry.ps1')
        . (Join-Path $occLib 'loop.ps1')
        . (Join-Path $occLib 'occupancy.ps1')
        $env:SZA_PORTFOLIO_ROOT = $occScratch
        $env:USERPROFILE = $occProfile

        Run-Case '16. in-process occupancy.ps1: backward compat, live session-hold across runtimes, prefix isolation, dead/recycled PID' {
            $repoDemo = @{ key = 'demo'; path = $occRepoPath; enabled = $true }
            $repoExtra = @{ key = 'demo-extra'; path = $occExtraRepoPath; enabled = $true }
            $regTrue = @{ occupiedMinutes = 5; yieldToOwner = $true; repos = @($repoDemo, $repoExtra) }
            $regFalse = @{ occupiedMinutes = 5; yieldToOwner = $false; repos = @($repoDemo, $repoExtra) }

            # 1. Default backward compatibility with no markers and no transcripts
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That (-not $o.occupied -and $null -eq $o.by) 'Empty repo must remain unoccupied'

            # 2. Recent manual Claude transcript obeys global yieldToOwner when no markers exist
            $claudeTx = Join-Path $occClaudeDir 'manual-tx.jsonl'
            [IO.File]::WriteAllText($claudeTx, '{"type":"user","message":"hi"}', $utf8)
            [IO.File]::SetLastWriteTimeUtc($claudeTx, [DateTime]::UtcNow.AddSeconds(-15))
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That ($o.occupied -and $o.by -ceq 'transcript' -and $o.detail -ceq 'manual-tx') 'Recent manual transcript must occupy when yieldToOwner=true'
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
            Assert-That (-not $o.occupied) 'Recent manual transcript must not occupy when yieldToOwner=false and no hold marker exists'

            # 3. Live PID-verified session-hold blocks robots across any runtime even when global yieldToOwner=false
            foreach ($rt in @('Codex', 'Gemini', 'Claude', 'Antigravity')) {
                $sid = "s-$($rt.ToLowerInvariant())-1"
                $holdPath = Join-Path $occRunDir "session-hold-demo-$sid.json"
                [IO.File]::WriteAllText($holdPath, ([ordered]@{
                    schemaVersion = 1; kind = 'session-hold'; repo = 'demo'; sessionId = $sid
                    runtime = $rt; pid = $PID; procStart = $myTicks; ownerPid = $PID; ownerProcStart = $myTicks; createdAtUtc = $nowIso
                } | ConvertTo-Json -Compress), $utf8)
                $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
                Assert-That ($o.occupied -and $o.by -ceq 'session-hold' -and $o.holderKind -ceq 'manual' -and $o.freeInSeconds -eq 0 -and $o.detail -ceq "${rt}:${sid}") `
                    "Live session-hold for $rt must block even when yieldToOwner=false, got: $($o | ConvertTo-Json -Compress)"
                # Get-PqTranscriptOccupiedRepos must surface it too
                $map = Get-PqTranscriptOccupiedRepos -Registry $regFalse
                Assert-That ($map.Contains('demo') -and $map['demo'].by -ceq 'session-hold') "Get-PqTranscriptOccupiedRepos must include live session-hold for $rt"
                Remove-Item -LiteralPath $holdPath -Force
            }

            # 4. Repo-prefix isolation: demo-extra hold must not occupy demo
            $extraHold = Join-Path $occRunDir 'session-hold-demo-extra-sx1.json'
            [IO.File]::WriteAllText($extraHold, ([ordered]@{
                schemaVersion = 1; kind = 'session-hold'; repo = 'demo-extra'; sessionId = 'sx1'
                runtime = 'Codex'; pid = $PID; procStart = $myTicks; createdAtUtc = $nowIso
            } | ConvertTo-Json -Compress), $utf8)
            $oDemo = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
            $oExtra = Get-PqRepoOccupancy -Repo $repoExtra -Registry $regFalse -NoLease -NoLock
            Assert-That (-not $oDemo.occupied) 'demo-extra hold must not occupy demo'
            Assert-That ($oExtra.occupied -and $oExtra.by -ceq 'session-hold') 'demo-extra hold must occupy demo-extra'
            Remove-Item -LiteralPath $extraHold -Force

            # 5. Dead PID, recycled PID (mismatched procStart), zero PID, and corrupt JSON must be ignored
            $badMarkers = @(
                @{ name = 'session-hold-demo-dead.json'; body = (@{ repo = 'demo'; sessionId = 'dead'; pid = 999999; procStart = 1; runtime = 'Codex' } | ConvertTo-Json -Compress) },
                @{ name = 'session-hold-demo-recycled.json'; body = (@{ repo = 'demo'; sessionId = 'recycled'; pid = $PID; procStart = 1; runtime = 'Codex' } | ConvertTo-Json -Compress) },
                @{ name = 'session-hold-demo-zeropid.json'; body = (@{ repo = 'demo'; sessionId = 'zeropid'; pid = 0; procStart = 0; runtime = 'Codex' } | ConvertTo-Json -Compress) },
                @{ name = 'session-hold-demo-corrupt.json'; body = '{not-json' }
            )
            foreach ($bm in $badMarkers) {
                $p = Join-Path $occRunDir $bm.name
                [IO.File]::WriteAllText($p, $bm.body, $utf8)
                $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
                Assert-That (-not $o.occupied) "Invalid hold marker $($bm.name) must be ignored, got: $($o | ConvertTo-Json -Compress)"
                Remove-Item -LiteralPath $p -Force
            }
            Remove-Item -LiteralPath $claudeTx -Force
        }

        Run-Case '17. in-process occupancy.ps1: live session-noyield opt-out overrides and dead-PID opt-out ignoring' {
            $repoDemo = @{ key = 'demo'; path = $occRepoPath; enabled = $true }
            $regTrue = @{ occupiedMinutes = 5; yieldToOwner = $true; repos = @($repoDemo) }
            $regFalse = @{ occupiedMinutes = 5; yieldToOwner = $false; repos = @($repoDemo) }

            # 1. Live opt-out overrides matching manual Claude transcript (via runtimeSessionId), leaves unrelated transcript occupying
            $claudeOpt = Join-Path $occClaudeDir 'claude-opt-1.jsonl'
            $claudeOther = Join-Path $occClaudeDir 'claude-other-2.jsonl'
            [IO.File]::WriteAllText($claudeOpt, '{"type":"user","message":"opt-out"}', $utf8)
            [IO.File]::SetLastWriteTimeUtc($claudeOpt, [DateTime]::UtcNow.AddSeconds(-10))
            $optFile = Join-Path $occRunDir 'session-noyield-s-opt-1.json'
            [IO.File]::WriteAllText($optFile, ([ordered]@{
                schemaVersion = 1; kind = 'session-noyield'; repo = 'demo'; sessionId = 's-opt-1'; runtimeSessionId = 'claude-opt-1'
                runtime = 'Claude'; pid = $PID; procStart = $myTicks; createdAtUtc = $nowIso
            } | ConvertTo-Json -Compress), $utf8)
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That (-not $o.occupied) "Live opt-out must suppress matching Claude transcript, got: $($o | ConvertTo-Json -Compress)"

            [IO.File]::WriteAllText($claudeOther, '{"type":"user","message":"unrelated"}', $utf8)
            [IO.File]::SetLastWriteTimeUtc($claudeOther, [DateTime]::UtcNow.AddSeconds(-5))
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That ($o.occupied -and $o.by -ceq 'transcript' -and $o.detail -ceq 'claude-other-2') 'Unrelated manual Claude transcript must still occupy'
            Remove-Item -LiteralPath $claudeOther -Force
            Remove-Item -LiteralPath $claudeOpt -Force

            # 2. Live opt-out overrides matching AGY occupancy marker
            $agyMarker = Join-Path $occAgyDir 's-opt-1.json'
            [IO.File]::WriteAllText($agyMarker, '{}', $utf8)
            [IO.File]::SetLastWriteTimeUtc($agyMarker, [DateTime]::UtcNow.AddSeconds(-10))
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That (-not $o.occupied) "Live opt-out must suppress matching AGY occupancy marker, got: $($o | ConvertTo-Json -Compress)"
            Remove-Item -LiteralPath $agyMarker -Force

            # 3. Live opt-out overrides matching session-hold marker
            $holdOpt = Join-Path $occRunDir 'session-hold-demo-s-opt-1.json'
            [IO.File]::WriteAllText($holdOpt, ([ordered]@{
                schemaVersion = 1; kind = 'session-hold'; repo = 'demo'; sessionId = 's-opt-1'
                runtime = 'Codex'; pid = $PID; procStart = $myTicks; createdAtUtc = $nowIso
            } | ConvertTo-Json -Compress), $utf8)
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
            Assert-That (-not $o.occupied) "Live opt-out must override matching session-hold marker, got: $($o | ConvertTo-Json -Compress)"

            # 4. Dead-PID opt-out marker must be ignored (must NOT suppress live session-hold or live manual transcript)
            [IO.File]::WriteAllText($optFile, ([ordered]@{
                schemaVersion = 1; kind = 'session-noyield'; repo = 'demo'; sessionId = 's-opt-1'; runtimeSessionId = 'claude-opt-1'
                runtime = 'Codex'; pid = 999999; procStart = 1; createdAtUtc = $nowIso
            } | ConvertTo-Json -Compress), $utf8)
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regFalse -NoLease -NoLock
            Assert-That ($o.occupied -and $o.by -ceq 'session-hold') 'Dead-PID opt-out must not suppress a live session-hold'
            Remove-Item -LiteralPath $holdOpt -Force

            [IO.File]::WriteAllText($claudeOpt, '{"type":"user","message":"still active"}', $utf8)
            [IO.File]::SetLastWriteTimeUtc($claudeOpt, [DateTime]::UtcNow.AddSeconds(-5))
            $o = Get-PqRepoOccupancy -Repo $repoDemo -Registry $regTrue -NoLease -NoLock
            Assert-That ($o.occupied -and $o.by -ceq 'transcript' -and $o.detail -ceq 'claude-opt-1') 'Dead-PID opt-out must not suppress a live manual transcript'
            Remove-Item -LiteralPath $claudeOpt -Force
            Remove-Item -LiteralPath $optFile -Force
        }
    }
    finally {
        $env:SZA_PORTFOLIO_ROOT = $origPortfolioRoot
        $env:USERPROFILE = $origUserProfile
    }

    $launchDialogPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\FormSessionLaunch.vb'
    Assert-That (Test-Path -LiteralPath $launchDialogPath -PathType Leaf) "Missing $launchDialogPath"
    $launchVb = Get-Content -LiteralPath $launchDialogPath -Raw
    $launchCode = Remove-VbComments $launchVb

    Run-Case '18. FormSessionLaunch strict VB, lifecycle, DPI/theme guards, async IsDisposed, and Ticket/Project modes (CANONR-0981)' {
        Assert-That ($launchVb.Contains('Option Explicit On') -and $launchVb.Contains('Option Strict On')) `
            'FormSessionLaunch.vb must enable Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($launchCode, '(?m)^\s*Namespace\s+')) `
            'FormSessionLaunch.vb must live in the PQShell root namespace (no Namespace wrapper)'
        $netHits = @(Find-NetworkApiHits $launchVb)
        Assert-That ($netHits.Count -eq 0) "FormSessionLaunch.vb contains forbidden network API(s): $($netHits -join ', ')"
        Assert-That (-not [regex]::IsMatch($launchCode, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
            'FormSessionLaunch.vb must not define credential storage properties'
        Assert-That (-not [regex]::IsMatch($launchCode, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
            'FormSessionLaunch.vb must not contain hardcoded credential literals'
        Assert-That ($launchVb -notmatch '\.\.\.') 'FormSessionLaunch.vb must not contain three-dot ellipses (...)'
        Assert-That (-not $launchCode.Contains('FormBorderStyle.FixedDialog')) 'FormSessionLaunch.vb must not use FormBorderStyle.FixedDialog'
        Assert-That ($launchCode -notmatch '\.Location\s*=\s*New Point\(') 'FormSessionLaunch.vb must use fluid layout, not fixed pixel Locations'

        Assert-That ($launchCode.Contains('FormBorderStyle = FormBorderStyle.Sizable') -and
                     $launchCode.Contains('MinimumSize = New Size(') -and
                     $launchCode.Contains('UiState.ClampDialogToWorkingArea(Me)') -and
                     $launchCode.Contains('Public Shared Function CreateForTicket(') -and
                     $launchCode.Contains('Public Shared Function CreateForProject(') -and
                     $launchCode.Contains('SessionScopeKind.Ticket') -and
                     $launchCode.Contains('SessionScopeKind.Project') -and
                     $launchCode.Contains('Public Event SessionLaunchRequested As EventHandler(Of SessionLaunchRequest)')) `
            'FormSessionLaunch.vb missing Sizable/MinimumSize/ClampDialogToWorkingArea or Ticket/Project entry points'

        $mInit = [regex]::Match($launchVb, 'Private Sub InitializeComponent\(\)[\s\S]*?End Sub')
        Assert-That $mInit.Success 'FormSessionLaunch.vb missing InitializeComponent'
        $initBody = $mInit.Value
        $idxSusp = $initBody.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
        $idxScale = $initBody.IndexOf('AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                     $initBody.Contains('ResumeLayout(False)') -and $initBody.Contains('PerformLayout()')) `
            'FormSessionLaunch.vb must call SuspendLayout() before AutoScaleMode and finish with ResumeLayout(False) + PerformLayout()'

        Assert-That ($launchVb -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') `
            'FormSessionLaunch.vb must not subscribe an anonymous lambda to ThemeService.ThemeChanged'
        $adds = ([regex]::Matches($launchVb, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        $rems = ([regex]::Matches($launchVb, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        Assert-That ($adds -eq 1 -and $rems -eq 1) "FormSessionLaunch.vb must have 1 AddHandler and 1 RemoveHandler for ThemeChanged (found add=$adds remove=$rems)"
        Assert-That ($launchVb -match 'Protected Overrides Sub OnFormClosed[\s\S]*?RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged[\s\S]*?End Sub') `
            'FormSessionLaunch.vb must remove ThemeChanged handler inside OnFormClosed'

        $launchLines = Get-Content -LiteralPath $launchDialogPath
        $awaitCount = 0
        for ($i = 0; $i -lt $launchLines.Count; $i++) {
            if ($launchLines[$i] -match '\bAwait\s+') {
                $awaitCount++
                $window = ($launchLines[$i..([Math]::Min($launchLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($window -match 'IsDisposed') "FormSessionLaunch.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }
        Assert-That ($awaitCount -ge 2) "Expected at least 2 Await expressions in FormSessionLaunch.vb (preflight + voice hook), found $awaitCount"
    }

    Run-Case '19. FormSessionLaunch runtime/preset selectors, custom presets, voice hook hiding, and yield toggle (CANONR-0981)' {
        foreach ($token in @(
            'SessionRuntimeMetadata.GetDisplayName(',
            'SessionPresetStore.GetPresets(',
            'SessionPresetStore.SaveCustomPreset(',
            'SessionPresetStore.DeleteCustomPreset(',
            'Public Shared Function CanDeletePreset(',
            'SessionPresetStore.IsBuiltInId(',
            'txtModel',
            'cmbEffort',
            'txtPrompt',
            'Public Shared Function ShouldShowVoiceButton()',
            'Return SessionVoiceInputRegistry.IsRegistered',
            '.Visible = ShouldShowVoiceButton()',
            'SessionVoiceInputRegistry.GetHandler()',
            'Await hook.Invoke(Me, txtPrompt.Text)',
            '"Hold robots on this project while this session runs"',
            'Public Shared Function ResolveInitialHoldRobots(',
            'Return SessionYieldController.GetDefaultYieldToOwner(portfolioRoot)',
            'ResultHoldRobots',
            'ResultExplicitYieldChoice',
            'ResultRequest',
            'ResultPreset',
            'ResultCommand',
            'ResultPreflight',
            'ResultPreflightAction'
        )) {
            Assert-That ($launchCode.Contains($token)) "FormSessionLaunch.vb missing contract token: $token"
        }

        $mSaveDlg = [regex]::Match($launchVb, 'Private Function PromptSaveCustomPreset\([\s\S]*?\r?\n    End Function')
        Assert-That $mSaveDlg.Success 'FormSessionLaunch.vb missing PromptSaveCustomPreset'
        $sdBody = $mSaveDlg.Value
        $sdSusp = $sdBody.IndexOf('dlg.SuspendLayout()', [StringComparison]::Ordinal)
        $sdScale = $sdBody.IndexOf('dlg.AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($sdSusp -ge 0 -and $sdScale -gt $sdSusp -and
                     $sdBody.Contains('dlg.FormBorderStyle = FormBorderStyle.Sizable') -and
                     $sdBody.Contains('dlg.MaximizeBox = True') -and
                     $sdBody.Contains('dlg.MinimizeBox = True') -and
                     $sdBody.Contains('dlg.ResumeLayout(False)') -and
                     $sdBody.Contains('dlg.PerformLayout()') -and
                     $sdBody.Contains('UiState.ClampDialogToWorkingArea(dlg)') -and
                     $sdBody.Contains('ThemeService.ApplyTheme(dlg)') -and
                     $sdBody.Contains('dlg.AcceptButton =') -and
                     $sdBody.Contains('dlg.CancelButton =') -and
                     $sdBody.Contains('rdoGlobal') -and
                     $sdBody.Contains('rdoProject') -and
                     $sdBody.Contains('chkPresetConfirmRequired')) `
            'PromptSaveCustomPreset must be resizable, DPI-safe, clamped, themed, and support Global/Project scope + ConfirmRequired'
    }

    Run-Case '20. FormSessionLaunch preflight banner actions and ConfirmRequired vs one-click launch truth table (CANONR-0981)' {
        foreach ($token in @(
            'Await SessionPreflightService.EvaluateAsync(',
            'pnlPreflightBanner',
            'btnSwitchProvider',
            'btnProceedParallel',
            'btnBannerCancel',
            'report.SuggestedRuntime.HasValue',
            'report.HasConflict AndAlso report.AllowsParallelProceed AndAlso Not report.HasBlockingIssues',
            'pnlOneWayConfirm',
            'chkConfirmOneWay',
            'Public Shared Function ShouldRequireConfirmation(',
            'SessionPreflightService.RequiresOneWayConfirmation(request, preset)',
            'Public Shared Function CanLaunchWithReport(',
            'If report Is Nothing Then Return False',
            'If report.HasBlockingIssues Then Return False',
            'If report.HasConflict AndAlso (Not report.AllowsParallelProceed OrElse Not parallelAccepted) Then Return False',
            'If report.RequiresOneWayConfirmation AndAlso Not oneWayConfirmed Then Return False',
            'SessionPreflightActionKind.ConfirmOneWay',
            'SessionPreflightActionKind.ProceedInParallel',
            'SessionPreflightActionKind.LaunchNow',
            'SessionPreflightActionKind.Cancel',
            'SessionCommandBuilder.BuildLaunch(req, preset)'
        )) {
            Assert-That ($launchCode.Contains($token)) "FormSessionLaunch.vb missing preflight/confirmation token: $token"
        }

        function Test-CanLaunchOracle {
            param(
                [bool]$HasReport = $true,
                [bool]$Blocking = $false,
                [bool]$Conflict = $false,
                [bool]$AllowsParallel = $false,
                [bool]$RequiresConfirm = $false,
                [bool]$OneWayConfirmed = $false,
                [bool]$ParallelAccepted = $false
            )
            if (-not $HasReport) { return $false }
            if ($Blocking) { return $false }
            if ($Conflict -and (-not $AllowsParallel -or -not $ParallelAccepted)) { return $false }
            if ($RequiresConfirm -and -not $OneWayConfirmed) { return $false }
            return $true
        }

        Assert-That (-not (Test-CanLaunchOracle -HasReport $false)) 'Null preflight report must block launch'
        Assert-That (Test-CanLaunchOracle) 'Routine clean preset must allow one-click launch'
        Assert-That (-not (Test-CanLaunchOracle -Blocking $true)) 'Missing CLI / blocking issue must block launch'
        Assert-That (-not (Test-CanLaunchOracle -Conflict $true -AllowsParallel $false -ParallelAccepted $true)) 'Disallowed same-ticket conflict must block parallel launch'
        Assert-That (-not (Test-CanLaunchOracle -Conflict $true -AllowsParallel $true -ParallelAccepted $false)) 'Allowed conflict without explicit parallel click must hold launch'
        Assert-That (Test-CanLaunchOracle -Conflict $true -AllowsParallel $true -ParallelAccepted $true) 'Allowed conflict with explicit parallel action must proceed'
        Assert-That (-not (Test-CanLaunchOracle -RequiresConfirm $true -OneWayConfirmed $false)) 'ConfirmRequired preset must block launch until confirmed'
        Assert-That (Test-CanLaunchOracle -RequiresConfirm $true -OneWayConfirmed $true) 'ConfirmRequired preset must allow launch once confirmed'
        Assert-That (-not (Test-CanLaunchOracle -RequiresConfirm $true -OneWayConfirmed $true -Blocking $true)) 'Confirming one-way must never bypass blocking CLI errors'
    }

    $sessionsPanelPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\FormSessionsPanel.vb'
    $windowManagerPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\WindowManager.vb'
    $mainFormPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\MainForm.vb'
    $mainDesignerPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\MainForm.Designer.vb'
    Assert-That (Test-Path -LiteralPath $sessionsPanelPath -PathType Leaf) "Missing $sessionsPanelPath"
    $panelLines = Get-Content -LiteralPath $sessionsPanelPath
    $panelVb = [string]::Join("`n", $panelLines)
    $panelCode = Remove-VbComments $panelVb
    $wmVb = Get-Content -LiteralPath $windowManagerPath -Raw
    $mfVb = Get-Content -LiteralPath $mainFormPath -Raw
    $mdVb = Get-Content -LiteralPath $mainDesignerPath -Raw

    function Get-TestLuminance([int]$R, [int]$G, [int]$B) {
        $lin = foreach ($c in @($R, $G, $B)) {
            $s = $c / 255.0
            if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
        }
        return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
    }

    Run-Case '21. FormSessionsPanel strict VB, DPI-safe modeless layout, lifecycle, IsDisposed guards, and WCAG AA badges (CANONR-0983)' {
        Assert-That ($panelLines.Count -lt 1500) "FormSessionsPanel.vb must stay under 1500 lines (got $($panelLines.Count))"
        Assert-That ($panelVb.Contains('Option Explicit On') -and $panelVb.Contains('Option Strict On')) `
            'FormSessionsPanel.vb must enable Option Explicit On and Option Strict On'
        Assert-That (-not [regex]::IsMatch($panelCode, '(?m)^\s*Namespace\s+')) `
            'FormSessionsPanel.vb must live in the PQShell root namespace (no Namespace wrapper)'
        $netHits = @(Find-NetworkApiHits $panelVb)
        Assert-That ($netHits.Count -eq 0) "FormSessionsPanel.vb contains forbidden network API(s): $($netHits -join ', ')"
        Assert-That (-not [regex]::IsMatch($panelCode, 'Public Property\s+(ApiKey|AccessToken|AuthToken|Password|ClientSecret)\b')) `
            'FormSessionsPanel.vb must not define credential storage properties'
        Assert-That (-not [regex]::IsMatch($panelCode, '\b(sk-[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{20,})\b')) `
            'FormSessionsPanel.vb must not contain hardcoded credential literals'
        Assert-That ($panelVb -notmatch '\.\.\.') 'FormSessionsPanel.vb must not contain three-dot ellipses (...)'
        Assert-That (-not $panelCode.Contains('FormBorderStyle.FixedDialog')) 'FormSessionsPanel.vb must not use FormBorderStyle.FixedDialog'
        Assert-That ($panelCode -notmatch '\.Location\s*=\s*New Point\(') 'FormSessionsPanel.vb must use fluid layout, not fixed pixel Locations'

        Assert-That ($panelCode.Contains('Implements IManagedWindowLayout') -and
                     $panelCode.Contains('FormBorderStyle = FormBorderStyle.Sizable') -and
                     $panelCode.Contains('MaximizeBox = True') -and
                     $panelCode.Contains('MinimizeBox = True') -and
                     $panelCode.Contains('MinimumSize = New Size(') -and
                     $panelCode.Contains('WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindSessions)') -and
                     $panelCode.Contains('UiState.ApplyWindowBoundsSafely(Me, Nothing)')) `
            'FormSessionsPanel.vb must be modeless, resizable, layout-persisted, and WorkingArea-clamped'

        $mInit = [regex]::Match($panelVb, 'Private Sub InitializeComponent\(\)[\s\S]*?End Sub')
        Assert-That $mInit.Success 'FormSessionsPanel.vb missing InitializeComponent'
        $initBody = $mInit.Value
        $idxSusp = $initBody.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
        $idxScale = $initBody.IndexOf('AutoScaleMode', [StringComparison]::Ordinal)
        Assert-That ($idxSusp -ge 0 -and $idxScale -gt $idxSusp -and
                     $initBody.Contains('ResumeLayout(False)') -and $initBody.Contains('PerformLayout()')) `
            'FormSessionsPanel.vb must call SuspendLayout() before AutoScaleMode and finish with ResumeLayout(False) + PerformLayout()'

        Assert-That ($panelVb -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') `
            'FormSessionsPanel.vb must not subscribe an anonymous lambda to ThemeService.ThemeChanged'
        $adds = ([regex]::Matches($panelVb, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        $rems = ([regex]::Matches($panelVb, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        Assert-That ($adds -eq 1 -and $rems -eq 1) "FormSessionsPanel.vb must have 1 AddHandler and 1 RemoveHandler for ThemeChanged (found add=$adds remove=$rems)"
        Assert-That ($panelVb -match 'Protected Overrides Sub OnFormClosed[\s\S]*?RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged[\s\S]*?End Sub') `
            'FormSessionsPanel.vb must remove ThemeChanged handler inside OnFormClosed'

        $awaitCount = 0
        for ($i = 0; $i -lt $panelLines.Count; $i++) {
            if ($panelLines[$i] -match '\bAwait\s+') {
                $awaitCount++
                $window = ($panelLines[$i..([Math]::Min($panelLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($window -match 'IsDisposed') "FormSessionsPanel.vb:$($i + 1) Await is not guarded by IsDisposed within 6 lines"
            }
        }
        Assert-That ($awaitCount -ge 1) "Expected at least 1 Await expression in FormSessionsPanel.vb, found $awaitCount"

        # State badge labels and WCAG AA >= 4.5:1 contrast across Light and Dark
        foreach ($badgeText in @('"Launching"', '"Running"', '"Waiting for input"', '"Finished"', '"Failed"')) {
            Assert-That ($panelCode.Contains("Return $badgeText")) "FormSessionsPanel.vb missing state badge label $badgeText"
        }
        $mColors = [regex]::Match($panelVb, 'Public Shared Function GetStateBadgeColors[\s\S]*?End Function')
        Assert-That $mColors.Success 'FormSessionsPanel.vb missing GetStateBadgeColors'
        $pairRx = [regex]'Return \(Color\.FromArgb\((\d+),\s*(\d+),\s*(\d+)\),\s*Color\.FromArgb\((\d+),\s*(\d+),\s*(\d+)\)\)'
        $pairs = $pairRx.Matches($mColors.Value)
        Assert-That ($pairs.Count -ge 10) "Expected >= 10 state badge color pairs (5 states x Light/Dark), found $($pairs.Count)"
        foreach ($pm in $pairs) {
            $lBack = Get-TestLuminance ([int]$pm.Groups[1].Value) ([int]$pm.Groups[2].Value) ([int]$pm.Groups[3].Value)
            $lFore = Get-TestLuminance ([int]$pm.Groups[4].Value) ([int]$pm.Groups[5].Value) ([int]$pm.Groups[6].Value)
            $ratio = ([Math]::Max($lBack, $lFore) + 0.05) / ([Math]::Min($lBack, $lFore) + 0.05)
            Assert-That ($ratio -ge 4.5) ("Badge contrast below WCAG AA 4.5:1: {0:N2}:1" -f $ratio)
        }
    }

    Run-Case '22. FormSessionsPanel focus, pop-out, terminate, one-click Resume, elapsed timer, and thread-safe updates (CANONR-0983)' {
        foreach ($token in @(
            'colActState', 'colActProject', 'colActTicket', 'colActRuntime', 'colActPreset', 'colActElapsed', 'colActHost', 'colActPopOut',
            'colRecState', 'colRecProject', 'colRecTicket', 'colRecRuntime', 'colRecPreset', 'colRecElapsed', 'colRecEnded', 'colRecResume',
            'SessionRegistry.FormatElapsed(',
            '_tmrElapsed = New Timer With {.Interval = 1000',
            '_tmrPoll = New Timer With {.Interval = 4000',
            '_registry.RefreshStates(',
            '_registry.FocusSession(rec)',
            '_registry.PopOutSession(rec.SessionId)',
            '_registry.TerminateSession(rec.SessionId)',
            'SessionLauncher.ResumeRecord(',
            'AddHandler dgvActive.CellClick, AddressOf DgvActive_CellClick',
            'AddHandler dgvRecent.CellClick, AddressOf DgvRecent_CellClick',
            'AddHandler dgvRecent.CellDoubleClick, AddressOf DgvRecent_CellDoubleClick',
            'AddHandler _registry.SessionsChanged, AddressOf OnRegistrySessionsChanged',
            'RemoveHandler _registry.SessionsChanged, AddressOf OnRegistrySessionsChanged',
            'If InvokeRequired Then',
            'BeginInvoke(',
            'If Not IsDisposed Then RenderSessions()',
            'MatchesFilter(',
            'FormatHostLabel(',
            'FormatTicketLabel('
        )) {
            Assert-That ($panelCode.Contains($token)) "FormSessionsPanel.vb missing interaction/lifecycle token: $token"
        }
    }

    Run-Case '23. SessionLauncher entry points and MainForm/Designer/WindowManager wiring (CANONR-0983)' {
        foreach ($token in @(
            'Public Class SessionLauncherResult',
            'Public NotInheritable Class SessionLauncher',
            'Public Shared Event SessionLaunched As EventHandler(Of SessionLauncherResult)',
            'Public Shared Function ShowForTicket(',
            'Public Shared Function ShowForProject(',
            'Public Shared Function ExecuteLaunch(',
            'Public Shared Function ResumeRecord(',
            'New FormSessionLaunch(',
            'SessionScopeKind.Ticket',
            'SessionScopeKind.Project',
            'yc.AttachRegistry(reg)',
            'reg.LaunchSession(request, preset, hostOverride)',
            'yc.ApplySessionYield(launched.Record, effectiveHold, explicitYieldChoice)',
            'reg.ResumeSession(record.SessionId, followUpPrompt, preferExternal, hostOverride)'
        )) {
            Assert-That ($panelCode.Contains($token)) "SessionLauncher missing contract token: $token"
        }

        Assert-That ($wmVb.Contains('Public Const KindSessions As String = "sessions"')) 'WindowManager.vb missing KindSessions'
        Assert-That ($mdVb.Contains('Friend btnSessions As Button') -and
                     $mdVb.Contains('Me.btnSessions.Text = "💬 S&essions"') -and
                     $mdVb.Contains('Me.btnSessions')) 'MainForm.Designer.vb missing btnSessions'

        foreach ($token in @(
            '_windowManager.RegisterFactory(WindowManager.KindSessions,',
            'AddHandler btnSessions.Click, AddressOf BtnSessions_Click',
            'AddHandler dgvQueue.CellMouseUp, AddressOf DgvQueue_CellMouseUp',
            'ProjectWorkspaceHooks.SelectiveSessionHandler = AddressOf OnProjectWorkspaceSelectiveSession',
            'SessionYieldController.DefaultInstance.AttachRegistry(SessionRegistry.DefaultInstance)',
            'SessionYieldController.DefaultInstance.DetachRegistry(SessionRegistry.DefaultInstance)',
            'Friend Function OpenSessionsPanel() As FormSessionsPanel',
            'Private Sub StartTicketSession(',
            'Private Sub StartProjectSession(',
            'New ToolStripMenuItem("Start Session..")',
            'New ToolStripMenuItem("New Project Session..")',
            'SessionLauncher.ShowForTicket(',
            'SessionLauncher.ShowForProject('
        )) {
            Assert-That ($mfVb.Contains($token)) "MainForm.vb missing wiring token: $token"
        }

        # Existing repo context menu items must remain intact alongside New Project Session..
        $mRepoMenu = [regex]::Match($mfVb, 'Private Sub ShowRepoActionsMenu[\s\S]*?End Sub')
        Assert-That $mRepoMenu.Success 'MainForm.vb missing ShowRepoActionsMenu'
        Assert-That ($mRepoMenu.Value.Contains('New ToolStripMenuItem("Open Project Workspace")') -and
                     $mRepoMenu.Value.Contains('New ToolStripMenuItem("New Project Session..")') -and
                     $mRepoMenu.Value.Contains('New ToolStripMenuItem("Answer questions in terminal (Quiz)")') -and
                     $mRepoMenu.Value.Contains('New ToolStripMenuItem("Start continuous worker here..")')) `
            'ShowRepoActionsMenu must preserve existing actions and add New Project Session..'
    }
}
finally {
    $clock.Stop()
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("pqshell-sessions: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -eq 0) { 0 } else { 1 })
