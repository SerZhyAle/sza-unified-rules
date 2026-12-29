#requires -Version 7.0
<#
.SYNOPSIS
    Cases for the Muse Code package: the tool-call adapter, the session-start memory, check 8 and the bump.

.DESCRIPTION
    The hooks run in this process with their stdin replaced, so no interpreter starts for them; check 8 is lifted
    out of check-rules.ps1 by its syntax tree. Only the version bump starts a child process. Muse itself is not
    needed, and nothing outside a scratch folder is written.

      1. edit_file that pushes a rules file past the hard limit: refused with exit 2 and the reason.
      2. edit_file and write_file that stay under the warning budget: silent; a write over it: a notice.
      3. powershell of an own-programs family: the reminder; a command outside them: silent.
      4. read_file, an unknown tool, broken input, SZA_HOOKS_OFF: allowed and silent.
      5. session start under Muse: the type memory gives way to the invariants, the global index is its own hook,
         both outputs stay under the 16384-byte ceiling; Claude Code's output is unchanged.
      6. check 8: this repository's manifest is in step; a missing skill, a stale version and a missing script are
         named.
      7. bump-canon-version writes the Muse manifest beside the Claude one.
      8. The manifest registers one script per hook and no matcher.
#>
[CmdletBinding()]
param([switch] $KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$adapter = Join-Path $repo 'hooks\muse-tool-call.ps1'
$sessionStart = Join-Path $repo 'hooks\session-start.ps1'

# Functions lifted out of a script by its syntax tree need the path wrapper the script itself loads.
. (Join-Path $PSScriptRoot '..\harness\lib\filedo-cli.ps1')

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string] $Name, [scriptblock] $Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

# A hook reads [Console]::In and may write to [Console]::Out or Error as well as to the pipeline: catch all three.
function Invoke-Hook([string] $Script, [string] $InputText) {
    Set-StrictMode -Off    # a host starts the hook without it, and a script called from here would inherit it
    $oldIn = [Console]::In; $oldOut = [Console]::Out; $oldErr = [Console]::Error
    $stdout = [IO.StringWriter]::new(); $stderr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetOut($stdout)
        [Console]::SetError($stderr)
        $global:LASTEXITCODE = 0
        $piped = @(& $Script) -join "`n"
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetOut($oldOut); [Console]::SetError($oldErr) }
    return [pscustomobject]@{ code = $code; out = ($piped + $stdout.ToString()).Trim(); err = $stderr.ToString().Trim() }
}

function New-Call([string] $Tool, [hashtable] $ToolInput, [string] $Cwd) {
    return (@{ hook_event_name = 'PreToolUse'; tool_name = $Tool; tool_input = $ToolInput; cwd = $Cwd } | ConvertTo-Json -Depth 5 -Compress)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('muse-plugin-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null
$saved = @{}
foreach ($name in 'SZA_HOOKS_OFF', 'MUSE_PLUGIN_ROOT', 'SZA_MEMORY_ROOT', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_USER_ENV_FILE', 'SZA_AGENT_MESSAGES_DIR', 'SZA_NO_AGENT_MESSAGES_HOOK', 'FILEDO_STATE_DIR', 'SZA_AGENT_ID', 'SZA_AGENT_NAME', 'SZA_PROJECT_KEY', 'SZA_PROJECT_NAME', 'SZA_PASS_TICKET', 'SZA_TICKET_ID', 'CLAUDE_CODE_SESSION_ID') {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
# An absent stand-in keeps the machine's User-scope guard switches and live agent-messages store out of every case.
$env:SZA_USER_ENV_FILE = Join-Path $scratch 'no-user-scope.json'
$env:FILEDO_STATE_DIR = Join-Path $scratch 'no-filedo-state'

try {
    # An adopting repository with a rules file just under the hard limit.
    $project = Join-Path $scratch 'project'
    New-Item -ItemType Directory -Path $project | Out-Null
    [IO.File]::WriteAllText((Join-Path $project '.sza-canon.json'), '{ "overlay": [], "canon": { "model": "reference" } }')
    [IO.File]::WriteAllText((Join-Path $project 'CLAUDE.md'), ('x' * 39990) + 'END')

    Run-Case '1 edit past the hard limit is refused' {
        $r = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'CLAUDE.md'; find = 'END'; replace = 'y' * 100 } $project)
        Assert-That ($r.code -eq 2) "exit $($r.code), out: $($r.out)"
        Assert-That ($r.err.Contains('REFUSED (sza rules budget)')) "stderr: $($r.err)"
    }
    Run-Case '2 under the budget silent, over the warning a notice' {
        $small = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'CLAUDE.md'; find = 'END'; replace = 'E' } $project)
        Assert-That ($small.code -eq 0 -and -not $small.out) "shrinking edit: $($small.code) $($small.out)"
        $tiny = Invoke-Hook $adapter (New-Call 'write_file' @{ path = 'AGENTS.md'; content = 'short' } $project)
        Assert-That ($tiny.code -eq 0 -and -not $tiny.out) "short write: $($tiny.code) $($tiny.out)"
        $big = Invoke-Hook $adapter (New-Call 'write_file' @{ path = (Join-Path $project 'GEMINI.md'); content = 'x' * 25000 } $project)
        Assert-That ($big.code -eq 0) "exit $($big.code)"
        Assert-That (($big.out | ConvertFrom-Json).hookSpecificOutput.additionalContext.Contains('over the 20000 budget')) "out: $($big.out)"
    }
    Run-Case '3 powershell reminder, own-programs guard and host-GUI refusal' {
        $copy = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'Copy-Item a b -Recurse' } $project)
        Assert-That ($copy.code -eq 0 -and $copy.out.Contains('additionalContext') -and $copy.out -match '(?i)filedo') "out: $($copy.out)"
        $quiet = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'git log -1' } $project)
        Assert-That ($quiet.code -eq 0 -and -not $quiet.out) "quiet command: $($quiet.out)"
        $guiDeny = Invoke-Hook $adapter (New-Call 'powershell' @{ command = '.\FileDo.exe --selftest' } $project)
        Assert-That ($guiDeny.code -eq 2 -and $guiDeny.err.Contains('guard-host-gui')) "gui deny: $($guiDeny.code) $($guiDeny.err)"
        $stageAllow = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'pwsh -NoProfile -File tools/harness/devices/windows-stage.ps1 run -Base . -Push bin -Command ".\FileDo.exe --selftest"' } $project)
        Assert-That ($stageAllow.code -eq 0 -and -not $stageAllow.err) "stage allow: $($stageAllow.code) $($stageAllow.err)"

        $guardProj = Join-Path $scratch 'guard-project'
        $guardBin = Join-Path $scratch 'guard-bin'
        New-Item -ItemType Directory -Path $guardProj, $guardBin -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $guardProj '.sza-profile.json'), '{ "ownProgramsGuard": true }')
        [IO.File]::WriteAllText((Join-Path $guardBin 'filedo.exe'), '')
        $savedPath = $env:PATH
        $savedGuard = $env:SZA_OWN_PROGRAMS_GUARD
        try {
            $env:PATH = $guardBin
            $env:SZA_OWN_PROGRAMS_GUARD = $null
            $guardDeny = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'du -sh .' } $guardProj)
            Assert-That ($guardDeny.code -eq 2 -and $guardDeny.err.Contains('filedo sizes <dir> --json')) "guard deny: $($guardDeny.code) $($guardDeny.err)"
            $env:SZA_OWN_PROGRAMS_GUARD = '0'
            $guardOff = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'du -sh .' } $guardProj)
            Assert-That ($guardOff.code -eq 0 -and -not $guardOff.err) "guard off: $($guardOff.code) $($guardOff.err)"
        }
        finally {
            $env:PATH = $savedPath
            $env:SZA_OWN_PROGRAMS_GUARD = $savedGuard
        }
    }
    Run-Case '4 everything else is allowed and silent' {
        foreach ($text in @((New-Call 'read_file' @{ path = 'CLAUDE.md' } $project), (New-Call 'search' @{ pattern = 'x' } $project), 'not json', '')) {
            $r = Invoke-Hook $adapter $text
            Assert-That ($r.code -eq 0 -and -not $r.out -and -not $r.err) "'$text': $($r.code) $($r.out) $($r.err)"
        }
        $env:SZA_HOOKS_OFF = '1'
        try {
            $off = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'CLAUDE.md'; find = 'END'; replace = 'y' * 100 } $project)
            Assert-That ($off.code -eq 0 -and -not $off.err) "switched off: $($off.code) $($off.err)"
        }
        finally { $env:SZA_HOOKS_OFF = $null }
    }
    Run-Case '5 session start stays under the ceiling of the host' {
        # The hooks write bytes to the standard output stream, past [Console]::Out: a child process reads them.
        $payload = @{ hook_event_name = 'SessionStart'; source = 'startup'; cwd = $project } | ConvertTo-Json -Compress
        $memory = Join-Path $scratch 'memory'
        $type = Join-Path $memory 'types\big'
        New-Item -ItemType Directory -Path $type -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $memory 'MEMORY.md'), ((1..400 | ForEach-Object { "- [note$_](note$_.md) - GLOBAL-MARKER line $_" }) -join "`n"))
        [IO.File]::WriteAllText((Join-Path $type 'type.json'), '{ "title": "Big", "match": { "overlay": ["A"] } }')
        [IO.File]::WriteAllText((Join-Path $type 'MEMORY.md'), ('- TYPE-MARKER ' + ('z' * 12000)))
        $adopter = Join-Path $scratch 'adopter'
        New-Item -ItemType Directory -Path $adopter | Out-Null
        [IO.File]::WriteAllText((Join-Path $adopter '.sza-canon.json'), '{ "overlay": ["A"], "channels": [], "role": "x", "site": { "kind": "none" } }')
        $typed = @{ hook_event_name = 'SessionStart'; cwd = $adopter } | ConvertTo-Json -Compress
        $env:SZA_MEMORY_ROOT = $memory
        try {
            $claude = $typed | & pwsh -NoProfile -File $sessionStart
            $env:MUSE_PLUGIN_ROOT = $repo
            $muse = $typed | & pwsh -NoProfile -File $sessionStart
            $global = $payload | & pwsh -NoProfile -File (Join-Path $repo 'hooks\muse-global-memory.ps1')
        }
        finally { $env:MUSE_PLUGIN_ROOT = $null; $env:SZA_MEMORY_ROOT = $null }
        $claudeText = ($claude -join '' | ConvertFrom-Json).hookSpecificOutput.additionalContext
        $museText = ($muse -join '' | ConvertFrom-Json).hookSpecificOutput.additionalContext
        $globalText = ($global -join '' | ConvertFrom-Json).hookSpecificOutput.additionalContext
        Assert-That ($claudeText.Contains('TYPE-MARKER') -and -not $claudeText.Contains('GLOBAL-MARKER')) 'Claude Code output changed'
        Assert-That ($museText.Contains('Hard invariants') -and -not $museText.Contains('TYPE-MARKER') -and $museText.Contains('over this host')) 'the type memory did not give way'
        Assert-That ($globalText.Contains('GLOBAL-MARKER line 1') -and $globalText.Contains('more lines: read')) 'the global index is missing or not cut'
        foreach ($out in $muse, $global) {
            $bytes = [Text.Encoding]::UTF8.GetByteCount($out -join '')
            Assert-That ($bytes -le 16384) "$bytes bytes of stdout"
        }
    }
    Run-Case '6 check 8' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'tools\check-rules.ps1'), [ref]$null, [ref]$null)
        $fn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-MusePlugin' }, $true))
        Assert-That ($fn.Count -eq 1) 'Test-MusePlugin is not defined exactly once'
        . ([scriptblock]::Create($fn[0].Extent.Text))
        $own = @(Test-MusePlugin -RepoRoot $repo)
        Assert-That ($own.Count -eq 0) "this repository: $($own -join '; ')"

        $broken = Join-Path $scratch 'broken'
        foreach ($d in '.muse-plugin', '.claude-plugin', 'skills\one', 'skills\two') { New-Item -ItemType Directory -Path (Join-Path $broken $d) -Force | Out-Null }
        foreach ($s in 'one', 'two') { [IO.File]::WriteAllText((Join-Path $broken "skills\$s\SKILL.md"), 'x') }
        [IO.File]::WriteAllText((Join-Path $broken '.claude-plugin\plugin.json'), '{ "name": "sza", "version": "2026.1.2" }')
        [IO.File]::WriteAllText((Join-Path $broken '.muse-plugin\plugin.json'),
            '{ "name": "sza", "version": "2026.1.1", "capabilities": { "skills": [ { "id": "one", "path": "skills/one/SKILL.md" }, { "id": "gone", "path": "skills/gone/SKILL.md" } ], "hooks": [ { "id": "h", "command": ["pwsh", "-File", "hooks/none.ps1"] } ] } }')
        $found = @(Test-MusePlugin -RepoRoot $broken) -join ' | '
        foreach ($want in 'version 2026.1.1 differs', 'skills/two/SKILL.md is not listed', 'skills/gone/SKILL.md does not exist', 'missing script hooks/none.ps1') {
            Assert-That ($found.Contains($want)) "no '$want' in: $found"
        }
    }
    Run-Case '7 the bump writes both manifests' {
        $root = Join-Path $scratch 'bump'
        foreach ($d in '.muse-plugin', '.claude-plugin') { New-Item -ItemType Directory -Path (Join-Path $root $d) -Force | Out-Null }
        [IO.File]::WriteAllText((Join-Path $root 'CANON_VERSION'), '2099.01.05.1')
        [IO.File]::WriteAllText((Join-Path $root '.claude-plugin\plugin.json'), "{`n  `"version`": `"2099.105.1`"`n}`n")
        [IO.File]::WriteAllText((Join-Path $root '.muse-plugin\plugin.json'), "{`n  `"schemaVersion`": 1,`n  `"version`": `"2099.105.1`"`n}`n")
        $null = & pwsh -NoProfile -File (Join-Path $repo 'tools\bump-canon-version.ps1') -Root $root 6>&1
        Assert-That ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
        $muse = [IO.File]::ReadAllText((Join-Path $root '.muse-plugin\plugin.json'))
        Assert-That ($muse -eq "{`n  `"schemaVersion`": 1,`n  `"version`": `"2099.105.2`"`n}`n") "muse manifest: $muse"
    }
    Run-Case '8 manifest wiring' {
        $hooks = @((Get-Content -LiteralPath (Join-Path $repo '.muse-plugin\plugin.json') -Raw | ConvertFrom-Json).capabilities.hooks)
        Assert-That ((@($hooks.event) -join ',') -eq 'SessionStart,SessionStart,UserPromptSubmit,PreToolUse,Stop') "events: $(@($hooks.event) -join ',')"
        $scripts = @($hooks | ForEach-Object { $_.command[-1] })
        Assert-That (@($scripts | Sort-Object -Unique).Count -eq $hooks.Count) "Muse refuses a script shared by two hooks: $($scripts -join ',')"
        Assert-That (@($hooks | Where-Object { $_.PSObject.Properties.Name -contains 'matcher' }).Count -eq 0) 'Muse refuses a matcher'
    }
    Run-Case '9 muse-tool-call AGENT-MESSAGES in-process delivery' {
        $msgRepo = Join-Path $scratch 'msg-repo'
        New-Item -ItemType Directory -Path (Join-Path $msgRepo 'PLAN') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $msgRepo '.sza-canon.json'), '{ "overlay": [], "canon": { "model": "reference" } }')
        [IO.File]::WriteAllText((Join-Path $msgRepo '.sza-profile.json'), (@{ version = '1'; projectName = 'demo-proj'; envPrefix = 'SZA'; paths = @{ specsDir = 'PLAN' } } | ConvertTo-Json -Depth 4))
        [IO.File]::WriteAllText((Join-Path $msgRepo 'PLAN\DEMO-0001_demo.md'), '# DEMO-0001')
        [IO.File]::WriteAllText((Join-Path $msgRepo 'CLAUDE.md'), ('x' * 39990) + 'END')

        function New-TestStore([string]$Tag) {
            $dir = Join-Path $scratch "store-$Tag"
            New-Item -ItemType Directory -Path (Join-Path $dir 'messages'), (Join-Path $dir 'acks') -Force | Out-Null
            return $dir
        }
        function Write-TestMsg([string]$Store, [string]$Id, [string]$Kind, [string]$TargetType, [string]$TargetValue, [string]$Text, [DateTime]$AtUtc, [string]$ExpIso = '') {
            $stamp = $AtUtc.ToUniversalTime().ToString('yyyyMMddTHHmmssfff', [Globalization.CultureInfo]::InvariantCulture) + 'Z'
            $safe = ($TargetValue.Trim() -replace '[^A-Za-z0-9\-]', '-' -replace '-{2,}', '-').Trim('-')
            $body = [ordered]@{
                schema    = 1
                id        = $Id
                at        = $AtUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
                kind      = $Kind
                target    = [ordered]@{ type = $TargetType; value = $TargetValue }
                sender    = [ordered]@{ id = 'agent-alpha'; name = 'amber-falcon'; program = 'claude-code'; project = 'sample-a'; ticket = 'DEMO-0001' }
                authority = 'agent'
                text      = $Text
            }
            if ($ExpIso) { $body['expiresAt'] = $ExpIso }
            [IO.File]::WriteAllText((Join-Path $Store "messages\${stamp}_${Kind}_${TargetType}_${safe}_${Id}.json"), ($body | ConvertTo-Json -Depth 5 -Compress), [Text.UTF8Encoding]::new($false))
        }

        $now = [DateTime]::UtcNow
        $env:SZA_AGENT_ID = 'agent-muse'
        $env:SZA_AGENT_NAME = 'nick-muse'
        $env:SZA_PROJECT_KEY = 'demo-proj'
        $env:SZA_PASS_TICKET = 'DEMO-0001'
        try {
            # stop refuses edit_file, write_file, powershell, mcp__filedo__write_text; allows clean-stop actions.
            $stopDir = New-TestStore 'muse-stop'
            Write-TestMsg $stopDir 'msg-m-stop' 'stop' 'agent' 'agent-muse' 'Stop Muse edits.' $now.AddMinutes(-1)
            $env:SZA_AGENT_MESSAGES_DIR = $stopDir
            foreach ($call in @(
                (New-Call 'edit_file' @{ path = 'src\app.ps1'; find = 'a'; replace = 'b' } $msgRepo),
                (New-Call 'write_file' @{ path = 'src\new.ps1'; content = 'x' } $msgRepo),
                (New-Call 'powershell' @{ command = 'git status' } $msgRepo),
                (New-Call 'mcp__filedo__write_text' @{ path = 'a.txt'; content = 'x' } $msgRepo)
            )) {
                $r = Invoke-Hook $adapter $call
                Assert-That ($r.code -eq 2 -and $r.err -match 'msg-m-stop' -and $r.err -match 'amber-falcon' -and $r.err -match 'info only') "stop should refuse: code=$($r.code) err=$($r.err)"
            }
            foreach ($clean in @(
                (New-Call 'edit_file' @{ path = 'PLAN\DEMO-0001_demo.md'; find = '#'; replace = '##' } $msgRepo),
                (New-Call 'powershell' @{ command = 'filedo agents confirm --id msg-m-stop' } $msgRepo),
                (New-Call 'mcp__filedo__agents' @{ action = 'read' } $msgRepo)
            )) {
                $r = Invoke-Hook $adapter $clean
                Assert-That ($r.code -eq 0 -and -not $r.err) "clean-stop should pass: code=$($r.code) err=$($r.err)"
            }

            # SZA_NO_AGENT_MESSAGES_HOOK=1 silences stop while still enforcing guard-rules-budget.
            $env:SZA_NO_AGENT_MESSAGES_HOOK = '1'
            try {
                $rOff = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'CLAUDE.md'; find = 'END'; replace = 'y' * 100 } $msgRepo)
                Assert-That ($rOff.code -eq 2 -and $rOff.err -match 'sza rules budget' -and $rOff.err -notmatch 'msg-m-stop') "no-hook budget: code=$($rOff.code) err=$($rOff.err)"
            }
            finally { $env:SZA_NO_AGENT_MESSAGES_HOOK = $null }

            # pause active refuses, expired allows.
            $pAct = New-TestStore 'muse-p-act'
            Write-TestMsg $pAct 'msg-m-pact' 'pause' 'project' 'demo-proj' 'Pause now.' $now.AddMinutes(-5) ($now.AddMinutes(30).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture))
            $env:SZA_AGENT_MESSAGES_DIR = $pAct
            $rp1 = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'src\app.ps1'; find = 'a'; replace = 'b' } $msgRepo)
            Assert-That ($rp1.code -eq 2 -and $rp1.err -match 'msg-m-pact') "active pause: $($rp1.code) $($rp1.err)"

            $pExp = New-TestStore 'muse-p-exp'
            Write-TestMsg $pExp 'msg-m-pexp' 'pause' 'project' 'demo-proj' 'Pause done.' $now.AddHours(-2) ($now.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture))
            $env:SZA_AGENT_MESSAGES_DIR = $pExp
            $rp2 = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'src\app.ps1'; find = 'a'; replace = 'b' } $msgRepo)
            Assert-That ($rp2.code -eq 0 -and -not $rp2.out -and -not $rp2.err) "expired pause: $($rp2.code) $($rp2.out) $($rp2.err)"

            # info shown once and merges cleanly with nudge-own-programs Copy-Item output.
            $infoDir = New-TestStore 'muse-info'
            Write-TestMsg $infoDir 'msg-m-info' 'info' 'agent' 'agent-muse' 'FYI updated.' $now.AddMinutes(-1)
            $env:SZA_AGENT_MESSAGES_DIR = $infoDir
            $ri1 = Invoke-Hook $adapter (New-Call 'powershell' @{ command = 'Copy-Item a b -Recurse' } $msgRepo)
            $parsed = $ri1.out | ConvertFrom-Json
            $ctx = [string]$parsed.hookSpecificOutput.additionalContext
            Assert-That ($ri1.code -eq 0 -and $ctx -match 'msg-m-info' -and $ctx -match '(?i)filedo') "merged info: $($ri1.out)"
            $ri2 = Invoke-Hook $adapter (New-Call 'edit_file' @{ path = 'src\app.ps1'; find = 'a'; replace = 'b' } $msgRepo)
            Assert-That ($ri2.code -eq 0 -and -not $ri2.out) "info repeat: $($ri2.out)"
        }
        finally {
            foreach ($k in 'SZA_AGENT_MESSAGES_DIR', 'SZA_NO_AGENT_MESSAGES_HOOK', 'SZA_AGENT_ID', 'SZA_AGENT_NAME', 'SZA_PROJECT_KEY', 'SZA_PASS_TICKET') {
                [Environment]::SetEnvironmentVariable($k, $null)
            }
        }
    }
    Run-Case '10 Muse Stop hook delivers unread once without loop' {
        $stopHook = Join-Path $repo 'hooks\on-stop-agent-messages.ps1'
        $stopDir = Join-Path $scratch 'store-muse-stop-ev'
        New-Item -ItemType Directory -Path (Join-Path $stopDir 'messages'), (Join-Path $stopDir 'acks') -Force | Out-Null
        $now = [DateTime]::UtcNow
        $stamp = $now.AddMinutes(-1).ToUniversalTime().ToString('yyyyMMddTHHmmssfff', [Globalization.CultureInfo]::InvariantCulture) + 'Z'
        $body = [ordered]@{
            schema = 1; id = 'msg-m-stop-ev'; at = $now.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
            kind = 'attention'; target = [ordered]@{ type = 'agent'; value = 'agent-muse-stop' }
            sender = [ordered]@{ id = 'agent-alpha'; name = 'amber-falcon'; program = 'claude-code'; project = 'sample-a'; ticket = 'DEMO-0001' }
            authority = 'agent'; text = 'Check before ending.'
        } | ConvertTo-Json -Depth 5 -Compress
        [IO.File]::WriteAllText((Join-Path $stopDir "messages\${stamp}_attention_agent_agent-muse-stop_msg-m-stop-ev.json"), $body, [Text.UTF8Encoding]::new($false))
        $payload = @{ hook_event_name = 'Stop'; cwd = $project } | ConvertTo-Json -Compress
        $env:SZA_AGENT_ID = 'agent-muse-stop'
        $env:SZA_AGENT_MESSAGES_DIR = $stopDir
        try {
            $env:SZA_NO_AGENT_MESSAGES_HOOK = '1'
            $rOff = Invoke-Hook $stopHook $payload
            Assert-That ($rOff.code -eq 0 -and -not $rOff.out) "no-hook stop: $($rOff.code) $($rOff.out)"
            $env:SZA_NO_AGENT_MESSAGES_HOOK = $null
            $r1 = Invoke-Hook $stopHook $payload
            $p1 = $r1.out | ConvertFrom-Json
            Assert-That ($r1.code -eq 0 -and $p1.decision -eq 'block' -and $p1.reason -match 'msg-m-stop-ev') "stop block: $($r1.code) $($r1.out)"
            $r2 = Invoke-Hook $stopHook $payload
            Assert-That ($r2.code -eq 0 -and -not $r2.out) "stop repeat: $($r2.code) $($r2.out)"
        }
        finally {
            foreach ($k in 'SZA_AGENT_MESSAGES_DIR', 'SZA_NO_AGENT_MESSAGES_HOOK', 'SZA_AGENT_ID') {
                [Environment]::SetEnvironmentVariable($k, $null)
            }
        }
    }
}
finally {
    foreach ($name in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("muse-plugin tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
