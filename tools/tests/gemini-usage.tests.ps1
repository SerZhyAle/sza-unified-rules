# Fast fixture for CANONR-0209: the usage of an agy child, read from the transcript of the session it opened.
# Files only, no child process.
#
#   pwsh -NoProfile -File tools/tests/gemini-usage.tests.ps1
#
# Exit codes: 0 every check passed; 1 a check failed.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repo 'tools\harness\batch\_pass-usage.ps1')

$script:failed = 0
function Check([bool]$Condition, [string]$Name) {
    if ($Condition) { Write-Output "PASS $Name" } else { Write-Output "FAIL $Name"; $script:failed++ }
}

$work = Join-Path $repo ('temp\CANONR-0209\gemini-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$since = [datetime]::Now.AddMinutes(-1)

function New-Session([string]$Id, [datetime]$Created, [string]$Prompt, [string[]]$Records) {
    $logs = Join-Path $work "$Id\.system_generated\logs"
    $null = New-Item -ItemType Directory -Path $logs -Force
    $first = [ordered]@{ step_index = 0; type = 'USER_INPUT'; created_at = $Created.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"); content = $Prompt } | ConvertTo-Json -Compress
    [IO.File]::WriteAllLines((Join-Path $logs 'transcript_full.jsonl'), [string[]](@($first) + $Records))
}
function Get-Usage([string]$Id = 'DEMO-0001', [string]$Root = 'P:\demo', [string]$SessionId = '') {
    Get-GeminiPassUsage -TicketId $Id -RepoRoot $Root -Since $since -BrainRoot $work -SessionId $SessionId
}

try {
    $prompt = '<USER_REQUEST> DEMO-0001 - the ticket is PLAN/DEMO-0001_x.md in P:\demo. </USER_REQUEST>'
    $records = @(
        '{"type":"PLANNER_RESPONSE","model":"gemini-x-high","input_tokens":100,"output_tokens":10,"cache_read_tokens":0}',
        '{"type":"GENERIC","content":"a tool output quoting \"input_tokens\": 999999"}',
        '{"type":"PLANNER_RESPONSE","model":"gemini-x-high","input_tokens":200,"output_tokens":30,"cache_read_tokens":100}')
    New-Session 'own' ([datetime]::Now) $prompt $records
    New-Session 'earlier' $since.AddHours(-1) $prompt $records
    New-Session 'other-repo' ([datetime]::Now) ($prompt -replace 'P:\\demo', 'P:\demo2') $records

    $snap = Read-PassPriceSnapshot
    $u = Get-Usage
    Check ($null -ne $u -and $u.usage.session -eq 'own' -and $u.usage.model -eq 'gemini-x-high') 'the session of this launch, ticket and repository'
    Check ($u.usage.input -eq 300 -and $u.usage.output -eq 40 -and $u.usage.cacheRead -eq 100 -and $u.usage.requests -eq 2) 'model records summed, quoted text ignored'
    Check ($u.usage.complete -eq $false -and $null -eq $u.costUsd -and $null -eq $u.priceAsOf) 'incomplete and unpriced when model is unknown'

    $mixed = @(
        '{"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":100000,"output_tokens":2000,"cache_read_tokens":200000}',
        '{"type":"PLANNER_RESPONSE","model":"gemini-4-hydrogen-high","input_tokens":100000,"output_tokens":2000,"cache_read_tokens":200000}')
    New-Session 'priced' ([datetime]::Now) ($prompt -replace 'DEMO-0001', 'DEMO-0004') $mixed
    $uPriced = Get-Usage -Id 'DEMO-0004'
    Check ($null -ne $uPriced -and $uPriced.usage.model -eq 'gemini-4-neon-high+gemini-4-hydrogen-high' -and $uPriced.usage.complete -eq $false) 'mixed orchestrator models recorded'
    Check ($uPriced.costUsd -eq 0.54 -and $uPriced.priceAsOf -eq $snap.priceAsOf) "mixed orchestrator models priced per record (got $($uPriced.costUsd) / $($uPriced.priceAsOf))"
    Check ($null -eq (Get-Usage -Id 'DEMO-0002')) 'no matching session gives no usage'

    New-Session 'twin' ([datetime]::Now) $prompt $records
    Check ($null -eq (Get-Usage)) 'two matching sessions give no usage'

    New-Session 'empty' ([datetime]::Now) ($prompt -replace 'DEMO-0001', 'DEMO-0003') @()
    Check ($null -eq (Get-Usage -Id 'DEMO-0003')) 'a session without token records gives no usage'

    # CANONR-0387 slice C: (a) lease UUID match without repository path in USER_INPUT.
    $leaseNoRoot = '11111111-2222-3333-4444-555555555555'
    $promptNoRoot = "You have no slash commands. Your ticket lease for DEMO-0010 is already reserved under id $leaseNoRoot (exported in SZA_AGENT_ID and SZA_PASS_LEASE). /spec-all DEMO-0010"
    New-Session 'lease-no-root' ([datetime]::Now) $promptNoRoot $records
    $uLease = Get-Usage -Id 'DEMO-0010' -Root 'P:\other' -SessionId $leaseNoRoot
    Check ($null -ne $uLease -and $uLease.usage.session -eq 'lease-no-root') 'lease UUID matches transcript with no repository path'
    Check ($null -eq (Get-Usage -Id 'DEMO-0010' -Root 'P:\other')) 'without lease id, transcript without repository path does not match'

    # CANONR-0387 slice C: (b) two same-repository transcripts with distinct lease UUIDs match only their own.
    $leaseA = 'aaaaaaaa-1111-2222-3333-444444444444'
    $leaseB = 'bbbbbbbb-1111-2222-3333-444444444444'
    $leaseOther = 'cccccccc-1111-2222-3333-444444444444'
    $promptA = "You have no slash commands. Your ticket lease for DEMO-0011 is already reserved under id $leaseA. DEMO-0011 in P:\demo."
    $promptB = "You have no slash commands. Your ticket lease for DEMO-0011 is already reserved under id $leaseB. DEMO-0011 in P:\demo."
    New-Session 'concurrent-a' ([datetime]::Now) $promptA @(
        '{"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":1000,"output_tokens":100,"cache_read_tokens":0}')
    New-Session 'concurrent-b' ([datetime]::Now) $promptB @(
        '{"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":2000,"output_tokens":200,"cache_read_tokens":0}')
    $uA = Get-Usage -Id 'DEMO-0011' -Root 'P:\demo' -SessionId $leaseA
    $uB = Get-Usage -Id 'DEMO-0011' -Root 'P:\demo' -SessionId $leaseB
    $uOther = Get-Usage -Id 'DEMO-0011' -Root 'P:\demo' -SessionId $leaseOther
    Check ($null -ne $uA -and $uA.usage.session -eq 'concurrent-a' -and $uA.usage.input -eq 1000) 'concurrent same-repo session A matches only its own lease id'
    Check ($null -ne $uB -and $uB.usage.session -eq 'concurrent-b' -and $uB.usage.input -eq 2000) 'concurrent same-repo session B matches only its own lease id'
    Check ($null -eq $uOther) 'unrelated lease id does not steal another pass transcript'

    # CANONR-0387 slice C: (c) run-spec-queue.ps1 passes -SessionId to Get-GeminiPassUsage.
    $runnerText = [IO.File]::ReadAllText((Join-Path $repo 'tools\harness\batch\run-spec-queue.ps1'))
    Check ($runnerText -match 'Get-GeminiPassUsage\b[^\r\n]*-SessionId\s+\$') 'run-spec-queue.ps1 passes -SessionId to Get-GeminiPassUsage'

    # CANONR-0387 slice D: CHECKPOINT compaction records (absent or null model) priced at session model, no empty model name.
    $checkpointRecords = @(
        '{"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","input_tokens":100000,"output_tokens":2000,"cache_read_tokens":200000}',
        '{"source":"SYSTEM","type":"CHECKPOINT","input_tokens":50000,"output_tokens":10000,"cache_read_tokens":400000}',
        '{"source":"SYSTEM","type":"CHECKPOINT","model":null,"input_tokens":0,"output_tokens":0,"cache_read_tokens":100000}')
    New-Session 'compacted' ([datetime]::Now) ($prompt -replace 'DEMO-0001', 'DEMO-0012') $checkpointRecords
    $uCp = Get-Usage -Id 'DEMO-0012'
    Check ($null -ne $uCp -and $uCp.usage.model -eq 'gemini-4-neon-high') "compacted session model keeps no empty name (got '$($uCp.usage.model)')"
    Check ($uCp.usage.input -eq 150000 -and $uCp.usage.output -eq 12000 -and $uCp.usage.cacheRead -eq 700000 -and $uCp.usage.requests -eq 3) 'compacted session includes CHECKPOINT tokens'
    Check ($uCp.costUsd -eq 0.735 -and $uCp.priceAsOf -eq $snap.priceAsOf) "compacted session prices CHECKPOINT tokens at session model (got $($uCp.costUsd) / $($uCp.priceAsOf))"

    New-Session 'checkpoint-only' ([datetime]::Now) ($prompt -replace 'DEMO-0001', 'DEMO-0013') @(
        '{"source":"SYSTEM","type":"CHECKPOINT","input_tokens":10000,"output_tokens":1000,"cache_read_tokens":50000}')
    $uCpOnly = Get-Usage -Id 'DEMO-0013'
    Check ($null -ne $uCpOnly -and $null -eq $uCpOnly.costUsd -and $uCpOnly.usage.model -eq '') 'checkpoint-only session with no model stays unpriced'
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) { Write-Output "gemini-usage: FAIL ($script:failed)"; exit 1 }
Write-Output 'gemini-usage: PASS'
exit 0
