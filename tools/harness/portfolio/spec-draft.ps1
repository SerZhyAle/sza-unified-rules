#requires -Version 7.0
<#
.SYNOPSIS
    Capture a task into any project as a Draft ticket and report whether the portfolio queue (pq) will work it.

.DESCRIPTION
    The mechanical half of the spec-draft skill, in one call: resolve the project, capture the ticket with the
    owner's words kept byte for byte, then say whether pq works that project at all. The agent chooses the
    slug, the level and the priority; nothing else is left to hand-run.

    Project: -Project is a key from `pq list`, or a folder. Left out, the project is the nearest folder above the
    current one that holds a .sza-profile.json or a .sza-canon.json.

    Plain capture: a project with no .sza-profile.json has no task flow, and the ticket is still captured - as one
    file, PLAN/<id>_<slug>.md, numbered the way the project already numbers its tickets (the most common
    <prefix><digits>_ among the files of PLAN/, PLAN/DONE and PLAN/archive, one past the highest; none found: S0001).
    The project's PLAN/TICKET_TEMPLATE.md is the form when it has one, else the canon's. Nothing else is created: no
    profile, no ledger, no queue row, because a second numbering scheme inside a project that has its own is worse
    than a ticket pq cannot pick up. The report says so (pq=no-task-flow); setting the flow up (task-flow-init) is
    the owner's call. A project with a profile but no ledger is half set up and is refused (exit 2).

    Capture: a project's own scripts/utils/capture-draft.ps1 wins when it has one (it owns its templates and
    attachments - FastMediaSorter_mob_v2 does); otherwise the canon's spec_catalog/capture-draft.ps1, which
    uses the project's PLAN/TICKET_TEMPLATE.md when it has one, else the canon's scaffold form (S0098 - the
    project keeps its own numbering, grammar and archive either way). Both write the ledger row, the spec file and the row in the project's
    ticket queue (PLAN/RELEASE_QUEUE.md): a new ticket lands at the END of the current release package, because
    the order of that file is the owner's plan and no tool reorders it.

    Priority, when -Priority is left out: 95 for a hotfix- slug, 90 for bugfix-, 50 otherwise. It orders the
    ledger; the order of the ticket queue file wins over it. A plain capture has no ledger to hold it and prints
    `priority=-`.

    The portfolio projection is refreshed after capture, including for a project-owned capture tool. Visibility is
    read from the registry and the portfolio queue file alone: registered? enabled? on hold in the registry or under
    `hold` in PORTFOLIO_QUEUE.md? No queue run and no picker is started, so the ticket's position is not computed.
    A hold, a disabled project or a missing registration is reported as it is. It is the owner's decision and this
    script does not undo it.

    -Pin puts the new ticket at the top of the first numbered package of PORTFOLIO_QUEUE.md (pq pin). It is
    refused for a project pq will not dispatch. A hotfix- slug is an urgent blocker and implies -Pin, so pq works
    it first (-NoPin leaves it in its place); the newest hotfix is the first of them.

    The last line printed is the machine-readable result:
        drafted <key>:<id> file=<path> priority=<n> pq=<verdict>
    verdict: dispatchable, held-by-queue, held, disabled, unregistered or no-task-flow. position is always 0/0.

.PARAMETER Project
    A registered key or a folder. Default: the project holding the current folder.

.PARAMETER Slug
    Kebab-case ticket name, [a-z0-9][a-z0-9_-]*, not starting with `spec_`, not ending in `-` or `_` (a bare
    `foo-` names nothing). A bug takes `bugfix-`, an urgent one `hotfix-`. Left out, or just `bugfix-` / `hotfix-`
    (what the New Specification dialog pre-fills), the name is made from the first words of the text, Cyrillic
    transliterated, and printed; a leading slash command (`/spec-draft ..`) and a registered project key right after
    it are not part of the name. A caller that can write a better name passes it.

.PARAMETER TextFile
    UTF-8 file holding the owner's text, written exactly as the owner gave it. The only way in: a command line
    mangles quotes, newlines and encodings.

.PARAMETER Priority
    0..100. Default by slug prefix, see above.

.PARAMETER Complexity
    `<level> - <one-line reason>`, the level a grade 0-100 (`75 pinned` for the owner's own, TASK-FLOW 0.32; a
    single digit `d` is accepted and written as `d*10+5`) or light, medium or hard. Omitted:
    `medium - not assessed at capture`. A bare level (what the New Specification dialog sends) is completed with
    a reason saying the level was picked at capture.

.PARAMETER DedupQuery
    A symptom searched in the catalog first. A hit on a closed ticket stops the capture with exit 3.

.PARAMETER AllowClosedDuplicate
    Capture anyway after a closed hit - the defect really did come back.

.PARAMETER Attach
    Semicolon-separated files to attach, in every project. Each is copied byte for byte into
    <ticket>/attachments/ beside the spec and linked in section 0 right after the request text; an existing file
    is never overwritten. A missing, unreadable, folder or repeated path stops the call before anything is
    created. A project's own capture script that takes -Attach gets the files itself; one that does not gets them
    linked after its capture. A copy or link failure after the ticket exists exits 1 naming the ticket.

.PARAMETER Pin
    Pin the new ticket to the top of PORTFOLIO_QUEUE.md after capture. Implied by a hotfix- slug.

.PARAMETER NoPin
    Do not pin a hotfix- ticket; it stays at the end of its package.

.PARAMETER Projects
    The campaign form: comma-separated registered keys (no folders). The same slug and text are captured into each,
    in the order given; one `pq sync` follows the last capture; one `drafted` line is printed per ticket and the last
    line is `campaign <slug>: <n> drafted, <m> failed`. Exit 1 when a target was not filed. A campaign never pins
    (-Pin is refused, a hotfix- slug is not pinned), lifts no hold and enables nothing. The ticket program reads the
    copies as one record with a part per project (`pqtickets chain <key>:<id>`).

.PARAMETER AllEnabled
    The campaign form over every enabled project of the registry, in its order, except the keys in -Skip (comma-
    separated registered keys; -Skip is the alias of -SkipKeys) and any key that contains `sandbox` - a sandbox is
    filed into only when -Projects names it.

.PARAMETER Parent
    <key>:<id> of an existing ticket that waits for the campaign: one `Blocker: <key>:<id>` line per child is written
    into its spec file, before a closing Blocked-tickets or Last-Audit block. A child releases it from Implemented on,
    once its tactical plan is finished (TASK-FLOW 0.54). Its status is not changed.

.PARAMETER Tracking
    Create one campaign checklist in the registered canon and file children only for repositories with work.
    Use with -Projects or -AllEnabled and exactly one of -NeedsWork or -Check. The `Blocker:` lines of the checklist
    ticket are written by the pass that parks it.

.PARAMETER NeedsWork
    Comma-separated keys from the campaign targets. Pass an empty string for a campaign with no child tickets.

.PARAMETER Check
    Path to a PowerShell script to run from each target repository root, with a five-second timeout.
    Exit 0 passes, exit 1 identifies work, other exit codes keep the row open without filing a child.

.PARAMETER TrackingTicket
    Recheck the existing canon checklist identified by <key>:<id>. Supply -Check again.
    This updates checklist rows and exits 1 if any check fails. It never files tickets.

.PARAMETER ReleasePrep
    Write `**Stage:** release-prep` into the new ticket's header (TASK-FLOW 57), so that pickers hold it until the
    project is in release preparation. Also in the campaign form and after a project's own capture script. Refused
    for a project without releases: registry role (else the .sza-canon.json role) `portfolio` or `canon-home`.
    Not available with -BatchFile/-BatchJson.

.PARAMETER Agent
    Comma-separated provider lane name(s) (TASK-FLOW 0.108) written into the new ticket's header as
    `**Agent:** <names>` directly after `**Complexity:**` / `**Created:**` / `**Status:**`. Validated as non-empty
    trimmed names and forwarded to campaign children.

.PARAMETER NoQueueReport
    Capture only: no sync, no project verdict, the result line says pq=deferred. The campaign form passes it to its children.

.PARAMETER AwaitApproval
    Park the captured specification directly in BlockQuestions with an APPROVE: token (TASK-FLOW 0.64) instead of
    starting in Draft, so pq does not dispatch it until the owner approves. Refused with -Pin.

.PARAMETER ApprovalSummary
    One-line summary for the APPROVE: token when -AwaitApproval is set. Defaults to the ticket slug.

.PARAMETER Help
    Print this help.

.EXAMPLE
    pwsh -NoProfile -File spec-draft.ps1 -Project fms-a -Slug bugfix-grid-crash -TextFile C:\tmp\owner.txt -DedupQuery "grid crash"

.EXAMPLE
    pwsh -NoProfile -File spec-draft.ps1 -Slug export-csv -TextFile owner.txt -Complexity "light - one new menu item" -WhatIf

Exit codes: 0 the ticket exists (or -WhatIf finished); 1 the catalog refused or the spec file could not be
written; 2 bad invocation, an unknown project or a half-set-up task flow; 3 the dedup query hit a closed ticket;
4 the robot filing throttle refused the request (TASK-FLOW section 71; only when the effective source is
robot and no critical defect is claimed).
#>
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [string] $Project = '',
    [string] $Slug = '',
    [string] $TextFile = '',
    [ValidateRange(-1, 100)]
    [int]    $Priority = -1,
    [string] $Complexity = '',
    [ValidateSet('', 'edit', 'build', 'emulator', 'device', 'stage')]
    [string] $Verify = '',
    [string] $Agent = '',
    [string] $DedupQuery = '',
    [switch] $AllowClosedDuplicate,
    [string] $Attach = '',
    [switch] $Pin,
    [switch] $NoPin,
    [string] $Projects = '',
    [switch] $AllEnabled,
    [Alias('Skip')]
    [string] $SkipKeys = '',
    [string] $Parent = '',
    [switch] $Tracking,
    [AllowEmptyString()]
    [string] $NeedsWork,
    [string] $Check = '',
    [string] $TrackingTicket = '',
    [switch] $NoQueueReport,
    [switch] $ReleasePrep,
    [switch] $AwaitApproval,
    [string] $ApprovalSummary = '',
    [string] $CriticalDefect = '',
    [string] $FollowUpKind = '',
    [string] $BatchFile = '',
    [string] $BatchJson = '',
    [switch] $Sync,
    [switch] $Help
)

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
. (Join-Path $PSScriptRoot '..\spec_catalog\_sync-dirty.ps1')

# CANONR-1192: in async mode this script's own queue sync goes into the dirty spool. $false = sync it inline.
function Add-DraftDeferredSync([string] $Root) {
    if ((Get-SzaSyncMode -Sync:$Sync) -cne 'async') { return $false }
    try {
        if (-not (Test-SzaFunction Find-PqRegisteredRepo)) { . (Join-Path $PSScriptRoot 'lib\paths.ps1') }
        $target = Resolve-SzaPortfolioDirtyPath -ProjectRoot $Root -Detailed
        if (-not $target.IsSpool) { return $false }
        $null = Write-SzaDirtySpoolEntry -Path $target.Path -Repo $target.Repo -RepoRoot $target.RepoRoot -NeedsPortfolio $true -NeedsArrange $true
        $null = Start-SzaSyncFlusherIfNeeded -PortfolioRoot $target.PortfolioRoot
        return $true
    } catch { return $false }
}

if ($Help) {
    . (Join-Path $PSScriptRoot '../_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$pq = if ($env:SZA_PQ_SCRIPT) { $env:SZA_PQ_SCRIPT } else { Join-Path $PSScriptRoot 'pq.ps1' }
$harness = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if (-not (Test-Path -LiteralPath 'Function:\Get-SzaFileDoText')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }
$pwshExe = [Environment]::ProcessPath

# TASK-FLOW 0.78 section 54 item A: the `**Verify:**` line of rule 62, under the Complexity line of a captured spec.
function Add-DraftVerifyLine([string] $SpecPath, [string] $Level) {
    if (-not $Level -or -not (Test-SzaFileDoPath -Path $SpecPath -PathType Leaf -DotNet)) { return }
    $text = Get-SzaFileDoText -Path $SpecPath -PreserveEol
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $line = "**Verify:** $Level - set at capture"
    $head = $null
    foreach ($name in @('Complexity', 'Created', 'Status')) {
        $m = [regex]::Match($text, "(?m)^\*\*$($name):\*\*[^`r`n]*")
        if ($m.Success) { $head = $m; break }
    }
    if ([regex]::IsMatch($text, '(?m)^\*\*Verify:\*\*') -or $null -eq $head) { return }
    Set-SzaFileDoText -Path $SpecPath -Content $text.Insert($head.Index + $head.Length, "$eol$line") -Replace
}
# -ReleasePrep: the `**Stage:** release-prep` header line. Written here, after the capture, so that a project's own
# capture script needs no switch of its own.
function Add-DraftStageLine([string] $SpecPath) {
    $text = Get-SzaFileDoText -Path $SpecPath -PreserveEol
    $section = [regex]::Match($text, '(?m)^##\s')
    $header = if ($section.Success) { $text.Substring(0, $section.Index) } else { $text }
    if ($header -match '(?m)^\*\*Stage:\*\*[ \t]*release-prep[ \t]*\r?$') { return }
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $head = $null
    foreach ($name in @('Complexity', 'Created', 'Status')) {
        $m = [regex]::Match($header, "(?m)^\*\*$($name):\*\*[^`r`n]*")
        if ($m.Success) { $head = $m; break }
    }
    $at = if ($head) { $head.Index + $head.Length } else { $header.TrimEnd().Length }
    Set-SzaFileDoText -Path $SpecPath -Content $text.Insert($at, "$eol**Stage:** release-prep") -Replace
}
# -Agent: the `**Agent:** <names>` header line (TASK-FLOW 0.108). Preserves BOM and line endings idempotently.
function Add-DraftAgentLine([string] $SpecPath, [string[]] $AgentNames) {
    if ($null -eq $AgentNames -or $AgentNames.Count -eq 0 -or -not (Test-SzaFileDoPath -Path $SpecPath -PathType Leaf -DotNet)) { return }
    if (-not (Test-SzaFunction Set-SzaAgentLineInText)) { . (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1') }
    $bytes = Read-SzaFileDoBytes -Path $SpecPath
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $skip = if ($bom) { 3 } else { 0 }
    $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $skip, $bytes.Length - $skip)
    $res = Set-SzaAgentLineInText -Text $text -Line (Format-SzaAgentLine $AgentNames)
    if (-not $res.changed) { return }
    if ($bom) { Set-SzaFileDoText -Path $SpecPath -Content $res.text -Bom -Replace }
    else { Set-SzaFileDoText -Path $SpecPath -Content $res.text -Replace }
}
# queue-file.ps1, ledger-watch.ps1, campaign-tracking.ps1, attachment-capture.ps1, and _quiz-questions.ps1 load lazily where used (CANONR-1207, CANONR-1219).
. (Join-Path $harness 'lib/command-timing.ps1')

$cmdTimer = Start-SzaCommandTiming -Command 'spec-draft'

function Complete-DraftTiming([int] $Code) {
    if ($null -eq $script:cmdTimer) { return }
    $timer = $script:cmdTimer
    $script:cmdTimer = $null
    Complete-SzaCommandTiming -Timer $timer -ExitCode $Code
}

trap {
    Complete-DraftTiming 1
    break
}

function Stop-Draft([int] $Code, [string] $Message) {
    Complete-DraftTiming $Code
    Write-Host "spec-draft: $Message" -ForegroundColor Red
    exit $Code
}

function Test-DraftThrottle([string] $Root, [string] $Kind, [int] $Count, [string] $RepoKey = '') {
    # TASK-FLOW section 71. One gate evaluation per filing: a nested canon capture carries the guard
    # and skips its own check, and a project-owned capture is covered by this up-front check.
    if ($WhatIfPreference) { return }
    if (-not (Test-Path -LiteralPath 'Function:\Test-RobotFilingAllowed') -or $null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore) -or $null -eq (Get-Variable -Name PqLogs -Scope Script -ErrorAction Ignore)) { . (Join-Path $harness 'spec_catalog/_robot-throttle.ps1') }
    $gate = Test-RobotFilingAllowed -RepoRoot $Root -FollowUpKind $Kind -CriticalDefect $CriticalDefect -BatchCount $Count -RepoKey $RepoKey
    if (-not [bool]$gate.Allowed) { Stop-Draft 4 $gate.Diagnostic }
}

# Null-safe property read: the registry and the profile leave most keys out, and StrictMode throws on a missing one.
function Get-Prop($Object, [string] $Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

function ConvertTo-PathKey([string] $Path) { return [IO.Path]::GetFullPath($Path).TrimEnd('\', '/').ToLowerInvariant() }

function Invoke-Pq([string[]] $PqArgs, [int] $TimeoutSeconds = 0) {
    $psi = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($pq)
    foreach ($a in $PqArgs) { $psi.ArgumentList.Add([string]$a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $PSScriptRoot
    $proc = [Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync()
    $err = $proc.StandardError.ReadToEndAsync()
    $timedOut = $false
    if ($TimeoutSeconds -gt 0) {
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            $timedOut = $true
            if ($IsWindows) {
                $procName = ''; try { $procName = "$($proc.ProcessName).exe" } catch { }
                $stopped = $false
                if (Test-SzaFunction Stop-SzaFileDoProcess) {
                    try { $null = Stop-SzaFileDoProcess -ProcessId $proc.Id -Name $procName -Tree -Force; $stopped = $true } catch { }
                }
                if (-not $stopped) {
                    try { $proc.Kill($true) } catch { }
                    try { & taskkill.exe /PID $proc.Id /T /F 2>&1 | Out-Null } catch { }
                }
            }
            else {
                try { $proc.Kill($true) } catch { }
            }
            [void]$proc.WaitForExit(5000)
        }
    }
    else {
        $proc.WaitForExit()
    }
    if ($timedOut) {
        return [pscustomobject]@{ code = 124; text = 'timed out'; timedOut = $true }
    }
    $proc.WaitForExit()
    $all = @($out.Result, $err.Result) | Where-Object { $_ }
    return [pscustomobject]@{ code = $proc.ExitCode; text = ($all -join "`n"); timedOut = $false }
}

# The name a ticket gets when the owner gave none: the first words of the owner's text, Cyrillic transliterated.
# ASCII-only source on purpose - the letters are code points, so the file reads the same under any encoding.
function ConvertTo-SlugFromText([string] $Text, [string[]] $ProjectKeys = @()) {
    # A request typed as a command ("/spec-draft <key> the grid is slow") is named from what follows it: a leading
    # /command token is dropped, and after it one token that is a registered project key (any letter case, '_' read
    # as '-', a trailing ':' or ',' ignored). A key with no command before it is an ordinary word and stays. Only the
    # name is made from the shortened text - the ticket keeps the owner's words whole.
    $cmd = [regex]::Match($Text, '^\s*/[A-Za-z][\w:-]*(?:\s+|$)')
    if ($cmd.Success) {
        $Text = $Text.Substring($cmd.Length)
        $first = [regex]::Match($Text, '^(?<t>\S+)(?:\s+|$)')
        if ($first.Success) {
            $token = $first.Groups['t'].Value.TrimEnd(':', ',').Replace('_', '-')
            if (@($ProjectKeys | Where-Object { $_ -and ([string]$_).Replace('_', '-') -ieq $token }).Count -gt 0) {
                $Text = $Text.Substring($first.Length)
            }
        }
    }
    # U+0430..U+044F in order (a b v g d e zh z i y k l m n o p r s t u f kh ts ch sh shch hard-sign y soft-sign e yu ya)
    $ru = @('a', 'b', 'v', 'g', 'd', 'e', 'zh', 'z', 'i', 'y', 'k', 'l', 'm', 'n', 'o', 'p', 'r', 's', 't', 'u', 'f', 'kh', 'ts', 'ch', 'sh', 'shch', '', 'y', '', 'e', 'yu', 'ya')
    $extra = @{ 0x0451 = 'yo'; 0x0456 = 'i'; 0x0457 = 'yi'; 0x0454 = 'ye'; 0x0491 = 'g' }
    $sb = [Text.StringBuilder]::new()
    foreach ($ch in $Text.ToLowerInvariant().ToCharArray()) {
        $cp = [int]$ch
        if ($cp -ge 0x0430 -and $cp -le 0x044F) { [void]$sb.Append($ru[$cp - 0x0430]) }
        elseif ($extra.ContainsKey($cp)) { [void]$sb.Append($extra[$cp]) }
        elseif (($cp -ge 0x61 -and $cp -le 0x7A) -or ($cp -ge 0x30 -and $cp -le 0x39)) { [void]$sb.Append($ch) }
        else { [void]$sb.Append(' ') }
    }
    # Up to 5 words of 3+ letters (the one- and two-letter ones are prepositions), 50 characters at most.
    $kept = [Collections.Generic.List[string]]::new()
    $len = 0
    foreach ($w in ($sb.ToString() -split ' ' | Where-Object { $_.Length -ge 3 })) {
        if ($kept.Count -ge 5 -or $len + $w.Length + $(if ($kept.Count) { 1 } else { 0 }) -gt 50) { break }
        $kept.Add($w)
        $len += $w.Length + $(if ($kept.Count -gt 1) { 1 } else { 0 })
    }
    if ($kept.Count -eq 0) { return '' }
    return ($kept -join '-')
}

# The whole-project rows under the queue file's hold heading; none when the file is absent or unreadable.
# A project's own capture-draft may take only the level words, not a grade (TASK-FLOW rule 51, amended in 0.32).
# Its refusal (exit 2 naming -Complexity, nothing created) is answered by one rerun with the grade's band; the grade
# stays in the reason.
function Invoke-OwnCapture([string[]] $CaptureArgs) {
    $out = & $pwshExe @CaptureArgs 2>&1
    $code = $LASTEXITCODE
    $at = [Array]::IndexOf($CaptureArgs, '-Complexity')
    if ($code -eq 2 -and $at -ge 0 -and ($out | Out-String) -match '-Complexity\b' -and
        $CaptureArgs[$at + 1] -match '^\s*([0-9]{1,3})(\s+pinned)?\s+-\s+(\S.*?)\s*$') {
        $digits = $Matches[1]
        $grade = if ($digits.Length -gt 1) { [int]$digits } else { [int]$digits * 10 + 5 }
        if ($grade -le 100) {
            $note = "grade $grade$(if ($Matches[2]) { ' pinned' })"
            $reason = $Matches[3]
            . (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1')
            $retry = [string[]]$CaptureArgs.Clone()
            $retry[$at + 1] = "$(Get-SzaGradeBand $grade) - $reason ($note)"
            Write-Host "spec-draft: the project's own capture-draft takes no grade - passing '$($retry[$at + 1])'"
            $out = & $pwshExe @retry 2>&1
            $code = $LASTEXITCODE
        }
    }
    return [pscustomobject]@{ out = $out; code = $code }
}

function Get-DraftQueueHeldKeys($Registry) {
    try {
        if (-not (Test-SzaFunction Get-PqPath)) { . (Join-Path $PSScriptRoot 'lib/paths.ps1') }
        $path = Get-PqPath -Kind queue -Override ([string](Get-Prop (Get-Prop $Registry 'paths') 'portfolioQueue' ''))
        if (-not [IO.File]::Exists($path)) { return @() } # native-guard: matches Read-PqQueueFile existence guard
        $raw = Get-SzaFileDoText -Path $path
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        # Lightweight scan of PORTFOLIO_QUEUE.md matching Get-PqQueueLine's hold + head grammar without loading queue-file.ps1 (CANONR-1219).
        $rowRx = [regex]::new('^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$')
        $inHold = $false
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $held = [Collections.Generic.List[string]]::new()
        foreach ($line in $raw.Split([char]10)) {
            $hashAt = $line.IndexOf([char]'#')
            $body = if ($hashAt -ge 0) { $line.Substring(0, $hashAt).Trim() } else { $line.Trim() }
            if ($body.Length -eq 0) { continue }
            if ($body -match '^\d+$' -or $body -ceq '--') { $inHold = $false; continue }
            if ($body -ieq 'hold') { $inHold = $true; continue }
            if (-not $inHold) { continue }
            if ($body -cmatch '^ticket\s+changed\s+status$') { continue }
            $token = ($body -split '\s+', 2)[0]
            $m = $rowRx.Match($token)
            if (-not $m.Success) { continue }
            if ($m.Groups['id'].Success -and $m.Groups['id'].Value -cne '*') { continue }
            $repoKey = $m.Groups['repo'].Value
            if ($seen.Add($repoKey)) { $held.Add($repoKey) }
        }
        return $held.ToArray()
    }
    catch { return @() }
}

# What pq does with a registered project, from its registry record and the queue file's hold rows - no process is started.
function Get-DraftVerdict($Record, [string[]] $HeldKeys) {
    if ((Get-Prop $Record 'enabled' $false) -ne $true) { return 'disabled' }
    if ((Get-Prop $Record 'hold' $false) -eq $true) { return 'held' }
    if ($HeldKeys -ccontains [string]$Record.key) { return 'held-by-queue' }
    return 'dispatchable'
}

function Resolve-DraftParent([string] $Pair, $Repos) {
    if (-not (Test-SzaFunction Get-PqLedgerSnapshot) -or $null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore)) {
        . (Join-Path $PSScriptRoot 'lib/ledger-watch.ps1')
    }
    # -Parent <key>:<id> -> @{ pair; file }: the parent's spec file, found through its project's own ledger.
    $m = [regex]::Match($Pair, '^(?<k>[A-Za-z][A-Za-z0-9-]*):(?<i>[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)$')
    if (-not $m.Success) { Stop-Draft 2 "invalid -Parent '$Pair' - expected <key>:<id> of an existing ticket" }
    $rec = @($Repos | Where-Object { [string]$_.key -ieq $m.Groups['k'].Value }) | Select-Object -First 1
    if (-not $rec) { Stop-Draft 2 "-Parent names project '$($m.Groups['k'].Value)', which is not registered" }
    $id = $m.Groups['i'].Value
    $snap = $null
    try { $snap = Get-PqLedgerSnapshot -RepoPath ([string]$rec.path) }
    catch { Stop-Draft 2 "-Parent: the ledger of $($rec.key) could not be read: $($_.Exception.Message)" }
    # TASK-FLOW 0.37: an old id names its ticket (CANONR-0195 G4); the blocker is written with the current id.
    if ($snap.ledgerRead -and -not $snap.tickets.Contains($id)) {
        $cur = Resolve-PqSnapshotTicketId $snap $id
        if ($cur) { $id = $cur }
    }
    if (-not $snap.ledgerRead -or -not $snap.tickets.Contains($id)) { Stop-Draft 2 "-Parent: $($rec.key) has no ticket $id in its ledger" }
    if ([string]$snap.tickets[$id].status -ceq 'Archived') { Stop-Draft 2 "-Parent: $($rec.key):$id is archived and cannot wait for anything" }
    $rel = [string]$snap.tickets[$id].file
    $file = if ($rel) { Resolve-PqRepoPathValue $snap.root $rel } else { '' }
    if (-not $file -or -not (Test-SzaFileDoPath -Path $file -PathType Leaf)) { Stop-Draft 2 "-Parent: the spec file of $($rec.key):$id is missing ($rel)" }
    return [pscustomobject]@{ pair = "$($rec.key):$id"; file = $file }
}

function Add-DraftParentBlockers([string] $File, [string[]] $Pairs, [string] $Name) {
    # One `Blocker: <key>:<id>` line per child, inserted before a closing Blocked-tickets or Last-Audit block (they
    # stay last, TASK-FLOW rule 69), else at the end. A pair the spec already names is not written twice. The BOM,
    # the line ending and every byte outside the inserted block are kept. Returns the number of lines written.
    $exact = Get-SzaFileDoTextExact -Path $File
    $bom = $exact.HasBom
    $text = $exact.Text
    $new = @($Pairs | Where-Object { $text -notmatch ('(?im)^[ \t]*Blocker:[ \t]*' + [regex]::Escape($_) + '[ \t]*\r?$') })
    if ($new.Count -eq 0) { return 0 }
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $closing = [regex]::Match($text, '(?m)^##[ \t]+(?:Blocked tickets[ \t]*\r?$|(?:\d+\.[ \t]*)?Last Audit\b)')
    $at = if ($closing.Success) { $closing.Index } else { $text.Length }
    $before = $text.Substring(0, $at)
    $lead = if ($before.Length -eq 0 -or $before -match '\n\r?\n\z') { '' } elseif ($before.EndsWith("`n")) { $eol } else { $eol + $eol }
    $block = $lead + "Campaign '$Name' - children filed $(Get-Date -Format 'yyyy-MM-dd') by spec-draft.ps1; this ticket waits on each:" + $eol + $eol +
        (@($new | ForEach-Object { "Blocker: $_" }) -join $eol) + $eol + $(if ($closing.Success) { $eol } else { '' })
    $updated = $text.Insert($at, $block)
    if ($bom) {
        Set-SzaFileDoText -Path $File -Content $updated -Bom -Replace
    }
    else {
        Set-SzaFileDoText -Path $File -Content $updated -Replace
    }
    return $new.Count
}

# ---- 1. the invocation, checked before anything is created ----
$agentNames = @()
if ($PSBoundParameters.ContainsKey('Agent')) {
    if (-not (Test-SzaFunction ConvertTo-SzaAgentLaneList)) { . (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1') }
    try { $agentNames = @(ConvertTo-SzaAgentLaneList $Agent) }
    catch { Stop-Draft 2 "invalid -Agent: $($_.Exception.Message)" }
}
if ($CriticalDefect -cnotin @('', 'data-loss', 'build-break')) { Stop-Draft 2 "invalid -CriticalDefect '$CriticalDefect' - expected '', 'data-loss' or 'build-break'" }
if ($FollowUpKind -cnotin @('', 'finding', 'split')) { Stop-Draft 2 "invalid -FollowUpKind '$FollowUpKind' - expected '', 'finding' or 'split'" }
$hasNeedsWork = $PSBoundParameters.ContainsKey('NeedsWork')
if ($TrackingTicket) {
    $unexpected = @($PSBoundParameters.Keys | Where-Object { $_ -notin @('TrackingTicket', 'Check', 'WhatIf') })
    if (-not $Check -or $unexpected.Count) { Stop-Draft 2 '-TrackingTicket takes only -Check and optionally -WhatIf' }
}
elseif ($Tracking) {
    if (-not ($Projects -or $AllEnabled) -or ($hasNeedsWork -eq [bool]$Check)) {
        Stop-Draft 2 '-Tracking requires campaign targets and exactly one of -NeedsWork or -Check'
    }
}
elseif ($hasNeedsWork -or $Check) { Stop-Draft 2 '-NeedsWork and -Check require tracking mode' }
if ($Check) {
    if ([IO.Path]::GetExtension($Check) -ine '.ps1' -or -not (Test-SzaFileDoPath -Path $Check -PathType Leaf)) {
        Stop-Draft 2 "-Check '$Check' must name an existing PowerShell script"
    }
    $Check = (Resolve-SzaFileDoRealPath -Path $Check)
}
$repos = @()   # the registry, read before the ticket is named: a derived name skips a registered key (section 2 uses it too)
$registry = $null
if ($env:SZA_PQ_SCRIPT) {
    $list = Invoke-Pq @('list', '-Json')
    if ($list.code -eq 0) {
        try {
            $registry = ConvertFrom-Json -InputObject $list.text -DateKind String
            $repos = @(Get-Prop $registry 'repos' @())
        }
        catch { $registry = $null; $repos = @() }
    }
}
else {
    try {
        if (-not (Test-SzaFunction Get-PqPath)) { . (Join-Path $PSScriptRoot 'lib/paths.ps1') }
        $regFile = Get-PqPath -Kind registry
        if (Test-SzaFileDoPath -Path $regFile -PathType Leaf -DotNet) {
            $regRaw = Get-SzaFileDoText -Path $regFile
            Set-SzaFileDoStoredText -Path $regFile -Text $regRaw -HasBom $false
            $registry = ConvertFrom-Json -InputObject $regRaw -DateKind String
            $repos = @(Get-Prop $registry 'repos' @())
        }
    }
    catch { $registry = $null; $repos = @() }
}
if ($Tracking -or $TrackingTicket) {
    if (-not (Test-SzaFunction Read-CampaignTable)) { . (Join-Path $PSScriptRoot 'lib/campaign-tracking.ps1') }
    $canon = @($repos | Where-Object { (Get-Prop $_ 'role') -ceq 'canon-home' })
    if ($canon.Count -ne 1) { Stop-Draft 2 'tracking requires exactly one registered canon-home repository' }
    $canon = $canon[0]
}
if ($TrackingTicket) {
    if (($TrackingTicket -split ':', 2)[0] -ine $canon.key) { Stop-Draft 2 '-TrackingTicket must name a ticket in the canon' }
    $trackingRef = Resolve-DraftParent $TrackingTicket $repos
    try {
        $checkBody = Get-SzaFileDoText -Path $trackingRef.file -PreserveEol
        $checklist = @(Read-CampaignTable $checkBody)
    }
    catch { Stop-Draft 2 $_.Exception.Message }
    if ($WhatIfPreference) {
        Write-Host "spec-draft: -WhatIf - would check $($checklist.Count) row(s) in $($trackingRef.pair)"
        Complete-DraftTiming 0
        exit 0
    }
    $checkFailed = Update-CampaignChecks $checklist $repos $pwshExe $Check
    try { Write-CampaignTable $trackingRef.file $checklist -ExpectedBody $checkBody }
    catch { Stop-Draft 1 "could not write $($trackingRef.pair): $($_.Exception.Message)" }
    $trackingExit = if ($checkFailed) { 1 } else { 0 }
    Complete-DraftTiming $trackingExit
    exit $trackingExit
}
$isBatch = ($BatchFile -ne '' -or $BatchJson -ne '')
if ($isBatch) {
    if ($BatchFile -and $BatchJson) { Stop-Draft 2 'give at most one of -BatchFile and -BatchJson' }
    if ($ReleasePrep) { Stop-Draft 2 '-ReleasePrep cannot be combined with -BatchFile/-BatchJson' }
    if ($TextFile -or $Projects -or $AllEnabled -or $Tracking -or $TrackingTicket -or $Pin -or $DedupQuery -or $Parent) {
        Stop-Draft 2 '-BatchFile/-BatchJson cannot be combined with -TextFile, -Projects, -AllEnabled, -Tracking, -TrackingTicket, -Pin, -DedupQuery or -Parent'
    }
    $batchRaw = if ($BatchFile) {
        if (-not (Test-SzaFileDoPath -Path $BatchFile -PathType Leaf)) { Stop-Draft 2 "-BatchFile '$BatchFile' does not exist" }
        Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $BatchFile) -PreserveEol
    } else { $BatchJson }
    if ([string]::IsNullOrWhiteSpace($batchRaw)) { Stop-Draft 2 'batch input is empty' }
    try {
        $batchItems = ConvertFrom-Json -InputObject $batchRaw -NoEnumerate -ErrorAction Stop
    } catch {
        Stop-Draft 2 "malformed batch JSON: $($_.Exception.Message)"
    }
    if ($null -eq $batchItems -or $batchItems -is [string] -or $batchItems -isnot [System.Collections.IEnumerable]) {
        Stop-Draft 2 'batch JSON must be an array of ticket objects'
    }
    $batchList = @($batchItems)
    if ($batchList.Count -eq 0) { Stop-Draft 2 'batch JSON array is empty' }

    $keys = if ($repos.Count) { (@($repos | ForEach-Object { [string]$_.key }) -join ', ') } else { 'none registered' }
    $defaultProjectRoot = $null
    if (-not $Project) {
        $dir = (Get-Location).Path
        $ancestors = [Collections.Generic.List[string]]::new()
        $markerPaths = [Collections.Generic.List[string]]::new()
        while ($dir) {
            $ancestors.Add($dir)
            $markerPaths.Add((Join-Path $dir '.sza-profile.json'))
            $markerPaths.Add((Join-Path $dir '.sza-canon.json'))
            $pdir = Split-Path -Parent $dir
            if (-not $pdir -or $pdir -eq $dir) { break }
            $dir = $pdir
        }
        if ($markerPaths.Count -gt 0) {
            $markerExists = @(Test-SzaFileDoPaths -Path $markerPaths.ToArray() -PathType Leaf)
            for ($i = 0; $i -lt $ancestors.Count; $i++) {
                if ($markerExists[2 * $i] -or $markerExists[2 * $i + 1]) { $defaultProjectRoot = $ancestors[$i]; break }
            }
        }
    }

    $containerSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $leafSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($defaultProjectRoot) {
        [void]$containerSet.Add($defaultProjectRoot)
        [void]$leafSet.Add((Join-Path $defaultProjectRoot '.sza-profile.json'))
    }
    foreach ($it in $batchList) {
        if ($null -eq $it -or $it -is [string] -or $it -is [ValueType]) { continue }
        $pa = if ($it.PSObject.Properties['project'] -and -not [string]::IsNullOrWhiteSpace([string]$it.project)) { [string]$it.project } else { $Project }
        if ($pa) {
            $mr = @($repos | Where-Object { [string]$_.key -ieq $pa }) | Select-Object -First 1
            if ($mr) {
                $mp = [string]$mr.path
                if ($mp) {
                    [void]$containerSet.Add($mp)
                    [void]$leafSet.Add((Join-Path $mp '.sza-profile.json'))
                }
            } else {
                [void]$containerSet.Add($pa)
            }
        }
        if ($it.PSObject.Properties['textFile'] -and -not [string]::IsNullOrWhiteSpace([string]$it.textFile)) {
            [void]$leafSet.Add([string]$it.textFile)
        }
    }
    $containerMap = @{}
    if ($containerSet.Count -gt 0) {
        $cArr = [string[]]@($containerSet)
        $cFlags = @(Test-SzaFileDoPaths -Path $cArr -PathType Container)
        for ($ci = 0; $ci -lt $cArr.Count; $ci++) { $containerMap[$cArr[$ci]] = [bool]$cFlags[$ci] }
    }
    $leafMap = @{}
    if ($leafSet.Count -gt 0) {
        $lArr = [string[]]@($leafSet)
        $lFlags = @(Test-SzaFileDoPaths -Path $lArr -PathType Leaf)
        for ($li = 0; $li -lt $lArr.Count; $li++) { $leafMap[$lArr[$li]] = [bool]$lFlags[$li] }
    }
    $journalMap = @{}

    $groups = [ordered]@{}
    $orderedBatch = New-Object System.Collections.Generic.List[object]
    for ($bi = 0; $bi -lt $batchList.Count; $bi++) {
        $it = $batchList[$bi]
        if ($null -eq $it -or $it -is [string] -or $it -is [ValueType]) { Stop-Draft 2 "batch item [$bi] is not an object" }
        $projArg = if ($it.PSObject.Properties['project'] -and -not [string]::IsNullOrWhiteSpace([string]$it.project)) { [string]$it.project } else { $Project }
        $tRec = $null
        $tRoot = $null
        if ($projArg) {
            $tRec = @($repos | Where-Object { [string]$_.key -ieq $projArg }) | Select-Object -First 1
            if ($tRec) { $tRoot = [string]$tRec.path }
            elseif ($(if ($containerMap.ContainsKey($projArg)) { $containerMap[$projArg] } else { Test-SzaFileDoPath -Path $projArg -PathType Container })) { $tRoot = (Resolve-SzaFileDoRealPath -Path $projArg) }
            else { Stop-Draft 2 "batch item [$bi]: unknown project '$projArg' (registered: $keys)" }
        } else {
            if (-not $defaultProjectRoot) { Stop-Draft 2 "batch item [$bi]: no project given and none found at $((Get-Location).Path)" }
            $tRoot = $defaultProjectRoot
        }
        $tRootExists = if ($containerMap.ContainsKey($tRoot)) { $containerMap[$tRoot] } else { $e = Test-SzaFileDoPath -Path $tRoot -PathType Container; $containerMap[$tRoot] = $e; $e }
        if (-not $tRootExists) { Stop-Draft 2 "batch item [$bi]: project folder '$tRoot' does not exist" }
        if (-not $tRec) {
            $rk = ConvertTo-PathKey $tRoot
            $tRec = @($repos | Where-Object { (ConvertTo-PathKey ([string]$_.path)) -ceq $rk }) | Select-Object -First 1
        }
        $pFile = Join-Path $tRoot '.sza-profile.json'
        $pFileExists = if ($leafMap.ContainsKey($pFile)) { $leafMap[$pFile] } else { $e = Test-SzaFileDoPath -Path $pFile -PathType Leaf; $leafMap[$pFile] = $e; $e }
        if (-not $pFileExists) {
            Stop-Draft 2 "batch item [$bi]: $tRoot has no .sza-profile.json (batch mode requires task-flow ledger)"
        }
        $tProf = ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $pFile) -DateKind String
        if ($null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'lib/ledger-watch.ps1') }
        $tJournalRel = [string](Get-Prop (Get-Prop $tProf 'paths') 'journal' $script:PqRepoDefaults.paths.journal)
        $tJournalPath = Join-Path $tRoot $tJournalRel
        $tJournalExists = if ($journalMap.ContainsKey($tJournalPath)) { $journalMap[$tJournalPath] } else { $e = Test-SzaFileDoPath -Path $tJournalPath -PathType Leaf; $journalMap[$tJournalPath] = $e; $e }
        if (-not $tJournalExists) {
            Stop-Draft 2 "batch item [$bi]: $tRoot has no ticket ledger at $tJournalRel"
        }

        $hasItemText = ($null -ne $it.PSObject.Properties['text'] -and $null -ne $it.PSObject.Properties['text'].Value)
        $pTextFile = if ($it.PSObject.Properties['textFile']) { [string]$it.textFile } else { '' }
        if ($hasItemText -eq [bool]$pTextFile) { Stop-Draft 2 "batch item [$bi]: give exactly one of text and textFile" }
        $pText = if ($pTextFile) {
            $tfExists = if ($leafMap.ContainsKey($pTextFile)) { $leafMap[$pTextFile] } else { Test-SzaFileDoPath -Path $pTextFile -PathType Leaf }
            if (-not $tfExists) { Stop-Draft 2 "batch item [$bi]: textFile '$pTextFile' does not exist" }
            Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $pTextFile) -PreserveEol
        } else { [string]$it.text }
        if ([string]::IsNullOrWhiteSpace($pText)) { Stop-Draft 2 "batch item [$bi]: text is empty" }

        $pSlug = if ($it.PSObject.Properties['slug']) { [string]$it.slug } else { '' }
        if ($pSlug -cmatch '^(?<prefix>(bugfix-|hotfix-)?)$') {
            $named = ConvertTo-SlugFromText $pText @($repos | ForEach-Object { [string]$_.key })
            if (-not $named) { $named = "captured-$bi-" + (Get-Date -Format 'yyyyMMdd-HHmmss') }
            $pSlug = $Matches['prefix'] + $named
        }
        if ($pSlug -cnotmatch '^[a-z0-9][a-z0-9_-]*$' -or $pSlug -match '^spec_') { Stop-Draft 2 "batch item [$bi]: invalid slug '$pSlug'" }
        if ($pSlug -match '[-_]$') { Stop-Draft 2 "batch item [$bi]: invalid slug '$pSlug' (ends with separator)" }

        $pPri = if ($it.PSObject.Properties['priority'] -and $null -ne $it.priority) { [int]$it.priority }
                elseif ($Priority -ge 0) { $Priority }
                elseif ($pSlug -like 'hotfix-*') { 95 }
                elseif ($pSlug -like 'bugfix-*') { 90 }
                else { 50 }
        if ($pPri -lt 0 -or $pPri -gt 100) { Stop-Draft 2 "batch item [$bi]: priority '$pPri' out of range 0..100" }

        $pCx = if ($it.PSObject.Properties['complexity']) { [string]$it.complexity } else { $Complexity }
        if ($pCx -cmatch '^(light|medium|hard|[0-9]{1,3}(?: pinned)?)$') {
            $pCx = "$pCx - " + $(if ($pCx -ceq 'medium') { 'not assessed at capture' } else { 'level picked by the owner at capture' })
        }
        if ($pCx -match '[\r\n]') { Stop-Draft 2 "batch item [$bi]: invalid complexity (multiline)" }
        if ($pCx -and $pCx -notmatch '^\s*(light|medium|hard|[0-9]{1,3}(?:\s+pinned)?)\s+-\s+\S') {
            Stop-Draft 2 "batch item [$bi]: invalid complexity '$pCx'"
        }

        $pAttach = if ($it.PSObject.Properties['attach']) { [string]$it.attach } else { '' }
        if ($pAttach) {
            if (-not (Test-SzaFunction Add-DraftOwnerText)) { . (Join-Path $harness 'spec_catalog/attachment-capture.ps1') }
            try { $pAttach = @(Resolve-DraftAttachments $pAttach) -join ';' } catch { Stop-Draft 2 "batch item [$bi]: $($_.Exception.Message)" }
        }
        $pAwait = ($it.PSObject.Properties['awaitApproval'] -and [bool]$it.awaitApproval) -or [bool]$AwaitApproval
        $pSum = if ($it.PSObject.Properties['approvalSummary']) { [string]$it.approvalSummary } else { '' }
        if ($pSum -and -not $pAwait) { Stop-Draft 2 "batch item [$bi]: approvalSummary requires awaitApproval" }
        if ($pSum -match '[\x00-\x1f]') { Stop-Draft 2 "batch item [$bi]: invalid approvalSummary" }

        $rootKey = ConvertTo-PathKey $tRoot
        if (-not $groups.Contains($rootKey)) {
            $groups[$rootKey] = [pscustomobject]@{
                root = $tRoot; rec = $tRec; profile = $tProf
                label = if ($tRec) { [string]$tRec.key } else { Split-Path -Leaf $tRoot }
                items = (New-Object System.Collections.Generic.List[object])
            }
        }
        $payloadItem = [ordered]@{
            slug = $pSlug; text = $pText; priority = $pPri
        }
        if ($it.PSObject.Properties['name'] -and -not [string]::IsNullOrWhiteSpace([string]$it.name)) { $payloadItem['name'] = [string]$it.name }
        if ($it.PSObject.Properties['tier'] -and $null -ne $it.tier) { $payloadItem['tier'] = [int]$it.tier }
        if ($pCx) { $payloadItem['complexity'] = $pCx }
        if ($pAttach) { $payloadItem['attach'] = $pAttach }
        $pAgentNames = $agentNames
        if ($it.PSObject.Properties['agent'] -and $null -ne $it.agent) {
            if (-not (Test-SzaFunction ConvertTo-SzaAgentLaneList)) { . (Join-Path $harness 'spec_catalog/lib/complexity-grade.ps1') }
            try { $pAgentNames = @(ConvertTo-SzaAgentLaneList ([string]$it.agent)) }
            catch { Stop-Draft 2 "batch item [$bi]: invalid agent: $($_.Exception.Message)" }
        }
        if ($pAwait) { $payloadItem['awaitApproval'] = $true }
        if ($pSum) { $payloadItem['approvalSummary'] = $pSum }
        $entryIdx = $groups[$rootKey].items.Count
        $groups[$rootKey].items.Add($payloadItem)
        $orderedBatch.Add([pscustomobject]@{ groupKey = $rootKey; groupIdx = $entryIdx; root = $tRoot; specTemplate = (Get-Prop (Get-Prop $tProf 'grammar') 'specFileTemplate' $script:PqRepoDefaults.grammar.specFileTemplate); slug = $pSlug; priority = $pPri; complexity = $pCx; agentNames = $pAgentNames })
    }

    if ($WhatIfPreference) {
        foreach ($b in $orderedBatch) { Write-Host "spec-draft: -WhatIf - slug=$($b.slug) grade=$($b.complexity) priority=$($b.priority)" }
        Write-Host "spec-draft: -WhatIf - $($orderedBatch.Count) ticket(s) validated across $($groups.Count) project(s); nothing was created"
        Complete-DraftTiming 0
        exit 0
    }

    $multiGroup = $groups.Count -gt 1
    $savedRoot = $env:SZA_PROJECT_ROOT
    $savedNoProj = $env:SZA_PQ_NO_PROJECTION
    if ($multiGroup -or $NoQueueReport) { $env:SZA_PQ_NO_PROJECTION = '1' }
    $groupResults = @{}
    $registeredTargets = New-Object System.Collections.Generic.List[object]
    $ownCapMap = @{}
    $ownCapPaths = [string[]]@($groups.Keys | ForEach-Object { Join-Path $groups[$_].root (Join-Path 'scripts' (Join-Path 'utils' 'capture-draft.ps1')) } | Sort-Object -Unique)
    if ($ownCapPaths.Count -gt 0) {
        $ownCapFlags = @(Test-SzaFileDoPaths -Path $ownCapPaths -PathType Leaf)
        for ($oi = 0; $oi -lt $ownCapPaths.Count; $oi++) { $ownCapMap[$ownCapPaths[$oi]] = [bool]$ownCapFlags[$oi] }
    }
    $batchKind = if ($FollowUpKind -ceq 'split') { 'split' } else { 'finding' }
    foreach ($gk in $groups.Keys) {
        # TASK-FLOW section 71. Every group is charged before anything is created: a refusal exits 4
        # with that group's diagnostic while no ticket exists yet.
        $grpKey = if ($groups[$gk].rec) { [string]$groups[$gk].rec.key } else { '' }
        Test-DraftThrottle $groups[$gk].root $batchKind $groups[$gk].items.Count $grpKey
    }
    $savedThrottleGuard = $env:SZA_ROBOT_THROTTLE_GUARD
    $env:SZA_ROBOT_THROTTLE_GUARD = '1'
    try {
        foreach ($gk in $groups.Keys) {
            $grp = $groups[$gk]
            $rRoot = $grp.root
            if ($grp.rec) { $registeredTargets.Add($grp.rec) }
            $tGrammar = Get-Prop $grp.profile 'grammar'
            $tIdPattern = [string](Get-Prop $tGrammar 'ticketIdPattern' '^S\d{4}$')
            $tSpecTemplate = [string](Get-Prop $tGrammar 'specFileTemplate' $script:PqRepoDefaults.grammar.specFileTemplate)

            $ownCap = Join-Path $rRoot (Join-Path 'scripts' (Join-Path 'utils' 'capture-draft.ps1'))
            $useOwn = [bool]$ownCapMap[$ownCap]
            $capScript = Join-Path $harness 'spec_catalog/capture-draft.ps1'
            $batchJsonStr = ConvertTo-Json -InputObject @($grp.items.ToArray()) -Compress -Depth 5
            $env:SZA_PROJECT_ROOT = $rRoot
            Push-Location -LiteralPath $rRoot
            try {
                if ($useOwn) {
                    $idsOut = New-Object System.Collections.Generic.List[string]
                    foreach ($itemObj in $grp.items) {
                        $tmpTxt = [IO.Path]::GetTempFileName()
                        try {
                            Set-SzaFileDoText -Path $tmpTxt -Content ([string]$itemObj.text) -Replace
                            $cArgs = @('-NoProfile', '-File', $ownCap, '-Slug', $itemObj.slug, '-TextFile', $tmpTxt, '-Priority', "$($itemObj.priority)")
                            if ($itemObj.Contains('complexity')) { $cArgs += @('-Complexity', $itemObj.complexity) }
                            $ownItem = Invoke-OwnCapture $cArgs
                            $out = $ownItem.out
                            if ($ownItem.code -ne 0) { Stop-Draft 1 "batch capture failed in $($grp.label): $($out | Out-String)" }
                            $foundId = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match $tIdPattern }) | Select-Object -Last 1
                            $idsOut.Add($foundId)
                        } finally {
                            if (Test-SzaFileDoPath -Path $tmpTxt) { Remove-SzaFileDoItem -Path $tmpTxt -Permanent -NoUndo -IgnoreErrors }
                        }
                    }
                } else {
                    $capArgs = @{ BatchJson = $batchJsonStr; FollowUpKind = $batchKind }
                    if ($CriticalDefect -ne '') { $capArgs['CriticalDefect'] = $CriticalDefect }
                    if ($Sync) { $capArgs['Sync'] = $true }
                    $out = & { Set-StrictMode -Off; $global:LASTEXITCODE = 0; & $capScript @capArgs *>&1 }
                    if ($LASTEXITCODE -eq 4) { Stop-Draft 4 "batch capture refused in $($grp.label): $($out | Out-String)" }
                    if ($LASTEXITCODE -ne 0) { Stop-Draft 1 "batch capture failed in $($grp.label): $($out | Out-String)" }
                    $idsOut = [System.Collections.Generic.List[string]]::new()
                    foreach ($l in @($out | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ })) {
                        Write-Host $l
                        if ($l -match $tIdPattern) { $idsOut.Add($l) }
                    }
                }
            } finally {
                Pop-Location
            }
            $groupResults[$gk] = [pscustomobject]@{
                label = $grp.label; rec = $grp.rec; specTemplate = $tSpecTemplate; ids = $idsOut
            }
        }
    } finally {
        if ($null -eq $savedThrottleGuard) { Remove-Item Env:SZA_ROBOT_THROTTLE_GUARD -ErrorAction SilentlyContinue -WhatIf:$false } else { $env:SZA_ROBOT_THROTTLE_GUARD = $savedThrottleGuard }
        if ($null -eq $savedRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue -WhatIf:$false } else { $env:SZA_PROJECT_ROOT = $savedRoot }
        if ($null -eq $savedNoProj) { Remove-Item Env:SZA_PQ_NO_PROJECTION -ErrorAction SilentlyContinue -WhatIf:$false } else { $env:SZA_PQ_NO_PROJECTION = $savedNoProj }
    }

    if (-not $NoQueueReport -and $registeredTargets.Count -gt 0 -and ($multiGroup -or $env:SZA_PQ_SCRIPT)) {
        if ($env:SZA_PQ_SCRIPT) {
            $syncRun = Invoke-Pq @('sync') -TimeoutSeconds 60
            if ($syncRun.timedOut -or $syncRun.code -ne 0) { Write-Host "pq: sync after batch reported a problem: $($syncRun.text.Trim())" }
        } else {
            if (-not (Test-SzaFunction Sync-PqRegisteredQueues) -or $null -eq (Get-Variable -Name PqQueueRowPattern -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'lib/queue-file.ps1') }
            $qp = Get-PqQueuePath $registry
            if (Test-SzaFileDoPath -Path $qp -PathType Leaf -DotNet) {
                foreach ($rt in ($registeredTargets | Sort-Object key -Unique)) {
                    if (Add-DraftDeferredSync ([string]$rt.path)) { continue }
                    $null = Sync-PqRegisteredQueues -Path $qp -Registry $registry -Key ([string]$rt.key) -Fast
                }
            }
        }
    }

    $heldKeys = if (-not $NoQueueReport -and $registry) { [string[]]@(Get-DraftQueueHeldKeys $registry) } else { @() }
    foreach ($ob in $orderedBatch) {
        $gr = $groupResults[$ob.groupKey]
        $tid = $gr.ids[$ob.groupIdx]
        $fRel = $gr.specTemplate -f $tid, $ob.slug
        if ($ob.agentNames -and $ob.agentNames.Count -gt 0) {
            Add-DraftAgentLine (Join-Path $ob.root $fRel) $ob.agentNames
        }
        $v = if ($NoQueueReport) { 'deferred' } elseif ($null -eq $gr.rec) { 'unregistered' } else { Get-DraftVerdict $gr.rec $heldKeys }
        Write-Host ("drafted {0}:{1} file={2} priority={3} pq={4}" -f $gr.label, $tid, $fRel, $ob.priority, $v)
    }
    Complete-DraftTiming 0
    exit 0
}

if (-not $TextFile -or -not (Test-SzaFileDoPath -Path $TextFile -PathType Leaf)) {
    Stop-Draft 2 "-TextFile '$TextFile' does not exist - write the owner's words to a UTF-8 file and pass it"
}
$textFull = (Resolve-Path -LiteralPath $TextFile).Path
$ownerText = Get-SzaFileDoText -Path $textFull -PreserveEol
if ([string]::IsNullOrWhiteSpace($ownerText)) {
    Stop-Draft 2 'the text is empty - a ticket with no words has nothing to be worked from'
}
$keys = if ($repos.Count) { (@($repos | ForEach-Object { [string]$_.key }) -join ', ') } else { 'none registered' }
# The New Specification dialog pre-fills the slug box with the type prefix and the owner types only the description, so
# no slug at all and a bare bugfix-/hotfix- are both "name it from the text". Any other bare prefix is still refused.
if ($Slug -cmatch '^(?<prefix>(bugfix-|hotfix-)?)$') {
    $named = ConvertTo-SlugFromText $ownerText @($repos | ForEach-Object { [string]$_.key })
    if (-not $named) { $named = 'captured-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
    $Slug = $Matches['prefix'] + $named
    Write-Host "spec-draft: no ticket name given - named it '$Slug' from the text"
}
if ($Slug -cnotmatch '^[a-z0-9][a-z0-9_-]*$' -or $Slug -match '^spec_') {
    Stop-Draft 2 "invalid -Slug '$Slug' - lowercase [a-z0-9_-], starting alphanumeric, not starting with 'spec_'"
}
if ($Slug -match '[-_]$') {
    Stop-Draft 2 "invalid -Slug '$Slug' - it ends with a separator, so nothing names the ticket after its prefix; write what it is about, e.g. '${Slug}no-full-build-outside-release'"
}
if ($ApprovalSummary -and -not $AwaitApproval) { Stop-Draft 2 '-ApprovalSummary requires -AwaitApproval' }
if ($ApprovalSummary -match '[\x00-\x1f]') { Stop-Draft 2 'invalid -ApprovalSummary - one line only, no line break or control character' }
# An urgent blocker goes first: pq works it before everything else, so the pin is not left to a checkbox.
if ($Pin -and $NoPin) { Stop-Draft 2 '-Pin and -NoPin contradict each other' }
if ($AwaitApproval -and $PSBoundParameters.ContainsKey('Pin')) { Stop-Draft 2 '-Pin cannot be used with -AwaitApproval (a parked approval specification is not dispatched until approved)' }
if ($Slug -like 'hotfix-*' -and -not $NoPin -and -not $AwaitApproval) { $Pin = $true }
# A bare level is what the New Specification dialog sends; the capture scripts want '<level> - <reason>'.
if ($Complexity -cmatch '^(light|medium|hard|[0-9]{1,3}(?: pinned)?)$') {
    $Complexity = "$Complexity - " + $(if ($Complexity -ceq 'medium') { 'not assessed at capture' } else { 'level picked by the owner at capture' })
}

if (-not ($Projects -or $AllEnabled)) {
    if ($SkipKeys) { Stop-Draft 2 '-Skip only narrows -AllEnabled' }
    if ($Parent) { Stop-Draft 2 '-Parent belongs to the campaign form (-Projects or -AllEnabled)' }
}
else {
    # ---- 1b. the campaign form: the same ticket into several registered projects ----
    # One child of this script per target does the capture; the queue is refreshed and asked ONCE, after the last
    # child. A campaign never pins, lifts no hold and enables nothing: each target is reported as pq finds it.
    if ($Projects -and $AllEnabled) { Stop-Draft 2 '-Projects and -AllEnabled contradict each other' }
    if ($Project) { Stop-Draft 2 '-Project names one target; a campaign takes -Projects or -AllEnabled' }
    if ($SkipKeys -and -not $AllEnabled) { Stop-Draft 2 '-Skip only narrows -AllEnabled' }
    if ($PSBoundParameters.ContainsKey('Pin')) { Stop-Draft 2 'a campaign never pins - put one ticket first afterwards with pq pin <key>:<id>' }
    if ($NoQueueReport) { Stop-Draft 2 '-NoQueueReport is for a single target' }
    $attachFull = ''
    if ($Attach) {
        if (-not (Test-SzaFunction Add-DraftOwnerText)) { . (Join-Path $harness 'spec_catalog/attachment-capture.ps1') }
        try { $attachFull = @(Resolve-DraftAttachments $Attach) -join ';' } catch { Stop-Draft 2 $_.Exception.Message }
    }
    if ($repos.Count -eq 0) { Stop-Draft 2 'the portfolio registry could not be read or is empty - a campaign needs registered projects (pq list)' }
    $known = @($repos | ForEach-Object { [string]$_.key })
    $keysGiven = @($(if ($AllEnabled) { $SkipKeys } else { $Projects }) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $unknown = @($keysGiven | Where-Object { $known -inotcontains $_ })
    if ($unknown.Count) { Stop-Draft 2 "unknown project key(s): $($unknown -join ', ') (registered: $($known -join ', '))" }
    $targets = [Collections.Generic.List[string]]::new()
    if ($AllEnabled) {
        foreach ($r in $repos) {
            $k = [string]$r.key
            if ((Get-Prop $r 'enabled' $false) -ne $true -or $keysGiven -icontains $k) { continue }
            if ($k -match 'sandbox') { Write-Host "spec-draft: left out $k - a sandbox is filed into only when -Projects names it"; continue }
            $targets.Add($k)
        }
    }
    else {
        foreach ($n in $keysGiven) { $k = [string](@($known | Where-Object { $_ -ieq $n })[0]); if (-not $targets.Contains($k)) { $targets.Add($k) } }
    }
    if ($targets.Count -eq 0) { Stop-Draft 2 'the campaign has no target - every project was skipped, disabled or a sandbox' }
    $parentRef = if ($Parent) { Resolve-DraftParent $Parent $repos } else { $null }
    $childArgs = @('-NoProfile', '-File', $PSCommandPath, '-Slug', $Slug, '-TextFile', $textFull, '-NoPin', '-NoQueueReport')
    if ($Priority -ge 0) { $childArgs += @('-Priority', "$Priority") }
    if ($Complexity) { $childArgs += @('-Complexity', $Complexity) }
    if ($Verify) { $childArgs += @('-Verify', $Verify) }
    if ($DedupQuery) { $childArgs += @('-DedupQuery', $DedupQuery) }
    if ($attachFull) { $childArgs += @('-Attach', $attachFull) }
    if ($AllowClosedDuplicate) { $childArgs += '-AllowClosedDuplicate' }
    if ($AwaitApproval) { $childArgs += '-AwaitApproval' }
    if ($ReleasePrep) { $childArgs += '-ReleasePrep' }
    if ($ApprovalSummary) { $childArgs += @('-ApprovalSummary', $ApprovalSummary) }
    $campaignKind = if ($Parent -or $FollowUpKind -ceq 'split') { 'split' } elseif ($FollowUpKind) { $FollowUpKind } else { '' }
    if ($campaignKind) { $childArgs += @('-FollowUpKind', $campaignKind) }
    if ($CriticalDefect -ne '') { $childArgs += @('-CriticalDefect', $CriticalDefect) }
    if ($WhatIfPreference) { $childArgs += '-WhatIf' }
    $rows = [Collections.Generic.List[object]]::new()
    $failed = [Collections.Generic.List[string]]::new()
    $captureTargets = $targets
    $trackingRef = $null
    if ($Tracking) {
        $workKeys = @($NeedsWork -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        $outside = @($workKeys | Where-Object { $targets -inotcontains $_ })
        if ($outside.Count) { Stop-Draft 2 "work keys outside the campaign: $($outside -join ', ')" }
        if ($WhatIfPreference) {
            Write-Host "spec-draft: -WhatIf - would capture one checklist in $($canon.key) for $($targets -join ', ')"
            Complete-DraftTiming 0
            exit 0
        }
        $checklist = @(foreach ($key in $targets) {
            [pscustomobject]@{
                key = $key
                work = if ($Check) { 'unknown' } elseif ($workKeys -icontains $key) { 'yes' } else { 'no' }
                check = 'pending'
                done = 'no'
            }
        })
        if ($Check) {
            [void](Update-CampaignChecks $checklist $repos $pwshExe $Check)
        }
        $captureTargets = @($canon.key) + @($checklist | Where-Object work -eq 'yes' | ForEach-Object key)
    }
    # The catalog writer refreshes the portfolio projection after every insert unless SZA_PQ_NO_PROJECTION is 1; the one
    # `pq sync` below does that for all targets together. The rows are born `campaign` (TASK-FLOW section 10) unless the
    # caller already names a source - a pass keeps `robot`, which the robot-filed cap counts.
    $savedNoProjection = $env:SZA_PQ_NO_PROJECTION
    $savedSource = $env:SZA_TICKET_SOURCE
    $env:SZA_PQ_NO_PROJECTION = '1'
    if (-not $env:SZA_TICKET_SOURCE) { $env:SZA_TICKET_SOURCE = 'campaign' }
    try {
        for ($index = 0; $index -lt $captureTargets.Count; $index++) {
            $k = $captureTargets[$index]
            $isTrackingSpec = $Tracking -and $index -eq 0
            $argsForTarget = $childArgs.Clone()
            if ($isTrackingSpec) {
                $argsForTarget[4] = "$Slug-tracking"
                $argsForTarget = @($argsForTarget | Where-Object { $_ -cne '-ReleasePrep' })
            }
            elseif ($agentNames.Count -gt 0) {
                $argsForTarget += @('-Agent', ($agentNames -join ', '))
            }
            $out = & $pwshExe @argsForTarget '-Project' $k 2>&1
            $code = $LASTEXITCODE
            $hit = $null
            foreach ($l in @($out | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ })) {
                $m = [regex]::Match($l, '^drafted\s+\S+?:(?<id>\S+)\s+file=(?<file>\S+)\s+priority=(?<pri>\S+)\s+pq=(?<pq>\S+)(?:\s+position=\S+)?$')
                if ($m.Success) { $hit = $m } else { Write-Host "[$k] $l" }
            }
            if ($isTrackingSpec) {
                if ($code -ne 0 -or -not $hit) { Stop-Draft 1 "the canon tracking capture returned exit $code and no usable ticket" }
                $trackingRef = Resolve-DraftParent "${k}:$($hit.Groups['id'].Value)" $repos
                Write-Host "tracking $($trackingRef.pair) file=$($hit.Groups['file'].Value)"
                try { Write-CampaignTable $trackingRef.file $checklist -Create }
                catch { Stop-Draft 1 "could not write the checklist for $($trackingRef.pair): $($_.Exception.Message)" }
                continue
            }
            if ($code -ne 0) { $failed.Add("$k (exit $code)"); continue }
            if ($hit) {
                $rows.Add([pscustomobject]@{ key = $k; id = $hit.Groups['id'].Value; file = $hit.Groups['file'].Value; pri = $hit.Groups['pri'].Value; pq = $hit.Groups['pq'].Value })
                if ($trackingRef) {
                    $row = $checklist | Where-Object key -ceq $k
                    $row.done = "no (${k}:$($hit.Groups['id'].Value))"
                    try { Write-CampaignTable $trackingRef.file $checklist }
                    catch { Stop-Draft 1 "child ${k}:$($hit.Groups['id'].Value) exists; could not update $($trackingRef.pair): $($_.Exception.Message)" }
                }
            }
            elseif (-not $WhatIfPreference) { $failed.Add("$k (no drafted line)") }
        }
    }
    finally { $env:SZA_PQ_NO_PROJECTION = $savedNoProjection; $env:SZA_TICKET_SOURCE = $savedSource }
    if ($WhatIfPreference) {
        Write-Host "spec-draft: -WhatIf - $($targets.Count) target(s) checked ($($targets -join ', ')); nothing was created"
        $campaignWhatIfExit = if ($failed.Count) { 1 } else { 0 }
        Complete-DraftTiming $campaignWhatIfExit
        exit $campaignWhatIfExit
    }
    if ($trackingRef -or @($rows | Where-Object { $_.pq -ceq 'deferred' }).Count) {
        $syncRun = Invoke-Pq @('sync') -TimeoutSeconds 60
        if ($syncRun.timedOut -or $syncRun.code -ne 0) { Write-Host "pq: the sync after the campaign reported a problem: $($syncRun.text.Trim()); repair with pq sync" }
        $heldKeys = [string[]]@(Get-DraftQueueHeldKeys $registry)
        foreach ($r in $rows) {
            if ($r.pq -cne 'deferred') { continue }
            $targetRec = @($repos | Where-Object { [string]$_.key -ceq $r.key }) | Select-Object -First 1
            $r.pq = Get-DraftVerdict $targetRec $heldKeys
        }
    }
    # A plain file has no ledger, so no ticket can wait for it.
    $pairs = [string[]]@($rows | Where-Object { $_.pq -cne 'no-task-flow' } | ForEach-Object { "$($_.key):$($_.id)" })
    if ($parentRef) {
        foreach ($r in @($rows | Where-Object { $_.pq -ceq 'no-task-flow' })) { Write-Host "spec-draft: $($r.key):$($r.id) is a plain file with no ledger - not named as a blocker of $($parentRef.pair)" }
        if ($pairs.Count) {
            try { Write-Host "spec-draft: $(Add-DraftParentBlockers $parentRef.file $pairs $Slug) Blocker line(s) written into $($parentRef.pair) ($($parentRef.file)); its status is not changed" }
            catch { $failed.Add("parent $($parentRef.pair) ($($_.Exception.Message))") }
        }
    }
    foreach ($r in $rows) { Write-Host ("drafted {0}:{1} file={2} priority={3} pq={4}" -f $r.key, $r.id, $r.file, $r.pri, $r.pq) }
    if ($Slug -like 'hotfix-*') { Write-Host 'pq: a campaign is not pinned - pq pin <key>:<id> puts one ticket first' }
    if ($failed.Count) {
        $retry = if ($trackingRef) { "file the missing children separately and record them in $($trackingRef.pair)" }
            else { 'once fixed, rerun with -Projects naming only the keys that failed' }
        Write-Host "spec-draft: NOT done - $($failed -join '; '); $retry" -ForegroundColor Red
    }
    Write-Host ("campaign {0}: {1} drafted, {2} failed{3}" -f $Slug, $rows.Count, $failed.Count, $(if ($parentRef) { ", parent $($parentRef.pair)" } else { '' }))
    $campaignExit = if ($failed.Count) { 1 } else { 0 }
    Complete-DraftTiming $campaignExit
    exit $campaignExit
}

# ---- 2. the project ----

$rec = $null
$root = $null
if ($Project) {
    $rec = @($repos | Where-Object { [string]$_.key -ieq $Project }) | Select-Object -First 1
    if ($rec) { $root = [string]$rec.path }
    elseif (Test-SzaFileDoPath -Path $Project -PathType Container) { $root = (Resolve-SzaFileDoRealPath -Path $Project) }
    else { Stop-Draft 2 "unknown project '$Project' - neither a registered key nor a folder (registered: $keys)" }
}
else {
    $dir = (Get-Location).Path
    $ancestors = [Collections.Generic.List[string]]::new()
    $markerPaths = [Collections.Generic.List[string]]::new()
    while ($dir) {
        $ancestors.Add($dir)
        $markerPaths.Add((Join-Path $dir '.sza-profile.json'))
        $markerPaths.Add((Join-Path $dir '.sza-canon.json'))
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    if ($markerPaths.Count -gt 0) {
        $markerExists = @(Test-SzaFileDoPaths -Path $markerPaths.ToArray() -PathType Leaf)
        for ($i = 0; $i -lt $ancestors.Count; $i++) {
            if ($markerExists[2 * $i] -or $markerExists[2 * $i + 1]) { $root = $ancestors[$i]; break }
        }
    }
    if (-not $root) {
        # TASK-FLOW 0.104 section 79: a project of one registry row has no marker file.
        $here = (ConvertTo-PathKey (Get-Location).ProviderPath) + [IO.Path]::DirectorySeparatorChar
        $row = @($repos | Where-Object { [string](Get-Prop $_ 'prefix' '') -and $here.StartsWith((ConvertTo-PathKey ([string]$_.path)) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) }) | Select-Object -First 1
        if ($row) { $root = [string]$row.path }
    }
    if (-not $root) { Stop-Draft 2 "no project here - no .sza-profile.json or .sza-canon.json at or above $((Get-Location).Path). Pass -Project <key|path> (registered: $keys)" }
}
$profileFile = Join-Path $root '.sza-profile.json'
if (-not [IO.Directory]::Exists($root)) { Stop-Draft 2 "project folder '$root' does not exist" } # native-guard: hot-path spec-draft project folder check
if (-not $rec) {
    $rootKey = ConvertTo-PathKey $root
    $rec = @($repos | Where-Object { (ConvertTo-PathKey ([string]$_.path)) -ceq $rootKey }) | Select-Object -First 1
}

if ($ReleasePrep) {
    $role = [string](Get-Prop $rec 'role' '')
    $stamp = Join-Path $root '.sza-canon.json'
    if (-not $role -and (Test-SzaFileDoPath -Path $stamp -PathType Leaf)) {
        $role = [string](Get-Prop (ConvertFrom-Json -InputObject (Get-SzaFileDoText -Path $stamp)) 'role' '')
    }
    if ($role -cin @('portfolio', 'canon-home')) {
        Stop-Draft 2 "-ReleasePrep is refused: $(if ($rec) { $rec.key } else { Split-Path -Leaf $root }) has no releases (role $role)"
    }
}
$attachmentPaths = @()
if ($Attach) {
    if (-not (Test-SzaFunction Add-DraftOwnerText)) { . (Join-Path $harness 'spec_catalog/attachment-capture.ps1') }
    try { $attachmentPaths = @(Resolve-DraftAttachments $Attach) }
    catch { Stop-Draft 2 $_.Exception.Message }
}
# TASK-FLOW 0.104 section 79: a registry record with a `prefix` and no profile is a ticket project of one row.
$hasProfile = [IO.File]::Exists($profileFile) # native-guard: hot-path spec-draft profile check
$rowPrefix = if ($hasProfile) { '' } else { [string](Get-Prop $rec 'prefix' '') }
if (-not $hasProfile -and $rowPrefix -cnotmatch '^[A-Z][A-Z0-9]{5}$') {
    if ($null -eq (Get-Variable -Name PqRepoDefaults -Scope Script -ErrorAction Ignore)) { . (Join-Path $PSScriptRoot 'lib/ledger-watch.ps1') }
    # ---- 2b. no task flow at all: one plain ticket file, numbered the way the project already numbers ----
    # Refusing here sent the owner to a setup they had not asked for. The ticket is captured, but only as a file; no
    # profile, ledger or queue row is written, because a second numbering scheme inside a project that has its own
    # (Streams_Player's SP-NNNN) is worse than a ticket pq cannot pick up. The report says that pq cannot.
    $label = if ($rec) { [string]$rec.key } else { Split-Path -Leaf $root }
    $planRel = [string]$script:PqRepoDefaults.paths.specsDir
    $planDir = Join-Path $root $planRel

    if ($Complexity -match '[\r\n]') { Stop-Draft 2 "invalid -Complexity - the reason is one line; expected '<0-100|light|medium|hard> - <one-line reason>'" }
    if ($Complexity) {
        # A level word, or a grade 0-100 (one digit d becomes d*10+5) with an optional `pinned` (TASK-FLOW 0.32, S0139) - the same shape capture-draft.ps1 takes.
        $cx = [regex]::Match($Complexity, '^\s*(light|medium|hard|[0-9]{1,3}(?:\s+pinned)?)\s+-\s+(\S.*?)\s*$', 'IgnoreCase')
        if (-not $cx.Success) { Stop-Draft 2 "invalid -Complexity '$Complexity' - expected '<level> - <one-line reason>' with level 0-100 (optionally '<n> pinned'), light, medium or hard" }
        $level = $cx.Groups[1].Value.ToLowerInvariant() -replace '\s+', ' '
        if ($level -match '^(?<n>[0-9]{1,3})(?<pin>\s+pinned)?$') {
            $digits = $Matches['n']
            if ($digits.Length -eq 1) {
                $level = "$([int]$digits * 10 + 5)$($Matches['pin'])"
            } elseif ([int]$digits -gt 100) {
                Stop-Draft 2 "invalid -Complexity '$Complexity' - grade '$digits' is above 100; expected 0-100"
            }
        }
        $Complexity = '{0} - {1}' -f $level, $cx.Groups[2].Value
    }
    else { $Complexity = 'medium - not assessed at capture' }

    $ownTemplate = Join-Path $planDir 'TICKET_TEMPLATE.md'
    $templatePath = if (Test-SzaFileDoPath -Path $ownTemplate -PathType Leaf) { $ownTemplate } else { Join-Path $harness 'scaffold/templates/ticket-template.md' }
    $template = Get-SzaFileDoText -Path $templatePath -PreserveEol
    if (-not $template.Contains('{{TEXT}}')) { Stop-Draft 2 "the ticket template $templatePath has no {{TEXT}} token, so the owner's words would be lost" }

    # The numbering is read from the tickets already there: PLAN/ and its closed-work folders, files and folders alike
    # (a tactical-plan folder spends its id too). The most common <prefix><digits>_ wins; the next number is one past
    # its highest. Nothing numbered: S0001, the canon's own form.
    function Get-PlainState {
        $archiveName = Split-Path -Leaf ([string]$script:PqRepoDefaults.paths.specArchiveDir)
        $dirs = @()
        if (Test-SzaFileDoPath -Path $planDir -PathType Container) {
            $dirs += $planDir
            $dirs += @(Get-SzaFileDoChildDirectories -Path $planDir -IncludeHidden | Where-Object { [IO.Path]::GetFileName($_) -match ('^(done|' + [regex]::Escape($archiveName) + ')$') })
        }
        $existing = @(foreach ($d in $dirs) {
            foreach ($e in (Get-SzaFileDoChildItems -Path $d -IncludeHidden)) {
                $m = [regex]::Match($e.Name, '^(?<p>[A-Za-z]+-?)(?<n>\d{2,6})_')
                if ($m.Success) { [pscustomobject]@{ prefix = $m.Groups['p'].Value; digits = $m.Groups['n'].Value; item = $e } }
            }
        })
        $prefix = 'S'; $width = 4; $next = 1
        $how = "no numbered tickets in $planRel/ - numbering starts at ${prefix}0001, the canon's form"
        if ($existing.Count) {
            $top = @($existing | Group-Object -Property prefix -CaseSensitive | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name' })[0]
            $prefix = [string]$top.Name
            $width = [int](($top.Group | ForEach-Object { $_.digits.Length } | Measure-Object -Maximum).Maximum)
            $highest = [int](($top.Group | ForEach-Object { [int]$_.digits } | Measure-Object -Maximum).Maximum)
            $next = $highest + 1
            $how = "numbering '$prefix' + $width digits, read from $($top.Count) existing ticket name(s), one past $prefix$("$highest".PadLeft($width, '0'))"
        }
        $newId = $prefix + "$next".PadLeft($width, '0')
        return [pscustomobject]@{ existing = $existing; id = $newId; fileRel = "$planRel/${newId}_$Slug.md"; numbering = $how }
    }

    $state = Get-PlainState
    if ($DedupQuery) {
        $hits = [Collections.Generic.List[object]]::new()
        foreach ($t in @($state.existing | Where-Object { $_.item -is [IO.FileInfo] -and $_.item.Extension -ieq '.md' })) {
            $head = try { @(Get-SzaFileDoTextLines -Path $t.item.FullName -Head 60) } catch { @() }
            if (("$($t.item.BaseName)`n" + ($head -join "`n")).IndexOf($DedupQuery, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $statusLine = @($head | Where-Object { $_ -match '^\*\*Status:\*\*' }) | Select-Object -First 1
            $status = if ($statusLine) { ([string]$statusLine -replace '^\*\*Status:\*\*\s*', '').Trim() } else { '?' }
            $hits.Add([pscustomobject]@{ id = ($t.item.Name -split '_')[0]; name = $t.item.BaseName; status = $status; closed = ($status -match '^(Verified|Archived)\b') })
        }
        foreach ($h in $hits | Select-Object -First 5) { Write-Host ('dedup: {0}  {1,-12} {2}' -f $h.id, $h.status.Substring(0, [Math]::Min(40, $h.status.Length)), $h.name) }
        if ($hits.Count -eq 0) { Write-Host "dedup: no hit for '$DedupQuery'" }
        $closedHit = @($hits | Where-Object { $_.closed }) | Select-Object -First 1
        if ($closedHit -and -not $AllowClosedDuplicate) {
            Write-Host ("capture-draft: {0} is already {1} - the defect behind this symptom is dealt with. Pass -AllowClosedDuplicate if it is a genuine regression." -f $closedHit.id, $closedHit.status) -ForegroundColor Yellow
            Complete-DraftTiming 3
            exit 3
        }
    }
    if ($WhatIfPreference) {
        Write-Host "spec-draft: -WhatIf - a plain capture would write $($state.fileRel) ($($state.numbering)); nothing was created"
        Complete-DraftTiming 0
        exit 0
    }

    # Two captures at once must not be handed one number: the numbering and the write sit under a per-project lock.
    $lockHash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes((ConvertTo-PathKey $root)))).Replace('-', '').Substring(0, 16)
    $lock = [Threading.Mutex]::new($false, "Global\sza-spec-draft-$lockHash")
    if (-not $lock.WaitOne(30000)) { $lock.Dispose(); Stop-Draft 1 "another capture holds $root and did not finish in 30 seconds; nothing was created" }
    try {
        $state = Get-PlainState
        $id = $state.id
        $fileRel = $state.fileRel
        $fileFull = Join-Path $root $fileRel
        if (Test-SzaFileDoPath -Path $fileFull) { Stop-Draft 1 "the spec file already exists: $fileFull" }

        $today = Get-Date -Format 'yyyy-MM-dd'
        $body = $template.Replace('{{ID}}', $id).Replace('{{SLUG}}', $Slug).Replace('{{NAME}}', $Slug).Replace('{{DATE}}', $today).Replace('{{COMPLEXITY}}', $Complexity)
        # The template's own line ending; the attachment block below follows it. The owner's words go in after the
        # tokens, so a token inside them is never expanded.
        $eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
        if ($AwaitApproval) {
            if (-not (Test-SzaFunction Format-DraftApprovalSummary) -or $null -eq (Get-Variable -Name QuizEntryPattern -Scope Script -ErrorAction Ignore)) {
                . (Join-Path $harness 'spec_catalog/_quiz-questions.ps1')
            }
            $approvalSummaryText = Format-DraftApprovalSummary -Summary $ApprovalSummary -FallbackSlug $Slug
            $approvalNote = "APPROVE: $approvalSummaryText"
            $body = Set-DraftApprovalBody -Body $body -Summary $approvalSummaryText -Note $approvalNote -Today $today -Newline $eol
        }
        if (-not (Test-SzaFileDoPath -Path $planDir -PathType Container)) { New-SzaFileDoDirectory -Path $planDir -Permanent }
        try {
            if (-not (Test-SzaFunction Add-DraftOwnerText)) { . (Join-Path $harness 'spec_catalog/attachment-capture.ps1') }
            $attachmentBlock = Copy-DraftAttachments -Paths $attachmentPaths -SpecPath $fileFull -Newline $eol
            $body = Add-DraftOwnerText -Body $body -Value ((Get-SzaFileDoText -Path $textFull -PreserveEol) + $attachmentBlock)
            Set-SzaFileDoText -Path $fileFull -Content $body -Replace
            Add-DraftVerifyLine $fileFull $Verify
            if ($ReleasePrep) { Add-DraftStageLine $fileFull }
            if ($agentNames.Count -gt 0) { Add-DraftAgentLine $fileFull $agentNames }
        }
        catch { Stop-Draft 1 "could not complete $fileRel or its attachments: $($_.Exception.Message); inspect the ticket folder before retrying" }
    }
    finally { $lock.ReleaseMutex(); $lock.Dispose() }

    Write-Host "pq: NOT dispatched - $label has no task flow (no .sza-profile.json, so no ledger), pq never sees this ticket and it is a plain file for the project's own process. Setting the flow up (task-flow-init) is the owner's call"
    if ($Pin) { Write-Host "pq: pin refused - pq will not dispatch $label (no-task-flow)" }
    if ($Priority -ge 0) { Write-Host "spec-draft: -Priority $Priority is not recorded - there is no ledger to hold it" }
    Write-Host ("drafted {0}:{1} file={2} priority=- pq=no-task-flow" -f $label, $id, $fileRel)
    Complete-DraftTiming 0
    exit 0
}
if ($hasProfile) {
    $profileRaw = Get-SzaFileDoText -Path $profileFile
    Set-SzaFileDoStoredText -Path $profileFile -Text $profileRaw -HasBom $false
    $profile = ConvertFrom-Json -InputObject $profileRaw -DateKind String
} else {
    $profile = [pscustomobject]@{ grammar = [pscustomobject]@{ ticketIdPattern = '^' + $rowPrefix + '-\d{4}$' } }
}
$tPathsObj = Get-Prop $profile 'paths'
$journalRel = [string](Get-Prop $tPathsObj 'journal' '')
$grammar = Get-Prop $profile 'grammar'
$idPattern = [string](Get-Prop $grammar 'ticketIdPattern' '^S\d{4}$')
$specTemplate = [string](Get-Prop $grammar 'specFileTemplate' '')
if (-not $journalRel -or -not $specTemplate) {
    # Read canon defaults via _profile.ps1 (populates AppDomain cache for capture-draft.ps1) instead of loading lib/ledger-watch.ps1 (CANONR-1207).
    $savedRootForDef = $env:SZA_PROJECT_ROOT
    $env:SZA_PROJECT_ROOT = $root
    try {
        $defs = & {
            . (Join-Path $harness '_profile.ps1')
            @{
                journal      = [string](Get-SzaProfileValue 'paths.journal')
                specTemplate = [string](Get-SzaProfileValue 'grammar.specFileTemplate')
            }
        }
    } finally {
        if ($null -eq $savedRootForDef) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue -WhatIf:$false }
        else { $env:SZA_PROJECT_ROOT = $savedRootForDef }
    }
    if (-not $journalRel) { $journalRel = $defs.journal }
    if (-not $specTemplate) { $specTemplate = $defs.specTemplate }
}
# A project of one row gets its ledger files with this first write.
if ($hasProfile -and -not [IO.File]::Exists((Join-Path $root $journalRel))) { # native-guard: hot-path spec-draft journal check
    Stop-Draft 2 "$root has no ticket ledger at $journalRel - run the task-flow-init skill there first"
}

# ---- 3. the capture script ----
# TASK-FLOW section 71. Charged before anything is created; -Parent implies a split child.
$singleKind = if ($Parent -or $FollowUpKind -ceq 'split') { 'split' } else { 'finding' }
Test-DraftThrottle $root $singleKind 1 $(if ($rec) { [string]$rec.key } else { '' })
$own = Join-Path $root (Join-Path 'scripts' (Join-Path 'utils' 'capture-draft.ps1'))
$ownScript = [IO.File]::Exists($own) # native-guard: hot-path spec-draft own capture script check
$captureScript = if ($ownScript) { $own } else { Join-Path $harness 'spec_catalog/capture-draft.ps1' }
if ($AwaitApproval -and $ownScript) {
    $ownParams = (Get-Command -Name $captureScript -CommandType ExternalScript).Parameters
    if (-not $ownParams.ContainsKey('AwaitApproval')) {
        Write-Host "spec-draft: $own does not support -AwaitApproval; using shared capture-draft.ps1 so the ticket is parked atomically" -ForegroundColor Yellow
        $ownScript = $false
        $captureScript = Join-Path $harness 'spec_catalog/capture-draft.ps1'
    }
}
# A capture script without -Attach still gets the files: they are linked after its capture, below.
$attachAfter = $attachmentPaths.Count -gt 0 -and -not (Get-Command -Name $captureScript -CommandType ExternalScript).Parameters.ContainsKey('Attach')
if ($Priority -lt 0) { $Priority = if ($Slug -like 'hotfix-*') { 95 } elseif ($Slug -like 'bugfix-*') { 90 } else { 50 } }

$captureHash = @{
    Slug         = $Slug
    TextFile     = $textFull
    Priority     = $Priority
    FollowUpKind = $singleKind
}
if ($CriticalDefect -ne '') { $captureHash['CriticalDefect'] = $CriticalDefect }
if ($Complexity) { $captureHash['Complexity'] = $Complexity }
if ($DedupQuery) { $captureHash['DedupQuery'] = $DedupQuery }
if ($AllowClosedDuplicate) { $captureHash['AllowClosedDuplicate'] = $true }
if ($AwaitApproval) { $captureHash['AwaitApproval'] = $true }
if ($ApprovalSummary) { $captureHash['ApprovalSummary'] = $ApprovalSummary }
# Resolved paths: the child runs in the project folder, where a relative path would point somewhere else.
if ($attachmentPaths.Count -and -not $attachAfter) { $captureHash['Attach'] = ($attachmentPaths -join ';') }
if ($WhatIfPreference) { $captureHash['WhatIf'] = $true }
# A pin needs the new row in the queue file now.
if ($Pin) { $Sync = $true }
if ($Sync) { $captureHash['Sync'] = $true }

Add-SzaPhaseSince 'gates' $cmdTimer.sw
$savedProjectRoot = $env:SZA_PROJECT_ROOT
$env:SZA_PROJECT_ROOT = $root
Push-Location -LiteralPath $root
$savedThrottleGuard = $env:SZA_ROBOT_THROTTLE_GUARD
$env:SZA_ROBOT_THROTTLE_GUARD = '1'
try {
    if ($ownScript) {
        $capture = @('-NoProfile', '-File', $captureScript, '-Slug', $Slug, '-TextFile', $textFull, '-Priority', "$Priority")
        if ($Complexity) { $capture += @('-Complexity', $Complexity) }
        if ($DedupQuery) { $capture += @('-DedupQuery', $DedupQuery) }
        if ($AllowClosedDuplicate) { $capture += '-AllowClosedDuplicate' }
        if ($AwaitApproval) { $capture += '-AwaitApproval' }
        if ($ApprovalSummary) { $capture += @('-ApprovalSummary', $ApprovalSummary) }
        if ($attachmentPaths.Count -and -not $attachAfter) { $capture += @('-Attach', ($attachmentPaths -join ';')) }
        if ($WhatIfPreference) { $capture += '-WhatIf' }
        $ownRun = Invoke-OwnCapture $capture
        $out = $ownRun.out
        $captureCode = $ownRun.code
    }
    else {
        # Share the already-resolved/read text file with in-process capture-draft.ps1 (CANONR-1219).
        $SzaDraftContext = @{ TextPath = $textFull; Text = $ownerText }
        $out = & { Set-StrictMode -Off; $global:LASTEXITCODE = 0; & $captureScript @captureHash *>&1 }
        $captureCode = $LASTEXITCODE
    }
}
finally {
    Pop-Location
    if ($null -eq $savedThrottleGuard) { Remove-Item Env:SZA_ROBOT_THROTTLE_GUARD -ErrorAction SilentlyContinue -WhatIf:$false }
    else { $env:SZA_ROBOT_THROTTLE_GUARD = $savedThrottleGuard }
    if ($null -eq $savedProjectRoot) { Remove-Item Env:SZA_PROJECT_ROOT -ErrorAction SilentlyContinue -WhatIf:$false }
    else { $env:SZA_PROJECT_ROOT = $savedProjectRoot }
}
$lines = @($out | ForEach-Object { "$_".TrimEnd() } | Where-Object { $_ })
if ($captureCode -ne 0) {
    foreach ($l in $lines) { Write-Host $l }
    Complete-DraftTiming $captureCode
    exit $captureCode
}
if ($WhatIfPreference) {
    foreach ($l in $lines) { Write-Host $l }
    Write-Host "spec-draft: -WhatIf - $(if ($ownScript) { 'the project''s own' } else { 'the canon''s' }) capture ran its dedup report only; nothing was created"
    Complete-DraftTiming 0
    exit 0
}

$id = $null
for ($i = $lines.Count - 1; $i -ge 0; $i--) {
    $token = ($lines[$i] -split '\s+')[0]
    if ($token -match $idPattern) { $id = $token; break }
}
if (-not $id) { Stop-Draft 1 "the capture exited 0 but printed no ticket id matching $idPattern" }
$fileRel = $specTemplate -f $id, $Slug
$confirmedByCapture = (-not $ownScript) -and (@($lines | Where-Object { $_.Trim() -ceq "capture-draft: $fileRel" }).Count -gt 0)
$fileShown = if ($confirmedByCapture -or (Test-SzaFileDoPath -Path (Join-Path $root $fileRel) -PathType Leaf)) { $fileRel } else { '?' }
Add-DraftVerifyLine (Join-Path $root $fileRel) $Verify
if ($ReleasePrep) {
    try { Add-DraftStageLine (Join-Path $root $fileRel) }
    catch { Stop-Draft 1 "ticket ${id} ($fileRel) was captured without its release-prep header: $($_.Exception.Message); add '**Stage:** release-prep' by hand" }
}
if ($agentNames.Count -gt 0) {
    try { Add-DraftAgentLine (Join-Path $root $fileRel) $agentNames }
    catch { Stop-Draft 1 "ticket ${id} ($fileRel) was captured without its agent lane header: $($_.Exception.Message); add '$(Format-SzaAgentLine $agentNames)' by hand" }
}
# Keep warnings or dedup hits from the capture script, but drop its redundant file/complexity/bare-id echoes.
foreach ($l in $lines) {
    $t = $l.Trim()
    if ($t -ceq $id) { continue }
    if ($t -ceq "capture-draft: $fileRel") { continue }
    if ($t -cmatch '^Complexity:\s+') { continue }
    Write-Host $l
}
if ($attachAfter) {
    try { Add-DraftAttachmentLinks -Paths $attachmentPaths -SpecPath (Join-Path $root $fileRel) -RequestText (Get-SzaFileDoText -Path $textFull -PreserveEol) }
    catch { Stop-Draft 1 "ticket ${id} ($fileRel) was captured but its attachments were not linked: $($_.Exception.Message); copy the files into $([IO.Path]::GetFileNameWithoutExtension($fileRel))/attachments/ beside the spec and link them in section 0 by hand" }
}

if ($NoQueueReport) {
    # The campaign form syncs once for all its targets; this child only captures.
    $label = if ($rec) { [string]$rec.key } else { Split-Path -Leaf $root }
    if ($AwaitApproval) { Write-Host 'status: BlockQuestions (APPROVE) - pending owner approval (clear with /sq in assistant chat)' }
    Write-Host ("drafted {0}:{1} file={2} priority={3} pq=deferred" -f $label, $id, $fileShown, $Priority)
    Complete-DraftTiming 0
    exit 0
}

# Project-owned capture tools may not use the shared catalog writer. Reconcile their result too;
# the shared canon capture-draft.ps1 already ran fast in-process projection inside Exit-CatalogLock.
$projectionWatch = [Diagnostics.Stopwatch]::StartNew()
if ($rec -and ($ownScript -or $env:SZA_PQ_SCRIPT) -and -not (Add-DraftDeferredSync $root)) {
    if ($env:SZA_PQ_SCRIPT) {
        $syncRun = Invoke-Pq @('sync', '-Path', $root) -TimeoutSeconds 60
        if ($syncRun.timedOut) {
            Write-Host "pq: sync timed out after capture; repair with pq sync -Path `"$root`""
        }
        elseif ($syncRun.code -ne 0) {
            Write-Host "pq: sync failed after capture: $($syncRun.text.Trim()); repair with pq sync -Path `"$root`""
        }
    }
    else {
        try {
            if (-not (Test-SzaFunction Sync-PqRegisteredQueues) -or $null -eq (Get-Variable -Name PqQueueRowPattern -Scope Script -ErrorAction Ignore)) {
                . (Join-Path $PSScriptRoot 'lib/queue-file.ps1')
            }
            $qpSync = Get-PqQueuePath $registry
            if (Test-SzaFileDoPath -Path $qpSync -PathType Leaf -DotNet) {
                $syncRes = Sync-PqRegisteredQueues -Path $qpSync -Registry $registry -Key ([string]$rec.key) -Fast
                if (-not $syncRes.ok) {
                    Write-Host "pq: sync failed after capture: $($syncRes.message); repair with pq sync -Path `"$root`""
                }
            }
        } catch {
            Write-Host "pq: sync failed after capture: $($_.Exception.Message); repair with pq sync -Path `"$root`""
        }
    }
}

Add-SzaPhaseSince 'projection' $projectionWatch

# ---- 4. whether pq works this project (registry and queue file only) ----
$label = if ($rec) { [string]$rec.key } else { Split-Path -Leaf $root }
$verdict = 'unregistered'
$notes = [Collections.Generic.List[string]]::new()

if (-not $rec) {
    $notes.Add("pq: NOT registered - $root is not in the portfolio registry, so pq never looks at it. Registering is the owner's call (it picks the permission mode): pwsh -NoProfile -File `"$pq`" register -Path `"$root`" -Enable -PermissionMode <mode>")
}
else {
    $heldForVerdict = if ((Get-Prop $rec 'enabled' $false) -eq $true -and (Get-Prop $rec 'hold' $false) -ne $true) {
        [string[]]@(Get-DraftQueueHeldKeys $registry)
    } else { [string[]]@() }
    $verdict = Get-DraftVerdict $rec $heldForVerdict
    switch ($verdict) {
        'held-by-queue' { $notes.Add("pq: NOT dispatched - $label sits under 'hold' in PORTFOLIO_QUEUE.md. The ticket waits; lifting the hold is the owner's call (pq release $label)") }
        'held'          { $notes.Add("pq: NOT dispatched - $label is on hold in the registry (pq release $label clears it). The ticket waits; that is the owner's call") }
        'disabled'      { $notes.Add("pq: NOT dispatched - $label is registered but not enabled (enabled=false in repos.json). Enabling is the owner's call") }
    }

    $mode = [string](Get-Prop $rec 'permissionMode' ([string](Get-Prop $registry 'permissionMode' '')))
    if (-not $mode) { $notes.Add("pq: warning - $label has no permissionMode (on its record or at the top of repos.json); pq start refuses unattended work there until one is set") }

    if ($Pin) {
        if ($verdict -ceq 'dispatchable') {
            $pinRun = Invoke-Pq @('pin', "${label}:${id}") -TimeoutSeconds 60
            if ($pinRun.code -eq 0) { $notes.Add("pq: pinned - ${label}:${id} is first in the first numbered package of PORTFOLIO_QUEUE.md") }
            else { $notes.Add("pq: pin failed (exit $($pinRun.code)): $($pinRun.text.Trim())") }
        }
        else { $notes.Add("pq: pin refused - pq will not dispatch $label ($verdict); a pin would not be worked, and lifting that is the owner's call") }
    }
    elseif ($Slug -like 'hotfix-*' -and $verdict -ceq 'dispatchable') {
        $notes.Add("pq: -NoPin left it in place - pq pin ${label}:${id} puts this hotfix first")
    }
}

if ($AwaitApproval) { Write-Host 'status: BlockQuestions (APPROVE) - pending owner approval (clear with /sq in assistant chat)' }
foreach ($n in $notes) { Write-Host $n }
Write-Host ("drafted {0}:{1} file={2} priority={3} pq={4}" -f $label, $id, $fileShown, $Priority, $verdict)
Complete-DraftTiming 0
exit 0
