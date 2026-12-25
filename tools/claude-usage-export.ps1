<#
.SYNOPSIS
    Exports this computer's Claude Code token usage, numbers only, for the PQ usage dashboard.

.DESCRIPTION
    Run it on a machine the dashboard cannot see (a work laptop) - never on the robot workstation itself, whose
    robot passes are already counted from runs.jsonl and would be counted twice. It reads the session transcripts under
    <claude home>\projects, counts each request once, and writes one JSON file with, per session, day and model:
    token counts and a request count. No prompts, answers, file paths, project or computer names leave the machine;
    a session is named by a short hash. Copy the file to <portfolio root>\external\ on the dashboard machine
    (%USERPROFILE%\.sza\portfolio\external) and regenerate with `pq charts`.

    Transcripts that Claude Code has already deleted (cleanupPeriodDays, 30 days by default) cannot be counted,
    so export at least monthly: the dashboard keeps what it has imported. Works in Windows PowerShell 5.1 and 7.

.PARAMETER Project
    The project name the dashboard files these sessions under.
.PARAMETER Out
    Output file; by default claude-usage-<date>.json on the desktop.
.PARAMETER ClaudeHome
    Claude Code's folder; by default CLAUDE_CONFIG_DIR, else %USERPROFILE%\.claude.
#>
[CmdletBinding()]
param(
    [string] $Project = '',
    [string] $Out = '',
    [string] $ClaudeHome = ''
)

$ErrorActionPreference = 'Stop'
$filedoCliLib = Join-Path $PSScriptRoot 'harness\lib\filedo-cli.ps1'
# native-guard: runs before the library is loaded
if (Test-Path -LiteralPath $filedoCliLib -PathType Leaf) { . $filedoCliLib }
else {
    function Test-SzaFileDoPath {
        param([string]$Path, [string]$PathType = 'Any')
        Test-Path -LiteralPath $Path -PathType $PathType # native-guard: standalone copy without the library
    }
}
# The default is built from code points: Windows PowerShell reads a script without a BOM as ANSI.
if (-not $Project) { $Project = -join [char[]](0x440, 0x430, 0x431, 0x43E, 0x442, 0x430) }
if (-not $ClaudeHome) { $ClaudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' } }
$projects = Join-Path $ClaudeHome 'projects'
if (-not (Test-SzaFileDoPath -Path $projects)) { Write-Host "No Claude Code transcripts at $projects"; exit 2 }
if (-not $Out) { $Out = Join-Path ([Environment]::GetFolderPath('Desktop')) ('claude-usage-{0}.json' -f (Get-Date -Format 'yyyyMMdd')) }

# One response's usage is repeated on each of its content blocks, and a resumed session copies earlier records:
# every request is counted once over all files, with the largest value seen per field.
$requests = @{}
$sha = [Security.Cryptography.SHA256]::Create()
$files = if (Test-Path -LiteralPath 'function:Get-SzaFileDoChildFiles') {
    @(Get-SzaFileDoChildFiles -Path $projects -Filter '*.jsonl' -Recurse)
} else {
    @(Get-ChildItem -LiteralPath $projects -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue)
}
foreach ($file in $files) {
    # native-guard: streams unbounded live transcripts line by line; FileDO read-text holds the whole text
    $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', 'ReadWrite')
    $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.IndexOf('"usage"') -lt 0 -or $line -notmatch '"type"\s*:\s*"assistant"') { continue }
            try { $rec = $line | ConvertFrom-Json } catch { continue }
            if ($rec.type -ne 'assistant' -or $null -eq $rec.message.usage) { continue }
            $u = $rec.message.usage
            $model = [string]$rec.message.model
            if ($model -eq '<synthetic>') { continue }
            $rid = [string]$rec.requestId
            if (-not $rid) { $rid = 'msg:' + [string]$rec.message.id }
            if ($rid -eq 'msg:') { continue }
            $cc = $u.cache_creation
            $w5 = if ($null -ne $cc) { [int64]$cc.ephemeral_5m_input_tokens } else { [int64]$u.cache_creation_input_tokens }
            $w1 = if ($null -ne $cc) { [int64]$cc.ephemeral_1h_input_tokens } else { [int64]0 }
            $values = @([int64]$u.input_tokens, [int64]$u.output_tokens, [int64]$u.cache_read_input_tokens, $w5, $w1)
            if ($requests.ContainsKey($rid)) {
                $have = $requests[$rid].v
                for ($i = 0; $i -lt 5; $i++) { if ($values[$i] -gt $have[$i]) { $have[$i] = $values[$i] } }
                continue
            }
            $when = $rec.timestamp
            $at = if ($when -is [datetime]) { $when.ToLocalTime() } else { ([datetimeoffset]::Parse([string]$when, [Globalization.CultureInfo]::InvariantCulture)).LocalDateTime }
            $requests[$rid] = @{ session = [string]$rec.sessionId; at = $at; model = $model; v = $values }
        }
    } finally { $reader.Dispose(); $stream.Dispose() }
}

$groups = @{}
foreach ($r in $requests.Values) {
    $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($r.session))[0..7] | ForEach-Object { $_.ToString('x2') })
    # A model with a long-prompt tier is priced per request: short and long requests are summed apart.
    $long = (($r.v[0] + $r.v[2] + $r.v[3] + $r.v[4]) -gt 100000)
    $day = $r.at.ToString('yyyy-MM-dd')
    $key = "$hash|$day|$($r.model)|$long"
    if (-not $groups.ContainsKey($key)) {
        $groups[$key] = [ordered]@{
            session = $hash; ts = $r.at.ToString('yyyy-MM-ddTHH:mm:ss'); model = $r.model; long = $long
            input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite5m = [int64]0; cacheWrite1h = [int64]0; requests = 0
        }
    }
    $g = $groups[$key]
    $stamp = $r.at.ToString('yyyy-MM-ddTHH:mm:ss')
    if ([string]::CompareOrdinal($stamp, $g.ts) -lt 0 -and $stamp.StartsWith($day)) { $g.ts = $stamp }
    $g.input += $r.v[0]; $g.output += $r.v[1]; $g.cacheRead += $r.v[2]; $g.cacheWrite5m += $r.v[3]; $g.cacheWrite1h += $r.v[4]
    $g.requests += 1
}

$result = [ordered]@{
    schema = 1
    project = $Project
    agent = 'claude'
    exportedAt = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss')
    rows = @($groups.Values)
}
$json = $result | ConvertTo-Json -Depth 4 -Compress
$outFull = [IO.Path]::GetFullPath($Out)
if (Test-Path -LiteralPath 'function:Set-SzaFileDoText') { Set-SzaFileDoText -Path $outFull -Content $json -Replace }
else { [IO.File]::WriteAllText($outFull, $json, (New-Object Text.UTF8Encoding($false))) }
Write-Host ("{0} request(s) from {1} transcript file(s), {2} row(s) -> {3}" -f $requests.Count, $files.Count, $groups.Count, $Out)
exit 0
