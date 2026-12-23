#requires -Version 7.0
<#
.SYNOPSIS
    Fast in-process tests for hooks/guard-agent-model.ps1 (CANONR-0723).

.DESCRIPTION
    Runs the hook in-process (no child pwsh per case) against a throwaway CLAUDE_CONFIG_DIR and project:
      1. Refuses a ticket build named opus, inherited from an Opus session (input field and transcript), pinned by
         a project, user or plugin definition, or set by CLAUDE_CODE_SUBAGENT_MODEL.
      2. Passes sonnet, a Sonnet session, read-only and design spawns, forks, read-only agent types, robot passes.
      3. Notes an unpinned non-build spawn on Opus.
      4. Judges a Workflow script, inline and by scriptPath.
      5. Fails open on malformed input and SZA_HOOKS_OFF=1.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$hook = Join-Path ([IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))) 'hooks\guard-agent-model.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('guard-agent-model-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$run = 0; $failed = 0

function Invoke-Guard([string]$InputText) {
    Set-StrictMode -Off
    $oldIn = [Console]::In; $oldErr = [Console]::Error
    $stderr = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetError($stderr)
        $global:LASTEXITCODE = 0
        $out = @(& $hook) -join "`n"
        $code = $global:LASTEXITCODE
    }
    finally { [Console]::SetIn($oldIn); [Console]::SetError($oldErr) }
    return [pscustomobject]@{ code = $code; out = $out; err = $stderr.ToString() }
}

function Payload([string]$Tool, [hashtable]$In, [string]$Model = 'claude-opus-5-6', [string]$Transcript = '') {
    $p = @{ tool_name = $Tool; tool_input = $In; cwd = (Join-Path $scratch 'repo\sub') }
    if ($Model) { $p['model'] = $Model }
    if ($Transcript) { $p['transcript_path'] = $Transcript }
    return ($p | ConvertTo-Json -Depth 6 -Compress)
}

# Expect: 'refuse' (exit 2), 'note' (exit 0 with additionalContext), 'pass' (exit 0, silent).
function Case([string]$Name, [string]$Expect, [string]$Json) {
    $script:run++
    $r = Invoke-Guard $Json
    $got = if ($r.code -eq 2 -and $r.err -match 'model') { 'refuse' }
        elseif ($r.code -eq 0 -and $r.out -match 'additionalContext') { 'note' }
        elseif ($r.code -eq 0 -and -not $r.out) { 'pass' }
        else { "exit $($r.code)" }
    if ($got -eq $Expect) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - expected: $Expect | actual: $got $($r.err)$($r.out)" }
}

function Spawn([hashtable]$More, [string]$Model = 'claude-opus-5-6', [string]$Transcript = '') {
    $in = @{ description = 'work'; prompt = 'Implement CANONR-0723 in this repository.' }
    foreach ($k in $More.Keys) { $in[$k] = $More[$k] }
    return (Payload 'Agent' $in $Model $Transcript)
}

$saved = @{}
$names = 'SZA_HOOKS_OFF', 'SZA_TICKET_SOURCE', 'CLAUDE_CONFIG_DIR', 'CLAUDE_CODE_SUBAGENT_MODEL', 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE'
foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }

try {
    $files = @{
        'repo\.claude\agents\dev.md'          = "---`nname: repo-developer`nmodel: opus`n---`nbody"
        'config\agents\mech.md'               = "---`nname: mech`nmodel: sonnet`n---`nbody"
        'config\agents\heir.md'               = "---`nname: heir`nmodel: inherit`n---`nbody"
        'plug\agents\builder.md'              = "---`nname: builder`nmodel: opus`n---`nbody"
        'config\plugins\installed_plugins.json' = (@{ plugins = @{ 'demo@m' = @(@{ installPath = (Join-Path $scratch 'plug') }) } } | ConvertTo-Json -Depth 5)
        'opus.jsonl'                          = '{"message":{"model":"claude-sonnet-5-6"}}' + "`n" + '{"message":{"model":"claude-opus-5-6"}}'
        'flow.js'                             = "const a = await agent('Implement STRWIN-0219')"
    }
    foreach ($rel in $files.Keys) {
        $path = Join-Path $scratch $rel
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $path)
        [IO.File]::WriteAllText($path, $files[$rel])
    }
    $env:CLAUDE_CONFIG_DIR = Join-Path $scratch 'config'

    Write-Host '--- refuse ---'
    Case 'opus named'                        'refuse' (Spawn @{ model = 'opus' } 'claude-sonnet-5-6')
    Case 'no model, Opus session'            'refuse' (Spawn @{ subagent_type = 'general-purpose' })
    Case 'no model, Fable session'           'refuse' (Spawn @{} 'claude-fable-5-2')
    Case 'session model from the transcript' 'refuse' (Spawn @{} '' (Join-Path $scratch 'opus.jsonl'))
    Case 'project definition pinned opus'    'refuse' (Spawn @{ subagent_type = 'repo-developer' } 'claude-sonnet-5-6')
    Case 'plugin definition pinned opus'     'refuse' (Spawn @{ subagent_type = 'demo:builder' } 'claude-sonnet-5-6')
    Case 'definition says inherit'           'refuse' (Spawn @{ subagent_type = 'heir' })
    Case 'verify and audit of a ticket'      'refuse' (Spawn @{ prompt = 'Verify and audit INTIPM-0051.' })
    Case 'lifecycle skill call'              'refuse' (Spawn @{ prompt = 'Run /sza:spec-all on the next one.' })
    Case 'Russian brief with a spec path'    'refuse' (Spawn @{ prompt = 'Реализуй PLAN/S0021_x.md' })
    Case 'read-only zones do not exempt'     'refuse' (Spawn @{ prompt = 'Fix CYRFLP-0271, respect read-only zones.' })

    Case 'ticket and verb in the description' 'refuse' (Spawn @{ description = 'INTIPM-0051 build and verify'; prompt = 'Verify with the read-only/preview path.' })
    Case 'a read-only remark about an area'  'refuse' (Spawn @{ prompt = ('Implement CANONR-0723. ' + ('x' * 220) + ' Archived specs are read-only).') })

    Write-Host '--- pass ---'
    Case 'READ-ONLY late in the brief'       'pass' (Spawn @{ model = 'opus'; description = 'Audit CANONR-0700'; prompt = (('x' * 220) + ' READ-ONLY - do not edit any file.') })
    Case 'declared read-only, sonnet'        'pass' (Spawn @{ model = 'sonnet'; prompt = (('x' * 220) + ' READ-ONLY - report how to fix CANONR-0700.') })
    Case 'sonnet named'                      'pass' (Spawn @{ model = 'sonnet' })
    Case 'sonnet over an opus definition'    'pass' (Spawn @{ subagent_type = 'repo-developer'; model = 'sonnet' })
    Case 'definition pinned sonnet'          'pass' (Spawn @{ subagent_type = 'mech' })
    Case 'Sonnet session'                    'pass' (Spawn @{} 'claude-sonnet-5-6')
    Case 'fork'                              'pass' (Spawn @{ subagent_type = 'fork' })
    Case 'read-only agent type'              'pass' (Spawn @{ subagent_type = 'Explore' })
    Case 'read-only audit, opus named'       'pass' (Spawn @{ model = 'opus'; prompt = 'Read-only audit of CANONR-0700.' })
    Case 'design, opus named'                'pass' (Spawn @{ model = 'opus'; prompt = 'Design the approach for CANONR-0700.' })
    Case 'build without a ticket, named'     'pass' (Spawn @{ model = 'opus'; prompt = 'Fix the SHA-256 helper.' })

    Write-Host '--- note ---'
    Case 'unpinned research on Opus'         'note' (Spawn @{ prompt = 'Search the logs for the last failure.' })

    Write-Host '--- environment ---'
    $env:SZA_TICKET_SOURCE = 'robot'
    Case 'robot pass'                        'pass' (Spawn @{ model = 'opus' })
    $env:SZA_TICKET_SOURCE = $null
    $env:CLAUDE_CODE_SUBAGENT_MODEL = 'sonnet'
    Case 'subagent variable sonnet'          'pass' (Spawn @{})
    $env:CLAUDE_CODE_SUBAGENT_MODEL = 'opus'
    Case 'subagent variable opus'            'refuse' (Spawn @{} 'claude-sonnet-5-6')
    $env:CLAUDE_CODE_SUBAGENT_MODEL = $null

    Write-Host '--- workflow ---'
    $build = "await agent('Implement STRWIN-0219')"
    Case 'inline, no model, Opus'            'refuse' (Payload 'Workflow' @{ script = $build })
    Case 'by scriptPath'                     'refuse' (Payload 'Workflow' @{ scriptPath = (Join-Path $scratch 'flow.js') })
    Case 'ticket only in args'               'refuse' (Payload 'Workflow' @{ script = "await agent('Implement ' + args.id)"; args = @{ id = 'CANONR-0001' } })
    Case 'opus named, Sonnet session'        'refuse' (Payload 'Workflow' @{ script = "await agent('Fix CANONR-0001', { model: 'opus' })" } 'claude-sonnet-5-6')
    Case 'sonnet named'                      'pass'   (Payload 'Workflow' @{ script = "await agent('Implement STRWIN-0219', { model: 'sonnet' })" })
    Case 'no model, Sonnet session'          'pass'   (Payload 'Workflow' @{ script = $build } 'claude-sonnet-5-6')
    Case 'research, no model'                'note'   (Payload 'Workflow' @{ script = "await agent('Survey the docs')" })
    Case 'design over tickets, no model'     'note'   (Payload 'Workflow' @{ script = "await agent('Redesign the FILEDO-0381 drafts, then build a roadmap')" })

    Write-Host '--- fail open ---'
    Case 'malformed input'                   'pass' 'not json'
    Case 'missing scriptPath'                'pass' (Payload 'Workflow' @{ scriptPath = (Join-Path $scratch 'absent.js') })
    $env:SZA_HOOKS_OFF = '1'
    Case 'SZA_HOOKS_OFF'                     'pass' (Spawn @{ model = 'opus' })
}
finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "guard-agent-model: $($run - $failed)/$run passed"
exit ($failed ? 1 : 0)
