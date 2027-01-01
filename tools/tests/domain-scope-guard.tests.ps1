#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for Get-SzaPathScopeVerdict, hooks/guard-domain-scope.ps1 and agy-hook.cjs composition (CANONR-1221).

.DESCRIPTION
    Runs guard-domain-scope.ps1 in-process against a throwaway repository (with .sza-canon.json and
    .sza-profile.json) plus an outside-repo sibling directory, and runs agy-hook.cjs with node for
    composition with guard-rules-budget.ps1:
      1. Both Claude (tool_input.file_path) and Antigravity (toolCall.args.Path) payload shapes:
         allow, deny, unmapped deny, unset variable, SZA_HOOKS_OFF=1, exempt paths (PLAN/, temp/,
         custom specsDir/specArchiveDir), shared-excluded path (refused without Code, allowed with Code),
         outside-repo path (absolute and relative traversal), and malformed JSON; and FileDO write_text /
         replace_text calls (path, writes[], paths[], wildcard, relative path, `host`, dry run).
      2. Refusal marker JSONL line ({ticket, at, path, domains, why, allowed}) in
         <tempDir>/<SZA_PASS_TICKET>/domain-drift.jsonl on exit 2, omitted when SZA_PASS_TICKET is unset,
         and non-blocking verdict when the marker path cannot be written.
      3. Direct Get-SzaPathScopeVerdict runspace isolation (caller profile and domain table untouched).
      4. agy-hook.cjs composition on edit_file/write_file: unset fast allow, first deny wins (domain scope
         before rules budget), budget warning survives when domain scope allows, and budget deny fires
         when domain scope allows.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$hook = Join-Path $repoRoot 'hooks\guard-domain-scope.ps1'
$agyHook = Join-Path $repoRoot 'hooks\agy-hook.cjs'
$ticketDomainsLib = Join-Path $repoRoot 'tools\harness\locks\ticket-domains.ps1'
$agentLockLib = Join-Path $repoRoot 'tools\harness\locks\agent-lock.ps1'

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('domain-scope-guard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$repo = Join-Path $scratch 'repo'
$outside = Join-Path $scratch 'outside'
$run = 0
$failed = 0

$hookSource = [regex]::Replace([IO.File]::ReadAllText($hook), '(?s)<#.*?#>', '')
$hookSource = $hookSource.Replace('$PSScriptRoot', ("'" + (Split-Path $hook -Parent).Replace("'", "''") + "'"))
$hookSource = [regex]::Replace($hookSource, '\bexit\s+(0|2)\b', '$global:LASTEXITCODE = $1; return')
$hookSb = [scriptblock]::Create($hookSource)

function Invoke-Guard([string]$InputText) {
    Set-StrictMode -Off
    $oldIn = [Console]::In
    $oldErr = [Console]::Error
    $oldOut = [Console]::Out
    $stderr = [IO.StringWriter]::new()
    $stdout = [IO.StringWriter]::new()
    try {
        [Console]::SetIn([IO.StringReader]::new($InputText))
        [Console]::SetError($stderr)
        [Console]::SetOut($stdout)
        $global:LASTEXITCODE = 0
        & $hookSb
        $code = $global:LASTEXITCODE
    }
    finally {
        [Console]::SetIn($oldIn)
        [Console]::SetError($oldErr)
        [Console]::SetOut($oldOut)
    }
    return [pscustomobject]@{ code = $code; out = $stdout.ToString(); err = $stderr.ToString() }
}

function Start-Agy([string]$Json, [string]$AllowedDomains, [string]$RepoRoot) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'node'
    $psi.ArgumentList.Add($agyHook)
    $psi.ArgumentList.Add('pretool')
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.Environment['SZA_PROJECT_ROOT'] = $RepoRoot
    if ($null -eq $AllowedDomains) { [void]$psi.Environment.Remove('SZA_PASS_ALLOWED_DOMAINS') }
    else { $psi.Environment['SZA_PASS_ALLOWED_DOMAINS'] = $AllowedDomains }
    [void]$psi.Environment.Remove('SZA_HOOKS_OFF')
    [void]$psi.Environment.Remove('SZA_PASS_TICKET')
    $proc = [Diagnostics.Process]::Start($psi)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Json)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.Close()
    return $proc
}

function Wait-Agy([Diagnostics.Process]$Proc) {
    $out = $Proc.StandardOutput.ReadToEnd().Trim()
    $err = $Proc.StandardError.ReadToEnd().Trim()
    $Proc.WaitForExit()
    return [pscustomobject]@{ code = $Proc.ExitCode; out = $out; err = $err }
}

function Claude-Payload([string]$Tool, [string]$Path) {
    return (@{ tool_name = $Tool; tool_input = @{ file_path = $Path } } | ConvertTo-Json -Compress -Depth 4)
}

function Agy-Payload([string]$Tool, [string]$Path, [hashtable]$ExtraArgs = @{}) {
    $argsMap = @{ Path = $Path }
    foreach ($k in $ExtraArgs.Keys) { $argsMap[$k] = $ExtraArgs[$k] }
    return (@{ toolCall = @{ name = $Tool; args = $argsMap } } | ConvertTo-Json -Compress -Depth 5)
}

function Assert-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    $script:run++
    if ($Ok) { Write-Host "PASS  $Name" }
    else { $script:failed++; Write-Host "FAIL  $Name - $Detail" }
}

$envNames = 'SZA_HOOKS_OFF', 'SZA_PASS_ALLOWED_DOMAINS', 'SZA_PASS_TICKET', 'SZA_PROJECT_ROOT', 'CLAUDE_PROJECT_DIR'
$saved = @{}
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }

try {
    foreach ($d in @($repo, $outside, (Join-Path $repo 'a'), (Join-Path $repo 'b'), (Join-Path $repo 'docs'), (Join-Path $repo 'tasks'), (Join-Path $repo 'archive'), (Join-Path $repo 'PLAN'), (Join-Path $repo 'temp'), (Join-Path $repo 'custom-temp'))) {
        $null = [IO.Directory]::CreateDirectory($d)
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-canon.json'), '{"canon":{"model":"reference"}}', [Text.UTF8Encoding]::new($false))
    $profile = @{
        version = '1'
        projectName = 'demo'
        paths = @{
            specsDir = 'tasks'
            specArchiveDir = 'archive'
            tempDir = 'custom-temp'
        }
        locks = @{
            domains = @(
                @{ name = 'Code.A'; type = 'Code'; rank = 1 }
                @{ name = 'Code.B'; type = 'Code'; rank = 2 }
                @{ name = 'Code.Canon'; type = 'Code'; rank = 3 }
            )
            pathRules = @(
                @{ pattern = '^a/'; domain = 'Code.A' }
                @{ pattern = '^b/'; domain = 'Code.B' }
                @{ pattern = '^(docs/|CLAUDE\.md$)'; domain = 'Code.Canon' }
            )
        }
    } | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), $profile, [Text.UTF8Encoding]::new($false))
    $claudeMd = Join-Path $repo 'CLAUDE.md'
    [IO.File]::WriteAllText($claudeMd, ('x' * 15000), [Text.UTF8Encoding]::new($false))

    $pathA = Join-Path $repo 'a\in.cs'
    $pathB = Join-Path $repo 'b\out.cs'
    $pathUnmapped = Join-Path $repo 'misc\unknown.cs'
    $pathShared = Join-Path $repo 'package.json'
    $pathPlan = Join-Path $repo 'PLAN\ticket.md'
    $pathTemp = Join-Path $repo 'temp\scratch.txt'
    $pathSpecs = Join-Path $repo 'tasks\spec.md'
    $pathArchive = Join-Path $repo 'archive\closed.md'
    $pathOutside = Join-Path $outside 'external.cs'
    $pathEscape = Join-Path $repo '..\outside\escape.cs'

    # Start one real read-only node -> agy-hook.cjs -> pwsh -> guard-domain-scope.ps1 call concurrently.
    $agyDomProc = Start-Agy (Agy-Payload 'write_file' $claudeMd @{ Content = ('z' * 45000) }) 'Code.A' $repo
    $agyUnsetProc = Start-Agy (Agy-Payload 'write_file' $pathB @{ Content = 'ok' }) $null $repo

    # Reset environment before cases.
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $null) }
    $env:SZA_PROJECT_ROOT = $repo
    # Preload ticket-domains once so in-process hook calls reuse the private module instead of rebuilding it 25 times.
    # Subprocess execution of guard-domain-scope.ps1 is covered by the agy-hook.cjs composition cases below.
    . $ticketDomainsLib

    # 1. Both payload shapes: unset, SZA_HOOKS_OFF, malformed JSON.
    foreach ($shape in @(
        @{ label = 'Claude'; allow = (Claude-Payload 'Edit' $pathA); deny = (Claude-Payload 'Write' $pathB); unmapped = (Claude-Payload 'Edit' $pathUnmapped); shared = (Claude-Payload 'Edit' $pathShared); plan = (Claude-Payload 'Edit' $pathPlan); temp = (Claude-Payload 'Write' $pathTemp); specs = (Claude-Payload 'Edit' $pathSpecs); archive = (Claude-Payload 'Edit' $pathArchive); outside = (Claude-Payload 'Write' $pathOutside); escape = (Claude-Payload 'Edit' $pathEscape) },
        @{ label = 'Agy';    allow = (Agy-Payload 'edit_file' $pathA); deny = (Agy-Payload 'write_file' $pathB); unmapped = (Agy-Payload 'edit_file' $pathUnmapped); shared = (Agy-Payload 'edit_file' $pathShared); plan = (Agy-Payload 'edit_file' $pathPlan); temp = (Agy-Payload 'write_file' $pathTemp); specs = (Agy-Payload 'edit_file' $pathSpecs); archive = (Agy-Payload 'edit_file' $pathArchive); outside = (Agy-Payload 'write_file' $pathOutside); escape = (Agy-Payload 'edit_file' $pathEscape) }
    )) {
        $lbl = $shape.label
        $env:SZA_PASS_ALLOWED_DOMAINS = $null
        $env:SZA_HOOKS_OFF = $null
        $env:SZA_PASS_TICKET = $null
        $r = Invoke-Guard $shape.deny
        Assert-Case "$lbl unset variable allows" ($r.code -eq 0 -and -not $r.out -and -not $r.err) "exit $($r.code) out='$($r.out)' err='$($r.err)'"

        $env:SZA_PASS_ALLOWED_DOMAINS = 'Code.A'
        $env:SZA_HOOKS_OFF = '1'
        $r = Invoke-Guard $shape.deny
        Assert-Case "$lbl SZA_HOOKS_OFF=1 allows" ($r.code -eq 0 -and -not $r.out -and -not $r.err) "exit $($r.code) err='$($r.err)'"
        $env:SZA_HOOKS_OFF = $null

        $r = Invoke-Guard $shape.allow
        Assert-Case "$lbl in-scope allowed" ($r.code -eq 0 -and -not $r.out -and -not $r.err) "exit $($r.code) err='$($r.err)'"

        $r = Invoke-Guard $shape.deny
        $denyOk = ($r.code -eq 2 -and $r.err -match 'b/out\.cs' -and $r.err -match 'Code\.B' -and $r.err -match 'Code\.A' -and $r.err -match '\*\*Domains:\*\*' -and $r.err -match 'In Progress or Partial' -and $r.err -match 'drift-requeue')
        Assert-Case "$lbl out-of-domain denied" $denyOk "exit $($r.code) err='$($r.err)'"

        $r = Invoke-Guard $shape.unmapped
        Assert-Case "$lbl unmapped path denied" ($r.code -eq 2 -and $r.err -match 'misc/unknown\.cs' -and $r.err -match 'Code\.B' -and $r.err -match 'Code\.Canon') "exit $($r.code) err='$($r.err)'"

        $r = Invoke-Guard $shape.shared
        Assert-Case "$lbl shared-excluded denied without Code" ($r.code -eq 2 -and $r.err -match 'package\.json' -and $r.err -match 'to Code') "exit $($r.code) err='$($r.err)'"

        $env:SZA_PASS_ALLOWED_DOMAINS = 'Code'
        $r = Invoke-Guard $shape.shared
        Assert-Case "$lbl shared-excluded allowed with Code" ($r.code -eq 0 -and -not $r.err) "exit $($r.code) err='$($r.err)'"
        $env:SZA_PASS_ALLOWED_DOMAINS = 'Code.A'

        foreach ($ex in @(@('PLAN/', $shape.plan), @('temp/', $shape.temp), @('specsDir', $shape.specs), @('specArchiveDir', $shape.archive), @('outside abs', $shape.outside), @('outside rel escape', $shape.escape))) {
            $r = Invoke-Guard $ex[1]
            Assert-Case "$lbl $($ex[0]) allowed" ($r.code -eq 0 -and -not $r.err) "exit $($r.code) err='$($r.err)'"
        }

        $r = Invoke-Guard '{malformed json'
        Assert-Case "$lbl malformed JSON fails open" ($r.code -eq 0 -and -not $r.err) "exit $($r.code) err='$($r.err)'"
    }

    # FileDO write_text / replace_text: every target is judged, and any refused one refuses the call.
    function FileDo-Payload([string]$Tool, [hashtable]$In) {
        return (@{ tool_name = "mcp__filedo__$Tool"; tool_input = $In; cwd = $repo } | ConvertTo-Json -Compress -Depth 5)
    }
    [IO.File]::WriteAllText($pathB, 'x', [Text.UTF8Encoding]::new($false))
    $pairs = @(@{ old = 'x'; new = 'y' })
    foreach ($c in @(
            @('write_text in-scope allowed', (FileDo-Payload 'write_text' @{ path = $pathA; text = 'x' }), 0),
            @('write_text out-of-domain denied', (FileDo-Payload 'write_text' @{ path = $pathB; text = 'x' }), 2),
            @('write_text relative denied', (FileDo-Payload 'write_text' @{ path = 'b/out.cs'; text = 'x' }), 2),
            @('writes in-scope and exempt allowed', (FileDo-Payload 'write_text' @{ writes = @(@{ path = $pathA }, @{ path = $pathPlan }) }), 0),
            @('writes with one outside denied', (FileDo-Payload 'write_text' @{ writes = @(@{ path = $pathA }, @{ path = $pathB }) }), 2),
            @('replace_text in-scope allowed', (FileDo-Payload 'replace_text' @{ paths = @($pathA); pairs = $pairs }), 0),
            @('replace_text with one outside denied', (FileDo-Payload 'replace_text' @{ paths = @($pathA, $pathB); pairs = $pairs }), 2),
            @('replace_text wildcard denied', (FileDo-Payload 'replace_text' @{ paths = @('?/*.cs'); pairs = $pairs }), 2),
            @('replace_text dry run allowed', (FileDo-Payload 'replace_text' @{ paths = @($pathB); pairs = $pairs; 'dry-run' = $true }), 0),
            @('write_text on a host allowed', (FileDo-Payload 'write_text' @{ host = 'BOX1'; path = $pathB; text = 'x' }), 0),
            @('replace_text on a host allowed', (FileDo-Payload 'replace_text' @{ host = 'BOX1'; paths = @($pathB); pairs = $pairs }), 0))) {
        $r = Invoke-Guard $c[1]
        $ok = if ($c[2] -eq 2) { $r.code -eq 2 -and $r.err -match 'b/out\.cs' } else { $r.code -eq 0 -and -not $r.err }
        Assert-Case "FileDO $($c[0])" $ok "exit $($r.code) err='$($r.err)'"
    }

    # 2. Root discovery without SZA_PROJECT_ROOT.
    $env:SZA_PROJECT_ROOT = $null
    $env:SZA_PASS_ALLOWED_DOMAINS = 'Code.A'
    $r = Invoke-Guard (Claude-Payload 'Edit' $pathB)
    Assert-Case 'root discovered from .sza-profile.json' ($r.code -eq 2 -and $r.err -match 'Code\.B') "exit $($r.code) err='$($r.err)'"
    $env:SZA_PROJECT_ROOT = $repo

    # 3. Refusal marker JSONL: written with SZA_PASS_TICKET, omitted without, unwritable never changes exit 2.
    $env:SZA_PASS_TICKET = $null
    $r = Invoke-Guard (Claude-Payload 'Edit' $pathB)
    $noTicketMarker = Join-Path $repo 'custom-temp'
    $foundAny = @([IO.Directory]::GetFiles($noTicketMarker, 'domain-drift.jsonl', [IO.SearchOption]::AllDirectories))
    Assert-Case 'no SZA_PASS_TICKET writes no marker' ($r.code -eq 2 -and $foundAny.Count -eq 0) "exit $($r.code) markers=$($foundAny.Count)"

    $env:SZA_PASS_TICKET = 'DEMO-0001'
    $r = Invoke-Guard (Claude-Payload 'Edit' $pathB)
    $markerFile = Join-Path $repo 'custom-temp\DEMO-0001\domain-drift.jsonl'
    $markerOk = $false
    $markerDetail = "exit $($r.code) exists=$([IO.File]::Exists($markerFile))"
    if ($r.code -eq 2 -and [IO.File]::Exists($markerFile)) {
        $lines = @([IO.File]::ReadAllLines($markerFile) | Where-Object { $_ })
        if ($lines.Count -eq 1) {
            $rec = $lines[0] | ConvertFrom-Json -DateKind String
            $parsedAt = [datetimeoffset]::MinValue
            $atOk = ([string]$rec.at).EndsWith('Z') -and [datetimeoffset]::TryParse([string]$rec.at, [ref]$parsedAt)
            $markerOk = ($rec.ticket -eq 'DEMO-0001' -and $atOk -and $rec.path -eq 'b/out.cs' -and
                (@($rec.domains) -join ',') -eq 'Code.B' -and $rec.why -eq 'outOfDomain' -and
                (@($rec.allowed) -join ',') -eq 'Code.A')
            $markerDetail = $lines[0]
        } else {
            $markerDetail = "expected 1 line, got $($lines.Count)"
        }
    }
    Assert-Case 'marker written on exit 2 with schema' $markerOk $markerDetail

    # Block marker directory creation by placing a regular file where <tempDir>/<ticket> must be a folder.
    $env:SZA_PASS_TICKET = 'DEMO-BLOCKED'
    $blocker = Join-Path $repo 'custom-temp\DEMO-BLOCKED'
    [IO.File]::WriteAllText($blocker, 'not-a-directory', [Text.UTF8Encoding]::new($false))
    $r = Invoke-Guard (Agy-Payload 'write_file' $pathShared)
    Assert-Case 'unwritable marker keeps exit 2' ($r.code -eq 2 -and $r.err -match 'package\.json') "exit $($r.code) err='$($r.err)'"
    $env:SZA_PASS_TICKET = $null

    # 4. Runspace isolation for Get-SzaPathScopeVerdict.
    . $agentLockLib
    $callerProfile = Get-SzaProfile
    $callerTable = $script:AgentLockDomainTable
    . $ticketDomainsLib
    $verdicts = @(Get-SzaPathScopeVerdict -RepoPath $repo -Path @('a/x.cs', 'b/y.cs', 'package.json', 'PLAN/z.md', $pathOutside) -AllowedDomains @('Code.A'))
    $isolationOk = ([object]::ReferenceEquals($callerProfile, (Get-SzaProfile)) -and
        [object]::ReferenceEquals($callerTable, $script:AgentLockDomainTable) -and
        $verdicts.Count -eq 5 -and
        $verdicts[0].why -eq 'inScope' -and $verdicts[0].allowed -and
        $verdicts[1].why -eq 'outOfDomain' -and -not $verdicts[1].allowed -and
        $verdicts[2].why -eq 'sharedExcluded' -and -not $verdicts[2].allowed -and (@($verdicts[2].domains) -join ',') -eq 'Code' -and
        $verdicts[3].why -eq 'exempt' -and $verdicts[3].allowed -and
        $verdicts[4].why -eq 'outsideRepo' -and $verdicts[4].allowed)
    Assert-Case 'Get-SzaPathScopeVerdict preserves caller tables' $isolationOk "count=$($verdicts.Count) whys=$(($verdicts | ForEach-Object why) -join ',')"

    # 5. agy-hook.cjs composition with guard-rules-budget.ps1 (real E2E calls launched above + fast composition matrix).
    $res = Wait-Agy $agyUnsetProc
    Assert-Case 'agy-hook unset allows non-budget file' ($res.code -eq 0 -and $res.out -eq '{"decision":"allow"}') "exit $($res.code) out='$($res.out)' err='$($res.err)'"

    $res = Wait-Agy $agyDomProc
    $firstDenyOk = $false
    if ($res.code -eq 0 -and $res.out) {
        $j = $res.out | ConvertFrom-Json
        $firstDenyOk = ($j.decision -eq 'deny' -and $j.reason -match 'sza domain scope' -and $j.reason -notmatch 'rules budget')
    }
    Assert-Case 'agy-hook real E2E domain deny wins over budget' $firstDenyOk "exit $($res.code) out='$($res.out)' err='$($res.err)'"

    # Exercise full guardFileEdit composition and shared 9 s deadline inside one fast node process.
    $nodeDriver = @'
const cp = require('child_process');
const fs = require('fs');
const path = require('path');
const agyPath = process.argv[2];
const repo = process.argv[3];
const origRead = fs.readFileSync;
const origWrite = process.stdout.write;
const origExit = process.exit;

function runCase(allowed, payloadPath, responder) {
  const calls = [];
  let stdout = '';
  const payload = JSON.stringify({ toolCall: { name: 'edit_file', args: { Path: payloadPath } } });
  process.env.SZA_PROJECT_ROOT = repo;
  if (allowed === null) delete process.env.SZA_PASS_ALLOWED_DOMAINS;
  else process.env.SZA_PASS_ALLOWED_DOMAINS = allowed;
  delete process.env.SZA_HOOKS_OFF;
  process.argv = ['node', agyPath, 'pretool'];
  const savedSpawn = cp.spawnSync;
  cp.spawnSync = (_cmd, args, opts) => {
    const script = path.basename(args[args.length - 1]);
    calls.push({ script, timeout: opts && opts.timeout });
    return responder(script);
  };
  fs.readFileSync = (fd, enc) => (fd === 0 ? payload : origRead.call(fs, fd, enc));
  process.stdout.write = (s) => { stdout += String(s); return true; };
  process.exit = (code) => { throw { __exit: code }; };
  delete require.cache[require.resolve(agyPath)];
  try { require(agyPath); } catch (e) { if (!e || typeof e.__exit !== 'number') throw e; }
  finally {
    cp.spawnSync = savedSpawn;
    fs.readFileSync = origRead;
    process.stdout.write = origWrite;
    process.exit = origExit;
  }
  return { calls, out: JSON.parse(stdout.trim()) };
}

const claudePath = path.join(repo, 'CLAUDE.md');
const warn = runCase('Code.Canon', claudePath, (s) =>
  s === 'guard-domain-scope.ps1'
    ? { status: 0, stdout: '', stderr: '' }
    : { status: 0, stdout: JSON.stringify({ decision: 'allow', reason: 'sza rules budget: warn' }), stderr: '' });
const domDeny = runCase('Code.A', claudePath, (s) =>
  s === 'guard-domain-scope.ps1'
    ? { status: 2, stdout: '', stderr: 'REFUSED (sza domain scope): out' }
    : { status: 0, stdout: JSON.stringify({ decision: 'deny', reason: 'REFUSED (sza rules budget): over' }), stderr: '' });
const budDeny = runCase('Code.Canon', claudePath, (s) =>
  s === 'guard-domain-scope.ps1'
    ? { status: 0, stdout: '', stderr: '' }
    : { status: 0, stdout: JSON.stringify({ decision: 'deny', reason: 'REFUSED (sza rules budget): over' }), stderr: '' });
origWrite.call(process.stdout, JSON.stringify({ warn, domDeny, budDeny }) + '\n');
'@
    $driverPath = Join-Path $scratch 'agy-matrix.cjs'
    [IO.File]::WriteAllText($driverPath, $nodeDriver, [Text.UTF8Encoding]::new($false))
    $matrixRaw = (& node $driverPath $agyHook $repo) -join ''
    $matrixExit = $LASTEXITCODE
    $matrixOk = $false
    if ($matrixExit -eq 0 -and $matrixRaw) {
        $m = $matrixRaw | ConvertFrom-Json
        $warnOk = ($m.warn.calls.Count -eq 2 -and $m.warn.calls[0].script -eq 'guard-domain-scope.ps1' -and
            $m.warn.calls[1].script -eq 'guard-rules-budget.ps1' -and
            $m.warn.calls[0].timeout -le 9000 -and $m.warn.calls[1].timeout -le $m.warn.calls[0].timeout -and
            $m.warn.out.decision -eq 'allow' -and $m.warn.out.reason -match 'sza rules budget')
        $denyFirstOk = ($m.domDeny.calls.Count -eq 1 -and $m.domDeny.calls[0].script -eq 'guard-domain-scope.ps1' -and
            $m.domDeny.out.decision -eq 'deny' -and $m.domDeny.out.reason -match 'sza domain scope')
        $budDenyOk = ($m.budDeny.calls.Count -eq 2 -and $m.budDeny.out.decision -eq 'deny' -and
            $m.budDeny.out.reason -match 'sza rules budget')
        Assert-Case 'agy-hook keeps budget warning and shared deadline' $warnOk $matrixRaw
        Assert-Case 'agy-hook first deny short-circuits budget guard' $denyFirstOk $matrixRaw
        Assert-Case 'agy-hook budget deny fires when domain allows' $budDenyOk $matrixRaw
    } else {
        Assert-Case 'agy-hook composition matrix runner' $false "exit $matrixExit raw='$matrixRaw'"
    }
}
finally {
    foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        [IO.Directory]::Delete($scratch, $true)
    }
}

Write-Host "domain-scope-guard: $($run - $failed)/$run passed"
exit ($failed ? 1 : 0)
