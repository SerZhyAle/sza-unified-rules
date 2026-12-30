#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for templates/codex-hooks.json, tools/install-codex-hooks.ps1, and
    hooks/guard-agent-messages.ps1 -Codex (CANONR-1449) and hooks/guard-filedo-mcp-program.ps1 -Codex
    (CANONR-1510).

.DESCRIPTION
    Exercises everything against scratch directories and stub files (never modifies the live
    ~/.codex/hooks.json or ~/.codex/config.toml):
      1. templates/codex-hooks.json structure, PreToolUse (-Codex) and Stop entries,
         {{HOOKS_DIR}} placeholder, zero hardcoded local paths, and existing hook scripts.
      2. tools/install-codex-hooks.ps1 CLI lifecycle (missing -Check, -DryRun, apply UTF-8 no BOM
         with /hooks trust note, clean -Check, idempotent apply, drifted entry -Check & repair,
         merge preserving unrelated SessionStart/PreToolUse entries and CRLF, -TargetPath
         override, invalid/stale template refusal, and exit 2 on invalid inputs).
      3. Direct verdict checks for hooks/guard-agent-messages.ps1 -Codex and
         hooks/on-stop-agent-messages.ps1 against a scratch AGENT-MESSAGES 0.1 store:
         active stop emits JSON permissionDecision=deny with exit 0; clean-stop read passes;
         unread info emits additionalContext once; Stop emits decision=block once.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$templatePath = Join-Path $repoRoot 'templates\codex-hooks.json'
$installPath = Join-Path $repoRoot 'tools\install-codex-hooks.ps1'
$hooksDir = Join-Path $repoRoot 'hooks'
$guardPath = Join-Path $hooksDir 'guard-agent-messages.ps1'
$stopPath = Join-Path $hooksDir 'on-stop-agent-messages.ps1'
$utf8 = [Text.UTF8Encoding]::new($false)

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-codex-hooks-install-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:run = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try {
        & $Body
        Write-Host "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

try {
    Test-Case '1. templates/codex-hooks.json structure, placeholder, and referenced scripts' {
        Assert-That (Test-Path -LiteralPath $templatePath -PathType Leaf) 'template missing'
        $raw = [IO.File]::ReadAllText($templatePath, $utf8)
        Assert-That (-not $raw.Contains("`r")) 'template must use LF endings'
        Assert-That ($raw -notmatch '(?i)[A-Z]:[\\/]|/Users/|/home/') 'template must not hardcode local paths'
        $doc = $raw | ConvertFrom-Json
        $preHooks = @($doc.hooks.PreToolUse)
        $stopHooks = @($doc.hooks.Stop)
        Assert-That ($preHooks.Count -eq 2) "expected 2 PreToolUse entries, got $($preHooks.Count)"
        $programH = $preHooks[1].hooks[0]
        Assert-That ($preHooks[1].matcher -ceq '^mcp__filedo__(run_program|run_chain|task)$') "bad matcher: $($preHooks[1].matcher)"
        Assert-That ($programH.commandWindows -match '\{\{HOOKS_DIR\}\}/guard-filedo-mcp-program\.ps1' -and $programH.command -match '-Codex' -and $programH.commandWindows -match '-Codex') "bad program commandWindows: $($programH.commandWindows)"
        Assert-That ($stopHooks.Count -eq 1) "expected 1 Stop entry, got $($stopHooks.Count)"
        $preH = $preHooks[0].hooks[0]
        $stopH = $stopHooks[0].hooks[0]
        Assert-That ($preH.command -match '\{\{HOOKS_DIR\}\}/guard-agent-messages\.ps1' -and $preH.command -match '-Codex') "bad PreToolUse command: $($preH.command)"
        Assert-That ($preH.commandWindows -match '\{\{HOOKS_DIR\}\}/guard-agent-messages\.ps1' -and $preH.commandWindows -match '-Codex') "bad PreToolUse commandWindows: $($preH.commandWindows)"
        Assert-That ($stopH.command -match '\{\{HOOKS_DIR\}\}/on-stop-agent-messages\.ps1') "bad Stop command: $($stopH.command)"
        Assert-That ($stopH.commandWindows -match '\{\{HOOKS_DIR\}\}/on-stop-agent-messages\.ps1') "bad Stop commandWindows: $($stopH.commandWindows)"
        Assert-That (Test-Path -LiteralPath $guardPath -PathType Leaf) 'guard-agent-messages.ps1 missing'
        Assert-That (Test-Path -LiteralPath $stopPath -PathType Leaf) 'on-stop-agent-messages.ps1 missing'
    }

    Test-Case '2. install-codex-hooks.ps1 lifecycle, merge preservation, refusal, and exit codes' {
        $fakeHome = Join-Path $scratch 'fake-home'
        $target = Join-Path $fakeHome '.codex/hooks.json'
        $overrideTarget = Join-Path $scratch 'custom/codex-hooks.json'
        $staleTpl = Join-Path $scratch 'stale-tpl.json'
        $badJsonTpl = Join-Path $scratch 'bad-json.json'
        $badTarget = Join-Path $scratch 'bad-target.json'
        $mergeTarget = Join-Path $scratch 'merge-home/.codex/hooks.json'
        $tplText = [IO.File]::ReadAllText($templatePath, $utf8)
        Write-Utf8 $staleTpl ($tplText.Replace(' -Codex', ''))
        Write-Utf8 $badJsonTpl '{broken'
        Write-Utf8 $badTarget '{not-json'
        $mergeInitial = (@(
            '{'
            '  "hooks": {'
            '    "SessionStart": [{ "hooks": [{ "type": "command", "command": "echo hi" }] }],'
            '    "PreToolUse": [{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "echo custom" }] }]'
            '  }'
            '}'
        ) -join "`r`n") + "`r`n"
        Write-Utf8 $mergeTarget $mergeInitial

        $driver = Join-Path $scratch 'run-driver.ps1'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $overrideTarget) -Force
        Write-Utf8 $driver @'
param(
    $Install, $HomeDir, $Target, $OverrideTarget, $MergeHome, $MergeTarget,
    $GoodTpl, $StaleTpl, $BadJsonTpl, $BadTarget, $HooksDir, $MissingPath,
    $GuardPath, $StopPath, $StoreDir
)
$ErrorActionPreference = 'Continue'
function Run-Step([string]$Tag, [hashtable]$ArgsMap) {
    $out = (& $Install @ArgsMap *>&1 | ForEach-Object { "$_" }) -join ' || '
    [pscustomobject]@{ tag = $Tag; code = $LASTEXITCODE; out = $out }
}
$rows = @()
$rows += Run-Step 'check_missing' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'dry_create' @{ DryRun = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += [pscustomobject]@{ tag = 'dry_no_file'; code = $(if (Test-Path -LiteralPath $Target) { 1 } else { 0 }); out = '' }
$rows += Run-Step 'apply_create' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'check_clean' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'apply_idem' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$cur = [IO.File]::ReadAllText($Target)
[IO.File]::WriteAllText($Target, $cur.Replace('"timeout": 10', '"timeout": 99'), [Text.UTF8Encoding]::new($false))
$rows += Run-Step 'check_drift' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'apply_repair' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'check_repaired' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$old = [IO.File]::ReadAllText($Target) | ConvertFrom-Json
$old.hooks.PreToolUse = @($old.hooks.PreToolUse[0])
[IO.File]::WriteAllText($OverrideTarget + '.old', ($old | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
$rows += Run-Step 'check_one_entry' @{ Check = $true; TargetPath = "$OverrideTarget.old"; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'apply_one_entry' @{ TargetPath = "$OverrideTarget.old"; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'check_two_entries' @{ Check = $true; TargetPath = "$OverrideTarget.old"; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'apply_merge' @{ HomeDir = $MergeHome; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'check_merge_clean' @{ Check = $true; HomeDir = $MergeHome; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'apply_override' @{ TargetPath = $OverrideTarget; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'refuse_stale_tpl' @{ TargetPath = $Target; TemplatePath = $StaleTpl; HooksDir = $HooksDir }
$rows += Run-Step 'bad_empty_home' @{ HomeDir = ''; TemplatePath = $GoodTpl; HooksDir = $HooksDir }
$rows += Run-Step 'bad_missing_tpl' @{ HomeDir = $HomeDir; TemplatePath = $MissingPath; HooksDir = $HooksDir }
$rows += Run-Step 'bad_missing_hooks' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; HooksDir = $MissingPath }
$rows += Run-Step 'bad_json_tpl' @{ HomeDir = $HomeDir; TemplatePath = $BadJsonTpl; HooksDir = $HooksDir }
$rows += Run-Step 'bad_json_target' @{ TargetPath = $BadTarget; TemplatePath = $GoodTpl; HooksDir = $HooksDir }

# Case 3 hook verdicts in the same child pwsh process
$env:SZA_HOOKS_OFF = ''
$env:SZA_NO_AGENT_MESSAGES_HOOK = ''
$env:SZA_AGENT_MESSAGES_DIR = $StoreDir
$env:SZA_AGENT_ID = 'codex-agent-1'
$env:SZA_PROJECT_KEY = 'codex-proj'
$env:SZA_TICKET_ID = 'CDX-0001'
$msgsDir = Join-Path $StoreDir 'messages'
$null = New-Item -ItemType Directory -Path $msgsDir -Force
$now = [DateTime]::UtcNow
$at = $now.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
$exp = $now.AddMinutes(30).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
$stamp = $now.ToString('yyyyMMddTHHmmssfff')

function Write-Msg([string]$Kind, [string]$Id, [string]$Text, [string]$TargetType = 'agent', [string]$TargetKey = 'codex-agent-1') {
    $fn = "${stamp}Z_${Kind}_${TargetType}_${TargetKey}_${Id}.json"
    $obj = [ordered]@{
        schema = 1; id = $Id; kind = $Kind; authority = 'agent'; at = $at
        sender = [ordered]@{ id = 'sender-1'; name = 'SenderOne'; program = 'claude'; project = 'other' }
        target = [ordered]@{ type = $TargetType; value = $TargetKey }
        text = $Text
    }
    if ($Kind -eq 'pause') { $obj['expiresAt'] = $exp }
    [IO.File]::WriteAllText((Join-Path $msgsDir $fn), ($obj | ConvertTo-Json -Compress -Depth 4), [Text.UTF8Encoding]::new($false))
}
function Invoke-HookJson([string]$Script, [string]$JsonIn, [switch]$CodexFlag) {
    $oldIn = [Console]::In; $oldOut = [Console]::Out; $oldErr = [Console]::Error
    $swOut = [IO.StringWriter]::new(); $swErr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($JsonIn))
        [Console]::SetOut($swOut); [Console]::SetError($swErr)
        $global:LASTEXITCODE = 0
        if ($CodexFlag) { & $Script -Codex } else { & $Script }
        $c = [int]$global:LASTEXITCODE
    }
    finally {
        [Console]::SetIn($oldIn); [Console]::SetOut($oldOut); [Console]::SetError($oldErr)
    }
    [pscustomobject]@{ code = $c; stdout = $swOut.ToString().Trim(); stderr = $swErr.ToString().Trim() }
}

$bashEdit = '{"hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"' + ($StoreDir.Replace('\','\\')) + '","session_id":"codex-agent-1","tool_input":{"command":"echo edit"}}'
$bashRead = '{"hook_event_name":"PreToolUse","tool_name":"Bash","cwd":"' + ($StoreDir.Replace('\','\\')) + '","session_id":"codex-agent-1","tool_input":{"command":"filedo agents read --json"}}'
$stopIn = '{"hook_event_name":"Stop","cwd":"' + ($StoreDir.Replace('\','\\')) + '","session_id":"codex-agent-1","stop_hook_active":false}'

Write-Msg -Kind 'stop' -Id 'msg-cdx-stop-1' -Text 'Stop and release locks'
$h1 = Invoke-HookJson -Script $GuardPath -JsonIn $bashEdit -CodexFlag
$h2 = Invoke-HookJson -Script $GuardPath -JsonIn $bashRead -CodexFlag
Remove-Item (Join-Path $msgsDir '*msg-cdx-stop-1*') -Force

Write-Msg -Kind 'info' -Id 'msg-cdx-info-1' -Text 'Heads up info'
$h3 = Invoke-HookJson -Script $GuardPath -JsonIn $bashEdit -CodexFlag
$h4 = Invoke-HookJson -Script $GuardPath -JsonIn $bashEdit -CodexFlag

Write-Msg -Kind 'attention' -Id 'msg-cdx-attn-1' -Text 'Unread turn-end notice'
$h5 = Invoke-HookJson -Script $StopPath -JsonIn $stopIn
$h6 = Invoke-HookJson -Script $StopPath -JsonIn $stopIn

$programPath = Join-Path (Split-Path -Parent $GuardPath) 'guard-filedo-mcp-program.ps1'
function New-ProgramCall([string]$Program, [string[]]$ProgramArgs) {
    @{ hook_event_name = 'PreToolUse'; tool_name = 'mcp__filedo__run_program'; cwd = $StoreDir; tool_input = @{ program = $Program; args = $ProgramArgs } } | ConvertTo-Json -Compress -Depth 5
}
$h7 = Invoke-HookJson -Script $programPath -JsonIn (New-ProgramCall 'shutdown' @('/r', '/t', '0')) -CodexFlag
$h8 = Invoke-HookJson -Script $programPath -JsonIn (New-ProgramCall 'git' @('status')) -CodexFlag

[pscustomobject]@{
    cli = $rows
    hooks = @{ stopDeny = $h1; stopClean = $h2; infoOnce = $h3; infoRepeat = $h4; stopHookOnce = $h5; stopHookRepeat = $h6; programDeny = $h7; programAllow = $h8 }
} | ConvertTo-Json -Compress -Depth 6
'@

        $storeDir = Join-Path $scratch 'store'
        $rawOut = (& pwsh -NoProfile -File $driver `
            -Install $installPath -HomeDir $fakeHome -Target $target -OverrideTarget $overrideTarget `
            -MergeHome (Join-Path $scratch 'merge-home') -MergeTarget $mergeTarget `
            -GoodTpl $templatePath -StaleTpl $staleTpl -BadJsonTpl $badJsonTpl -BadTarget $badTarget `
            -HooksDir $hooksDir -MissingPath (Join-Path $scratch 'none') `
            -GuardPath $guardPath -StopPath $stopPath -StoreDir $storeDir 2>&1) -join "`n"
        $script:probeRes = $rawOut | ConvertFrom-Json
        $byTag = @{}
        foreach ($r in $script:probeRes.cli) { $byTag[$r.tag] = $r }

        Assert-That ($byTag['check_missing'].code -eq 1 -and $byTag['check_missing'].out -match 'missing file') "check_missing: $($byTag['check_missing'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['dry_create'].code -eq 0 -and $byTag['dry_no_file'].code -eq 0) "dry_create failed"
        Assert-That ($byTag['apply_create'].code -eq 0 -and (Test-Path -LiteralPath $target)) "apply_create: $($byTag['apply_create'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_create'].out -match '/hooks') "apply_create missing /hooks trust note: $($byTag['apply_create'].out)"
        $bytes = [IO.File]::ReadAllBytes($target)
        Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'BOM written to hooks.json'
        Assert-That ($byTag['check_clean'].code -eq 0) "check_clean: $($byTag['check_clean'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_idem'].code -eq 0 -and $byTag['apply_idem'].out -match 'changed=0') "apply_idem: $($byTag['apply_idem'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['check_drift'].code -eq 1 -and $byTag['check_drift'].out -match 'differs from template') "check_drift: $($byTag['check_drift'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_repair'].code -eq 0 -and $byTag['check_repaired'].code -eq 0) "repair failed"
        Assert-That ($byTag['check_one_entry'].code -eq 1 -and $byTag['check_one_entry'].out -match 'missing managed entry guard-filedo-mcp-program') "check_one_entry: $($byTag['check_one_entry'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_one_entry'].code -eq 0 -and $byTag['check_two_entries'].code -eq 0) "one-entry upgrade: $($byTag['check_two_entries'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_merge'].code -eq 0 -and $byTag['check_merge_clean'].code -eq 0) "merge failed: $($byTag['apply_merge'] | ConvertTo-Json -Compress)"
        $mergedRaw = [IO.File]::ReadAllText($mergeTarget, $utf8)
        Assert-That ($mergedRaw.Contains("`r`n")) 'merge did not preserve CRLF'
        $mergedObj = $mergedRaw | ConvertFrom-Json
        Assert-That (@($mergedObj.hooks.SessionStart).Count -eq 1) 'merge dropped SessionStart'
        Assert-That (@($mergedObj.hooks.PreToolUse).Count -eq 3) 'merge did not preserve custom PreToolUse alongside both managed entries'
        Assert-That (@($mergedObj.hooks.Stop).Count -eq 1) 'merge missing Stop entry'
        Assert-That ($byTag['apply_override'].code -eq 0 -and (Test-Path -LiteralPath $overrideTarget)) 'TargetPath override failed'
        Assert-That ($byTag['refuse_stale_tpl'].code -eq 1 -and $byTag['refuse_stale_tpl'].out -match '-Codex') "refuse_stale_tpl: $($byTag['refuse_stale_tpl'] | ConvertTo-Json -Compress)"
        foreach ($tag in 'bad_empty_home', 'bad_missing_tpl', 'bad_missing_hooks', 'bad_json_tpl', 'bad_json_target') {
            Assert-That ($byTag[$tag].code -eq 2) "${tag}: expected exit 2, got $($byTag[$tag].code) ($($byTag[$tag].out))"
        }
    }

    Test-Case '3. guard-agent-messages.ps1 -Codex and on-stop-agent-messages.ps1 verdicts' {
        $h = $script:probeRes.hooks
        Assert-That ($h.stopDeny.code -eq 0) "stopDeny exit $($h.stopDeny.code)"
        $denyObj = $h.stopDeny.stdout | ConvertFrom-Json
        Assert-That ($denyObj.hookSpecificOutput.hookEventName -ceq 'PreToolUse') 'wrong hookEventName'
        Assert-That ($denyObj.hookSpecificOutput.permissionDecision -ceq 'deny') "expected deny, got $($denyObj.hookSpecificOutput.permissionDecision)"
        Assert-That (-not [string]::IsNullOrWhiteSpace($denyObj.hookSpecificOutput.permissionDecisionReason)) 'empty permissionDecisionReason'
        Assert-That ($denyObj.hookSpecificOutput.permissionDecisionReason -match 'authority: agent') 'missing non-authority notice'

        Assert-That ($h.stopClean.code -eq 0 -and [string]::IsNullOrEmpty($h.stopClean.stdout)) "stopClean should pass silently: $($h.stopClean.stdout)"

        Assert-That ($h.infoOnce.code -eq 0) "infoOnce exit $($h.infoOnce.code)"
        $infoObj = $h.infoOnce.stdout | ConvertFrom-Json
        Assert-That ($infoObj.hookSpecificOutput.additionalContext -match 'Heads up info') "infoOnce missing text: $($h.infoOnce.stdout)"
        Assert-That ($h.infoRepeat.code -eq 0 -and [string]::IsNullOrEmpty($h.infoRepeat.stdout)) "infoRepeat should be silent: $($h.infoRepeat.stdout)"

        Assert-That ($h.stopHookOnce.code -eq 0) "stopHookOnce exit $($h.stopHookOnce.code)"
        $stopObj = $h.stopHookOnce.stdout | ConvertFrom-Json
        Assert-That ($stopObj.decision -ceq 'block' -and $stopObj.reason -match 'Unread turn-end notice') "stopHookOnce: $($h.stopHookOnce.stdout)"
        Assert-That ($h.stopHookRepeat.code -eq 0 -and [string]::IsNullOrEmpty($h.stopHookRepeat.stdout)) "stopHookRepeat should be silent: $($h.stopHookRepeat.stdout)"
    }

    Test-Case '4. guard-filedo-mcp-program.ps1 -Codex verdicts' {
        $h = $script:probeRes.hooks
        Assert-That ($h.programDeny.code -eq 0 -and [string]::IsNullOrEmpty($h.programDeny.stderr)) "programDeny exit $($h.programDeny.code) stderr=$($h.programDeny.stderr)"
        $deny = ($h.programDeny.stdout | ConvertFrom-Json).hookSpecificOutput
        Assert-That ($deny.hookEventName -ceq 'PreToolUse' -and $deny.permissionDecision -ceq 'deny') "expected deny: $($h.programDeny.stdout)"
        Assert-That ($deny.permissionDecisionReason -match 'run_program starts shutdown') "reason: $($deny.permissionDecisionReason)"
        Assert-That ($h.programAllow.code -eq 0 -and [string]::IsNullOrEmpty($h.programAllow.stdout)) "programAllow should pass silently: $($h.programAllow.stdout)"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($script:failed -gt 0) {
    Write-Host "codex-hooks-install: FAILED ($($script:failed) of $($script:run) failed)" -ForegroundColor Red
    exit 1
}
Write-Host "codex-hooks-install: OK ($($script:run) cases)" -ForegroundColor Green
exit 0
