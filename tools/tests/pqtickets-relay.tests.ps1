#requires -Version 7.0
<#
.SYNOPSIS
    The call of an agent through FileDO to the ticket program: contract LOCAL-RELAY, portfolio/gui/tickets/Relay.cs,
    lib/ticket-agent-run.ps1 and the relay setting install-ticket-engine.ps1 writes (CANONR-1593).
.DESCRIPTION
    Default: the seven actions and nothing else, refusals of wrong arguments, the reading actions, the setting beside
    other keys, and `filedo relay` over that setting. A scratch portfolio and a scratch FileDO folder; the live program
    and the owner's settings are not touched.
    -Scripts <part,..>: the cases that start scripts, instead of the default ones. The parts share nothing, so they may
    run at the same time in processes of their own:
      draft   - against spec-draft.ps1 on a second copy of the fixture, ledger and ticket file byte for byte
      several - one call into two projects with an attached file, and the pin step of a hotfix
      refuse  - the dry run, a closed duplicate, the filing limit of a robot pass
      status  - a change, and one the gates refuse
      stopped - not-running through `filedo relay`, and the script still files
    Exit 0 when every case passed, 1 on any failure.
#>
[CmdletBinding()]
param([ValidateSet('draft', 'several', 'refuse', 'status', 'stopped')] [string[]] $Scripts = @())

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\ticket-write-parity.ps1')
$installer = Join-Path $script:SzaParityHarness 'portfolio\install-ticket-engine.ps1'
$script:failed = 0
$script:cases = 0

function Assert-That($Condition, [string]$Name) {
    $script:cases++
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name" -ForegroundColor Red }
}

function New-Fixture([string]$Root) {
    Write-SzaParityText "$Root/.sza-profile.json" '{"paths":{"specArchiveDir":"PLAN"},"probes":{"enabled":false}}'
    $today = Get-Date -Format 'yyyy-MM-dd'
    $rows = foreach ($t in 'S0001|Draft|первый-тикет', 'S0002|Verified|closed-symptom', 'S0003|Draft|found-one', 'S0004|Draft|found-two') {
        $id, $status, $name = $t.Split('|')
        $row = [ordered]@{ id = $id; name = $name; status = $status; priority = 50; file = "PLAN/${id}_t.md"; created = '2026-11-01'; updated = '2026-11-01 10:00' }
        # Two tickets a robot pass filed today: one more of that pass is over its limit.
        if ($name -like 'found-*') { $row.created = $today; $row.source = 'robot'; $row.origin = 'S0001'; $row.kind = 'finding' }
        $row | ConvertTo-Json -Compress
        Write-SzaParityText "$Root/PLAN/${id}_t.md" "# ${id}_t`n`n**Status:** $status`n`nПотерянная аренда.`n`n### 3.3 Owner inputs (Approval gate)`n`n- **Related tickets:** none`n"
    }
    Write-SzaParityText "$Root/PLAN/spec-catalog.jsonl" (($rows -join "`n") + "`n")
}

# One line there, one line back, over a connection of its own, as FileDO does it. `raw` is the line as it came.
function Invoke-Relay([string]$Action, $Arguments, [hashtable]$Caller = @{}, $Version = 1, [int]$Seconds = 5) {
    $request = [ordered]@{ relayVersion = $Version; action = $Action; caller = $Caller }
    if ($null -ne $Arguments) { $request.args = $Arguments }
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', (Get-SzaTicketPipeName), [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pipe.Connect(3000)
        $bytes = [Text.Encoding]::UTF8.GetBytes(($request | ConvertTo-Json -Compress -Depth 5) + "`n")
        $pipe.Write($bytes, 0, $bytes.Length)
        $read = [IO.StreamReader]::new($pipe, [Text.UTF8Encoding]::new($false)).ReadLineAsync()
        if (-not $read.Wait($Seconds * 1000)) { throw "no answer to $Action in $Seconds s" }
        return $read.Result | ConvertFrom-Json -DateKind String | Add-Member raw $read.Result -PassThru
    }
    finally { $pipe.Dispose() }
}

function Assert-Refused([string]$Name, [string]$Code, [string]$Says, $Answer) {
    Assert-That (-not $Answer.ok -and $Answer.error.code -ceq $Code -and $Answer.error.message -like "*$Says*") "$Name - $($Answer.raw)"
}

function Invoke-Installer([string[]]$Arguments) {
    $out = & pwsh -NoProfile -File $installer @Arguments 2>&1 | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out }
}

function Test-Reading {
    $help = Invoke-Relay help $null
    Assert-That ($help.ok -and (@($help.data.actions.PSObject.Properties.Name) -join ' ') -ceq 'help search get chain now draft status') "help - $($help.raw)"
    Assert-That ($help.data.actions.draft.args.text -and $help.data.actions.draft.example.slug -and $null -eq $help.PSObject.Properties['v']) 'help names the arguments of draft'

    foreach ($closed in 'stop', 'update', 'insert', 'capture', 'compare', 'rows', 'wait', 'nothing') { Assert-Refused "action $closed" 'unknown-action' $closed (Invoke-Relay $closed @{}) }
    Assert-Refused 'another version' 'relay-version' '1' (Invoke-Relay help @{} -Version 2)
    Assert-Refused 'an unknown argument' 'bad-args' 'takes id' (Invoke-Relay get @{ id = 'alpha:S0001'; project = 'alpha' })
    Assert-Refused 'args not an object' 'bad-args' 'object' (Invoke-Relay search 'words')
    Assert-Refused 'a number as text' 'bad-args' 'limit' (Invoke-Relay search @{ words = 'x'; limit = '5' })
    Assert-Refused 'a flag as text' 'bad-args' 'pin' (Invoke-Relay draft @{ project = 'alpha'; text = 'x'; pin = 'yes' })
    Assert-Refused 'no words' 'bad-args' 'words' (Invoke-Relay draft @{ project = 'alpha' })
    Assert-Refused 'empty words' 'bad-args' 'empty' (Invoke-Relay draft @{ project = 'alpha'; text = "`n" })
    Assert-Refused 'words twice' 'bad-args' 'once' (Invoke-Relay draft @{ project = 'alpha'; text = 'x'; textFile = 'C:\x.md' })
    Assert-Refused 'a relative file' 'bad-args' 'full path' (Invoke-Relay draft @{ project = 'alpha'; textFile = 'x.md' })
    Assert-Refused 'a relative project' 'bad-args' 'project' (Invoke-Relay draft @{ project = '.'; text = 'x' })
    Assert-Refused 'no project' 'bad-args' 'alpha, beta' (Invoke-Relay draft @{ text = 'x' } -Caller @{ project = 'elsewhere' })
    Assert-Refused 'no status' 'bad-args' 'status' (Invoke-Relay status @{ id = 'alpha:S0001' })
    Assert-Refused 'no such ticket' 'not-found' 'S0404' (Invoke-Relay get @{ id = 'alpha:S0404' })

    $got = Invoke-Relay get @{ id = 'alpha:S0001' }
    Assert-That ($got.data.status -ceq 'Draft' -and [IO.File]::Exists($got.data.path) -and $null -eq $got.data.PSObject.Properties['row']) "get - $($got.raw)"
    $found = Invoke-Relay search @{ words = 'первый'; project = 'alpha' }
    Assert-That ($found.ok -and $found.raw.Contains('S0001') -and $found.raw.Contains('первый-тикет')) "search, Cyrillic readable in the answer - $($found.raw)"
    Assert-That ((Invoke-Relay now @{ id = 'alpha:S0001' }).data.status -ceq 'Draft' -and (Invoke-Relay chain @{ id = 'alpha:S0001' }).data.ticket -ceq 'alpha:S0001') 'now and chain'
    Assert-That ($null -ne (Invoke-SzaTicketEngine -Action get -Arguments @{ id = 'alpha:S0001' }).row) 'the older request form answers as before'
}

function Test-Setting([string]$Folder) {
    $file = Join-Path $Folder 'cli-settings.json'
    $env:FILEDO_STATE_DIR = Join-Path $Folder 'absent'
    Assert-That ((Invoke-Installer '-RelayOnly').Code -eq 0 -and -not [IO.Directory]::Exists($env:FILEDO_STATE_DIR)) 'no FileDO: nothing written, exit 0'
    $env:FILEDO_STATE_DIR = $Folder
    $other = '{"hosts":[{"name":"ПК","ssh":"a"}],"agents":{"enabled":true}}'
    Write-SzaParityText $file $other
    $run = Invoke-Installer '-RelayOnly'
    $set = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    Assert-That ($run.Code -eq 0 -and $set.relay.name -ceq 'tickets' -and $set.relay.pipe -ceq (Get-SzaTicketPipeName)) "the setting is written - $($run.Out)"
    Assert-That (($set | Select-Object hosts, agents | ConvertTo-Json -Compress -Depth 5) -ceq $other) 'the other settings are kept'
    $foreign = '{"relay":{"name":"other","pipe":"other-pipe"}}'
    Write-SzaParityText $file $foreign
    Assert-That ((Invoke-Installer '-RelayOnly').Code -eq 1 -and [IO.File]::ReadAllText($file) -ceq $foreign) 'the relay of another program is left alone'
    $set | ConvertTo-Json -Depth 5 | ForEach-Object { Write-SzaParityText $file $_ }
}

# What FileDO itself makes of the setting: its answer is the program's line, unchanged.
function Invoke-FileDoRelay([string]$Action, [string]$Json = '{}') {
    $out = & filedo relay tickets $Action --args $Json --json 2>&1 | Out-String
    return @{ Code = $LASTEXITCODE; Out = $out }
}

$deferred = @{ SZA_SYNC_MODE = 'async'; SZA_PQ_NO_PROJECTION = '' }

function Test-Draft($State) {
    $plan = { param($root) $all = Get-SzaParityTree $root @($State.Present, $State.Program); @($all.Keys | Where-Object { $_ -like 'PLAN/*' } | ForEach-Object { "$_ :: $($all[$_])" }) -join "`n" }
    $words = "Аренда теряется: `"телефон уснул`", 'и всё' - ёлка.`r`nSecond line with a `$dollar, a ``tick``, {{ID}} and a back\slash.`n`n- a list row; 100%`n"

    $first = Invoke-Relay draft @{ project = 'alpha'; slug = 'hotfix-lease-lost'; text = $words; dedup = 'lease sleep'; complexity = '25 - small'; verify = 'edit'; noPin = $true } -Seconds 90
    $ticket = $first.data.tickets
    Assert-That ($first.ok -and $ticket.id -ceq 'S0005' -and $ticket.priority -eq 95 -and $ticket.project -ceq 'alpha' -and [IO.File]::Exists($ticket.path)) "draft - $($first.raw)"
    Write-Host "draft took $($first.ms) ms"
    $file = Join-Path $State.Work 'words.md'
    Write-SzaParityText $file $words
    $script = Invoke-SzaParityRun $State $State.Present 'portfolio/spec-draft.ps1' @('-Project', 'beta', '-Slug', 'hotfix-lease-lost', '-TextFile', $file,
        '-DedupQuery', 'lease sleep', '-Complexity', '25 - small', '-Verify', 'edit', '-NoPin') $deferred
    Assert-That ($script.Code -eq 0) "spec-draft.ps1 - $($script.Out) $($script.Err)"
    $a, $b = (& $plan $State.Present), (& $plan $State.Program)
    Assert-That ($a -ceq $b) "the ledger and the file differ from those of spec-draft.ps1:`n$a`n--- draft:`n$b"
    Assert-That ([IO.File]::ReadAllText($ticket.path).Replace("`r`n", "`n").Contains($words.Replace("`r`n", "`n"))) 'the words are not in the file as they were given'
}

function Test-Several($State) {
    $shot = Join-Path $State.Work 'shot one.txt'
    Write-SzaParityText $shot 'attached'
    $both = Invoke-Relay draft @{ projects = @('alpha', 'beta'); slug = 'in-both'; text = 'the same words'; attach = @($shot) } -Seconds 90
    Assert-That ($both.ok -and (@($both.data.tickets | ForEach-Object { "$($_.project):$($_.id)" }) -join ' ') -ceq 'alpha:S0005 beta:S0005') "two projects - $($both.raw)"
    foreach ($ticket in $both.data.tickets) {
        $copy = Join-Path ([IO.Path]::ChangeExtension($ticket.path, $null).TrimEnd('.')) 'attachments'
        Assert-That ([IO.Directory]::Exists($copy) -and [IO.Directory]::GetFiles($copy).Count -eq 1) "the attached file of $($ticket.project) is not in $copy"
    }
    $first = Invoke-Relay draft @{ project = 'alpha'; slug = 'hotfix-now'; text = 'it crashes' } -Seconds 90
    # The fixture project is not enabled, so the script answers the pin with its reason: the step is reached.
    Assert-That ($first.ok -and $first.data.tickets.priority -eq 95 -and ($first.data.output -join ' ') -match 'pq: pin refused') "a hotfix reaches the pin - $($first.raw)"
}

function Test-Refusals($State) {
    $ledger = { [IO.File]::ReadAllLines("$($State.Program)/PLAN/spec-catalog.jsonl").Count }
    $before = & $ledger
    $dry = Invoke-Relay draft @{ text = 'only looked at'; slug = 'dry'; dryRun = $true } -Caller @{ project = 'alpha' } -Seconds 90
    Assert-That ($dry.ok -and @($dry.data.tickets).Count -eq 0) "the dry run, project of the caller - $($dry.raw)"
    Assert-Refused 'a closed duplicate' 'closed-duplicate' 'S0002' (Invoke-Relay draft @{ project = 'alpha'; slug = 'again'; text = 'x'; dedup = 'closed-symptom' } -Seconds 90)
    Assert-Refused 'the limit of a robot pass' 'throttled' '' (Invoke-Relay draft @{ project = 'alpha'; slug = 'one-more'; text = 'x' } -Caller @{ agent = 'a-1'; ticket = 'S0001' } -Seconds 90)
    Assert-That ((& $ledger) -eq $before) 'a refusal wrote a row'
}

function Test-Status($State) {
    $done = Invoke-Relay status @{ id = 'alpha:S0003'; status = 'Approved' } -Seconds 90
    Assert-That ($done.ok -and $done.data.status -ceq 'Approved' -and $done.data.file) "status - $($done.raw)"
    Write-Host "status took $($done.ms) ms"
    Assert-Refused 'a status the gates refuse' 'refused' '' (Invoke-Relay status @{ id = 'alpha:S0003'; status = 'BlockQuestions' } -Seconds 90)
    Assert-That ((Invoke-Relay get @{ id = 'alpha:S0003' }).data.status -ceq 'Approved') 'a refused change left the status'
}

function Test-Stopped($State) {
    $file = Join-Path $State.Work 'words.md'
    Write-SzaParityText $file 'words'
    Assert-That ((Invoke-Installer '-RelayOnly').Code -eq 0) 'the setting is written'
    Stop-SzaParityServer $State
    $gone = Invoke-FileDoRelay draft '{"project":"alpha","text":"x"}'
    Assert-That ($gone.Code -eq 11 -and $gone.Out.Contains('spec-draft.ps1')) "stopped: not-running and the way by script - $($gone.Code) $($gone.Out)"
    $script = Invoke-SzaParityRun $State $State.Program 'portfolio/spec-draft.ps1' @('-Project', 'alpha', '-Slug', 'without-the-program', '-TextFile', $file) $deferred
    Assert-That ($script.Code -eq 0 -and $script.Out.Contains('drafted alpha:S0005')) "stopped: the script still files - $($script.Out) $($script.Err)"
}

# A robot pass that runs this suite has these set; the cases name their own caller.
$inherited = @{}
foreach ($name in 'SZA_PASS_TICKET', 'SZA_PROJECT_KEY', 'SZA_ROBOT_THROTTLE_GUARD', 'SZA_PQ_SCRIPT', 'SZA_TICKET_LANES', 'FILEDO_STATE_DIR') {
    $inherited[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $null)
}
$template = Join-Path ([IO.Path]::GetTempPath()) ('ticket-relay-template-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$state = $null
try {
    New-Fixture $template
    $state = Start-SzaParity -Template $template
    Copy-SzaParityTree $template $state.Present
    # A stand-in live worker keeps the queue refresh of a new ticket from starting a flusher.
    $started = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
    Write-SzaParityText (Join-Path $state.Portfolio 'run\worker-standin.json') (@{ dirtySpool = $true; pid = $PID; startedAt = $started } | ConvertTo-Json -Compress)
    $settings = Join-Path $state.Work 'filedo'
    [void][IO.Directory]::CreateDirectory($settings)
    $env:FILEDO_STATE_DIR = $settings
    if (-not $Scripts) {
        Test-Reading
        Test-Setting $settings
        $through = Invoke-FileDoRelay get '{"id":"alpha:S0001"}'
        Assert-That ($through.Code -eq 0 -and ($through.Out | ConvertFrom-Json).data.id -ceq 'S0001') "filedo relay - $($through.Out)"
        Assert-That ((Invoke-Installer '-RelayOnly', '-Remove').Code -eq 0 -and $null -eq ([IO.File]::ReadAllText("$settings/cli-settings.json") | ConvertFrom-Json).PSObject.Properties['relay']) 'the setting is taken out'
    }
    if ('draft' -in $Scripts) { Test-Draft $state }
    if ('several' -in $Scripts) { Test-Several $state }
    if ('refuse' -in $Scripts) { Test-Refusals $state }
    if ('status' -in $Scripts) { Test-Status $state }
    if ('stopped' -in $Scripts) { Test-Stopped $state }
}
finally {
    if ($state) { Stop-SzaParity $state }
    foreach ($name in $inherited.Keys) { [Environment]::SetEnvironmentVariable($name, $inherited[$name]) }
    if ([IO.Directory]::Exists($template)) { [IO.Directory]::Delete($template, $true) }
}

if ($script:failed) { Write-Host "pqtickets-relay: $($script:failed) of $($script:cases) cases FAILED" -ForegroundColor Red; exit 1 }
Write-Host "pqtickets-relay: $($script:cases) cases passed" -ForegroundColor Green
exit 0
