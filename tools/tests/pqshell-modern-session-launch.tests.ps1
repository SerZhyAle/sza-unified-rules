#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1581, CANONR-1582: starting a manual session on a ticket or a project in PQShell.Modern - presets, command line, preflight,
    robot hold, launch model and runner. Compiles gui/modern/Sessions only; opens no window and runs no agent.
.DESCRIPTION
    Cases:
      1. built-in presets: the command line of each one for each agent
      2. robot pass: pq start for a ticket and for a project, no prompt, ignored model named
      3. quoting: the deck command run once with a stand-in agent gives back the same arguments and exit code
      4. credentials refused in the prompt, in options, in a preset and in environment names
      5. limits: cmd shims, command length, leading dash, option values
      6. finding an agent program: folder order and extension order
      7. preset file: classic shape read and kept, unreadable or newer file never overwritten
      8. preflight, blocking: folder, ticket, agent program, PowerShell 7
      9. preflight, leases: same ticket, robot pass, stale, neighbour in project scope
     10. preflight, other work: worker, open tab, lock, hold marker, transcript
     11. preflight, provider hold with a fallback, one-way intent, ready
     12. hold marker: format, release, opt-out, dead sweep, shutdown
     13. hold marker as lib/occupancy.ps1 of the robots reads it
     14. launch model: report revision, consents, own instructions, plan
     15. runner: deck first, external window on refusal, hold given back at the end, hold failure
     16. wiring: one launcher for every ticket view, Kit controls only, the stand-in text is gone
     17. project commands: ids, target, disabled reasons, one list for Projects and the Dashboard
     18. start without a window: Claude in the project folder, other work named, a blocking finding stops it
    Touches a scratch folder under the temp folder, and one hidden pwsh process in case 3.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modern = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-session-launch-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = [Text.UTF8Encoding]::new($false)
$script:failures = 0
$script:run = 0

function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Same($Actual, $Expected, [string]$What) {
    if ([string]$Actual -cne [string]$Expected) { throw "$What`n    expected: $Expected`n    actual:   $Actual" }
}
function Assert-Throws([scriptblock]$Body, [string]$Like) {
    $message = $null
    try { $null = & $Body } catch {
        $ex = $_.Exception
        while ($ex.InnerException) { $ex = $ex.InnerException }
        $message = $ex.Message
    }
    if ($null -eq $message) { throw "No refusal, expected: $Like" }
    if ($message -notlike $Like) { throw "Wrong refusal, expected: $Like, got: $message" }
    return $message
}
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; Write-Host "PASS  $Name" }
    catch { $script:failures++; Write-Host "FAIL  $Name`n      $($_.Exception.Message)" -ForegroundColor Red }
}
function Write-File([string]$Path, [string]$Text) {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
function New-Folder([string]$Name) { return [IO.Directory]::CreateDirectory((Join-Path $scratch $Name)).FullName }

try {
    $null = [IO.Directory]::CreateDirectory($scratch)
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomic = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot
    $sources = [IO.Directory]::GetFiles((Join-Path $modern 'Sessions'), '*.cs')
    Add-Type -Path $sources -ReferencedAssemblies (@([IO.Directory]::GetFiles("$PSHOME/ref", '*.dll')) + $atomic.AssemblyPath) `
        -CompilerOptions '/nullable:enable', '/warnaserror:CS0108,CS0162,CS0164,CS0168,CS0219,CS0414,CS0649,CS1998'

    $ns = 'PQShell.Modern.Sessions'
    $Builder = [type]"$ns.SessionCommandBuilder"
    $StoreType = [type]"$ns.SessionPresetStore"
    $Preflight = [type]"$ns.SessionPreflight"
    $HoldType = [type]"$ns.SessionRobotHold"

    $repo = New-Folder 'repo'
    $portfolio = New-Folder 'portfolio'
    $profileDir = New-Folder 'profile'
    $now = [DateTimeOffset]::UtcNow
    $me = Get-Process -Id $PID
    $deadPid = 2147483000

    function New-Preset([string]$Id) {
        foreach ($s in 'Ticket', 'Project') {
            foreach ($p in $StoreType::BuiltInPresets($s)) { if ($p.Id -ceq $Id) { return $p } }
        }
        throw "No built-in preset $Id"
    }
    function New-Request([string]$Agent = 'Claude', [string]$Preset = 'ticket-lifecycle', [hashtable]$Set = @{}) {
        $r = New-Object "$ns.SessionLaunchRequest"
        $r.Runtime = $Agent
        $r.Preset = New-Preset $Preset
        $r.Scope = $r.Preset.Scope
        $r.RepoKey = 'demo'
        $r.RepoPath = $repo
        if ($r.Scope -eq 'Ticket') { $r.TicketId = 'S0001' }
        $r.PqScriptPath = 'C:\pq dir\pq.ps1'
        foreach ($k in $Set.Keys) { $r.$k = $Set[$k] }
        return $r
    }
    function Build($Request, [string]$Program = 'agent') { return $Builder::Build($Request, $Program, 'pwsh') }
    function New-Inputs([hashtable]$Set = @{}) {
        $i = New-Object "$ns.SessionPreflightInputs"
        $i.PortfolioRoot = $portfolio
        $i.UserProfile = $profileDir
        $i.NowUtc = $now
        $i.FindProgram = [Func[string, string]] { param($name) "C:\bin\$name.exe" }
        foreach ($k in $Set.Keys) { $i.$k = $Set[$k] }
        return $i
    }
    function New-Item2([string]$Type, [hashtable]$Set) {
        $o = New-Object "$ns.$Type"
        foreach ($k in $Set.Keys) { $o.$k = $Set[$k] }
        return $o
    }
    function Get-Finding($Report, [string]$Kind) { return , @($Report.Findings | Where-Object { $_.Kind -eq $Kind }) }
    function Get-Millis([double]$MinutesAgo) { return $now.AddMinutes(-$MinutesAgo).ToUnixTimeMilliseconds() }

    Run-Case '1. built-in presets: the command line of each one for each agent' {
        $full = [ordered]@{
            'ticket-lifecycle'      = 'Work ticket S0001 in demo through the full lifecycle to audit.'
            'ticket-quiz'           = 'Run an interactive quiz to clear open questions on ticket S0001 in demo.'
            'ticket-spec-plan'      = 'Refine the specification and tactical plan for ticket S0001 in demo. Do not implement code changes yet.'
            'ticket-audit'          = 'Perform a static adversarial audit of ticket S0001 in demo against its acceptance criteria. Do not edit source code unless asked.'
            'ticket-scen'           = 'Run the live UX scenario for ticket S0001 in demo and inspect each screen from a novice user perspective.'
            'ticket-custom'         = 'Ticket S0001 (demo): look here'
            'project-chat'          = ''
            'project-questions'     = 'Review and clear open questions waiting for the owner in project demo.'
            'project-release-walk'  = 'Run the release preparation walk for project demo: preflight checks, notes, and packaging readiness.'
            'project-contract-sync' = 'Sync shared contracts, pointers, and compatibility records for project demo.'
            'project-helper'        = "Act as a focused helper session in project demo ($repo)."
        }
        $slash = @{
            'ticket-lifecycle' = '/sza:spec-all S0001'; 'ticket-quiz' = '/sza:spec-quiz S0001'; 'ticket-scen' = '/sza:scen S0001'
            'project-questions' = '/sza:spec-quiz'; 'project-release-walk' = '/sza:release'; 'project-contract-sync' = '/sza:contract-sync'
        }
        $all = @($StoreType::BuiltInPresets('Ticket')) + @($StoreType::BuiltInPresets('Project')) | ForEach-Object Id | Where-Object { $_ -cne 'project-worker' }
        Assert-Same ($all -join ',') (@($full.Keys) -join ',') 'Presets under test'
        foreach ($id in $full.Keys) {
            $set = @{}
            if ($id -ceq 'ticket-custom') { $set.CustomPrompt = 'look here' }
            foreach ($agent in 'Claude', 'Codex', 'Gemini', 'Antigravity') {
                $prompt = $agent -ceq 'Claude' -and $slash.Contains($id) ? $slash[$id] : $full[$id]
                $flag = $agent -in 'Gemini', 'Antigravity' ? "'--prompt-interactive' " : ''
                $name = @{ Claude = 'claude'; Codex = 'codex'; Gemini = 'gemini'; Antigravity = 'agy' }[$agent]
                $expected = $prompt ? "$name $flag'$prompt'" : $name
                $line = Build (New-Request $agent $id $set)
                Assert-Same $line.DisplayText $expected "$id for $agent"
                Assert-That ($line.DeckCommandLine.StartsWith('pwsh -NoLogo -NoProfile -EncodedCommand ')) "$id for ${agent}: deck command must run through PowerShell"
            }
        }
        $options = @{ Model = 'm1'; Effort = 'high' }
        Assert-Same (Build (New-Request 'Claude' 'ticket-quiz' ($options + @{ RuntimeSessionId = 'abc' }))).DisplayText "claude '--model' 'm1' '--effort' 'high' '--session-id' 'abc' '/sza:spec-quiz S0001'" 'Claude options'
        Assert-That ((Build (New-Request 'Codex' 'ticket-quiz' $options)).DisplayText.StartsWith("codex '--model' 'm1' '--config' 'model_reasoning_effort=`"high`"' '")) 'Codex options'
        Assert-That ((Build (New-Request 'Antigravity' 'ticket-quiz' $options)).DisplayText.StartsWith("agy '--model' 'm1' '--effort' 'high' '--prompt-interactive' '")) 'Antigravity options'
        $gemini = Build (New-Request 'Gemini' 'ticket-quiz' $options)
        Assert-That ($gemini.DisplayText.StartsWith("gemini '--model' 'm1' '--prompt-interactive' '") -and $gemini.Effort -ceq '') 'Gemini takes no effort'
        Assert-That ($gemini.Warnings.Count -eq 1 -and $gemini.Warnings[0] -like "*ignoring effort override 'high'*") 'The ignored effort must be named'
        Assert-Same (Build (New-Request 'Claude' 'ticket-quiz' @{ CustomPrompt = 'keep {ticketId} as typed' })).Prompt "/sza:spec-quiz S0001`n`nkeep {ticketId} as typed" 'Own instructions follow the preset'
    }

    Run-Case '2. robot pass: pq start for a ticket and for a project, no prompt, ignored model named' {
        $line = Build (New-Request 'RobotPass' 'ticket-lifecycle' @{ Model = 'm1' })
        Assert-Same $line.DeckCommandLine 'pwsh -NoProfile -File "C:\pq dir\pq.ps1" start -Ticket demo:S0001' 'Ticket pass'
        Assert-That ($line.Prompt -ceq '' -and $line.Warnings[0] -like '*your choice is ignored*') 'A robot pass takes no prompt and names the ignored model'
        Assert-Same (Build (New-Request 'RobotPass' 'project-worker')).DeckCommandLine 'pwsh -NoProfile -File "C:\pq dir\pq.ps1" start -Repo demo' 'Project worker'
        $null = Assert-Throws { Build (New-Request 'RobotPass' 'project-worker' @{ PqScriptPath = '' }) } 'The pq script was not found*'
    }

    Run-Case '3. quoting: the deck command run once with a stand-in agent gives back the same arguments and exit code' {
        $agentDir = New-Folder "agent's dir"
        $agent = Join-Path $agentDir 'agent.ps1'
        $dump = Join-Path $agentDir 'args.json'
        Write-File $agent '[IO.File]::WriteAllText((Join-Path $PSScriptRoot "args.json"), (ConvertTo-Json -Compress -InputObject @($args))); exit 7'
        $custom = "it's `"quoted`" `$env:PATH `$(1+1) %TEMP% & | < > ^ ! C:\dir\`nsecond line; 'x' " + [char]0x0451
        $line = $Builder::Build((New-Request 'Claude' 'ticket-custom' @{ CustomPrompt = $custom; Model = 'm1' }), $agent, (Join-Path $PSHOME 'pwsh.exe'))
        $at = $line.DeckCommandLine.IndexOf(' -NoLogo ')
        $psi = [Diagnostics.ProcessStartInfo]::new($line.DeckCommandLine.Substring(0, $at).Trim('"'), $line.DeckCommandLine.Substring($at + 1))
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $process = [Diagnostics.Process]::Start($psi)
        if (-not $process.WaitForExit(20000)) { $process.Kill($true); throw 'The deck command did not end' }
        Assert-Same $process.ExitCode 7 'Exit code of the agent'
        $got = @([IO.File]::ReadAllText($dump) | ConvertFrom-Json)
        Assert-Same ($got -join '|') ("--model|m1|Ticket S0001 (demo): " + $custom) 'Arguments'
        Assert-Same $Builder::QuoteWindowsArgument('C:\a b\') '"C:\a b\\"' 'Trailing backslash'
        Assert-Same $Builder::QuoteWindowsArgument('a\"b') '"a\\\"b"' 'Backslash before a quote'
        Assert-Same $Builder::QuoteWindowsArgument('') '""' 'Empty argument'
    }

    Run-Case '4. credentials refused in the prompt, in options, in a preset and in environment names' {
        $message = Assert-Throws { Build (New-Request 'Claude' 'ticket-custom' @{ CustomPrompt = 'run --api-key=abc123' }) } 'Credential flags are not allowed in the prompt.'
        Assert-That ($message -notlike '*abc123*') 'The value must not be repeated'
        foreach ($flag in '--token x', '--password=x', '-secret x', '--auth-token x', '--client_secret x') {
            $null = Assert-Throws { Build (New-Request 'Codex' 'ticket-custom' @{ CustomPrompt = $flag }) } 'Credential flags are not allowed*'
        }
        $null = Assert-Throws { Build (New-Request 'Claude' 'ticket-quiz' @{ Model = '--api-key=abc' }) } 'Credential flags are not allowed in model.'
        $guard = [type]"$ns.SessionCredentialGuard"
        $message = Assert-Throws { $guard::AssertArguments([string[]]@('--model', '--api-key=abc123')) } "*credential flag in argument '--api-key'."
        foreach ($name in 'ANTHROPIC_API_KEY', 'openai_api_key', 'GH_TOKEN', 'MY_ACCESS_TOKEN', 'DB_PASSWORD', 'APP_SECRET') {
            $environment = [Collections.Generic.Dictionary[string, string]]::new()
            $environment[$name] = 'abc123'
            $message = Assert-Throws { Build (New-Request 'Claude' 'ticket-quiz' @{ Environment = $environment }) } "*credential environment variable '$name'."
            Assert-That ($message -notlike '*abc123*') 'The value must not be repeated'
        }
        foreach ($name in 'SZA_TICKET_TARGET', 'TOKEN_BUDGET', 'PATH') { Assert-That (-not $guard::IsForbiddenName($name)) "$name is no credential" }
        $line = Build (New-Request 'Claude' 'ticket-custom' @{ CustomPrompt = 'explain the token budget and the password screen' })
        Assert-That ($line.Prompt -like '*token budget*') 'Plain words are no credentials'
        $store = $StoreType::new((New-Folder 'cred-presets'))
        $null = Assert-Throws { $store.SaveCustomPreset((New-Item2 'SessionPreset' @{ Name = 'x'; PromptTemplate = 'use --token abc' })) } 'Credential flags are not allowed in preset prompt.'
        Assert-That (-not [IO.File]::Exists($store.StorePath)) 'A refused preset writes nothing'
    }

    Run-Case '5. limits: cmd shims, command length, leading dash, option values' {
        $custom = New-Request 'Codex' 'ticket-custom' @{ CustomPrompt = 'a & b' }
        $null = Assert-Throws { Build $custom 'C:\npm\codex.cmd' } "'codex.cmd' runs through cmd*"
        Assert-That ($null -ne (Build $custom 'C:\npm\codex.ps1')) 'A .ps1 shim carries every prompt'
        Assert-That ($null -ne (Build (New-Request 'Codex' 'ticket-quiz') 'C:\npm\codex.cmd')) 'A plain prompt passes through cmd'
        $null = Assert-Throws { Build (New-Request 'Codex' 'ticket-custom' @{ CustomPrompt = ('x' * 20000) }) } 'The prompt is too long*'
        Assert-That ($null -ne (Build (New-Request 'Codex' 'ticket-custom' @{ CustomPrompt = ('x' * $Builder::MaxCustomPromptLength) }))) 'The longest allowed instructions must fit'
        Assert-Same (Build (New-Request 'Codex' 'project-chat' @{ CustomPrompt = '-v is odd' })).Prompt ' -v is odd' 'A leading dash is no option'
        $null = Assert-Throws { Build (New-Request 'Codex' 'ticket-quiz' @{ Model = 'a b' }) } 'Model must not contain whitespace.'
        $null = Assert-Throws { Build (New-Request 'Codex' 'ticket-quiz' @{ Model = '-x' }) } "Model must not start with '-'."
        $null = Assert-Throws { Build (New-Request 'Codex' 'ticket-quiz' @{ Effort = 'a"b' }) } 'Effort must not contain quotes.'
    }

    Run-Case '6. finding an agent program: folder order and extension order' {
        $probe = [type]"$ns.SessionCliProbe"
        $a = New-Folder 'bin-a'; $b = New-Folder 'bin-b'
        foreach ($f in 'tool.cmd', 'tool.ps1') { Write-File (Join-Path $a $f) '' }
        Write-File (Join-Path $b 'tool.exe') ''
        Assert-Same $probe::Find('tool', [string[]]@('', 'relative', "`"$a`"", $b)) (Join-Path $a 'tool.ps1') 'First folder wins, .ps1 before .cmd'
        Assert-Same $probe::Find('tool', [string[]]@($b, $a)) (Join-Path $b 'tool.exe') 'Other order'
        Assert-That (-not $probe::Find('absent', [string[]]@($a, $b))) 'An absent program is not found'
    }

    Run-Case '7. preset file: classic shape read and kept, unreadable or newer file never overwritten' {
        $root = New-Folder 'presets'
        $store = $StoreType::new($root)
        Write-File $store.StorePath @'
{"SchemaVersion":1,
 "GlobalPresets":[{"Id":"custom-global-mine","Name":"Mine","Description":"d","Scope":"Ticket","Safety":"Routine","IsBuiltIn":false,"ProjectKey":"","PromptTemplate":"Do {ticketId}","SlashCommand":"","DefaultRuntime":"Codex","DefaultModel":"m9","DefaultEffort":"","RequiresCustomPrompt":false,"UpdatedAtUtc":""},
  {"Id":"ticket-quiz","Name":"Stolen name","Scope":"Ticket"}],
 "ProjectPresets":{"demo":[{"Id":"custom-demo-own","Name":"Own","Scope":"Ticket","PromptTemplate":"p"}],"other":[{"Id":"custom-other-x","Name":"X","Scope":"Ticket","PromptTemplate":"p"}]}}
'@
        $ids = @($store.GetPresets('Ticket', 'DEMO') | ForEach-Object Id)
        Assert-Same ($ids[-2..-1] -join ',') 'custom-global-mine,custom-demo-own' 'Own presets follow the built-in ones'
        Assert-Same $ids.Count 8 'Six built-in and two own'
        $mine = $store.GetPresets('Ticket', 'demo') | Where-Object Id -CEQ 'custom-global-mine'
        Assert-That ($mine.DefaultRuntime -eq 'Codex' -and $mine.DefaultModel -ceq 'm9') 'Classic fields'

        $saved = $store.SaveCustomPreset((New-Item2 'SessionPreset' @{ Name = ' New one '; ProjectKey = 'demo'; PromptTemplate = 'p'; DefaultRuntime = 'Antigravity' }))
        Assert-Same $saved.Id 'custom-demo-new-one' 'Id of a project preset'
        $json = [IO.File]::ReadAllText($store.StorePath) | ConvertFrom-Json
        Assert-Same (@($json.PSObject.Properties.Name) -join ',') 'SchemaVersion,GlobalPresets,ProjectPresets' 'File shape'
        Assert-Same (@($json.ProjectPresets.demo[1].PSObject.Properties.Name) -join ',') 'Id,Name,Description,Scope,Safety,IsBuiltIn,ProjectKey,PromptTemplate,SlashCommand,DefaultRuntime,DefaultModel,DefaultEffort,RequiresCustomPrompt,UpdatedAtUtc' 'Preset shape'
        Assert-Same $json.ProjectPresets.demo[1].DefaultRuntime 'Antigravity' 'Names, not numbers'
        Assert-Same $json.ProjectPresets.other[0].Id 'custom-other-x' 'Another project keeps its presets'
        $russian = [string]::new([char[]](0x041C, 0x043E, 0x0439))
        Assert-That ($store.SaveCustomPreset((New-Item2 'SessionPreset' @{ Name = $russian })).Id -cmatch '^custom-global-preset-[0-9a-f]{8}$') 'A name without Latin letters gets its own id'
        Assert-That ($store.DeleteCustomPreset('custom-demo-new-one', 'demo') -and -not $store.DeleteCustomPreset('custom-demo-new-one', 'demo')) 'Delete once'
        $null = Assert-Throws { $store.DeleteCustomPreset('ticket-quiz', '') } 'Cannot delete built-in preset*'

        foreach ($bad in '{"GlobalPresets":[{"Id":', '{"SchemaVersion":99,"GlobalPresets":[]}') {
            Write-File $store.StorePath $bad
            Assert-Same @($store.GetPresets('Ticket', 'demo')).Count 6 'The built-in presets stay'
            $null = Assert-Throws { $store.SaveCustomPreset((New-Item2 'SessionPreset' @{ Name = 'x' })) } 'The preset file cannot be read, so nothing was changed*'
            $null = Assert-Throws { $store.DeleteCustomPreset('custom-x', '') } 'The preset file cannot be read, so nothing was changed*'
            Assert-Same ([IO.File]::ReadAllText($store.StorePath)) $bad 'The file is untouched'
        }
    }

    Run-Case '8. preflight, blocking: folder, ticket, agent program, PowerShell 7' {
        $r = $Preflight::Evaluate((New-Request -Set @{ RepoPath = (Join-Path $scratch 'absent') }), (New-Inputs))
        Assert-That ($r.HasBlocking -and $r.BlockReason($true, $true) -like 'Repository is missing. The folder of ''demo'' was not found*') 'Missing folder'
        $r = $Preflight::Evaluate((New-Request -Set @{ TicketId = ' ' }), (New-Inputs))
        Assert-That ($r.BlockReason($true, $true) -like 'Ticket id is missing.*') 'Missing ticket'
        $r = $Preflight::Evaluate((New-Request), (New-Inputs @{ FindProgram = [Func[string, string]] { param($n) $n -ceq 'claude' ? $null : "C:\bin\$n.exe" } }))
        Assert-Same $r.BlockReason($true, $true) "Claude CLI unavailable. Executable 'claude' was not found on PATH." 'Missing agent'
        Assert-Same $r.SuggestedRuntime 'Codex' 'Another agent is offered'
        $r = $Preflight::Evaluate((New-Request), (New-Inputs @{ FindProgram = [Func[string, string]] { param($n) $n -ceq 'pwsh' ? $null : "C:\bin\$n.exe" } }))
        Assert-That ($r.BlockReason($true, $true) -like 'PowerShell 7 unavailable.*') 'Missing PowerShell 7'
    }

    $leases = Join-Path $repo 'temp\SPEC-TICKET.LEASES'
    Run-Case '9. preflight, leases: same ticket, robot pass, stale, neighbour in project scope' {
        $file = Join-Path $leases 'S0001.json'
        Write-File $file (@{ id = 'S0001'; sessionId = 'sess-9'; host = 'PC1'; reason = 'spec-all'; claimedAt = (Get-Millis 30); lastSeenAt = (Get-Millis 5) } | ConvertTo-Json)
        $r = $Preflight::Evaluate((New-Request), (New-Inputs))
        $f = Get-Finding $r 'TicketLease'
        Assert-That ($f.Count -eq 1 -and $f[0].Title -ceq 'Ticket S0001 is leased' -and $f[0].Detail -ceq "Held by session 'sess-9' on PC1 (spec-all), last seen 5 min ago.") "Lease finding: $($f.Detail)"
        Assert-That (-not $r.AllowsParallel -and $r.BlockReason($true, $true) -like "Ticket S0001 is leased. Held by session 'sess-9'*") 'The ticket of another session cannot be started in parallel'

        $r = $Preflight::Evaluate((New-Request -Set @{ TicketId = 'S0002' }), (New-Inputs))
        Assert-That ($r.Findings.Count -eq 0) 'A lease on another ticket does not concern this one'
        $r = $Preflight::Evaluate((New-Request 'Claude' 'project-chat'), (New-Inputs))
        Assert-That ((Get-Finding $r 'TicketLease')[0].Title -ceq 'Active lease on S0001' -and $r.AllowsParallel) 'A project session names every lease and may go beside it'

        Write-File $file (@{ id = 'S0001'; sessionId = 'p1'; reason = 'run-spec-queue pq2'; lastSeenAt = (Get-Millis 1) } | ConvertTo-Json)
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs))) 'TicketLease')[0].Detail -like "Held by robot pass 'p1'*") 'A robot pass is named as one'
        Write-File $file (@{ id = 'S0001'; sessionId = 'old'; lastSeenAt = (Get-Millis 500) } | ConvertTo-Json)
        Assert-That ($Preflight::Evaluate((New-Request), (New-Inputs)).Findings.Count -eq 0) 'A stale lease holds nothing'
        [IO.File]::Delete($file)

        Write-File (Join-Path $repo '.sza-profile.json') '{"paths":{"leasesDir":"work/leases"}}'
        Write-File (Join-Path $repo 'work\leases\S0001.json') (@{ id = 'S0001'; sessionId = 'q'; lastSeenAt = (Get-Millis 1) } | ConvertTo-Json)
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs))) 'TicketLease').Count -eq 1) 'The profile of the project names the folder'
        [IO.File]::Delete((Join-Path $repo '.sza-profile.json'))
    }

    Run-Case '10. preflight, other work: worker, open tab, lock, hold marker, transcript' {
        $worker = New-Item2 'SessionWorkerState' @{ Slot = 2; ProcessId = 77; RepoKey = 'demo'; TicketId = 'S0005'; Agent = 'codex' }
        $inputs = New-Inputs @{ Workers = [object[]]@($worker) -as "$ns.SessionWorkerState[]" }
        $r = $Preflight::Evaluate((New-Request), $inputs)
        Assert-Same (Get-Finding $r 'Worker')[0].Detail 'Slot 2 (codex, pid 77) is running demo:S0005.' 'Worker'
        Assert-That ($r.AllowsParallel -and $r.BlockReason($false, $false) -like "*Turn on 'Proceed in parallel'*" -and $r.BlockReason($true, $false) -ceq '') 'A worker on another ticket needs consent'
        Assert-That (-not $Preflight::Evaluate((New-Request -Set @{ TicketId = 's0005' }), $inputs).AllowsParallel) 'A worker on this ticket blocks'
        Assert-That (-not $Preflight::Evaluate((New-Request 'RobotPass' 'project-worker'), $inputs).AllowsParallel) 'No second worker in one project'

        $tab = New-Item2 'SessionActiveState' @{ SessionId = 'tab1'; RepoKey = 'demo'; TicketId = 'S0001'; Title = 'Codex - demo:S0001'; RuntimeSessionId = 'tx-own' }
        $withTab = @{ ActiveSessions = [object[]]@($tab) -as "$ns.SessionActiveState[]" }
        $r = $Preflight::Evaluate((New-Request), (New-Inputs $withTab))
        Assert-That ((Get-Finding $r 'ActiveSession')[0].Title -ceq 'Active session already open on S0001' -and -not $r.AllowsParallel) 'An open tab on the ticket blocks'

        $lock = Join-Path $repo 'temp\BUILD.LOCK'
        Write-File $lock (@{ acquiredAt = (Get-Millis 60); pid = $PID; reason = 'build' } | ConvertTo-Json)
        $r = $Preflight::Evaluate((New-Request), (New-Inputs))
        Assert-That ((Get-Finding $r 'LocalOccupancy')[0].Title -ceq 'Repository lock held (BUILD.LOCK)' -and $r.AllowsParallel) 'A lock of a live process is named'
        Write-File $lock (@{ acquiredAt = (Get-Millis 60); pid = $deadPid } | ConvertTo-Json)
        Assert-That ($Preflight::Evaluate((New-Request), (New-Inputs)).Findings.Count -eq 0) 'An old lock of a dead process is not'
        [IO.File]::Delete($lock)

        $marker = Join-Path $portfolio 'run\session-hold-demo-tab1.json'
        Write-File $marker (@{ repo = 'demo'; sessionId = 'tab1'; pid = $PID; procStart = $me.StartTime.Ticks } | ConvertTo-Json)
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs))) 'LocalOccupancy')[0].Title -ceq 'Session hold active for demo') 'A live hold is named'
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs $withTab))) 'LocalOccupancy').Count -eq 0) 'The hold of an open tab is not named twice'
        Write-File $marker (@{ repo = 'demo'; sessionId = 'tab1'; pid = $deadPid; procStart = 1 } | ConvertTo-Json)
        Assert-That ($Preflight::Evaluate((New-Request), (New-Inputs)).Findings.Count -eq 0) 'A dead hold is not'
        [IO.File]::Delete($marker)

        $transcript = Join-Path $profileDir (".claude\projects\" + [regex]::Replace($repo, '[^A-Za-z0-9]', '-') + '\tx-own.jsonl')
        Write-File $transcript '{"type":"user","message":"hi"}'
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs))) 'LocalOccupancy')[0].Title -ceq 'Recent manual Claude session detected') 'A recent manual session is named'
        Assert-That ((Get-Finding ($Preflight::Evaluate((New-Request), (New-Inputs $withTab))) 'LocalOccupancy').Count -eq 0) 'The transcript of an open tab is not named twice'
        Write-File $transcript '{"type":"user","message":"This is an unattended queue pass."}'
        Assert-That ($Preflight::Evaluate((New-Request), (New-Inputs)).Findings.Count -eq 0) 'A robot transcript is no manual session'
        [IO.File]::Delete($transcript)
    }

    Run-Case '11. preflight, provider hold with a fallback, one-way intent, ready' {
        $pools = @(
            New-Item2 'SessionProviderState' @{ Agent = 'claude'; Label = 'Claude'; Position = 1; Held = $true }
            New-Item2 'SessionProviderState' @{ Agent = 'codex'; Position = 2; Stopped = $true }
            New-Item2 'SessionProviderState' @{ Agent = 'gemini'; Position = 3 }
        ) -as "$ns.SessionProviderState[]"
        $r = $Preflight::Evaluate((New-Request), (New-Inputs @{ Providers = $pools }))
        Assert-That ((Get-Finding $r 'ProviderLimit')[0].Title -ceq 'Claude is rate-limited' -and -not $r.HasBlocking -and $r.BlockReason($false, $false) -ceq '') 'A hold warns and does not block'
        Assert-Same $r.SuggestedRuntime 'Antigravity' 'The next free agent in the order of the robots'
        $r = $Preflight::Evaluate((New-Request 'RobotPass'), (New-Inputs @{ Providers = $pools }))
        Assert-Same (Get-Finding $r 'ProviderLimit')[0].Severity 'Info' 'A robot pass falls back by itself'

        $r = $Preflight::Evaluate((New-Request 'Claude' 'project-release-walk'), (New-Inputs))
        Assert-That ($r.NeedsConfirmation -and $r.BlockReason($true, $false) -like 'Confirm the one-way*' -and $r.BlockReason($true, $true) -ceq '') 'A release walk asks for consent'
        foreach ($text in 'publish the app', 'push the tag', 'run deploy.ps1', 'cut a release', '/sza:store-publish x') { Assert-That $Preflight::HasOneWayIntent($text) "One-way: $text" }
        foreach ($text in 'run deploy.ps1 -DryRun', 'fix the release notes', 'read the tag list', '') { Assert-That (-not $Preflight::HasOneWayIntent($text)) "Not one-way: $text" }

        $r = $Preflight::Evaluate((New-Request), (New-Inputs))
        Assert-That ($r.Summary() -ceq 'Ready to launch.' -and $r.BlockReason($false, $false) -ceq '' -and $r.AgentProgram -ceq 'C:\bin\claude.exe') 'Ready'
    }

    function New-HoldRequest([hashtable]$Set = @{}) {
        return New-Item2 'SessionHoldRequest' (@{ SessionId = 's1'; RepoKey = 'demo'; RepoPath = $repo; TicketId = 'S0001'; Runtime = 'Codex'; ProcessId = $PID; HoldRobots = $true } + $Set)
    }

    Run-Case '12. hold marker: format, release, opt-out, dead sweep, shutdown' {
        $root = New-Folder 'hold'
        $hold = $HoldType::new($root)
        $path = $hold.Apply((New-HoldRequest))
        Assert-Same $path (Join-Path $root 'run\session-hold-demo-s1.json') 'Path'
        $m = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        Assert-Same (@($m.PSObject.Properties.Name) -join ',') 'schemaVersion,kind,repo,repoPath,sessionId,runtimeSessionId,runtime,ticketId,pid,procStart,ownerPid,ownerProcStart,createdAtUtc' 'Fields'
        Assert-That ($m.kind -ceq 'session-hold' -and $m.runtime -ceq 'Codex' -and $m.pid -eq $PID -and $m.procStart -eq $me.StartTime.Ticks) 'Values'
        $hold.Release('s1')
        Assert-That (-not [IO.File]::Exists($path)) 'The end of the session gives the project back'

        $null = $hold.Apply((New-HoldRequest))
        $r = New-HoldRequest; $r.HoldRobots = $false; $r.RuntimeSessionId = 'tx'
        $optOut = $hold.Apply($r)
        Assert-That ($optOut -like '*session-noyield-s1.json' -and -not [IO.File]::Exists($path)) 'The opt-out replaces the hold'
        $hold.Release('s1')
        Assert-Same @([IO.Directory]::GetFiles((Join-Path $root 'run'))).Count 0 'Nothing is left'

        $r = New-HoldRequest; $r.Runtime = 'RobotPass'
        Assert-Same $hold.Apply($r) '' 'A robot pass holds no robots'
        $r = New-HoldRequest; $r.SessionId = 'outlives'; $r.SurvivesPanel = $true
        $stays = $hold.Apply($r)
        $null = $hold.Apply((New-HoldRequest))
        $hold.ReleaseForShutdown()
        Assert-That ([IO.File]::Exists($stays) -and -not [IO.File]::Exists($path)) 'Closing the panel ends only the holds that end with it'
        $dead = Join-Path $root 'run\session-hold-demo-dead.json'
        Write-File $dead (@{ repo = 'demo'; sessionId = 'dead'; pid = $deadPid; procStart = 1 } | ConvertTo-Json)
        Assert-That ($hold.SweepDead() -eq 1 -and [IO.File]::Exists($stays) -and -not [IO.File]::Exists($dead)) 'The sweep removes dead markers only'

        Assert-That $HoldType::ReadDefault($root) 'On without repos.json'
        Write-File (Join-Path $root 'repos.json') '{"yieldToOwner":false}'
        Assert-That (-not $HoldType::ReadDefault($root)) 'Off when the owner said so'
    }

    Run-Case '13. hold marker as lib/occupancy.ps1 of the robots reads it' {
        $savedRoot = $env:SZA_PORTFOLIO_ROOT; $savedProfile = $env:USERPROFILE
        try {
            $root = New-Folder 'robots'
            $env:SZA_PORTFOLIO_ROOT = $root
            $env:USERPROFILE = $profileDir
            foreach ($lib in 'paths', 'events', 'registry', 'loop', 'occupancy') { . (Join-Path $repoRoot "tools\harness\portfolio\lib\$lib.ps1") }
            $row = @{ key = 'demo'; path = $repo; enabled = $true }
            $registry = @{ occupiedMinutes = 5; yieldToOwner = $false; repos = @($row) }
            $hold = $HoldType::new($root)
            $null = $hold.Apply((New-HoldRequest))
            $o = Get-PqRepoOccupancy -Repo $row -Registry $registry -NoLease -NoLock
            Assert-That ($o.occupied -and $o.by -ceq 'session-hold' -and $o.detail -ceq 'Codex:s1') "The robots must yield, got: $($o | ConvertTo-Json -Compress)"
            $hold.Release('s1')
            $o = Get-PqRepoOccupancy -Repo $row -Registry $registry -NoLease -NoLock
            Assert-That (-not $o.occupied) 'The robots go on after the end'

            $transcript = Join-Path $profileDir ('.claude\projects\' + [regex]::Replace($repo, '[^A-Za-z0-9]', '-') + '\tx-77.jsonl')
            Write-File $transcript '{"type":"user","message":"hi"}'
            $registry.yieldToOwner = $true
            Assert-That (Get-PqRepoOccupancy -Repo $row -Registry $registry -NoLease -NoLock).occupied 'A manual transcript holds the project by default'
            $r = New-HoldRequest; $r.Runtime = 'Claude'; $r.HoldRobots = $false; $r.RuntimeSessionId = 'tx-77'
            $null = $hold.Apply($r)
            Assert-That (-not (Get-PqRepoOccupancy -Repo $row -Registry $registry -NoLease -NoLock).occupied) 'With the hold off the robots overlook this transcript'
            [IO.File]::Delete($transcript)
        }
        finally { $env:SZA_PORTFOLIO_ROOT = $savedRoot; $env:USERPROFILE = $savedProfile }
    }

    function New-Model([string]$Root, [hashtable]$Set = @{}) {
        $target = New-Item2 'SessionLaunchTarget' (@{ RepoKey = 'demo'; RepoPath = $repo; TicketId = 'S0001'; SpecPath = 'PLAN/S0001.md' } + $Set)
        return ([type]"$ns.SessionLaunchModel")::new($target, $StoreType::new($Root), $true, 'C:\pq\pq.ps1')
    }
    function Update-Report($Model, [hashtable]$Set = @{}) { $Model.AcceptReport($Model.Revision, $Preflight::Evaluate($Model.CreateRequest(), (New-Inputs $Set))) }

    Run-Case '14. launch model: report revision, consents, own instructions, plan' {
        $model = New-Model (New-Folder 'model')
        Assert-That ($model.Preset.Id -ceq 'ticket-lifecycle' -and $model.HoldRobots -and $model.StartBlockedReason() -ceq $model::CheckingText) 'Start waits for the check'
        $early = $model.Revision
        $report = $Preflight::Evaluate($model.CreateRequest(), (New-Inputs))
        $model.SelectRuntime('Codex')
        $model.AcceptReport($early, $report)
        Assert-That ($null -eq $model.Report) 'The report of another choice does not count'
        Update-Report $model
        Assert-Same $model.StartBlockedReason() '' 'Ready'
        $plan = $model.CreatePlan()
        Assert-That ($plan.Title -ceq 'Codex - demo:S0001' -and $plan.Target.RepoPath -ceq $repo -and $plan.Command.Program -ceq 'C:\bin\codex.exe' -and $plan.Command.Prompt -like '*S0001*') 'The plan runs the agent in the project with the ticket in the prompt'
        Assert-That ($plan.HoldRobots -and -not $plan.NeedsLocalTerminal -and $plan.Environment['SZA_TICKET_TARGET'] -ceq 'demo:S0001' -and $plan.Environment['SZA_TICKET_SPEC'] -ceq 'PLAN/S0001.md') 'Plan details'
        $model.Effort = 'high'
        Assert-That $model.CreatePlan().NeedsLocalTerminal 'An effort cannot go through the session host'
        $model.SelectRuntime('Claude')
        Assert-Same $model.Effort '' 'Options of another agent are dropped'
        $model.HoldRobots = $false
        Update-Report $model
        $plan = $model.CreatePlan()
        Assert-That ($plan.RuntimeSessionId -and $plan.Command.DisplayText -like "*'--session-id' '$($plan.RuntimeSessionId)'*" -and $plan.NeedsLocalTerminal) 'Without a hold the transcript id is chosen here'

        $one = New-Item2 'SessionWorkerState' @{ Slot = 1; RepoKey = 'demo'; TicketId = 'S0005' }
        Update-Report $model @{ Workers = @($one) -as "$ns.SessionWorkerState[]" }
        Assert-That ($model.StartBlockedReason() -like '*Proceed in parallel*') 'Other work asks for consent'
        $model.ParallelAccepted = $true
        Assert-Same $model.StartBlockedReason() '' 'Consent given'
        $tab = New-Item2 'SessionActiveState' @{ SessionId = 't'; RepoKey = 'demo'; Title = 'x' }
        Update-Report $model @{ Workers = @($one) -as "$ns.SessionWorkerState[]"; ActiveSessions = @($tab) -as "$ns.SessionActiveState[]" }
        Assert-That (-not $model.ParallelAccepted -and $model.StartBlockedReason().Length -gt 0) 'New conflicts ask again'
        $null = Assert-Throws { $model.CreatePlan() } '*Proceed in parallel*'

        $model.SelectPreset('ticket-custom')
        Update-Report $model
        Assert-Same $model.StartBlockedReason() 'This preset needs your instructions. Write them first.' 'Custom prompt required'
        $model.CustomPrompt = 'publish the app'
        Update-Report $model
        Assert-That ($model.StartBlockedReason() -like 'Confirm the one-way*') 'One-way intent in own words'
        $model.Confirmed = $true
        Assert-Same $model.StartBlockedReason() '' 'Confirmed'
        $model.CustomPrompt = 'publish the build'
        Update-Report $model
        Assert-That (-not $model.Confirmed) 'Another prompt asks again'
        $model.CustomPrompt = 'use --token abc'
        Assert-Same $model.StartBlockedReason() 'Credential flags are not allowed in the prompt.' 'A credential switches Start off and says why'
        $model.CustomPrompt = 'x' * 8001
        Assert-That ($model.StartBlockedReason() -like 'Your instructions are longer than 8000*') 'Length'

        $model.CustomPrompt = 'check the tests'
        $saved = $model.SavePreset('Check tests', $true)
        Assert-That ($model.Preset.Id -ceq $saved.Id -and $model.CustomPrompt -ceq '' -and $model.PromptText() -ceq 'Ticket S0001 (demo): check the tests') "Saved preset: $($model.PromptText())"
        $model.DeletePreset()
        Assert-That ($model.Preset.Id -ceq 'ticket-lifecycle' -and $model.Presets.Count -eq 6) 'Deleted preset'
    }

    Run-Case '15. runner: deck first, external window on refusal, hold given back at the end, hold failure' {
        $root = New-Folder 'runner'
        $runnerType = [type]"$ns.SessionLaunchRunner"
        $planType = [type]"$ns.SessionLaunchPlan"; $startedType = [type]"$ns.SessionStarted"
        $func = [Func`2].MakeGenericType($planType, $startedType)
        $state = @{ ended = $null; calls = [Collections.Generic.List[string]]::new(); notes = [Collections.Generic.List[string]]::new() }
        $report = [Action[string]] { param($t) $state.notes.Add($t) }
        $newStarted = {
            param($p, $place)
            $state.calls.Add($place)
            $s = New-Object $startedType
            $s.SessionId = $p.SessionId; $s.ProcessId = $PID; $s.Place = $place
            $s.WhenEnded = [Action[Action]] { param($done) $state.ended = $done }
            return $s
        }
        $deckOk = { param($p) & $newStarted $p 'Session Deck' } -as $func
        $deckNo = { param($p) throw 'no console' } -as $func
        $deckNone = { param($p) $null } -as $func
        $outside = { param($p) & $newStarted $p 'a terminal window' } -as $func
        $broken = { param($p) throw 'no terminal' } -as $func
        $model = New-Model (New-Folder 'runner-presets')
        $model.SelectRuntime('Codex')
        Update-Report $model
        $run = Join-Path $root 'run'

        $runner = $runnerType::new($HoldType::new($root), $deckOk, $outside, $report)
        $plan = $model.CreatePlan()
        $outcome = $runner.Start($plan)
        Assert-Same $outcome.Message 'Started Codex - demo:S0001 in Session Deck. Robots take no new ticket in this project until it ends.' 'Message'
        Assert-That ($outcome.Launched -and ($state.calls -join ',') -ceq 'Session Deck') 'The deck is asked first and alone'
        Assert-Same @([IO.Directory]::GetFiles($run, 'session-hold-demo-*.json')).Count 1 'The hold is on'
        Assert-That ($null -ne $runner.FindRunning($plan.SessionId)) 'The running plan is known'
        $state.ended.Invoke()
        Assert-Same @([IO.Directory]::GetFiles($run)).Count 0 'The hold ends with the agent'
        Assert-That ($null -eq $runner.FindRunning($plan.SessionId)) 'The plan is forgotten'

        foreach ($deck in $deckNo, $deckNone) {
            $state.calls.Clear()
            $outcome = $runnerType::new($HoldType::new($root), $deck, $outside, $report).Start($model.CreatePlan())
            Assert-That ($outcome.Launched -and ($state.calls -join ',') -ceq 'a terminal window') 'An external window replaces the deck'
            $state.ended.Invoke()
        }
        Assert-That ($state.notes.Count -eq 1 -and $state.notes[0] -like '*external terminal is used instead: *no console*') 'The reason is reported once'
        $outcome = $runnerType::new($HoldType::new($root), $deckNo, $broken, $report).Start($model.CreatePlan())
        Assert-That (-not $outcome.Launched -and $outcome.Message -like 'The session did not start: *no terminal*') 'Nothing started is said so'
        Assert-Same @([IO.Directory]::GetFiles($run)).Count 0 'No hold without a session'

        $blocked = New-Folder 'runner-blocked'
        Write-File (Join-Path $blocked 'run') 'a file in place of the folder'
        $outcome = $runnerType::new($HoldType::new($blocked), $deckOk, $outside, $report).Start($model.CreatePlan())
        Assert-That ($outcome.Launched -and $outcome.Message -like '*The robots could not be asked to yield: *') 'A failed hold is named, the session goes on'
    }

    Run-Case '16. wiring: one launcher for every ticket view, Kit controls only, the stand-in text is gone' {
        $read = { param($f) [IO.File]::ReadAllText((Join-Path $modern $f)) }
        $shell = & $read 'Ui\ModernShellWindow.cs'
        foreach ($text in 'TicketWorkbenchModule?.SetSessionLauncher(_selectiveSessionLauncher)', 'DependencyGraphModule?.SetSessionLauncher(_selectiveSessionLauncher)',
            'TicketFlowBoardModule.SetSessionLauncher(_selectiveSessionLauncher)', 'SelectiveSessionLauncher = _selectiveSessionLauncher', '_selectiveSessionLauncher.Dispose()', 'startReq => LaunchDeckSession(startReq).Session') {
            Assert-That $shell.Contains($text) "ModernShellWindow.cs lost: $text"
        }
        $launcher = & $read 'Ui\TicketSessionLauncher.cs'
        foreach ($text in 'Command = plan.Command.DeckCommandLine', 'WorkingDirectory = plan.Target.RepoPath', 'SessionPreflight.Evaluate(', '_runner.Shutdown()') {
            Assert-That $launcher.Contains($text) "TicketSessionLauncher.cs lost: $text"
        }
        $dialog = & $read 'Ui\SessionLaunchDialog.cs'
        Assert-That ($dialog.Contains('CanRun = _ => !_starting && _model.StartBlockedReason().Length == 0')) 'Start must follow the check'
        foreach ($raw in 'TextBox', 'ComboBox', 'CheckBox', 'Button', 'TextBlock', 'ListBox', 'StackPanel') {
            Assert-That ($dialog -cnotmatch "new $raw\b") "SessionLaunchDialog.cs must use Kit controls, found: new $raw"
        }
        foreach ($file in [IO.Directory]::GetFiles($modern, '*.cs', 'AllDirectories')) {
            if ($file -match '\\(obj|bin)\\') { continue }
            Assert-That (-not [IO.File]::ReadAllText($file).Contains('Selective session for')) "The stand-in text is back in $file"
        }
        Assert-That ((& $read 'Help\PqContextHelpCatalog.cs').Contains('AddPageWithAliases("dialog.session-launch"')) 'The window has its help page'
    }

    $Commands = [type]"$ns.ProjectSessionCommands"
    Run-Case '17. project commands: ids, target, disabled reasons, one list for Projects and the Dashboard' {
        Assert-Same $Commands::NewSessionId 'projects.new-session' 'Id of the window command'
        Assert-Same $Commands::ClaudeTerminalId 'projects.claude-terminal' 'Id of the terminal command'
        $target = $Commands::CreateTarget(' demo ', $repo)
        Assert-That ($target.Scope -eq 'Project' -and $target.RepoPath -ceq $repo -and $target.TicketId -ceq '' -and $target.DisplayName -ceq 'demo') 'The target is the project folder without a ticket'

        $absent = Join-Path $scratch 'absent'
        Assert-Same $Commands::DisabledReason('demo', $repo, $true) '' 'A project with its folder'
        Assert-Same $Commands::DisabledReason('demo', $absent, $true) "The folder of 'demo' was not found: $absent" 'Missing folder'
        Assert-Same $Commands::DisabledReason('demo', ' ', $true) "No folder is registered for 'demo'." 'No folder'
        Assert-Same $Commands::DisabledReason('', $repo, $true) 'Select a project first.' 'No selection'
        Assert-Same $Commands::DisabledReason('demo', $repo, $false) 'Sessions cannot be started from this window.' 'No launcher'

        $read = { param($f) [IO.File]::ReadAllText((Join-Path $modern $f)) }
        $panel = & $read 'Ui\Panels\ProjectsPanelModule.cs'
        $list = [regex]::Match($panel, '(?s)var commands = new\[\]\s*\{.*?\n            \};').Value
        foreach ($text in 'ProjectSessionCommands.NewSessionId,', '"New project session.."', 'launcher.OpenProjectSessionAsync(repo.Key, repo.Path,',
            'ProjectSessionCommands.ClaudeTerminalId,', '"Open Claude terminal here"', 'launcher.StartClaudeTerminalAsync(repo.Key, repo.Path,') {
            Assert-That $list.Contains($text) "The project commands lost: $text"
        }
        foreach ($text in 'CanRun = ctx => SessionDisabledReason(ctx).Length == 0', 'DisabledReason = SessionDisabledReason') { Assert-That $panel.Contains($text) "ProjectsPanelModule.cs lost: $text" }
        Assert-That (& $read 'Ui\Dashboard\DashboardView.cs').Contains('_module.Projects.BuildProjectsTable(') 'The Dashboard must build its project menu from the same list'
        $shell = & $read 'Ui\ModernShellWindow.cs'
        foreach ($text in 'as ProjectsPanelModule)?.SetSessionLauncher(_selectiveSessionLauncher)', 'DashboardModule?.Projects.SetSessionLauncher(_selectiveSessionLauncher)') {
            Assert-That $shell.Contains($text) "ModernShellWindow.cs lost: $text"
        }
    }

    Run-Case '18. start without a window: Claude in the project folder, other work named, a blocking finding stops it' {
        $root = New-Folder 'direct'
        $requestType = [type]"$ns.SessionLaunchRequest"; $reportType = [type]"$ns.SessionPreflightReport"
        $planType = [type]"$ns.SessionLaunchPlan"; $startedType = [type]"$ns.SessionStarted"
        $checkType = [Func`3].MakeGenericType($requestType, [Threading.CancellationToken], [Threading.Tasks.Task`1].MakeGenericType($reportType))
        $state = @{ plan = $null; inputs = $null }
        $deck = {
            param($p)
            $state.plan = $p
            $s = New-Object $startedType
            $s.SessionId = $p.SessionId; $s.ProcessId = $PID; $s.Place = 'Session Deck'
            return $s
        } -as [Func`2].MakeGenericType($planType, $startedType)
        $check = { param($request, $ct) [Threading.Tasks.Task]::FromResult($Preflight::Evaluate($request, $state.inputs)) } -as $checkType
        $runner = ([type]"$ns.SessionLaunchRunner")::new($HoldType::new($root), $deck, $deck, $null)
        $start = {
            param([string]$Path)
            $model = ([type]"$ns.SessionLaunchModel")::new($Commands::CreateTarget('demo', $Path), $StoreType::new($root), $true, 'C:\pq\pq.ps1')
            $state.plan = $null
            return $runner.StartDirectAsync($model, $check, [Threading.CancellationToken]::None).GetAwaiter().GetResult()
        }

        $state.inputs = New-Inputs
        $outcome = & $start $repo
        Assert-Same $outcome.Message 'Started Claude - demo in Session Deck. Robots take no new ticket in this project until it ends.' 'Message'
        $plan = $state.plan
        Assert-That ($plan.Runtime -eq 'Claude' -and $plan.Command.Program -ceq 'C:\bin\claude.exe' -and $plan.Command.Prompt -ceq '' -and $plan.NeedsLocalTerminal) 'Claude waits for the owner in a local terminal'
        Assert-That ($plan.Target.RepoPath -ceq $repo -and $plan.Target.TicketId -ceq '' -and $plan.Environment.Count -eq 0) 'The project folder and no ticket'
        Assert-Same @([IO.Directory]::GetFiles((Join-Path $root 'run'), 'session-hold-demo-*.json')).Count 1 'The robots yield'

        $worker = New-Item2 'SessionWorkerState' @{ Slot = 1; RepoKey = 'demo'; TicketId = 'S0005' }
        $state.inputs = New-Inputs @{ Workers = @($worker) -as "$ns.SessionWorkerState[]" }
        $outcome = & $start $repo
        Assert-That ($outcome.Launched -and $outcome.Message -like '*Other work is active here: Robot worker active in demo.') "Other work is named: $($outcome.Message)"

        $state.inputs = New-Inputs @{ FindProgram = [Func[string, string]] { param($n) $n -ceq 'claude' ? $null : "C:\bin\$n.exe" } }
        $outcome = & $start $repo
        Assert-That (-not $outcome.Launched -and $null -eq $state.plan -and $outcome.Message -ceq "The session did not start: Claude CLI unavailable. Executable 'claude' was not found on PATH.") "Missing program: $($outcome.Message)"
        $state.inputs = New-Inputs
        $outcome = & $start (Join-Path $scratch 'absent')
        Assert-That (-not $outcome.Launched -and $null -eq $state.plan -and $outcome.Message -like '*The folder of ''demo'' was not found*') "Missing folder: $($outcome.Message)"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        try { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction Stop } catch { Write-Host "scratch left: $scratch" }
    }
}

Write-Host "pqshell-modern-session-launch: $script:run case(s), $script:failures failure(s)"
if ($script:failures -gt 0) { exit 1 }
exit 0
