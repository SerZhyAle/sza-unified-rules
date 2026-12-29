#requires -Version 7.0
<#
    CANONR-1432: fast in-process tests for agent runtime, model, instance, and entrypoint resolution,
    queue-runner runtime mapping, session-env scrubbing, agent-id invariance, and schema-1 chat writes.
    Cases:
      1. Explicit <envPrefix>_AGENT_RUNTIME/MODEL/QUEUE_INSTANCE precedence over SZA_* and SZA_* fallback under custom envPrefix.
      2. Env marker detection (Claude Code + ANTHROPIC_MODEL, CLAUDE_CODE_SESSION_ID, Antigravity, Muse Code, Gemini CLI,
         Codex, Copilot) and negative checks for ambient MUSE_CONTRIBUTOR_MODE=0 and CODEX_HOME.
      3. Host-id and ancestor-process fallback (pqshellmodern, PQShell, muse-bin-*, agy, codex, claude, opencode, vibe-acp).
      4. Agent id invariance (Get-AgentIdentityResolution and Get-AgentIdentityId unchanged across runtime/model/instance changes).
      5. Real schema-1 progress chat records written via New-AgentChatMessage for claude-code, codex, antigravity, muse-code,
         pqshell, and pq-robot (with entrypoint=robot when SZA_TICKET_SOURCE=robot).
      6. Resolve-ChildAgentRuntime (AST-extracted from run-spec-queue.ps1) and Remove-PqAgentSessionEnv (from picker.ps1).
      7. PowerShell syntax parse check across all 8 modified scripts.
    Touches only a throwaway scratch folder under temp/CANONR-1432/ unless -KeepScratch is passed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$SourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$scratch = Join-Path $SourceRoot ("temp/CANONR-1432/test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fixture = Join-Path $scratch 'repo'
$chatDir = Join-Path $scratch 'agent-chat'
[void][IO.Directory]::CreateDirectory($fixture)
[void][IO.Directory]::CreateDirectory($chatDir)
Set-Content -LiteralPath (Join-Path $fixture '.sza-profile.json') -Value '{"envPrefix":"XYZ"}' -NoNewline

# Snapshot full environment so every variable added or cleared is restored cleanly.
$savedEnv = @{}
foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) {
    $savedEnv[[string]$entry.Key] = [string]$entry.Value
}

$managedPrefixes = @('ANTIGRAVITY_', 'CODEX_', 'COPILOT_', 'CLAUDE', 'GEMINI_', 'MUSE_', 'XYZ_', 'SZA_AGENT_', 'SZA_QUEUE_', 'SZA_TICKET_SOURCE', 'ANTHROPIC_MODEL')
function Clear-AgentTestEnv {
    foreach ($k in @([Environment]::GetEnvironmentVariables().Keys)) {
        $ks = [string]$k
        if ($managedPrefixes | Where-Object { $ks.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }) {
            [Environment]::SetEnvironmentVariable($ks, [NullString]::Value)
        }
    }
    $env:SZA_PROJECT_ROOT = $fixture
    $env:XYZ_AGENT_CHAT_ROOT = $chatDir
    $env:SZA_AGENT_CHAT_ROOT = $chatDir
    $env:XYZ_AGENT_NAME = 'test-agent'
    $env:SZA_AGENT_NAME = 'test-agent'
}

$run = 0; $passed = 0; $failed = 0
function Assert-Eq($Actual, $Expected, [string]$Label) {
    if ($Actual -cne $Expected) {
        throw "$Label - expected '$Expected', actual '$Actual'"
    }
}
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Clear-AgentTestEnv
    if (Get-Command Reset-SzaProfileCache -ErrorAction SilentlyContinue) { Reset-SzaProfileCache }
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

Push-Location -LiteralPath $fixture
try {
    $env:SZA_PROJECT_ROOT = $fixture
    . (Join-Path $SourceRoot 'tools/harness/locks/agent-lock.ps1')
    . (Join-Path $SourceRoot 'tools/harness/portfolio/lib/picker.ps1')

    # Case 1: explicit env precedence and SZA_* fallback under custom envPrefix.
    Test-Case 'explicit precedence and SZA_* fallback' {
        $env:XYZ_AGENT_RUNTIME = 'custom-rt'
        $env:SZA_AGENT_RUNTIME = 'pq-robot'
        $env:XYZ_AGENT_MODEL = 'custom-model'
        $env:SZA_AGENT_MODEL = 'sza-model'
        $env:XYZ_QUEUE_INSTANCE = 'xyz-1'
        $env:SZA_QUEUE_INSTANCE = 'sza-1'
        $env:XYZ_AGENT_ID = 'id-explicit-1'
        $id = Get-AgentIdentity
        Assert-Eq $id.runtime 'custom-rt' 'XYZ_AGENT_RUNTIME wins over SZA_AGENT_RUNTIME'
        Assert-Eq $id.model 'custom-model' 'XYZ_AGENT_MODEL wins over SZA_AGENT_MODEL'
        Assert-Eq $id.instance 'xyz-1' 'XYZ_QUEUE_INSTANCE wins over SZA_QUEUE_INSTANCE'

        $env:XYZ_AGENT_RUNTIME = $null
        $env:XYZ_AGENT_MODEL = $null
        $env:XYZ_QUEUE_INSTANCE = $null
        $id2 = Get-AgentIdentity
        Assert-Eq $id2.runtime 'pq-robot' 'SZA_AGENT_RUNTIME fallback under custom envPrefix'
        Assert-Eq $id2.model 'sza-model' 'SZA_AGENT_MODEL fallback under custom envPrefix'
        Assert-Eq $id2.instance 'sza-1' 'SZA_QUEUE_INSTANCE fallback under custom envPrefix'
    }

    # Case 2: program env marker detection + negative checks for ambient vars.
    Test-Case 'env markers and negative checks' {
        $env:XYZ_AGENT_HOST_WALK = '0'

        $env:CLAUDECODE = '1'
        $env:ANTHROPIC_MODEL = 'claude-sonnet-5-5'
        $id = Get-AgentIdentity
        Assert-Eq $id.runtime 'claude-code' 'CLAUDECODE -> claude-code'
        Assert-Eq $id.model 'claude-sonnet-5-5' 'ANTHROPIC_MODEL populates model for claude-code'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:CLAUDE_CODE_SESSION_ID = '11111111-1111-1111-1111-111111111111'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'claude-code' 'CLAUDE_CODE_SESSION_ID fallback -> claude-code'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:ANTIGRAVITY_AGENT = '1'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'antigravity' 'ANTIGRAVITY_AGENT -> antigravity'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:ANTIGRAVITY_CONVERSATION_ID = 'conv-123'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'antigravity' 'ANTIGRAVITY_* -> antigravity'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:MUSE_PLUGIN_ROOT = 'C:\muse\plugins\sza'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'muse-code' 'MUSE_PLUGIN_ROOT -> muse-code'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:MUSE_CONTRIBUTOR_MODE = '0'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'unknown' 'MUSE_CONTRIBUTOR_MODE alone stays unknown'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:CODEX_HOME = 'C:\Users\demo\.codex'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'unknown' 'CODEX_HOME alone stays unknown'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        [Environment]::SetEnvironmentVariable('ANTIGRAVITY_CONVERSATION_ID', '')
        [Environment]::SetEnvironmentVariable('CODEX_THREAD_ID', '')
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'unknown' 'empty-valued env keys stay unknown'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:CODEX_THREAD_ID = 'thread-1'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'codex' 'CODEX_THREAD_ID -> codex'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:COPILOT_CLI = '1'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'copilot' 'COPILOT_* -> copilot'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        $env:GEMINI_CLI = '1'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'gemini' 'GEMINI_CLI -> gemini'

        Clear-AgentTestEnv; $env:XYZ_AGENT_HOST_WALK = '0'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @()) 'unknown' 'clean env -> unknown'
    }

    # Case 3: host-id and ancestor-process fallback.
    Test-Case 'host id and ancestor process fallback' {
        Assert-Eq (Get-AgentIdentityRuntime -HostId 'host-pqshellmodern-26912-639341101246451642' -AncestorNames @()) 'pqshell' 'host-pqshellmodern -> pqshell'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'PQShell')) 'pqshell' 'PQShell ancestor -> pqshell'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'muse-bin-1.5.5-R11585.1')) 'muse-code' 'muse-bin-* ancestor -> muse-code'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'agy')) 'antigravity' 'agy ancestor -> antigravity'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'codex')) 'codex' 'codex ancestor -> codex'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'claude')) 'claude-code' 'claude ancestor -> claude-code'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'opencode')) 'opencode' 'opencode ancestor -> opencode'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'vibe-acp')) 'mistral-vibe' 'vibe-acp ancestor -> mistral-vibe'
        Assert-Eq (Get-AgentIdentityRuntime -AncestorNames @('pwsh', 'explorer')) 'unknown' 'unknown ancestor -> unknown'
    }

    # Case 4: agent id invariance.
    Test-Case 'agent id invariance' {
        $env:XYZ_AGENT_ID = '22222222-2222-2222-2222-222222222222'
        $before = Get-AgentIdentityResolution
        $env:XYZ_AGENT_RUNTIME = 'antigravity'
        $env:XYZ_AGENT_MODEL = 'gemini-pro-orchestrator'
        $env:XYZ_QUEUE_INSTANCE = 'pq1'
        $env:SZA_TICKET_SOURCE = 'robot'
        $after = Get-AgentIdentityResolution
        Assert-Eq $after.Id $before.Id 'explicit id unchanged'
        Assert-Eq $after.HostWalk 'not-reached' 'explicit hostWalk unchanged'

        Clear-AgentTestEnv
        $env:CLAUDE_CODE_SESSION_ID = '33333333-3333-3333-3333-333333333333'
        $before2 = Get-AgentIdentityId
        $env:SZA_AGENT_RUNTIME = 'claude-code'
        $env:SZA_AGENT_MODEL = 'opus'
        Assert-Eq (Get-AgentIdentityId) $before2 'CLAUDE_CODE_SESSION_ID id unchanged'
        Assert-Eq $before2 '33333333-3333-3333-3333-333333333333' 'CLAUDE_CODE_SESSION_ID value'

        Clear-AgentTestEnv
        $before3 = Get-AgentIdentityResolution
        $env:SZA_AGENT_RUNTIME = 'pq-robot'
        $env:SZA_AGENT_MODEL = 'gpt-6.2-sol'
        $after3 = Get-AgentIdentityResolution
        Assert-Eq $after3.Id $before3.Id 'host walk id unchanged'
        Assert-Eq $after3.HostWalk $before3.HostWalk 'host walk outcome unchanged'

        Clear-AgentTestEnv
        $env:XYZ_AGENT_HOST_WALK = '0'
        $before4 = Get-AgentIdentityResolution
        $env:SZA_AGENT_RUNTIME = 'muse-code'
        $after4 = Get-AgentIdentityResolution
        Assert-Eq $after4.Id "pid-$PID" 'pid fallback id shape'
        Assert-Eq $after4.Id $before4.Id 'pid fallback id unchanged'
    }

    # Case 5: real schema-1 progress chat records for all 6 required programs.
    Test-Case 'schema-1 chat records for 6 programs' {
        $scenarios = @(
            @{ rt = 'claude-code'; model = 'sonnet'; inst = 'r1'; src = 'robot'; ep = 'robot' },
            @{ rt = 'codex';       model = 'gpt-6.2-sol'; inst = 'pq1'; src = 'robot'; ep = 'robot' },
            @{ rt = 'antigravity'; model = 'gemini-pro-orchestrator'; inst = 'pq2'; src = 'robot'; ep = 'robot' },
            @{ rt = 'muse-code';   model = 'muse-spark-1.3'; inst = 'pq3'; src = 'robot'; ep = 'robot' },
            @{ rt = 'pqshell';     model = ''; inst = ''; src = ''; ep = '-' },
            @{ rt = 'pq-robot';    model = ''; inst = 'pq1'; src = ''; ep = '-' }
        )
        foreach ($sc in $scenarios) {
            Clear-AgentTestEnv
            $env:XYZ_AGENT_ID = "id-$($sc.rt)"
            $env:SZA_AGENT_RUNTIME = $sc.rt
            if ($sc.model) { $env:SZA_AGENT_MODEL = $sc.model }
            if ($sc.inst) { $env:SZA_QUEUE_INSTANCE = $sc.inst }
            if ($sc.src) { $env:SZA_TICKET_SOURCE = $sc.src }
            $msg = New-AgentChatMessage -Stream progress -Kind note -Ticket 'CANONR-1432' -Note "check $($sc.rt)" -NoSweep
            $disk = Get-Content -LiteralPath $msg.path -Raw | ConvertFrom-Json
            Assert-Eq $disk.schema 1 "schema for $($sc.rt)"
            Assert-Eq $disk.agent.id "id-$($sc.rt)" "id for $($sc.rt)"
            Assert-Eq $disk.agent.runtime $sc.rt "runtime for $($sc.rt)"
            Assert-Eq $disk.agent.model $(if ($sc.model) { $sc.model } else { 'unknown' }) "model for $($sc.rt)"
            Assert-Eq $disk.agent.instance $(if ($sc.inst) { $sc.inst } else { '-' }) "instance for $($sc.rt)"
            Assert-Eq $disk.agent.entrypoint $sc.ep "entrypoint for $($sc.rt)"
        }
    }

    # Case 6: Resolve-ChildAgentRuntime (AST-extracted) and Remove-PqAgentSessionEnv.
    Test-Case 'Resolve-ChildAgentRuntime and Remove-PqAgentSessionEnv' {
        $runnerPath = Join-Path $SourceRoot 'tools/harness/batch/run-spec-queue.ps1'
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$null, [ref]$errors)
        if ($errors.Count -gt 0) { throw "run-spec-queue.ps1 parse errors: $($errors.Count)" }
        $fnAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq 'Resolve-ChildAgentRuntime' }, $true)
        if ($null -eq $fnAst) { throw 'Resolve-ChildAgentRuntime not found in run-spec-queue.ps1' }
        . ([scriptblock]::Create($fnAst.Extent.Text))

        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'claude') 'claude-code' 'claude'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'claude-api') 'claude-code' 'claude-api'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'zai') 'claude-code' 'zai'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'codex') 'codex' 'codex'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'openai') 'codex' 'openai'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'gemini') 'antigravity' 'gemini'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'gemini-claude') 'antigravity' 'gemini-claude'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'muse') 'muse-code' 'muse'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'mistral') 'mistral-vibe' 'mistral'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider 'gemini-plan') 'opencode' 'gemini-plan'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider '' -Command 'C:\bin\muse-bin-1.5.5-R11585.1.exe') 'muse-code' 'binary fallback muse-bin'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider '' -Command 'C:\bin\agy.exe') 'antigravity' 'binary fallback agy'
        Assert-Eq (Resolve-ChildAgentRuntime -Provider '' -Command 'C:\bin\unknown.exe') 'pq-robot' 'binary fallback unknown -> pq-robot'

        $bag = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
        $bag['SZA_AGENT_ID'] = 'a'
        $bag['FMS_AGENT_RUNTIME'] = 'codex'
        $bag['SZA_AGENT_MODEL'] = 'opus'
        $bag['XYZ_QUEUE_INSTANCE'] = 'r1'
        $bag['ANTIGRAVITY_AGENT'] = '1'
        $bag['MUSE_PLUGIN_ROOT'] = 'C:\p'
        $bag['GEMINI_CLI'] = '1'
        $bag['COPILOT_CLI'] = '1'
        $bag['CODEX_THREAD_ID'] = 't1'
        $bag['MUSE_CONTRIBUTOR_MODE'] = '0'
        $bag['CODEX_HOME'] = 'C:\codex'
        $bag['ANTHROPIC_API_KEY'] = 'keep'
        $bag['CLAUDE_CODE_OAUTH_TOKEN'] = 'keep'
        Remove-PqAgentSessionEnv -Environment $bag
        foreach ($gone in @('SZA_AGENT_ID', 'FMS_AGENT_RUNTIME', 'SZA_AGENT_MODEL', 'XYZ_QUEUE_INSTANCE', 'ANTIGRAVITY_AGENT', 'MUSE_PLUGIN_ROOT', 'GEMINI_CLI', 'COPILOT_CLI', 'CODEX_THREAD_ID')) {
            if ($bag.ContainsKey($gone)) { throw "expected '$gone' to be stripped" }
        }
        foreach ($kept in @('MUSE_CONTRIBUTOR_MODE', 'CODEX_HOME', 'ANTHROPIC_API_KEY', 'CLAUDE_CODE_OAUTH_TOKEN')) {
            if (-not $bag.ContainsKey($kept)) { throw "expected '$kept' to be preserved" }
        }
    }

    # Case 7: parse check all 8 modified scripts.
    Test-Case 'syntax parse check on 8 modified scripts' {
        $targets = @(
            'tools/harness/locks/agent-identity.ps1',
            'tools/harness/batch/run-spec-queue.ps1',
            'tools/harness/portfolio/lib/picker.ps1',
            'tools/harness/portfolio/lib/loop.ps1',
            'tools/harness/portfolio/lib/stop.ps1',
            'tools/harness/portfolio/lib/queue-file.ps1',
            'tools/harness/portfolio/muse-exec-pass.ps1',
            'tools/harness/portfolio/vibe-acp-pass.ps1'
        )
        foreach ($rel in $targets) {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $SourceRoot $rel), [ref]$null, [ref]$errors)
            if ($errors.Count -gt 0) { throw "$rel has $($errors.Count) parse error(s): $($errors[0].Message)" }
        }
    }
}
finally {
    Pop-Location
    foreach ($k in @([Environment]::GetEnvironmentVariables().Keys)) {
        if (-not $savedEnv.ContainsKey([string]$k)) {
            [Environment]::SetEnvironmentVariable([string]$k, [NullString]::Value)
        }
    }
    foreach ($kv in $savedEnv.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable([string]$kv.Key, [string]$kv.Value)
    }
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("RESULT: {0}/{1} passed, {2} failed" -f $passed, $run, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
