<#
guard-agent-model.ps1 - Claude Code PreToolUse hook (matcher: Agent|Task|Workflow), shipped by the sza plugin.

Stops a subagent from building a ticket on an expensive model (Opus or Fable).

Canon home: AI_USAGE.md section 3, "Route a subagent to a tier deliberately" (owner order 2026-12-23). The same
order stood there as text while spawns without a model kept running on the session's Opus.

Refused (exit 2) - a ticket-building spawn whose model resolves to Opus or Fable: named in the call, pinned by
the agent's definition, taken from CLAUDE_CODE_SUBAGENT_MODEL, or inherited from the session.
Allowed with a notice - any other spawn that inherits such a session model without a model named in the call.
Allowed untouched - a cheaper model; a fork (always the parent's model); the read-only agent types; a prompt that
says `read-only`; a robot pass (SZA_TICKET_SOURCE=robot), which has routes of its own.

"Ticket-building" is read off the text: a lifecycle skill call, or a ticket id or PLAN/ spec path beside a verb
such as implement, fix, verify or audit. A brief that calls itself read-only passes; otherwise a description holding both is
enough. It is a heuristic over a prompt, so it can miss a vaguely worded brief.

Model order (vendor sub-agents page): call, definition, CLAUDE_CODE_SUBAGENT_MODEL, parent;
CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1 puts the variable first. The parent's model is the `model` field of the hook
input, or the last one in the transcript on a version that does not send it.

A Workflow script is judged whole, because a model cannot be attributed to each agent() call without parsing
JavaScript: refused when it shows a ticket build and names Opus, or names no model and no agentType at all.

Escape hatch: SZA_HOOKS_OFF=1. Fails open on any parse, path or IO error.

Exit codes (DEVELOPMENT.md section 15, reachable-exit-code contract):
  0  allow, with or without a notice
  2  refuse, the reason on stderr
#>

$ReadOnlyTypes = @('Explore', 'Plan', 'claude-code-guide', 'statusline-setup', 'web-fetch', 'fork')
$BuiltinModels = @{ 'statusline-setup' = 'sonnet'; 'claude-code-guide' = 'haiku' }
$Expensive = 'opus|fable'
$AnyVerb = '(?i)\b(implement|build|fix|verify|audit|finish|complete|execute|deliver|work on)\b|реализ|построй|построить|исправ|сделай|доделай|доведи|проверь|аудит|выполни'
# A workflow script is long and nearly always holds some verb, so only an implementing one, or a verb right
# before a ticket, counts there.
$ScriptVerb = '(?i)\bimplement\b|реализ|\b(build|fix|verify|audit)\s+(ticket\s+|spec\s+)?([A-Z][A-Z0-9]{5}-\d{4}|S\d{4}|PLAN[\\/])'

if ($env:SZA_HOOKS_OFF -in @('1', 'true', 'TRUE')) { exit 0 }
if ($env:SZA_TICKET_SOURCE -eq 'robot') { exit 0 }

$fdCli = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/harness/lib/filedo-cli.ps1'
$script:HasFileDoCli = [IO.File]::Exists($fdCli) # native-guard: probes for the library before it is loaded
if ($script:HasFileDoCli) { . $fdCli }
else {
    function Test-SzaFileDoPath([string]$Path, [string]$PathType = 'Any') { Test-Path -LiteralPath $Path -PathType $PathType } # native-guard: library absent
    function Test-SzaFileDoPaths([string[]]$Path) { foreach ($p in $Path) { Test-Path -LiteralPath $p } } # native-guard: library absent
}

function Read-HookText([string]$Path) {
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        return (Get-SzaFileDoText -Path $Path -PreserveEol)
    }
    return [IO.File]::ReadAllText($Path)
}

function Test-TicketBuild([string]$headline, [string]$text, [string]$verbs) {
    $ref = '\b[A-Z][A-Z0-9]{5}-\d{4}\b|\bS\d{4}\b|\bPLAN[\\/][\w.\\/-]+\.md\b'
    $area = '(?![\s-]*(zone|area|path|folder|file|attribute|share|flag))'
    # read-only counts only as the spawn's own description of itself, not as a remark about some area.
    if ($text -cmatch '\bREAD-ONLY\b' -or $text -match "(?im)^\s*(this is an? )?read-only\b$area" -or
        $text -match "(?i)\bread-only\b$area[^\r\n]{0,40}\b(do not edit|no edits|no file edits|no builds|research|review|analysis|audit|survey)\b") { return $false }
    # The short description names the job: a ticket and a verb there are enough.
    if ($headline -cmatch $ref -and $headline -match $AnyVerb) { return $true }
    if ($text -match '(?i)(?<![\w.\\/-])/(sza:)?(spec-to-audit|spec-all|spec-next|spec-dev)\b|\bsza:(spec-to-audit|spec-all|spec-next)\b') { return $true }
    return $text -cmatch $ref -and $text -match $verbs
}

function Get-DefinitionModel([string]$type, [string]$cwd) {
    $claude = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $roots = @()
    $name = $type
    if ($type.Contains(':')) {
        $parts = $type.Split(':')
        $name = $parts[-1]
        $record = Join-Path $claude 'plugins/installed_plugins.json'
        if (Test-SzaFileDoPath -Path $record) {
            $plugins = ((Read-HookText $record) | ConvertFrom-Json).plugins
            foreach ($p in $plugins.PSObject.Properties) {
                if ($p.Name.StartsWith($parts[0] + '@')) {
                    $roots += @($p.Value | ForEach-Object { Join-Path $_.installPath 'agents' })
                }
            }
        }
    }
    else {
        $dir = $cwd
        while ($dir) {
            $roots += Join-Path $dir '.claude/agents'
            $dir = [IO.Path]::GetDirectoryName($dir)
        }
        $roots += Join-Path $claude 'agents'
    }
    $present = @(Test-SzaFileDoPaths -Path $roots)
    for ($r = 0; $r -lt $roots.Count; $r++) {
        if (-not $present[$r]) { continue }
        $root = $roots[$r]
        $agentFiles = if ($script:HasFileDoCli) {
            $WarningPreference = 'SilentlyContinue'
            @(Get-SzaFileDoChildFiles -Path $root -Filter '*.md' -Recurse)
        } else {
            @(Get-ChildItem -LiteralPath $root -Filter '*.md' -File -Recurse -ErrorAction SilentlyContinue)
        }
        foreach ($file in $agentFiles) {
            $front = [regex]::Match((Read-HookText $file.FullName), '(?s)\A\uFEFF?---\r?\n(.*?)\r?\n---')
            if (-not $front.Success) { continue }
            $declared = [regex]::Match($front.Groups[1].Value, '(?m)^name:\s*["'']?([^"''\r\n]+)').Groups[1].Value.Trim()
            if (($declared ? $declared : $file.BaseName) -ne $name) { continue }
            return [regex]::Match($front.Groups[1].Value, '(?m)^model:\s*["'']?([\w.\[\]-]+)').Groups[1].Value
        }
    }
    return ''
}

function Get-SessionModel($payload) {
    if ($payload.model -is [string] -and $payload.model) { return $payload.model }
    $path = [string]$payload.transcript_path
    if (-not $path -or -not (Test-SzaFileDoPath -Path $path)) { return '' }
    $tail = $null
    if ($script:HasFileDoCli) {
        $WarningPreference = 'SilentlyContinue'
        $length = [IO.FileInfo]::new($path).Length
        $tail = Read-SzaFileDoTailText -Path $path -Start ([Math]::Max([long]0, $length - 262144)) -Length $length
    }
    if ($null -eq $tail) {
        # native-guard: fallback when FileDO cannot answer
        $stream = [IO.FileStream]::new($path, 'Open', 'Read', 'ReadWrite')
        try {
            $null = $stream.Seek([Math]::Max(0, $stream.Length - 262144), 'Begin')
            # native-guard: fallback when FileDO cannot answer
            $tail = [IO.StreamReader]::new($stream).ReadToEnd()
        }
        finally { $stream.Dispose() }
    }
    $found = [regex]::Matches($tail, '"model":"(claude-[^"]+)"')
    if ($found.Count) { return $found[$found.Count - 1].Groups[1].Value }
    return ''
}

function Deny([string]$msg) {
    [Console]::Error.WriteLine("REFUSED (sza agent model): $msg Owner order 2026-12-23: a subagent never builds a ticket on Opus (AI_USAGE.md section 3).")
    exit 2
}

function Note([string]$msg) {
    @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = "sza agent model: $msg" } } |
        ConvertTo-Json -Compress -Depth 4
    exit 0
}

try {
    $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $tool = [string]$payload.tool_name
    $call = $payload.tool_input
    $cwd = [string]$payload.cwd
    $envModel = [string]$env:CLAUDE_CODE_SUBAGENT_MODEL
    if ($envModel -eq 'inherit') { $envModel = '' }

    if ($tool -in @('Agent', 'Task')) {
        $type = if ($call.subagent_type) { [string]$call.subagent_type } else { 'general-purpose' }
        if ($type -in $ReadOnlyTypes) { exit 0 }

        $named = [string]$call.model
        $model = ''; $why = ''
        if ($envModel -and $env:CLAUDE_CODE_SUBAGENT_MODEL_FORCE -eq '1') { $model = $envModel; $why = 'forced by CLAUDE_CODE_SUBAGENT_MODEL' }
        elseif ($named) { $model = $named; $why = 'named in the call' }
        else {
            $pinned = Get-DefinitionModel $type $cwd
            if ($pinned -and $pinned -ne 'inherit') { $model = $pinned; $why = "pinned by the $type definition" }
            elseif (-not $pinned -and $BuiltinModels.ContainsKey($type)) { $model = $BuiltinModels[$type] }
            elseif (-not $pinned -and $envModel) { $model = $envModel; $why = 'set by CLAUDE_CODE_SUBAGENT_MODEL' }
            else { $model = Get-SessionModel $payload; $why = 'inherited from the session' }
        }
        if ($model -notmatch $Expensive) { exit 0 }

        if (Test-TicketBuild ([string]$call.description) ("$($call.description)`n$($call.prompt)") $AnyVerb) {
            Deny "this spawn would build a ticket on $model ($why). Leave the ticket to the pq robots, or repeat the call with model: `"sonnet`". A spawn that writes nothing says read-only in its prompt."
        }
        if (-not $named) { Note "this $type spawn runs on $model ($why). Name a light or mid tier for mechanical work." }
        exit 0
    }

    if ($tool -eq 'Workflow') {
        $script = [string]$call.script
        if ($call.scriptPath) {
            $file = [string]$call.scriptPath
            if (-not [IO.Path]::IsPathRooted($file)) { $file = [IO.Path]::GetFullPath($file, $cwd) }
            $script = Read-HookText $file
        }
        if ($script -notmatch '\bagent\s*\(') { exit 0 }

        $namesExpensive = $script -match "\bmodel\s*:\s*[`"'``][\w.-]*($Expensive)"
        $namesNone = $script -notmatch '\bmodel\b\s*[:,}]|\bagentType\b'
        $session = if ($envModel) { $envModel } else { Get-SessionModel $payload }
        if (-not ($namesExpensive -or ($namesNone -and $session -match $Expensive))) { exit 0 }

        if (Test-TicketBuild '' ($script + "`n" + ($call.args | ConvertTo-Json -Depth 6 -Compress)) $ScriptVerb) {
            Deny "this workflow would build a ticket with agents on Opus ($(if ($namesExpensive) { 'named in the script' } else { "no model named, inherited $session" })). Leave the ticket to the pq robots, or give every agent() call model: 'sonnet'. A workflow that writes nothing says read-only in its prompts."
        }
        if ($namesNone) { Note "no agent() call of this workflow names a model, so all of them run on $session. Pin a light or mid tier for bounded slices." }
    }
}
catch {
    exit 0
}
exit 0
