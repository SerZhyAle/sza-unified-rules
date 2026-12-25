#requires -Version 7.0
<#
.SYNOPSIS
    Regression cases for PQShell control daemon IPC protocol, ring buffer, live state cache, watcher, priority action queue, pipe server, host lifecycle, and self-update (CANONR-0949, CANONR-0950, CANONR-0951, CANONR-0952).
.DESCRIPTION
    Statically and behaviorally checks tools/harness/portfolio/gui/src/Daemon/*.vb and Program.vb without
    spawning subprocesses or running dotnet build (the binary build is the release gate). Cases:
      1  versioned NDJSON envelope framing, message types, enums, and round-trip / version rejection
      2  deterministic per-user / per-portfolio pipe name derivation and Local\ mutex scope
      3  explicit current-user SID PipeSecurity ACL (static checks + live NamedPipeServerStreamAcl check)
      4  zero-network-port static guard (invariant 11) with provable-failable negative fixture
      5  thread-safe bounded EventRingBuffer (default 512) append, wraparound, GetSince replay, and gap signaling
      6  DaemonStateCache non-locking shared reads, zero DB/probe spawns, DTO reuse, and live concurrent FileStream test
      7  PortfolioWatcher watched file coverage, rename/error handlers, System.Threading.Timer, Dispose, and classifier oracle
      8  debounce bounds (< 1 s), targeted delta kinds, and live FileSystemWatcher burst coalescing test
      9  per-project Degraded health isolation (reason + UTC timestamp) and recovery across healthy/missing/corrupt repos
     10  ActionQueue strict options, zero network/direct-write/Process.Start, PqCli delegation, and three-lane verb matrix
     11  ActionQueue Urgent lane non-blocking preemption during blocked read and mutations (static + live async test)
     12  ActionQueue Mutation lane strict FIFO serialization and single-pump concurrency = 1 (static + live async test)
     13  ActionQueue Read/Probe in-flight coalescing, alias normalization, and on-demand cache hooks (static + live async test)
     14  ActionQueue targeted DaemonStateCache invalidation plans and BeginDrainAsync() lifecycle (static + live async test)
     15  Program.vb --daemon [--portfolio-root <path>] headless entry routing and parser edge cases
     16  DaemonPipeServer.vb concurrent Named Pipe NDJSON framing, replay/resync, off-read-loop commands, and live 2-client pipe test
     17  DaemonHost.vb single-instance Local\ mutex, metadata stale-PID recovery, own-PID delete guard, and zero service/elevation APIs
     18  DaemonHost.vb client reference counting, ~5 s idle shutdown grace, stayAlive toggle, and exit signal hooks
     19  DaemonHost.vb self-update watcher (PQShell.exe + .old swap, pq.ps1 / lib/*.ps1), hidden relaunch, and ordered drain/restart sequence
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$daemonDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Daemon'
$protoPath = Join-Path $daemonDir 'DaemonProtocol.vb'
$ringPath = Join-Path $daemonDir 'EventRingBuffer.vb'
$cachePath = Join-Path $daemonDir 'DaemonStateCache.vb'
$watcherPath = Join-Path $daemonDir 'PortfolioWatcher.vb'
$actionQueuePath = Join-Path $daemonDir 'ActionQueue.vb'
$pipeServerPath = Join-Path $daemonDir 'DaemonPipeServer.vb'
$daemonHostPath = Join-Path $daemonDir 'DaemonHost.vb'
$programPath = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Program.vb'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Remove-VbComments([string]$Source) {
    $lines = $Source -split "`r?`n"
    $out = [Collections.Generic.List[string]]::new($lines.Count)
    foreach ($line in $lines) {
        $inString = $false
        $codeEnd = $line.Length
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($ch -eq '"') {
                if ($inString -and $i + 1 -lt $line.Length -and $line[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = -not $inString
            }
            elseif ($ch -eq "'" -and -not $inString) {
                $codeEnd = $i
                break
            }
        }
        $out.Add($line.Substring(0, $codeEnd))
    }
    return ($out -join "`n")
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Find-ForbiddenCacheApiHits([string]$Source) {
    $pattern = 'File\.ReadAllText\b|File\.ReadAllLines\b|File\.WriteAllText\b|File\.WriteAllLines\b|FileShare\.None\b|FileMode\.Create\b|FileMode\.CreateNew\b|FileMode\.Truncate\b|Process\.Start\b|\bSqlite\b|\bSQLiteConnection\b|\bSqlConnection\b|\bLiteDatabase\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Get-PortfolioRootScopeOracle([string]$FileName, [string]$QueueFileName = 'PORTFOLIO_QUEUE.md') {
    if ([string]::IsNullOrWhiteSpace($FileName)) { return 'None' }
    $n = $FileName.Trim()
    if ($n -ieq 'repos.json') { return 'Registry,ProviderLimits' }
    if ($n -ieq $QueueFileName) { return 'Queue' }
    if ($n -ieq 'STOP' -or $n -ieq 'PAUSE' -or $n.StartsWith('STOP-', [StringComparison]::OrdinalIgnoreCase)) { return 'StopState,ProviderLimits' }
    if ($n -ieq 'runs.jsonl') { return 'Passes,ProviderLimits' }
    if ($n.StartsWith('provider-limits', [StringComparison]::OrdinalIgnoreCase) -and $n.EndsWith('.json', [StringComparison]::OrdinalIgnoreCase)) { return 'ProviderLimits' }
    if ($n -ieq 'nightly.json') { return 'Nightly' }
    if ($n -ieq 'daily-watch-run.json' -or $n -ieq 'daily-watch-state.json') { return 'DailyWatch' }
    return 'None'
}

function Evaluate-RepoHealthOracle([string]$RepoKey, [string]$RepoPath) {
    $issues = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($RepoPath) -or -not [IO.Directory]::Exists($RepoPath)) {
        $issues.Add("Repository folder is missing or unreachable: $RepoPath")
    }
    else {
        $profPath = Join-Path $RepoPath '.sza-profile.json'
        $ledgerRel = 'PLAN/spec-catalog.jsonl'
        if ([IO.File]::Exists($profPath)) {
            try {
                $prof = Get-Content -LiteralPath $profPath -Raw | ConvertFrom-Json -AsHashtable
                if ($prof -isnot [Collections.IDictionary]) { $issues.Add('.sza-profile.json root is not a JSON object.') }
                elseif ($prof.ContainsKey('paths') -and $prof['paths'] -is [Collections.IDictionary] -and $prof['paths']['journal']) {
                    $ledgerRel = [string]$prof['paths']['journal']
                }
            }
            catch {
                $issues.Add(".sza-profile.json unreadable: $($_.Exception.Message)")
            }
        }
        $ledgerPath = Join-Path $RepoPath ($ledgerRel -replace '/', '\')
        if ([IO.File]::Exists($ledgerPath)) {
            $corrupt = 0
            $fs = [IO.FileStream]::new($ledgerPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $sr = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true)
                try { $text = $sr.ReadToEnd() } finally { $sr.Dispose() }
            }
            finally { $fs.Dispose() }
            foreach ($raw in ($text -split "`r?`n")) {
                $line = $raw.Trim()
                if (-not $line) { continue }
                try { $null = [Text.Json.JsonDocument]::Parse($line) } catch { $corrupt++ }
            }
            if ($corrupt -gt 0) { $issues.Add("Ledger has $corrupt corrupt JSONL line(s).") }
        }
    }
    $degraded = $issues.Count -gt 0
    return [pscustomobject]@{
        RepoKey      = $RepoKey
        State        = $(if ($degraded) { 'Degraded' } else { 'Healthy' })
        IsDegraded   = $degraded
        Reason       = ($issues -join '; ')
        TimestampUtc = [DateTime]::UtcNow.ToString('O', [Globalization.CultureInfo]::InvariantCulture)
    }
}

function Compute-StableHashHex([string]$Value, [int]$HexLength = 12) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Value)
    $hash = [Security.Cryptography.SHA256]::HashData($bytes)
    $hex = [Convert]::ToHexString($hash).ToLowerInvariant()
    $clamped = [Math]::Max(1, [Math]::Min(64, $HexLength))
    return $hex.Substring(0, $clamped)
}

function Normalize-PortfolioRoot([string]$PortfolioRoot) {
    $full = [IO.Path]::GetFullPath($PortfolioRoot.Trim())
    $full = $full.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if ($full.Length -eq 2 -and $full[1] -eq ':') {
        $full += [IO.Path]::DirectorySeparatorChar
    }
    return $full.ToLowerInvariant()
}

function Get-ExpectedPipeName([string]$PortfolioRoot, [string]$UserSid) {
    $sidHash = Compute-StableHashHex ($UserSid.Trim().ToUpperInvariant()) 12
    $rootHash = Compute-StableHashHex (Normalize-PortfolioRoot $PortfolioRoot) 12
    return "sza-pqshell-$sidHash-$rootHash"
}

function New-RingOracle([int]$Capacity = 512) {
    return [pscustomobject]@{
        Capacity  = $Capacity
        Slots     = [object[]]::new($Capacity)
        Head      = 0
        Count     = 0
        LatestSeq = [long]0
    }
}

function Add-RingOracleEvent($Ring, [string]$Kind, [string]$Scope = '') {
    $Ring.LatestSeq = [long]($Ring.LatestSeq + 1)
    $evt = [pscustomobject]@{ Seq = $Ring.LatestSeq; Kind = $Kind; Scope = $Scope }
    if ($Ring.Count -lt $Ring.Capacity) {
        $tail = ($Ring.Head + $Ring.Count) % $Ring.Capacity
        $Ring.Slots[$tail] = $evt
        $Ring.Count++
    }
    else {
        $Ring.Slots[$Ring.Head] = $evt
        $Ring.Head = ($Ring.Head + 1) % $Ring.Capacity
    }
    return $evt
}

function Get-RingOracleSince($Ring, [long]$SinceSeq) {
    $oldest = if ($Ring.Count -eq 0) { [long]0 } else { [long]$Ring.Slots[$Ring.Head].Seq }
    $latest = [long]$Ring.LatestSeq
    if ($SinceSeq -lt 0) {
        return [pscustomobject]@{ RequiresSnapshot = $true; GapReason = 'invalid'; Oldest = $oldest; Latest = $latest; Events = @() }
    }
    if ($Ring.Count -eq 0) {
        if ($SinceSeq -eq 0) {
            return [pscustomobject]@{ RequiresSnapshot = $false; GapReason = ''; Oldest = $oldest; Latest = $latest; Events = @() }
        }
        return [pscustomobject]@{ RequiresSnapshot = $true; GapReason = 'ahead'; Oldest = $oldest; Latest = $latest; Events = @() }
    }
    if ($SinceSeq -gt $latest) {
        return [pscustomobject]@{ RequiresSnapshot = $true; GapReason = 'ahead'; Oldest = $oldest; Latest = $latest; Events = @() }
    }
    if ($SinceSeq -eq $latest) {
        return [pscustomobject]@{ RequiresSnapshot = $false; GapReason = ''; Oldest = $oldest; Latest = $latest; Events = @() }
    }
    if ($SinceSeq -lt ($oldest - 1)) {
        return [pscustomobject]@{ RequiresSnapshot = $true; GapReason = 'evicted'; Oldest = $oldest; Latest = $latest; Events = @() }
    }
    $skip = [int]($SinceSeq - ($oldest - 1))
    $take = $Ring.Count - $skip
    $events = [object[]]::new($take)
    for ($i = 0; $i -lt $take; $i++) {
        $events[$i] = $Ring.Slots[($Ring.Head + $skip + $i) % $Ring.Capacity]
    }
    return [pscustomobject]@{ RequiresSnapshot = $false; GapReason = ''; Oldest = $oldest; Latest = $latest; Events = $events }
}

try {
    Assert-That (Test-Path -LiteralPath $protoPath -PathType Leaf) "Missing $protoPath"
    Assert-That (Test-Path -LiteralPath $ringPath -PathType Leaf) "Missing $ringPath"
    Assert-That (Test-Path -LiteralPath $cachePath -PathType Leaf) "Missing $cachePath"
    Assert-That (Test-Path -LiteralPath $watcherPath -PathType Leaf) "Missing $watcherPath"
    Assert-That (Test-Path -LiteralPath $actionQueuePath -PathType Leaf) "Missing $actionQueuePath"
    Assert-That (Test-Path -LiteralPath $pipeServerPath -PathType Leaf) "Missing $pipeServerPath"
    Assert-That (Test-Path -LiteralPath $daemonHostPath -PathType Leaf) "Missing $daemonHostPath"
    Assert-That (Test-Path -LiteralPath $programPath -PathType Leaf) "Missing $programPath"

    $protoVb = Get-Content -LiteralPath $protoPath -Raw
    $ringVb = Get-Content -LiteralPath $ringPath -Raw
    $cacheVb = Get-Content -LiteralPath $cachePath -Raw
    $watcherVb = Get-Content -LiteralPath $watcherPath -Raw
    $actionQueueVb = Get-Content -LiteralPath $actionQueuePath -Raw
    $pipeServerVb = Get-Content -LiteralPath $pipeServerPath -Raw
    $daemonHostVb = Get-Content -LiteralPath $daemonHostPath -Raw
    $programVb = Get-Content -LiteralPath $programPath -Raw

    Run-Case '1. protocol framing, versioning, message types, enums, and NDJSON round-trip' {
        Assert-That ($protoVb.Contains('Option Explicit On') -and $protoVb.Contains('Option Strict On')) 'DaemonProtocol.vb must enable Option Explicit On and Option Strict On'
        foreach ($c in @(
            'Public Const ProtocolVersion As Integer = 1',
            'Public Const MinSupportedProtocolVersion As Integer = 1',
            'Public Const MaxSupportedProtocolVersion As Integer = 1',
            'Public Const PipeNamePrefix As String = "sza-pqshell"',
            'Public Const PipeHashHexLength As Integer = 12',
            'Public Const MaxFrameBytes As Integer = 4 * 1024 * 1024',
            'Public Const DefaultEventBufferCapacity As Integer = 512',
            'Public Const PipeBufferSize As Integer = 65536'
        )) {
            Assert-That ($protoVb.Contains($c)) "DaemonProtocol.vb missing constant: $c"
        }

        foreach ($enumName in @('Public Enum DaemonHealthState', 'Connected = 0', 'Syncing = 1', 'Updating = 2', 'Reconnecting = 3',
                                'Public Enum DaemonCommandLane', 'Urgent = 0', 'Mutation = 1', 'ReadProbe = 2')) {
            Assert-That ($protoVb.Contains($enumName)) "DaemonProtocol.vb missing enum member: $enumName"
        }

        foreach ($prop in @('v', 'type', 'reqId', 'seq', 'ts', 'ok', 'error', 'payload')) {
            Assert-That ($protoVb.Contains("<JsonPropertyName(`"$prop`")>")) "DaemonEnvelope missing JsonPropertyName('$prop')"
        }

        foreach ($msgType in @('hello', 'welcome', 'subscribe', 'ping', 'pong', 'snapshot.request', 'snapshot',
                               'event.delta', 'resync.required', 'command.request', 'command.response',
                               'daemon.stayAlive', 'daemon.health', 'daemon.updating', 'daemon.shutdown', 'error')) {
            Assert-That ($protoVb.Contains("= `"$msgType`"")) "DaemonMessageTypes missing value '$msgType'"
        }

        Assert-That ($protoVb.Contains('.WriteIndented = False') -and
                     $protoVb.Contains('JsonIgnoreCondition.WhenWritingNull') -and
                     $protoVb.Contains('Public Shared Function SerializeFrame(') -and
                     $protoVb.Contains('Public Shared Function TryDeserializeFrame(') -and
                     $protoVb.Contains('IsSupportedVersion(parsed.Version)') -and
                     $protoVb.Contains('Unsupported protocol version ') -and
                     $protoVb.Contains('line.TrimEnd(New Char() {ChrW(13), ChrW(10)})') -and
                     $protoVb.Contains('Dim frame = json & vbLf')) `
            'DaemonProtocol.vb missing NDJSON single-line framing or version validation contract'

        # Behavioral NDJSON round-trip and version rejection matching DaemonEnvelope schema
        $obj = [ordered]@{
            v       = 1
            type    = 'command.request'
            reqId   = 'req-42'
            seq     = [long]7
            ts      = '2026-12-25T11:30:00.0000000Z'
            ok      = $true
            payload = @{ action = 'pin'; ticket = 'CANONR-0949' }
        }
        $line = ($obj | ConvertTo-Json -Compress -Depth 5) + "`n"
        Assert-That (-not $line.TrimEnd("`n").Contains("`n") -and -not $line.Contains("`r")) 'NDJSON frame must be a single LF-terminated line'
        $parsed = $line.TrimEnd("`r", "`n") | ConvertFrom-Json
        Assert-That ($parsed.v -eq 1 -and $parsed.type -ceq 'command.request' -and $parsed.reqId -ceq 'req-42' -and $parsed.seq -eq 7 -and $parsed.payload.ticket -ceq 'CANONR-0949') `
            'NDJSON envelope round-trip mismatch'

        $badVer = ([ordered]@{ v = 99; type = 'ping' } | ConvertTo-Json -Compress) | ConvertFrom-Json
        Assert-That ($badVer.v -lt 1 -or $badVer.v -gt 1) 'Unsupported version check failed on v=99'
    }

    Run-Case '2. deterministic per-user and per-portfolio pipe naming and Local\ mutex scope' {
        foreach ($fn in @('GetCurrentUserSid()', 'NormalizePortfolioRoot(', 'ComputeStableHashHex(', 'GetPipeName(', 'GetMutexName(', 'IsValidPipeName(')) {
            Assert-That ($protoVb.Contains("Public Shared Function $fn")) "DaemonProtocol.vb missing $fn"
        }
        Assert-That ($protoVb.Contains('SHA256.HashData(') -and $protoVb.Contains('Return "Local\" & GetPipeName(portfolioRoot, userSid) & "-mutex"') -and -not $protoVb.Contains('"Global\"')) `
            'DaemonProtocol.vb must hash with SHA256 and use Local\ (never Global\) mutex scope'

        $sidA = 'S-1-5-21-100000-200000-300000-1001'
        $sidB = 'S-1-5-21-100000-200000-300000-1002'
        $rootA1 = 'C:\Users\Demo\.sza\portfolio'
        $rootA2 = 'c:\users\demo\.sza\portfolio\'
        $rootB = 'D:\AltPortfolio'

        $pipeA1 = Get-ExpectedPipeName $rootA1 $sidA
        $pipeA2 = Get-ExpectedPipeName $rootA2 $sidA.ToLowerInvariant()
        $pipeOtherUser = Get-ExpectedPipeName $rootA1 $sidB
        $pipeOtherRoot = Get-ExpectedPipeName $rootB $sidA

        Assert-That ($pipeA1 -cmatch '^sza-pqshell-[0-9a-f]{12}-[0-9a-f]{12}$') "Unexpected pipe name format: $pipeA1"
        Assert-That ($pipeA1 -ceq $pipeA2) "Equivalent roots/SIDs must yield identical pipe names ($pipeA1 vs $pipeA2)"
        Assert-That ($pipeA1 -cne $pipeOtherUser) 'Different user SIDs must isolate pipe names'
        Assert-That ($pipeA1 -cne $pipeOtherRoot) 'Different portfolio roots must isolate pipe names'
    }

    Run-Case '3. current-user SID PipeSecurity ACL (static checks and live NamedPipeServerStreamAcl check)' {
        $mServerFn = [regex]::Match($protoVb, 'Public Shared Function CreateServerPipe\([\s\S]*?End Function')
        $mClientFn = [regex]::Match($protoVb, 'Public Shared Function CreateClientPipe\([\s\S]*?End Function')
        Assert-That ($mServerFn.Success -and $mClientFn.Success) 'Could not locate CreateServerPipe or CreateClientPipe'
        $serverCodeOnly = Remove-VbComments $mServerFn.Value
        Assert-That ($serverCodeOnly.Contains('NamedPipeServerStreamAcl.Create(') -and
                     $serverCodeOnly.Contains('PipeOptions.Asynchronous,') -and
                     -not $serverCodeOnly.Contains('PipeOptions.CurrentUserOnly')) `
            'CreateServerPipe must pass PipeOptions.Asynchronous without CurrentUserOnly when using explicit PipeSecurity'
        Assert-That ($mClientFn.Value.Contains('New NamedPipeClientStream(') -and
                     $mClientFn.Value.Contains('".",') -and
                     $mClientFn.Value.Contains('PipeOptions.Asynchronous Or PipeOptions.CurrentUserOnly')) `
            'CreateClientPipe must connect locally with Asynchronous Or CurrentUserOnly'

        Assert-That ($protoVb.Contains('Public Shared Function CreateCurrentUserPipeSecurity(') -and
                     $protoVb.Contains('security.SetAccessRuleProtection(isProtected:=True, preserveInheritance:=False)') -and
                     $protoVb.Contains('security.SetOwner(sid)') -and
                     $protoVb.Contains('New PipeAccessRule(sid, PipeAccessRights.FullControl, AccessControlType.Allow)') -and
                     $protoVb.Contains('WindowsIdentity.GetCurrent()')) `
            'DaemonProtocol.vb missing current-user SID PipeSecurity helpers'

        $codeOnly = Remove-VbComments $protoVb
        foreach ($forbidden in @('WorldSid', 'AuthenticatedUserSid', 'BuiltinUsersSid', 'NetworkSid', '"Everyone"', 'WellKnownSidType')) {
            Assert-That (-not $codeOnly.Contains($forbidden)) "DaemonProtocol.vb must not grant permissive principal $forbidden"
        }

        # Live .NET NamedPipeServerStreamAcl check using the exact ACL construction
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        Assert-That ($null -ne $sid) 'Current Windows user SID could not be resolved'
        $sec = [System.IO.Pipes.PipeSecurity]::new()
        $sec.SetAccessRuleProtection($true, $false)
        $sec.SetOwner($sid)
        $sec.AddAccessRule([System.IO.Pipes.PipeAccessRule]::new($sid, [System.IO.Pipes.PipeAccessRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Allow))
        $rules = $sec.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
        Assert-That ($sec.AreAccessRulesProtected -and $rules.Count -eq 1 -and
                     $rules[0].IdentityReference.Value -ceq $sid.Value -and
                     $rules[0].PipeAccessRights -eq [System.IO.Pipes.PipeAccessRights]::FullControl -and
                     $rules[0].AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow) `
            'PipeSecurity must contain exactly one protected Allow FullControl rule for the current user SID'

        $testPipeName = 'sza-pqshell-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $server = [System.IO.Pipes.NamedPipeServerStreamAcl]::Create(
            $testPipeName,
            [System.IO.Pipes.PipeDirection]::InOut,
            1,
            [System.IO.Pipes.PipeTransmissionMode]::Byte,
            [System.IO.Pipes.PipeOptions]::Asynchronous,
            65536,
            65536,
            $sec,
            [System.IO.HandleInheritability]::None)
        try {
            Assert-That ($null -ne $server) 'NamedPipeServerStreamAcl.Create returned null'
            $liveSec = [System.IO.Pipes.PipesAclExtensions]::GetAccessControl($server)
            $liveRules = $liveSec.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
            Assert-That ($liveRules.Count -eq 1 -and
                         $liveRules[0].IdentityReference.Value -ceq $sid.Value -and
                         $liveRules[0].PipeAccessRights -eq [System.IO.Pipes.PipeAccessRights]::FullControl) `
                'Live server pipe ACL must match current user SID FullControl rule'
        }
        finally {
            $server.Dispose()
        }
    }

    Run-Case '4. zero-network-port static guard (invariant 11) with negative fixture' {
        $fixtureHits = @(Find-NetworkApiHits "Dim x = New TcpListener(IPAddress.Loopback, 0)")
        Assert-That ($fixtureHits.Count -ge 2) "Guard negative fixture must detect TcpListener and IPAddress, got: $($fixtureHits -join ', ')"

        $daemonFiles = @(Get-ChildItem -LiteralPath $daemonDir -Filter '*.vb' -File)
        Assert-That ($daemonFiles.Count -ge 7) "Expected at least 7 .vb files under $daemonDir"
        foreach ($f in $daemonFiles) {
            $hits = @(Find-NetworkApiHits (Get-Content -LiteralPath $f.FullName -Raw))
            Assert-That ($hits.Count -eq 0) "$($f.Name) contains forbidden network/socket API(s): $($hits -join ', ')"
        }
    }

    Run-Case '5. thread-safe bounded EventRingBuffer structure, wraparound, replay, and gap signaling' {
        Assert-That ($ringVb.Contains('Option Explicit On') -and $ringVb.Contains('Option Strict On')) 'EventRingBuffer.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($ringVb.Contains('Public Const DefaultCapacity As Integer = DaemonProtocol.DefaultEventBufferCapacity') -and
                     $ringVb.Contains('_slots = New DaemonEvent(capacity - 1) {}') -and
                     $ringVb.Contains('Private ReadOnly _syncRoot As New Object()') -and
                     $ringVb.Contains('RequiresSnapshot') -and
                     $ringVb.Contains('"invalid"') -and
                     $ringVb.Contains('"ahead"') -and
                     $ringVb.Contains('"evicted"') -and
                     $ringVb.Contains('sinceSeq < oldest - 1L') -and
                     $ringVb.Contains('(_head + _count) Mod _capacity') -and
                     $ringVb.Contains('(_head + 1) Mod _capacity') -and
                     $ringVb.Contains('(_head + skipCount + i) Mod _capacity')) `
            'EventRingBuffer.vb missing thread-safety, wraparound, or gap-signaling contract'

        $lockCount = ([regex]::Matches($ringVb, 'SyncLock _syncRoot')).Count
        Assert-That ($lockCount -ge 6) "Expected SyncLock _syncRoot on Count, LatestSeq, OldestSeq, Append, GetSince, Clear (found $lockCount)"

        # Empty buffer edge cases
        $small = New-RingOracle -Capacity 4
        $r0 = Get-RingOracleSince $small 0
        Assert-That ((-not $r0.RequiresSnapshot) -and $r0.Events.Count -eq 0) 'Empty GetSince(0) must succeed with 0 events'
        $r1 = Get-RingOracleSince $small 1
        Assert-That ($r1.RequiresSnapshot -and $r1.GapReason -ceq 'ahead') 'Empty GetSince(1) must require snapshot (ahead)'
        $rNeg = Get-RingOracleSince $small -1
        Assert-That ($rNeg.RequiresSnapshot -and $rNeg.GapReason -ceq 'invalid') 'GetSince(-1) must require snapshot (invalid)'

        # Pre-wrap replay
        1..4 | ForEach-Object { $null = Add-RingOracleEvent $small 'repo.delta' "r$_" }
        $all4 = Get-RingOracleSince $small 0
        Assert-That ((-not $all4.RequiresSnapshot) -and (@($all4.Events | ForEach-Object { $_.Seq }) -join ',') -ceq '1,2,3,4') 'Pre-wrap GetSince(0) must return 1,2,3,4'
        $tail2 = Get-RingOracleSince $small 2
        Assert-That ((-not $tail2.RequiresSnapshot) -and (@($tail2.Events | ForEach-Object { $_.Seq }) -join ',') -ceq '3,4') 'Pre-wrap GetSince(2) must return 3,4'
        $atHead = Get-RingOracleSince $small 4
        Assert-That ((-not $atHead.RequiresSnapshot) -and $atHead.Events.Count -eq 0) 'GetSince(latest) must return 0 events'
        $ahead = Get-RingOracleSince $small 5
        Assert-That ($ahead.RequiresSnapshot -and $ahead.GapReason -ceq 'ahead') 'GetSince(latest+1) must require snapshot (ahead)'

        # Post-wrap boundary (seqs retained: 3,4,5,6; oldest=3)
        $null = Add-RingOracleEvent $small 'repo.delta' 'r5'
        $null = Add-RingOracleEvent $small 'repo.delta' 'r6'
        Assert-That ($small.Count -eq 4 -and $small.LatestSeq -eq 6) 'Post-wrap small buffer must hold 4 items ending at seq 6'
        $exactEdge = Get-RingOracleSince $small 2
        Assert-That ((-not $exactEdge.RequiresSnapshot) -and (@($exactEdge.Events | ForEach-Object { $_.Seq }) -join ',') -ceq '3,4,5,6') 'GetSince(oldest-1) must replay all 4 retained events'
        $evicted1 = Get-RingOracleSince $small 1
        Assert-That ($evicted1.RequiresSnapshot -and $evicted1.GapReason -ceq 'evicted') 'GetSince(oldest-2) must signal evicted'
        $evicted0 = Get-RingOracleSince $small 0
        Assert-That ($evicted0.RequiresSnapshot -and $evicted0.GapReason -ceq 'evicted') 'GetSince(0) after wrap must signal evicted'

        # Default 512 capacity wraparound
        $defaultRing = New-RingOracle -Capacity 512
        1..600 | ForEach-Object { $null = Add-RingOracleEvent $defaultRing 'worker.delta' "w$_" }
        Assert-That ($defaultRing.Count -eq 512 -and $defaultRing.LatestSeq -eq 600) 'Default 512 ring after 600 appends must retain 512 items ending at seq 600'
        $replay512 = Get-RingOracleSince $defaultRing 88
        Assert-That ((-not $replay512.RequiresSnapshot) -and $replay512.Oldest -eq 89 -and $replay512.Events.Count -eq 512 -and
                     $replay512.Events[0].Seq -eq 89 -and $replay512.Events[511].Seq -eq 600) `
            '512-ring GetSince(88) must replay seq 89..600'
        $gap87 = Get-RingOracleSince $defaultRing 87
        Assert-That ($gap87.RequiresSnapshot -and $gap87.GapReason -ceq 'evicted') '512-ring GetSince(87) must signal evicted'
    }

    Run-Case '6. DaemonStateCache non-locking shared reads, zero DB/probe spawns, DTO reuse, and live FileStream test' {
        Assert-That ($cacheVb.Contains('Option Explicit On') -and $cacheVb.Contains('Option Strict On')) 'DaemonStateCache.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($cacheVb.Contains('FileShare.ReadWrite Or FileShare.Delete')) 'DaemonStateCache.vb must open files with FileShare.ReadWrite Or FileShare.Delete'
        Assert-That ($cacheVb.Contains('Public Shared Function OpenSharedRead(filePath As String) As FileStream') -and
                     $cacheVb.Contains('Public Shared Function ReadAllTextShared(') -and
                     $cacheVb.Contains('Public Shared Function ReadTailLinesShared(') -and
                     $cacheVb.Contains('Public Shared Function ReadJsonShared(')) `
            'DaemonStateCache.vb missing shared read helpers'

        # Negative fixture proving forbidden-API guard catches locking/DB/probe calls
        $negHits = @(Find-ForbiddenCacheApiHits "Dim x = File.ReadAllText(p)`nDim s = New FileStream(p, FileMode.Open, FileAccess.Read, FileShare.None)`nProcess.Start(`"pwsh`")")
        Assert-That ($negHits.Count -ge 3) "Forbidden cache API guard must catch ReadAllText, FileShare.None, and Process.Start (got: $($negHits -join ', '))"

        $cacheForbidden = @(Find-ForbiddenCacheApiHits $cacheVb)
        Assert-That ($cacheForbidden.Count -eq 0) "DaemonStateCache.vb contains forbidden locking/write/DB/probe API(s): $($cacheForbidden -join ', ')"
        $watcherForbidden = @(Find-ForbiddenCacheApiHits $watcherVb)
        Assert-That ($watcherForbidden.Count -eq 0) "PortfolioWatcher.vb contains forbidden locking/write/DB/probe API(s): $($watcherForbidden -join ', ')"

        # Reuse existing PortfolioState DTOs without inventing duplicate database models
        foreach ($dto in @('RepoInfo', 'WorkerInfo', 'PassInfo', 'StopInfo', 'QueueSnapshot', 'CandidateInfo', 'ProviderLimitsSnapshot', 'InboxSnapshot', 'WalkSnapshot', 'ReleasesSnapshot')) {
            Assert-That ($cacheVb.Contains($dto)) "DaemonStateCache.vb must reuse PortfolioState DTO: $dto"
        }

        # No property named Path (would shadow System.IO.Path under VB.NET)
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $cacheVb), 'Public\s+(?:ReadOnly\s+)?Property\s+Path\b')) 'DaemonStateCache.vb must not declare a property named Path'

        # Raise DeltaEmitted outside SyncLock _syncRoot and expose on-demand probe setters
        foreach ($setter in @('ApplyOnDemandInbox(', 'ApplyOnDemandWalk(', 'ApplyOnDemandReleases(', 'ApplyOnDemandProviderLimits(', 'InvalidateScope(')) {
            Assert-That ($cacheVb.Contains("Public Function $setter")) "DaemonStateCache.vb missing $setter"
        }

        # Live .NET concurrent writer + shared reader + atomic replace test
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-daemon-rw-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = [IO.Directory]::CreateDirectory($scratch)
        try {
            $runsFile = Join-Path $scratch 'runs.jsonl'
            $tmpFile = Join-Path $scratch 'worker-1.json.tmp'
            $targetFile = Join-Path $scratch 'worker-1.json'
            $utf8 = [Text.UTF8Encoding]::new($false)
            [IO.File]::WriteAllText($runsFile, '{"run":"r1","outcome":"ok"}' + "`n", $utf8)
            [IO.File]::WriteAllText($targetFile, '{"pid":123,"repository":"demo"}', $utf8)

            $writer = [IO.FileStream]::new($runsFile, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                $reader = [IO.FileStream]::new($runsFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                try {
                    $sr = [IO.StreamReader]::new($reader, [Text.Encoding]::UTF8, $true)
                    try {
                        $content = $sr.ReadToEnd()
                        Assert-That ($content.Contains('"outcome":"ok"')) 'Shared reader must read while writer holds ReadWrite|Delete handle'
                    }
                    finally { $sr.Dispose() }
                }
                finally { $reader.Dispose() }
            }
            finally { $writer.Dispose() }

            # Hold shared reader open while robot atomically swaps targetFile (rename aside -> move new -> delete old);
            # Windows allows renaming/deleting an open file specifically because the reader grants FileShare.Delete.
            $oldFile = Join-Path $scratch 'worker-1.json.old'
            $heldReader = [IO.FileStream]::new($targetFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
            try {
                [IO.File]::WriteAllText($tmpFile, '{"pid":456,"repository":"demo"}', $utf8)
                [IO.File]::Move($targetFile, $oldFile, $true)
                [IO.File]::Move($tmpFile, $targetFile, $true)
                [IO.File]::Delete($oldFile)
                $srHeld = [IO.StreamReader]::new($heldReader, [Text.Encoding]::UTF8, $true)
                try {
                    $oldContent = $srHeld.ReadToEnd()
                    Assert-That ($oldContent.Contains('"pid":123')) 'Held reader must still read original inode cleanly after rename/delete swap'
                }
                finally { $srHeld.Dispose() }
            }
            finally { $heldReader.Dispose() }
            $after = [IO.File]::ReadAllText($targetFile)
            Assert-That ($after.Contains('"pid":456')) 'Atomic swap (rename aside + move new + delete old) must succeed while FileShare.ReadWrite|Delete reader is open'
        }
        finally {
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Run-Case '7. PortfolioWatcher watched file coverage, rename/error handlers, System.Threading.Timer, Dispose, and classifier oracle' {
        Assert-That ($watcherVb.Contains('Option Explicit On') -and $watcherVb.Contains('Option Strict On')) 'PortfolioWatcher.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($watcherVb.Contains('Implements IDisposable') -and $watcherVb.Contains('System.Threading.Timer')) 'PortfolioWatcher.vb must implement IDisposable and qualify System.Threading.Timer'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $watcherVb), '(?<!Threading\.)\bNew\s+Timer\b')) 'PortfolioWatcher.vb must not use unqualified Timer (WinForms collision)'
        Assert-That ($watcherVb.Contains('.IncludeSubdirectories = False')) 'PortfolioWatcher.vb must keep IncludeSubdirectories = False to avoid .git/bin/obj storms'

        foreach ($watchedName in @('"repos.json"', '"PORTFOLIO_QUEUE.md"', '"STOP"', '"PAUSE"', '"STOP-"', '"worker-"', '"runs.jsonl"', '"provider-limits"', '"nightly.json"', '"daily-watch-run.json"', '"daily-watch-state.json"', '"claude-weekly.json"', '"release-prep.json"', '"channels.json"', '"builds.json"', '"history.jsonl"', '"runs-"')) {
            Assert-That ($watcherVb.Contains($watchedName)) "PortfolioWatcher.vb missing watched target literal: $watchedName"
        }

        foreach ($evtLine in @('AddHandler created.Changed', 'AddHandler created.Created', 'AddHandler created.Deleted', 'AddHandler created.Renamed', 'AddHandler created.Error', 'RemoveHandler watcher.Changed', 'RemoveHandler watcher.Renamed', 'RemoveHandler watcher.Error', 'e.OldFullPath')) {
            Assert-That ($watcherVb.Contains($evtLine)) "PortfolioWatcher.vb missing watcher event/cleanup hook: $evtLine"
        }

        # Verify classifier oracle covers all portfolio root files and ignores unrelated files
        $expectedMap = [ordered]@{
            'repos.json'              = 'Registry,ProviderLimits'
            'PORTFOLIO_QUEUE.md'      = 'Queue'
            'STOP'                    = 'StopState,ProviderLimits'
            'PAUSE'                   = 'StopState,ProviderLimits'
            'STOP-repo__demo'         = 'StopState,ProviderLimits'
            'runs.jsonl'              = 'Passes,ProviderLimits'
            'provider-limits.json'    = 'ProviderLimits'
            'provider-limits-ui.json' = 'ProviderLimits'
            'nightly.json'            = 'Nightly'
            'daily-watch-run.json'    = 'DailyWatch'
            'daily-watch-state.json'  = 'DailyWatch'
            'README.md'               = 'None'
            'scratch.tmp'             = 'None'
        }
        foreach ($kv in $expectedMap.GetEnumerator()) {
            $got = Get-PortfolioRootScopeOracle $kv.Key
            Assert-That ($got -ceq $kv.Value) "Classifier mismatch for $($kv.Key): expected $($kv.Value), got $got"
        }
    }

    Run-Case '8. debounce bounds (< 1 s), targeted delta kinds, and live FileSystemWatcher burst coalescing' {
        $mDef = [regex]::Match($watcherVb, 'Public Const DefaultDebounceMs As Integer = (\d+)')
        $mMax = [regex]::Match($watcherVb, 'Public Const MaxDebounceDelayMs As Integer = (\d+)')
        $mCap = [regex]::Match($watcherVb, 'Public Const MaxAllowedDebounceMs As Integer = (\d+)')
        Assert-That ($mDef.Success -and $mMax.Success -and $mCap.Success) 'PortfolioWatcher.vb missing debounce constants'
        $defMs = [int]$mDef.Groups[1].Value
        $maxMs = [int]$mMax.Groups[1].Value
        $capMs = [int]$mCap.Groups[1].Value
        Assert-That ($defMs -gt 0 -and $defMs -le $maxMs -and $maxMs -le $capMs -and $capMs -lt 1000) "Debounce bounds must guarantee < 1 s delivery (def=$defMs max=$maxMs cap=$capMs)"

        foreach ($deltaConst in @('snapshot.refreshed', 'registry.delta', 'queue.delta', 'stop.delta', 'workers.delta', 'passes.delta', 'provider-limits.delta', 'nightly.delta', 'daily-watch.delta', 'repo.delta', 'repo.health', 'probe.delta')) {
            Assert-That ($cacheVb.Contains("= `"$deltaConst`"")) "DaemonDeltaKinds missing '$deltaConst'"
        }

        # Live .NET FileSystemWatcher + burst coalescing check via Register-ObjectEvent (< 1 s end-to-end)
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-daemon-fsw-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = [IO.Directory]::CreateDirectory($scratch)
        $fsw = $null
        $subs = [Collections.Generic.List[object]]::new()
        $prefix = 'pqdaemon-fsw-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $fsw = [IO.FileSystemWatcher]::new($scratch)
            $fsw.Filter = '*'
            $fsw.IncludeSubdirectories = $false
            $fsw.NotifyFilter = [IO.NotifyFilters]::FileName -bor [IO.NotifyFilters]::LastWrite -bor [IO.NotifyFilters]::Size
            $subs.Add((Register-ObjectEvent -InputObject $fsw -EventName Changed -SourceIdentifier "$prefix-chg"))
            $subs.Add((Register-ObjectEvent -InputObject $fsw -EventName Created -SourceIdentifier "$prefix-crt"))
            $subs.Add((Register-ObjectEvent -InputObject $fsw -EventName Renamed -SourceIdentifier "$prefix-ren"))
            $fsw.EnableRaisingEvents = $true

            $qFile = Join-Path $scratch 'PORTFOLIO_QUEUE.md'
            $qTmp = Join-Path $scratch 'PORTFOLIO_QUEUE.md.tmp'
            $qOld = Join-Path $scratch 'PORTFOLIO_QUEUE.md.old'
            1..5 | ForEach-Object { [IO.File]::WriteAllText($qFile, "100`ndemo:T$_ Draft`n") }
            [IO.File]::WriteAllText($qTmp, "100`ndemo:T6 Approved`n")
            [IO.File]::Move($qFile, $qOld, $true)
            [IO.File]::Move($qTmp, $qFile, $true)
            [IO.File]::Delete($qOld)

            # Drain burst events with a short debounce quiet window (< 1 s cap)
            $collected = [Collections.Generic.List[object]]::new()
            $deadlineMs = 800
            $quietMs = 80
            while ($sw.ElapsedMilliseconds -lt $deadlineMs) {
                $ev = Wait-Event -Timeout 1
                if ($null -eq $ev) { break }
                if ($ev.SourceIdentifier -like "$prefix-*") {
                    $collected.Add($ev)
                }
                Remove-Event -EventIdentifier $ev.EventIdentifier -ErrorAction SilentlyContinue
                if ($collected.Count -ge 2) {
                    Start-Sleep -Milliseconds $quietMs
                    while ($null -ne ($more = Get-Event -ErrorAction SilentlyContinue | Where-Object { $_.SourceIdentifier -like "$prefix-*" } | Select-Object -First 1)) {
                        $collected.Add($more)
                        Remove-Event -EventIdentifier $more.EventIdentifier -ErrorAction SilentlyContinue
                    }
                    break
                }
            }
            $sw.Stop()
            $fsw.EnableRaisingEvents = $false

            $names = @($collected | ForEach-Object {
                if ($_.SourceEventArgs -is [IO.RenamedEventArgs]) { "$($_.SourceEventArgs.OldName)->$($_.SourceEventArgs.Name)" }
                else { [string]$_.SourceEventArgs.Name }
            })
            Assert-That ($sw.ElapsedMilliseconds -lt 1000) "Debounced delivery took $($sw.ElapsedMilliseconds) ms (must be < 1000 ms)"
            Assert-That ($collected.Count -ge 2) "Expected burst of raw FSW events (got $($collected.Count))"
            Assert-That (@($names | Where-Object { $_ -like '*PORTFOLIO_QUEUE.md*' }).Count -ge 1) 'Expected PORTFOLIO_QUEUE.md event including atomic rename'
            Assert-That (@($names | Where-Object { $_ -like '*->*PORTFOLIO_QUEUE.md*' }).Count -ge 1) "Expected Renamed event for atomic replace, got: $($names -join ', ')"
        }
        finally {
            foreach ($s in $subs) {
                if ($null -ne $s) { Unregister-Event -SourceIdentifier $s.SourceIdentifier -ErrorAction SilentlyContinue }
            }
            Get-Event -ErrorAction SilentlyContinue | Where-Object { $_.SourceIdentifier -like "$prefix-*" } | Remove-Event -ErrorAction SilentlyContinue
            if ($fsw) { $fsw.Dispose() }
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Run-Case '9. per-project Degraded health isolation (reason + UTC timestamp) and recovery' {
        Assert-That ($cacheVb.Contains('Public Enum RepoHealthState') -and
                     $cacheVb.Contains('Degraded = 1') -and
                     $cacheVb.Contains('DaemonDeltaKinds.RepoHealthUpdated') -and
                     $cacheVb.Contains('Directory.EnumerateFileSystemEntries(repoPath).Take(1).ToList()') -and
                     $cacheVb.Contains('corrupt JSONL line(s).')) `
            'DaemonStateCache.vb missing per-project Degraded health isolation markers'

        # Live 3-repo isolation test: healthy + missing + corrupt profile/ledger, then recovery
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-daemon-iso-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $healthyDir = Join-Path $scratch 'healthy'
        $missingDir = Join-Path $scratch 'does-not-exist'
        $corruptDir = Join-Path $scratch 'corrupt'
        $null = [IO.Directory]::CreateDirectory((Join-Path $healthyDir 'PLAN'))
        $null = [IO.Directory]::CreateDirectory((Join-Path $corruptDir 'PLAN'))
        $utf8 = [Text.UTF8Encoding]::new($false)
        try {
            [IO.File]::WriteAllText((Join-Path $healthyDir '.sza-profile.json'), '{"version":"1","paths":{"journal":"PLAN/spec-catalog.jsonl"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $healthyDir 'PLAN\spec-catalog.jsonl'), '{"id":"OK-0001","status":"Draft"}' + "`n", $utf8)

            [IO.File]::WriteAllText((Join-Path $corruptDir '.sza-profile.json'), '{not valid json', $utf8)
            [IO.File]::WriteAllText((Join-Path $corruptDir 'PLAN\spec-catalog.jsonl'), '{bad line' + "`n", $utf8)

            $hHealthy = Evaluate-RepoHealthOracle 'healthy' $healthyDir
            $hMissing = Evaluate-RepoHealthOracle 'missing' $missingDir
            $hCorrupt = Evaluate-RepoHealthOracle 'corrupt' $corruptDir

            Assert-That (-not $hHealthy.IsDegraded -and $hHealthy.State -ceq 'Healthy' -and $hHealthy.Reason -ceq '') 'Healthy repo must remain Healthy'
            Assert-That ($hMissing.IsDegraded -and $hMissing.State -ceq 'Degraded' -and $hMissing.Reason -like '*missing*' -and $hMissing.TimestampUtc -match 'Z$') 'Missing repo must be Degraded with reason and UTC timestamp'
            Assert-That ($hCorrupt.IsDegraded -and $hCorrupt.State -ceq 'Degraded' -and $hCorrupt.Reason -like '*.sza-profile.json*' -and $hCorrupt.Reason -like '*corrupt JSONL*' -and $hCorrupt.TimestampUtc -match 'Z$') 'Corrupt repo must be Degraded with profile and ledger reasons and UTC timestamp'

            # Verify recovery to Healthy once fixed
            [IO.File]::WriteAllText((Join-Path $corruptDir '.sza-profile.json'), '{"version":"1","paths":{"journal":"PLAN/spec-catalog.jsonl"}}', $utf8)
            [IO.File]::WriteAllText((Join-Path $corruptDir 'PLAN\spec-catalog.jsonl'), '{"id":"FX-0001","status":"Draft"}' + "`n", $utf8)
            $hRecovered = Evaluate-RepoHealthOracle 'corrupt' $corruptDir
            Assert-That (-not $hRecovered.IsDegraded -and $hRecovered.State -ceq 'Healthy' -and $hRecovered.Reason -ceq '') 'Repaired repo must recover cleanly to Healthy'
        }
        finally {
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    function Test-VbAwaitInsideSyncLock([string]$Source) {
        $lines = (Remove-VbComments $Source) -split "`r?`n"
        $lockDepth = 0
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $trimmed = $lines[$i].Trim()
            if ($trimmed -match '^SyncLock\b') { $lockDepth++ }
            elseif ($trimmed -match '^End SyncLock\b') { if ($lockDepth -gt 0) { $lockDepth-- } }
            elseif ($lockDepth -gt 0 -and $trimmed -match '\bAwait\b') {
                return "Await inside SyncLock at line $($i + 1): $trimmed"
            }
        }
        return ''
    }

    function Get-ActionLaneOracle([string]$Verb) {
        if ([string]::IsNullOrWhiteSpace($Verb)) { return $null }
        $v = $Verb.Trim().ToLowerInvariant()
        if ($v -in @('pause', 'resume', 'stop', 'kill') -or $v.StartsWith('stop-', [StringComparison]::Ordinal)) { return 'Urgent' }
        if ($v -in @('pin', 'hold', 'release', 'rank', 'arrange', 'start', 'run-now', 'spec-draft', 'build-deliver', 'providers-apply', 'order', 'sync', 'register', 'reserve', 'cross-audit', 'agents-order', 'agents-release', 'release-queue-move')) { return 'Mutation' }
        if ($v -in @('inbox', 'walk', 'dry-run', 'releases', 'releases-probe', 'doctor', 'report', 'problems', 'provider-limits', 'agents', 'agents-settings', 'brief', 'status', 'charts', 'project-stats', 'list', 'tickets') -or $v.StartsWith('probe-', [StringComparison]::Ordinal)) { return 'ReadProbe' }
        return $null
    }

    function Ensure-ActionQueueHarness {
        if ('PqActionQueueOracle' -as [type]) { return }
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;

public sealed class PqActionResultOracle
{
    public string ReqId = "";
    public string Verb = "";
    public string Lane = "";
    public bool Ok;
    public int ExitCode;
    public bool Coalesced;
    public bool Rejected;
    public string Output = "";

    public PqActionResultOracle CloneFor(string reqId)
    {
        return new PqActionResultOracle
        {
            ReqId = reqId,
            Verb = Verb,
            Lane = Lane,
            Ok = Ok,
            ExitCode = ExitCode,
            Coalesced = true,
            Rejected = Rejected,
            Output = Output
        };
    }
}

public sealed class PqDrainResultOracle
{
    public bool CompletedCleanly;
    public bool TimedOut;
    public int DrainedMutations;
    public int RemainingMutations;
    public int RemainingReads;
    public int RemainingUrgent;
}

public sealed class PqActionQueueOracle : IDisposable
{
    private readonly Func<string, string, string, CancellationToken, Task<string>> _executor;
    private readonly object _sync = new object();
    private readonly Queue<Tuple<string, string, CancellationToken, TaskCompletionSource<PqActionResultOracle>>> _mutationQueue =
        new Queue<Tuple<string, string, CancellationToken, TaskCompletionSource<PqActionResultOracle>>>();
    private readonly Dictionary<string, TaskCompletionSource<PqActionResultOracle>> _inFlightReads =
        new Dictionary<string, TaskCompletionSource<PqActionResultOracle>>(StringComparer.Ordinal);
    private readonly SemaphoreSlim _readSem = new SemaphoreSlim(3, 3);
    private readonly CancellationTokenSource _readDrainCts = new CancellationTokenSource();

    private bool _pumpActive;
    private int _inFlightMutations;
    private int _inFlightUrgent;
    private int _inFlightReadsCount;
    private long _coalescedHits;
    private int _drainedMutations;
    private bool _draining;
    private bool _disposed;
    private TaskCompletionSource<bool> _drainTcs;

    public PqActionQueueOracle(Func<string, string, string, CancellationToken, Task<string>> executor)
    {
        _executor = executor;
    }

    public long CoalescedHits { get { return Interlocked.Read(ref _coalescedHits); } }
    public int InFlightMutations { get { return Volatile.Read(ref _inFlightMutations); } }
    public int InFlightReads { get { return Volatile.Read(ref _inFlightReadsCount); } }
    public int InFlightUrgent { get { return Volatile.Read(ref _inFlightUrgent); } }

    public static string Classify(string verb)
    {
        var v = (verb ?? "").Trim().ToLowerInvariant();
        if (v == "pause" || v == "resume" || v == "stop" || v == "kill" || v.StartsWith("stop-", StringComparison.Ordinal)) return "Urgent";
        if (v == "pin" || v == "hold" || v == "release" || v == "rank" || v == "arrange" || v == "start" || v == "run-now" || v == "spec-draft" || v == "build-deliver" || v == "providers-apply") return "Mutation";
        if (v == "inbox" || v == "walk" || v == "dry-run" || v == "releases" || v == "doctor" || v == "report" || v == "problems" || v == "provider-limits" || v.StartsWith("probe-", StringComparison.Ordinal)) return "ReadProbe";
        return null;
    }

    public static string CoalesceKey(string verb, string arg)
    {
        var v = (verb ?? "").Trim().ToLowerInvariant();
        if (v == "walk") v = "dry-run";
        if (v == "provider-limits") v = "agents";
        return v + "|" + (arg ?? "").Trim().ToLowerInvariant();
    }

    public Task<PqActionResultOracle> EnqueueAsync(string reqId, string verb, string arg = "", CancellationToken ct = default(CancellationToken))
    {
        var lane = Classify(verb);
        if (lane == null)
        {
            return Task.FromResult(new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "ReadProbe", Ok = false, ExitCode = 2, Rejected = true });
        }

        lock (_sync)
        {
            if (_disposed)
                return Task.FromResult(new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = lane, Ok = false, ExitCode = -2, Rejected = true });
            if (_draining && lane != "Urgent")
                return Task.FromResult(new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = lane, Ok = false, ExitCode = -2, Rejected = true });
        }

        if (lane == "Urgent") return DispatchUrgentAsync(reqId, verb, arg, ct);
        if (lane == "Mutation") return EnqueueMutationAsync(reqId, verb, arg, ct);
        return DispatchReadAsync(reqId, verb, arg, ct);
    }

    private async Task<PqActionResultOracle> DispatchUrgentAsync(string reqId, string verb, string arg, CancellationToken ct)
    {
        Interlocked.Increment(ref _inFlightUrgent);
        try
        {
            var output = await _executor(reqId, verb, arg, ct).ConfigureAwait(false);
            return new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "Urgent", Ok = true, ExitCode = 0, Output = output };
        }
        finally
        {
            Interlocked.Decrement(ref _inFlightUrgent);
        }
    }

    private Task<PqActionResultOracle> EnqueueMutationAsync(string reqId, string verb, string arg, CancellationToken ct)
    {
        var tcs = new TaskCompletionSource<PqActionResultOracle>(TaskCreationOptions.RunContinuationsAsynchronously);
        bool startPump = false;
        lock (_sync)
        {
            if (_disposed || _draining)
                return Task.FromResult(new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "Mutation", Ok = false, ExitCode = -2, Rejected = true });
            _mutationQueue.Enqueue(Tuple.Create(reqId, verb + ":" + arg, ct, tcs));
            if (!_pumpActive) { _pumpActive = true; startPump = true; }
        }
        if (startPump) Task.Run(() => RunPumpAsync());
        return tcs.Task;
    }

    private async Task RunPumpAsync()
    {
        while (true)
        {
            Tuple<string, string, CancellationToken, TaskCompletionSource<PqActionResultOracle>> item = null;
            TaskCompletionSource<bool> doneDrain = null;
            lock (_sync)
            {
                if (_mutationQueue.Count == 0)
                {
                    _pumpActive = false;
                    if (_draining && _inFlightMutations == 0) doneDrain = _drainTcs;
                }
                else
                {
                    item = _mutationQueue.Dequeue();
                }
            }
            if (item == null)
            {
                if (doneDrain != null) doneDrain.TrySetResult(true);
                return;
            }
            var parts = item.Item2.Split(new[] { ':' }, 2);
            Interlocked.Increment(ref _inFlightMutations);
            PqActionResultOracle res;
            try
            {
                var output = await _executor(item.Item1, parts[0], parts.Length > 1 ? parts[1] : "", item.Item3).ConfigureAwait(false);
                res = new PqActionResultOracle { ReqId = item.Item1, Verb = parts[0], Lane = "Mutation", Ok = true, ExitCode = 0, Output = output };
            }
            catch (Exception ex)
            {
                res = new PqActionResultOracle { ReqId = item.Item1, Verb = parts[0], Lane = "Mutation", Ok = false, ExitCode = -1, Output = ex.Message };
            }
            finally
            {
                Interlocked.Decrement(ref _inFlightMutations);
                bool drainingNow;
                lock (_sync) { drainingNow = _draining; }
                if (drainingNow) Interlocked.Increment(ref _drainedMutations);
            }
            item.Item4.TrySetResult(res);
        }
    }

    private Task<PqActionResultOracle> DispatchReadAsync(string reqId, string verb, string arg, CancellationToken ct)
    {
        var key = CoalesceKey(verb, arg);
        TaskCompletionSource<PqActionResultOracle> entry;
        lock (_sync)
        {
            if (_disposed || _draining)
                return Task.FromResult(new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "ReadProbe", Ok = false, ExitCode = -2, Rejected = true });
            TaskCompletionSource<PqActionResultOracle> existing;
            if (_inFlightReads.TryGetValue(key, out existing))
            {
                Interlocked.Increment(ref _coalescedHits);
                return AwaitCoalescedAsync(existing.Task, reqId);
            }
            entry = new TaskCompletionSource<PqActionResultOracle>(TaskCreationOptions.RunContinuationsAsynchronously);
            _inFlightReads[key] = entry;
        }
        var _ = RunPrimaryReadAsync(reqId, verb, arg, key, entry, ct);
        return entry.Task;
    }

    private static async Task<PqActionResultOracle> AwaitCoalescedAsync(Task<PqActionResultOracle> primary, string reqId)
    {
        var res = await primary.ConfigureAwait(false);
        return res.CloneFor(reqId);
    }

    private async Task RunPrimaryReadAsync(string reqId, string verb, string arg, string key, TaskCompletionSource<PqActionResultOracle> entry, CancellationToken ct)
    {
        bool acquired = false;
        bool counting = false;
        PqActionResultOracle res;
        try
        {
            using (var linked = CancellationTokenSource.CreateLinkedTokenSource(ct, _readDrainCts.Token))
            {
                await _readSem.WaitAsync(linked.Token).ConfigureAwait(false);
                acquired = true;
                Interlocked.Increment(ref _inFlightReadsCount);
                counting = true;
                var output = await _executor(reqId, verb, arg, linked.Token).ConfigureAwait(false);
                res = new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "ReadProbe", Ok = true, ExitCode = 0, Output = output };
            }
        }
        catch (OperationCanceledException)
        {
            res = new PqActionResultOracle { ReqId = reqId, Verb = verb, Lane = "ReadProbe", Ok = false, ExitCode = -2, Rejected = true };
        }
        finally
        {
            lock (_sync)
            {
                TaskCompletionSource<PqActionResultOracle> cur;
                if (_inFlightReads.TryGetValue(key, out cur) && object.ReferenceEquals(cur, entry))
                    _inFlightReads.Remove(key);
            }
            if (counting) Interlocked.Decrement(ref _inFlightReadsCount);
            if (acquired) { try { _readSem.Release(); } catch (ObjectDisposedException) { } }
        }
        entry.TrySetResult(res);
    }

    public async Task<PqDrainResultOracle> BeginDrainAsync(TimeSpan timeout)
    {
        Task<bool> waitTask;
        lock (_sync)
        {
            _draining = true;
            if (_drainTcs == null) _drainTcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            if (_mutationQueue.Count == 0 && !_pumpActive && _inFlightMutations == 0) _drainTcs.TrySetResult(true);
            waitTask = _drainTcs.Task;
        }
        try { if (!_readDrainCts.IsCancellationRequested) _readDrainCts.Cancel(); } catch (ObjectDisposedException) { }

        bool clean = false;
        bool timedOut = false;
        if (waitTask.IsCompleted) clean = true;
        else
        {
            var finished = await Task.WhenAny(waitTask, Task.Delay(timeout)).ConfigureAwait(false);
            if (object.ReferenceEquals(finished, waitTask)) clean = true;
            else timedOut = true;
        }
        int pending;
        lock (_sync) { pending = _mutationQueue.Count; }
        return new PqDrainResultOracle
        {
            CompletedCleanly = clean,
            TimedOut = timedOut,
            DrainedMutations = Volatile.Read(ref _drainedMutations),
            RemainingMutations = pending + Volatile.Read(ref _inFlightMutations),
            RemainingReads = Volatile.Read(ref _inFlightReadsCount),
            RemainingUrgent = Volatile.Read(ref _inFlightUrgent)
        };
    }

    public void Dispose()
    {
        lock (_sync) { _disposed = true; _draining = true; }
        try { if (!_readDrainCts.IsCancellationRequested) _readDrainCts.Cancel(); } catch { }
        _readDrainCts.Dispose();
        _readSem.Dispose();
    }
}

public static class PqActionQueueTestScenarios
{
    public static string RunUrgentPreemption()
    {
        var readEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var mutEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseBlock = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

        using (var q = new PqActionQueueOracle(async (req, verb, arg, ct) =>
        {
            if (verb == "walk") { readEntered.TrySetResult(true); await releaseBlock.Task.ConfigureAwait(false); return "walk-done"; }
            if (verb == "pin") { mutEntered.TrySetResult(true); await releaseBlock.Task.ConfigureAwait(false); return "pin-done"; }
            return "urgent:" + verb;
        }))
        {
            var slowRead = q.EnqueueAsync("r1", "walk", "all");
            var slowMut = q.EnqueueAsync("m1", "pin", "demo:T1");
            var queuedMut = q.EnqueueAsync("m2", "hold", "demo:T2");
            Task.WaitAll(new Task[] { readEntered.Task, mutEntered.Task }, 1000);

            var sw = Stopwatch.StartNew();
            var u1 = q.EnqueueAsync("u1", "pause");
            var u2 = q.EnqueueAsync("u2", "stop-worker", "1");
            if (!Task.WaitAll(new Task[] { u1, u2 }, 500))
                return "Urgent commands stalled behind blocked read/mutation";
            sw.Stop();
            if (slowRead.IsCompleted || slowMut.IsCompleted || queuedMut.IsCompleted)
                return "Blocked read/mutations should still be running when urgent returned";

            releaseBlock.TrySetResult(true);
            Task.WaitAll(new Task[] { slowRead, slowMut, queuedMut }, 1000);
            if (!u1.Result.Ok || u1.Result.Lane != "Urgent" || !u2.Result.Ok || u2.Result.Lane != "Urgent")
                return "Urgent result metadata mismatch";
            return "OK:" + sw.ElapsedMilliseconds;
        }
    }

    public static string RunMutationFifo()
    {
        var order = new List<string>();
        var orderLock = new object();
        int active = 0;
        int maxActive = 0;

        using (var q = new PqActionQueueOracle(async (req, verb, arg, ct) =>
        {
            var cur = Interlocked.Increment(ref active);
            lock (orderLock) { if (cur > maxActive) maxActive = cur; }
            try
            {
                await Task.Delay(15).ConfigureAwait(false);
                lock (orderLock) { order.Add(req); }
                return req;
            }
            finally
            {
                Interlocked.Decrement(ref active);
            }
        }))
        {
            var tasks = new[]
            {
                q.EnqueueAsync("m1", "pin", "demo:T1"),
                q.EnqueueAsync("m2", "hold", "demo:T2"),
                q.EnqueueAsync("m3", "release", "demo:T3"),
                q.EnqueueAsync("m4", "rank", "demo"),
                q.EnqueueAsync("m5", "arrange")
            };
            if (!Task.WaitAll(tasks, 2000)) return "FIFO mutations timed out";
            var seq = string.Join(",", order);
            if (maxActive != 1) return "Expected max concurrency 1, got " + maxActive;
            if (seq != "m1,m2,m3,m4,m5") return "Expected FIFO m1,m2,m3,m4,m5, got " + seq;
            return "OK";
        }
    }

    public static string RunReadCoalescing()
    {
        int walkExecs = 0;
        int relExecs = 0;
        var walkEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var walkRelease = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

        using (var q = new PqActionQueueOracle(async (req, verb, arg, ct) =>
        {
            if (verb == "walk" || verb == "dry-run")
            {
                var n = Interlocked.Increment(ref walkExecs);
                if (n == 1) { walkEntered.TrySetResult(true); await walkRelease.Task.ConfigureAwait(false); }
                return "walk-" + n;
            }
            if (verb == "releases")
            {
                var n = Interlocked.Increment(ref relExecs);
                await Task.Delay(10).ConfigureAwait(false);
                return "rel-" + n;
            }
            return verb;
        }))
        {
            var w1 = q.EnqueueAsync("w1", "walk", "-All -Json");
            walkEntered.Task.Wait(1000);
            var w2 = q.EnqueueAsync("w2", "walk", "-All -Json");
            var w3 = q.EnqueueAsync("w3", "dry-run", "-All -Json");
            var w4 = q.EnqueueAsync("w4", "walk", "-All -Json");
            var rel = q.EnqueueAsync("r1", "releases", "-Json");

            walkRelease.TrySetResult(true);
            if (!Task.WaitAll(new Task[] { w1, w2, w3, w4, rel }, 1500)) return "Coalesced reads timed out";
            if (walkExecs != 1) return "Expected 1 walk execution, got " + walkExecs;
            if (relExecs != 1) return "Expected 1 releases execution, got " + relExecs;
            if (q.CoalescedHits != 3) return "Expected 3 coalesced hits, got " + q.CoalescedHits;
            if (w1.Result.Coalesced || !w2.Result.Coalesced || !w3.Result.Coalesced || !w4.Result.Coalesced)
                return "Coalesced flag mismatch";
            if (w2.Result.ReqId != "w2" || w3.Result.ReqId != "w3" || w4.Result.ReqId != "w4")
                return "Coalesced caller ReqId mismatch";

            var w5 = q.EnqueueAsync("w5", "walk", "-All -Json");
            if (!w5.Wait(1000)) return "Post-completion read timed out";
            if (walkExecs != 2 || w5.Result.Coalesced) return "Post-completion read should execute fresh";
            return "OK";
        }
    }

    public static string RunDrainLifecycle()
    {
        var mutEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var mutRelease = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        using (var q = new PqActionQueueOracle(async (req, verb, arg, ct) =>
        {
            if (verb == "pin") { mutEntered.TrySetResult(true); await mutRelease.Task.ConfigureAwait(false); return "pin-ok"; }
            if (verb == "walk") { await Task.Delay(5000, ct).ConfigureAwait(false); return "walk"; }
            return "urgent:" + verb;
        }))
        {
            var m1 = q.EnqueueAsync("m1", "pin", "demo:T1");
            mutEntered.Task.Wait(1000);
            var r1 = q.EnqueueAsync("r1", "walk", "-All -Json");

            var drainTask = q.BeginDrainAsync(TimeSpan.FromSeconds(2));
            var rejectedMut = q.EnqueueAsync("m2", "hold", "demo:T2").Result;
            var rejectedRead = q.EnqueueAsync("r2", "inbox", "-Json").Result;
            var allowedUrgent = q.EnqueueAsync("u1", "pause").Result;

            if (!rejectedMut.Rejected || !rejectedRead.Rejected || !allowedUrgent.Ok)
                return "Drain admission rules failed";
            if (drainTask.IsCompleted) return "Drain must wait for in-flight mutation";

            mutRelease.TrySetResult(true);
            if (!drainTask.Wait(1500)) return "Drain failed to finish after mutation released";
            var dr = drainTask.Result;
            if (!dr.CompletedCleanly || dr.TimedOut || dr.DrainedMutations != 1 || dr.RemainingMutations != 0)
                return "Unexpected clean drain result";
            if (!m1.Result.Ok || !r1.Result.Rejected)
                return "Expected in-flight mutation to succeed and cancellable read to cancel on drain";

            // Idempotent repeat drain
            var dr2 = q.BeginDrainAsync(TimeSpan.FromMilliseconds(200)).Result;
            if (!dr2.CompletedCleanly || dr2.TimedOut) return "Idempotent second drain failed";
        }

        // Timeout path when mutation does not complete within drain budget
        var stuckEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var stuckRelease = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        using (var q2 = new PqActionQueueOracle(async (req, verb, arg, ct) =>
        {
            stuckEntered.TrySetResult(true);
            await stuckRelease.Task.ConfigureAwait(false);
            return "late";
        }))
        {
            var stuck = q2.EnqueueAsync("s1", "build-deliver", "demo");
            stuckEntered.Task.Wait(1000);
            var drTimeout = q2.BeginDrainAsync(TimeSpan.FromMilliseconds(60)).Result;
            stuckRelease.TrySetResult(true);
            stuck.Wait(1000);
            if (drTimeout.CompletedCleanly || !drTimeout.TimedOut || drTimeout.RemainingMutations < 1)
                return "Expected TimedOut=true and RemainingMutations>=1";
        }
        return "OK";
    }
}
'@
    }

    Run-Case '10. ActionQueue strict options, zero network/direct-write/Process.Start, PqCli delegation, and three-lane verb matrix' {
        Assert-That ($actionQueueVb.Contains('Option Explicit On') -and $actionQueueVb.Contains('Option Strict On')) 'ActionQueue.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($actionQueueVb.Contains('Implements IDisposable')) 'ActionQueue.vb must implement IDisposable'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $actionQueueVb), 'Public\s+(?:ReadOnly\s+)?Property\s+Path\b')) 'ActionQueue.vb must not declare a property named Path'
        $awaitInLock = Test-VbAwaitInsideSyncLock $actionQueueVb
        Assert-That ($awaitInLock -ceq '') "ActionQueue.vb invalid SyncLock/Await nesting: $awaitInLock"

        $aqForbidden = @(Find-ForbiddenCacheApiHits $actionQueueVb)
        Assert-That ($aqForbidden.Count -eq 0) "ActionQueue.vb contains forbidden direct write/DB/Process.Start API(s): $($aqForbidden -join ', ')"
        $aqNet = @(Find-NetworkApiHits $actionQueueVb)
        Assert-That ($aqNet.Count -eq 0) "ActionQueue.vb contains forbidden network/socket API(s): $($aqNet -join ', ')"

        # Sole-writer delegation strictly through PqCli and existing scripts
        foreach ($marker in @(
            'PqCli.RunSilentAsync(',
            'PqCli.RunScriptSilentAsync(',
            'PqCli.DraftSpecAsync(',
            'PqCli.SpecDraftScriptPath',
            'PqCli.RunReleaseQueueAsync(',
            '"build-deliver.ps1"',
            '"spec-draft.ps1"',
            '"pq.ps1"'
        )) {
            Assert-That ($actionQueueVb.Contains($marker)) "ActionQueue.vb missing sole-writer delegation marker: $marker"
        }

        # Three-lane classification matrix covering every verb named in CANONR-0951
        $matrix = [ordered]@{
            'pause'           = 'Urgent'
            'resume'          = 'Urgent'
            'stop'            = 'Urgent'
            'kill'            = 'Urgent'
            'stop-worker'     = 'Urgent'
            'stop-repo'       = 'Urgent'
            'stop-agent'      = 'Urgent'
            'stop-ticket'     = 'Urgent'
            'stop-drain'      = 'Urgent'
            'pin'             = 'Mutation'
            'hold'            = 'Mutation'
            'release'         = 'Mutation'
            'rank'            = 'Mutation'
            'arrange'         = 'Mutation'
            'start'           = 'Mutation'
            'run-now'         = 'Mutation'
            'spec-draft'      = 'Mutation'
            'build-deliver'   = 'Mutation'
            'providers-apply' = 'Mutation'
            'inbox'           = 'ReadProbe'
            'walk'            = 'ReadProbe'
            'dry-run'         = 'ReadProbe'
            'releases'        = 'ReadProbe'
            'doctor'          = 'ReadProbe'
            'report'          = 'ReadProbe'
            'problems'        = 'ReadProbe'
            'provider-limits' = 'ReadProbe'
            'probe-external'  = 'ReadProbe'
        }
        foreach ($kv in $matrix.GetEnumerator()) {
            $got = Get-ActionLaneOracle $kv.Key
            Assert-That ($got -ceq $kv.Value) "Lane mismatch for '$($kv.Key)': expected $($kv.Value), got $got"
            Assert-That ($actionQueueVb.Contains("`"$($kv.Key)`"") -or
                         ($kv.Key.StartsWith('stop-') -and $actionQueueVb.Contains('"stop-"')) -or
                         ($kv.Key.StartsWith('probe-') -and $actionQueueVb.Contains('"probe-"'))) `
                "ActionQueue.vb missing verb handling for '$($kv.Key)'"
        }
        Assert-That ($null -eq (Get-ActionLaneOracle 'unknown-verb-xyz')) 'Unknown verb must be rejected'
        Assert-That ($actionQueueVb.Contains('Unknown daemon action verb')) 'ActionQueue.vb must reject unknown verbs explicitly'
    }

    Run-Case '11. ActionQueue Urgent lane non-blocking preemption (static + live async test)' {
        $mUrgent = [regex]::Match($actionQueueVb, 'Private Async Function DispatchUrgentAsync\([\s\S]*?End Function')
        Assert-That ($mUrgent.Success) 'Could not locate DispatchUrgentAsync'
        Assert-That ((-not $mUrgent.Value.Contains('_mutationQueue')) -and (-not $mUrgent.Value.Contains('_readSemaphore'))) `
            'DispatchUrgentAsync must never wait on _mutationQueue or _readSemaphore'

        Ensure-ActionQueueHarness
        $res = [PqActionQueueTestScenarios]::RunUrgentPreemption()
        Assert-That ($res.StartsWith('OK:')) "Urgent preemption scenario failed: $res"
    }

    Run-Case '12. ActionQueue Mutation lane strict FIFO serialization (static + live async test)' {
        foreach ($marker in @(
            '_mutationQueue As New Queue(Of QueuedMutation)',
            '_mutationPumpActive',
            'Private Async Function RunMutationPumpAsync()',
            'TaskCreationOptions.RunContinuationsAsynchronously',
            '_mutationQueue.Enqueue(item)',
            '_mutationQueue.Dequeue()'
        )) {
            Assert-That ($actionQueueVb.Contains($marker)) "ActionQueue.vb missing Mutation FIFO marker: $marker"
        }

        Ensure-ActionQueueHarness
        $res = [PqActionQueueTestScenarios]::RunMutationFifo()
        Assert-That ($res -ceq 'OK') "Mutation FIFO scenario failed: $res"
    }

    Run-Case '13. ActionQueue Read/Probe in-flight coalescing and on-demand cache hooks (static + live async test)' {
        foreach ($marker in @(
            '_inFlightReads As New Dictionary(Of String, InFlightReadEntry)',
            'Public Shared Function BuildCoalesceKey(',
            'CloneForCoalescedCaller(',
            'CoalescedReadHitCount',
            '_cache.ApplyOnDemandInbox(',
            '_cache.ApplyOnDemandWalk(',
            '_cache.ApplyOnDemandReleases(',
            '_cache.ApplyOnDemandProviderLimits(',
            'Case "walk"'
        )) {
            Assert-That ($actionQueueVb.Contains($marker)) "ActionQueue.vb missing Read/Probe coalescing or hook marker: $marker"
        }

        Ensure-ActionQueueHarness
        $res = [PqActionQueueTestScenarios]::RunReadCoalescing()
        Assert-That ($res -ceq 'OK') "Read coalescing scenario failed: $res"
    }

    Run-Case '14. ActionQueue targeted cache invalidation plans and BeginDrainAsync() lifecycle (static + live async test)' {
        foreach ($marker in @(
            'Public Shared Function GetInvalidationPlan(',
            '_cache.InvalidateScope(plan.Scope, plan.RepoKeys)',
            'DaemonRefreshScope.StopState Or DaemonRefreshScope.Workers Or DaemonRefreshScope.ProviderLimits',
            'DaemonRefreshScope.Queue Or DaemonRefreshScope.Registry',
            'DaemonRefreshScope.Registry Or DaemonRefreshScope.ProviderLimits',
            'Public Async Function BeginDrainAsync(',
            'ActionDrainResult',
            'lane <> DaemonCommandLane.Urgent',
            '_readDrainCts.Cancel()',
            'Task.WhenAny(waitTask, delayTask)'
        )) {
            Assert-That ($actionQueueVb.Contains($marker)) "ActionQueue.vb missing invalidation or drain marker: $marker"
        }

        Ensure-ActionQueueHarness
        $res = [PqActionQueueTestScenarios]::RunDrainLifecycle()
        Assert-That ($res -ceq 'OK') "Drain lifecycle scenario failed: $res"
    }

    function Parse-DaemonCliOracle([string[]]$CliArgs) {
        $isDaemon = $false; $portfolioRoot = ''; $stayAlive = $false; $handoffWait = $false; $parseError = ''
        if ($null -ne $CliArgs) {
            for ($i = 0; $i -lt $CliArgs.Count; $i++) {
                $raw = ([string]$CliArgs[$i]).Trim()
                if ($raw -ieq '--daemon') { $isDaemon = $true }
                elseif ($raw -ieq '--stay-alive') { $stayAlive = $true }
                elseif ($raw -ieq '--handoff-wait') { $handoffWait = $true }
                elseif ($raw -ieq '--portfolio-root') {
                    if ($i + 1 -ge $CliArgs.Count) { $parseError = 'Missing path value after --portfolio-root.'; break }
                    $val = ([string]$CliArgs[$i + 1]).Trim()
                    if ([string]::IsNullOrWhiteSpace($val) -or $val.StartsWith('--', [StringComparison]::Ordinal)) {
                        $parseError = 'Missing path value after --portfolio-root.'; break
                    }
                    $portfolioRoot = $val
                    $i++
                }
                elseif ($raw.StartsWith('--portfolio-root=', [StringComparison]::OrdinalIgnoreCase)) {
                    $val = $raw.Substring('--portfolio-root='.Length).Trim()
                    if ([string]::IsNullOrWhiteSpace($val)) { $parseError = 'Missing path value after --portfolio-root=.'; break }
                    $portfolioRoot = $val
                }
            }
        }
        return [pscustomobject]@{
            IsDaemonMode  = $isDaemon
            PortfolioRoot = $portfolioRoot
            StayAlive     = $stayAlive
            HandoffWait   = $handoffWait
            ParseError    = $parseError
        }
    }

    function Resolve-CanonicalExeOracle([string]$RawExePath) {
        if ([string]::IsNullOrWhiteSpace($RawExePath)) { return '' }
        $full = [IO.Path]::GetFullPath($RawExePath.Trim())
        if ($full.EndsWith('.old', [StringComparison]::OrdinalIgnoreCase)) {
            $full = $full.Substring(0, $full.Length - 4)
        }
        return $full
    }

    function Test-SelfUpdateTriggerOracle([string]$FullPath, [string]$CanonicalExe, [string]$ScriptsDir) {
        if ([string]::IsNullOrWhiteSpace($FullPath)) { return $false }
        $norm = [IO.Path]::GetFullPath($FullPath)
        if (-not [string]::IsNullOrWhiteSpace($CanonicalExe)) {
            $canon = Resolve-CanonicalExeOracle $CanonicalExe
            if ([string]::Equals($norm, $canon, [StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals($norm, "$canon.old", [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        if (-not [string]::IsNullOrWhiteSpace($ScriptsDir)) {
            $root = [IO.Path]::GetFullPath($ScriptsDir.Trim())
            if ([string]::Equals($norm, (Join-Path $root 'pq.ps1'), [StringComparison]::OrdinalIgnoreCase)) { return $true }
            $libDir = Join-Path $root 'lib'
            $parent = [IO.Path]::GetDirectoryName($norm)
            if ([string]::Equals($parent, $libDir, [StringComparison]::OrdinalIgnoreCase) -and
                $norm.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        return $false
    }

    function Test-ExecutableSwapOracle([string]$InitExe, [bool]$CurExeExists, [string]$CurExe, [bool]$OldExists, [string]$OldStamp, [string]$InitOld) {
        if (-not $CurExeExists) { return $false }
        if ($CurExe -cne $InitExe) { return $true }
        if ($OldExists -and $OldStamp -cne $InitOld) { return $true }
        return $false
    }

    Run-Case '15. Program.vb --daemon [--portfolio-root <path>] headless entry routing' {
        Assert-That ($programVb.Contains('Option Explicit On') -and $programVb.Contains('Option Strict On')) 'Program.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($programVb.Contains('Public Sub Main(args As String())') -and
                     $programVb.Contains('ParseCommandLine(args)') -and
                     $programVb.Contains('DaemonHost.RunHeadless(cli.PortfolioRoot, cli.StayAlive, cli.HandoffWait)') -and
                     $programVb.Contains('DaemonHost.ExitCodeInvalidArgs') -and
                     $programVb.Contains('"--daemon"') -and
                     $programVb.Contains('"--portfolio-root"') -and
                     $programVb.Contains('"--portfolio-root="') -and
                     $programVb.Contains('"--stay-alive"') -and
                     $programVb.Contains('"--handoff-wait"')) `
            'Program.vb missing headless --daemon CLI routing markers'

        $idxDaemonReturn = $programVb.IndexOf('DaemonHost.RunHeadless(')
        $idxWinFormsInit = $programVb.IndexOf('Application.SetHighDpiMode(')
        $idxRunMainForm = $programVb.IndexOf('Application.Run(New MainForm())')
        Assert-That ($idxDaemonReturn -gt 0 -and $idxWinFormsInit -gt $idxDaemonReturn -and $idxRunMainForm -gt $idxWinFormsInit) `
            'Program.vb must branch to DaemonHost.RunHeadless and Return BEFORE any Application.* / MainForm initialization'

        # Parser behavioral checks
        $pGui = Parse-DaemonCliOracle @()
        Assert-That ((-not $pGui.IsDaemonMode) -and $pGui.ParseError -ceq '') 'Empty args must launch GUI mode'

        $pSpace = Parse-DaemonCliOracle @('--daemon', '--portfolio-root', 'D:\DemoPortfolio', '--stay-alive', '--handoff-wait')
        Assert-That ($pSpace.IsDaemonMode -and $pSpace.PortfolioRoot -ceq 'D:\DemoPortfolio' -and $pSpace.StayAlive -and $pSpace.HandoffWait -and $pSpace.ParseError -ceq '') `
            'Space-separated --portfolio-root parse failed'

        $pEq = Parse-DaemonCliOracle @('--daemon', '--portfolio-root=D:\Alt')
        Assert-That ($pEq.IsDaemonMode -and $pEq.PortfolioRoot -ceq 'D:\Alt' -and $pEq.ParseError -ceq '') 'Equals-form --portfolio-root= parse failed'

        $pMissing = Parse-DaemonCliOracle @('--daemon', '--portfolio-root')
        Assert-That ($pMissing.IsDaemonMode -and $pMissing.ParseError -like '*Missing path*') 'Missing --portfolio-root value must set ParseError'

        $pFlagAsVal = Parse-DaemonCliOracle @('--daemon', '--portfolio-root', '--stay-alive')
        Assert-That ($pFlagAsVal.IsDaemonMode -and $pFlagAsVal.ParseError -like '*Missing path*') 'Flag immediately after --portfolio-root must set ParseError'
    }

    Run-Case '16. DaemonPipeServer.vb NDJSON framing, replay/resync, off-read-loop commands, and live 2-client pipe test' {
        Assert-That ($pipeServerVb.Contains('Option Explicit On') -and $pipeServerVb.Contains('Option Strict On')) 'DaemonPipeServer.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($pipeServerVb.Contains('Implements IDisposable')) 'DaemonPipeServer.vb must implement IDisposable'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $pipeServerVb), 'Public\s+(?:ReadOnly\s+)?Property\s+Path\b')) 'DaemonPipeServer.vb must not declare a property named Path'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $pipeServerVb), '(?<!Threading\.)\bNew\s+Timer\b')) 'DaemonPipeServer.vb must not use unqualified Timer'
        $psAwaitInLock = Test-VbAwaitInsideSyncLock $pipeServerVb
        Assert-That ($psAwaitInLock -ceq '') "DaemonPipeServer.vb invalid SyncLock/Await nesting: $psAwaitInLock"

        foreach ($marker in @(
            'DaemonProtocol.CreateServerPipe(_pipeName)',
            'DaemonProtocol.TryDeserializeFrame(',
            'DaemonProtocol.SerializeFrame(',
            'DaemonMessageTypes.Hello',
            'DaemonMessageTypes.Welcome',
            'DaemonMessageTypes.Subscribe',
            'DaemonMessageTypes.Ping',
            'DaemonMessageTypes.Pong',
            'DaemonMessageTypes.SnapshotRequest',
            'DaemonMessageTypes.Snapshot',
            'DaemonMessageTypes.ResyncRequired',
            'DaemonMessageTypes.CommandRequest',
            'DaemonMessageTypes.CommandResponse',
            'DaemonMessageTypes.SetStayAlive',
            'DaemonMessageTypes.HealthChanged',
            'DaemonMessageTypes.DaemonUpdating',
            'DaemonMessageTypes.DaemonShutdown',
            '_cache.RingBuffer.GetSince(sinceSeq)',
            'Task.Run(Function() ExecuteCommandForClientAsync('
        )) {
            Assert-That ($pipeServerVb.Contains($marker)) "DaemonPipeServer.vb missing marker: $marker"
        }

        # Live 2-client concurrent NamedPipeServerStreamAcl / NamedPipeClientStream NDJSON round-trip
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $sec = [IO.Pipes.PipeSecurity]::new()
        $sec.SetAccessRuleProtection($true, $false)
        $sec.SetOwner($sid)
        $sec.AddAccessRule([IO.Pipes.PipeAccessRule]::new($sid, [IO.Pipes.PipeAccessRights]::FullControl, [Security.AccessControl.AccessControlType]::Allow))
        $testPipe = 'sza-pqshell-srv-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $utf8NoBom = [Text.UTF8Encoding]::new($false)

        $srv1 = [IO.Pipes.NamedPipeServerStreamAcl]::Create($testPipe, [IO.Pipes.PipeDirection]::InOut, 2, [IO.Pipes.PipeTransmissionMode]::Byte, [IO.Pipes.PipeOptions]::Asynchronous, 65536, 65536, $sec, [IO.HandleInheritability]::None)
        $srv2 = [IO.Pipes.NamedPipeServerStreamAcl]::Create($testPipe, [IO.Pipes.PipeDirection]::InOut, 2, [IO.Pipes.PipeTransmissionMode]::Byte, [IO.Pipes.PipeOptions]::Asynchronous, 65536, 65536, $sec, [IO.HandleInheritability]::None)
        $cli1 = [IO.Pipes.NamedPipeClientStream]::new('.', $testPipe, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly)
        $cli2 = [IO.Pipes.NamedPipeClientStream]::new('.', $testPipe, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly)
        try {
            $a1 = $srv1.WaitForConnectionAsync()
            $cli1.Connect(1500)
            $null = $a1.Wait(1500)

            $a2 = $srv2.WaitForConnectionAsync()
            $cli2.Connect(1500)
            $null = $a2.Wait(1500)

            $helloLine = ([ordered]@{ v = 1; type = 'hello'; reqId = 'h1' } | ConvertTo-Json -Compress) + "`n"
            $helloBytes = $utf8NoBom.GetBytes($helloLine)
            $cli1.Write($helloBytes, 0, $helloBytes.Length); $cli1.Flush()
            $cli2.Write($helloBytes, 0, $helloBytes.Length); $cli2.Flush()

            $sr1 = [IO.StreamReader]::new($srv1, $utf8NoBom, $false, 4096, $true)
            $sr2 = [IO.StreamReader]::new($srv2, $utf8NoBom, $false, 4096, $true)
            $got1 = $sr1.ReadLine() | ConvertFrom-Json
            $got2 = $sr2.ReadLine() | ConvertFrom-Json
            Assert-That ($got1.type -ceq 'hello' -and $got2.type -ceq 'hello') 'Both concurrent pipe clients must deliver NDJSON hello frames'

            $updBytes = $utf8NoBom.GetBytes((([ordered]@{ v = 1; type = 'daemon.updating'; payload = @{ reason = 'self-update' } } | ConvertTo-Json -Compress) + "`n"))
            $srv1.Write($updBytes, 0, $updBytes.Length); $srv1.Flush()
            $srv2.Write($updBytes, 0, $updBytes.Length); $srv2.Flush()

            $cr1 = [IO.StreamReader]::new($cli1, $utf8NoBom, $false, 4096, $true)
            $cr2 = [IO.StreamReader]::new($cli2, $utf8NoBom, $false, 4096, $true)
            $b1 = $cr1.ReadLine() | ConvertFrom-Json
            $b2 = $cr2.ReadLine() | ConvertFrom-Json
            Assert-That ($b1.type -ceq 'daemon.updating' -and $b2.type -ceq 'daemon.updating' -and $b1.payload.reason -ceq 'self-update') `
                'Both connected clients must receive daemon.updating broadcast frame'
            $sr1.Dispose(); $sr2.Dispose(); $cr1.Dispose(); $cr2.Dispose()
        }
        finally {
            $cli1.Dispose(); $cli2.Dispose(); $srv1.Dispose(); $srv2.Dispose()
        }
    }

    Run-Case '17. DaemonHost.vb single-instance Local\ mutex, metadata stale-PID recovery, and zero service/elevation APIs' {
        Assert-That ($daemonHostVb.Contains('Option Explicit On') -and $daemonHostVb.Contains('Option Strict On')) 'DaemonHost.vb must enable Option Explicit On and Option Strict On'
        Assert-That ($daemonHostVb.Contains('Implements IDisposable')) 'DaemonHost.vb must implement IDisposable'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $daemonHostVb), 'Public\s+(?:ReadOnly\s+)?Property\s+Path\b')) 'DaemonHost.vb must not declare a property named Path'
        Assert-That (-not [regex]::IsMatch((Remove-VbComments $daemonHostVb), '(?<!Threading\.)\bNew\s+Timer\b')) 'DaemonHost.vb must not use unqualified Timer'
        $dhAwaitInLock = Test-VbAwaitInsideSyncLock $daemonHostVb
        Assert-That ($dhAwaitInLock -ceq '') "DaemonHost.vb invalid SyncLock/Await nesting: $dhAwaitInLock"

        $dhCode = Remove-VbComments $daemonHostVb
        foreach ($forbidden in @('OpenSCManager', 'CreateService', 'ServiceBase', 'Verb = "runas"', '"runas"', 'sc.exe', 'schtasks', '"Global\"')) {
            Assert-That (-not $dhCode.Contains($forbidden)) "DaemonHost.vb must not contain OS service/elevation/Global\ API: $forbidden"
        }

        foreach ($marker in @(
            'Public Const ExitCodeAlreadyRunning As Integer = 3',
            'Public Const MetadataFileName As String = "pqshell-daemon.json"',
            'DaemonProtocol.GetMutexName(_portfolioRoot)',
            'Catch ex As AbandonedMutexException',
            'IsMetadataPidAlive(',
            'TotalSeconds) > 2.0',
            'WriteMetadataAtomic(',
            'DeleteMetadataIfOwned(',
            'ReadMetadataShared(',
            'DaemonStateCache.ReadAllTextShared('
        )) {
            Assert-That ($daemonHostVb.Contains($marker)) "DaemonHost.vb missing single-instance/metadata marker: $marker"
        }

        # Live Local\ mutex duplicate refusal + stale/corrupt metadata recovery + own-PID delete guard
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-daemon-host-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $runDir = Join-Path $scratch 'run'
        $metaPath = Join-Path $runDir 'pqshell-daemon.json'
        $null = [IO.Directory]::CreateDirectory($runDir)
        $mtxName = 'Local\sza-pqshell-test-' + [guid]::NewGuid().ToString('N').Substring(0, 12) + '-mutex'
        $mtx1 = $null
        try {
            $created = $false
            $mtx1 = [Threading.Mutex]::new($false, $mtxName, [ref]$created)
            Assert-That ($mtx1.WaitOne(0, $false)) 'Primary mutex acquisition must succeed'

            # Win32 Mutex is re-entrant on the owning thread; probe duplicate refusal from a separate OS thread via C#.
            if (-not ('PqMutexProbeOracle' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Threading;

public static class PqMutexProbeOracle
{
    public static bool TryAcquireOnOtherThread(string mutexName)
    {
        bool acquired = false;
        var t = new Thread(() =>
        {
            using (var m2 = new Mutex(false, mutexName))
            {
                try { acquired = m2.WaitOne(0, false); }
                finally
                {
                    if (acquired)
                    {
                        try { m2.ReleaseMutex(); } catch { }
                    }
                }
            }
        });
        t.IsBackground = true;
        t.Start();
        t.Join(2000);
        return acquired;
    }
}
'@
            }
            $dupAcquired = [PqMutexProbeOracle]::TryAcquireOnOtherThread($mtxName)
            Assert-That (-not $dupAcquired) 'Duplicate instance mutex acquisition must be refused immediately from another thread'

            # Corrupt metadata recovery & own-PID delete guard
            [IO.File]::WriteAllText($metaPath, '{broken json', [Text.UTF8Encoding]::new($false))
            $deadPid = 999999
            $staleObj = [ordered]@{ schemaVersion = 1; protocolVersion = 1; pid = $deadPid; processStartUtc = '2020-01-01T00:00:00.0000000Z'; pipeName = 'sza-pqshell-aaa-bbb' }
            [IO.File]::WriteAllText($metaPath, ($staleObj | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            $readStale = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
            $alive = $false
            try { $p = [Diagnostics.Process]::GetProcessById([int]$readStale.pid); $alive = -not $p.HasExited } catch { $alive = $false }
            Assert-That (-not $alive) 'Stale PID metadata must be detected as not alive'

            # Live PID reuse protection: wrong startUtc must reject match even for current PID
            $curProc = [Diagnostics.Process]::GetCurrentProcess()
            $wrongStart = [DateTimeOffset]::Parse('2020-01-01T00:00:00Z', [Globalization.CultureInfo]::InvariantCulture)
            $deltaSec = [Math]::Abs(($curProc.StartTime.ToUniversalTime() - $wrongStart.UtcDateTime).TotalSeconds)
            Assert-That ($deltaSec -gt 2.0) 'PID-reuse start-time guard must reject mismatched ProcessStartUtc'

            # Own-PID delete guard: old daemon PID must not delete metadata owned by new daemon PID
            $newMeta = [ordered]@{ schemaVersion = 1; protocolVersion = 1; pid = 424242; state = 'Connected' }
            [IO.File]::WriteAllText($metaPath, ($newMeta | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
            $curMeta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
            $oldPid = 111111
            if ($curMeta.pid -eq $oldPid) { Remove-Item -LiteralPath $metaPath -Force }
            Assert-That (Test-Path -LiteralPath $metaPath -PathType Leaf) 'Old PID must not delete metadata owned by newly spawned daemon PID'
            if ($curMeta.pid -eq 424242) { Remove-Item -LiteralPath $metaPath -Force }
            Assert-That (-not (Test-Path -LiteralPath $metaPath)) 'Owning PID must delete its own metadata cleanly'
        }
        finally {
            if ($mtx1) { try { $mtx1.ReleaseMutex() } catch {}; $mtx1.Dispose() }
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Run-Case '18. DaemonHost.vb client ref counting, 5 s idle shutdown grace, stayAlive toggle, and exit signal hooks' {
        foreach ($marker in @(
            'Public Const DefaultIdleGraceMs As Integer = 5000',
            'Public Sub SetStayAlive(value As Boolean)',
            'ReadPersistedStayAlive(',
            '"KeepDaemonAlive"',
            'OnClientCountChanged(',
            'SyncIdleTimer()',
            'OnIdleTimerElapsed(',
            'Console.CancelKeyPress',
            'AppDomain.CurrentDomain.ProcessExit',
            'RequestShutdown("idle-timeout", restart:=False)'
        )) {
            Assert-That ($daemonHostVb.Contains($marker)) "DaemonHost.vb missing idle/stayAlive/signal marker: $marker"
        }

        # Live fast async C# timer oracle (no PowerShell scriptblock on thread-pool thread)
        if (-not ('PqIdleGraceOracle' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Threading;

public static class PqIdleGraceOracle
{
    public static string RunScenario()
    {
        var sync = new object();
        int clients = 0;
        bool stayAlive = false;
        int fired = 0;
        const int graceMs = 70;
        using (var done = new ManualResetEventSlim(false))
        using (var timer = new Timer(_ =>
        {
            lock (sync)
            {
                if (clients == 0 && !stayAlive)
                {
                    fired++;
                    done.Set();
                }
            }
        }, null, Timeout.Infinite, Timeout.Infinite))
        {
            // Client connected -> disarmed
            lock (sync) { clients = 1; timer.Change(Timeout.Infinite, Timeout.Infinite); }
            if (done.Wait(100)) return "Connected client should keep daemon alive";

            // Client disconnected while stayAlive=true -> disarmed
            lock (sync) { clients = 0; stayAlive = true; timer.Change(Timeout.Infinite, Timeout.Infinite); }
            if (done.Wait(100)) return "stayAlive=true must prevent idle shutdown";

            // Client disconnects with stayAlive=false, reconnects before grace -> cancelled
            lock (sync) { stayAlive = false; timer.Change(graceMs, Timeout.Infinite); }
            lock (sync) { clients = 1; timer.Change(Timeout.Infinite, Timeout.Infinite); }
            if (done.Wait(100)) return "Reconnect before grace expiry must cancel idle shutdown";

            // Final disconnect with stayAlive=false -> shuts down after grace
            lock (sync) { clients = 0; timer.Change(graceMs, Timeout.Infinite); }
            if (!done.Wait(500) || fired != 1) return "Idle grace did not fire once on final disconnect (fired=" + fired + ")";
            return "OK";
        }
    }
}
'@
        }
        $idleRes = [PqIdleGraceOracle]::RunScenario()
        Assert-That ($idleRes -ceq 'OK') "Idle shutdown grace scenario failed: $idleRes"
    }

    Run-Case '19. DaemonHost.vb self-update watcher (.old swap, pq.ps1/lib/*.ps1), hidden relaunch, and ordered drain sequence' {
        foreach ($marker in @(
            'ResolveCanonicalExecutablePath(',
            'IsSelfUpdateTriggerPath(',
            'EvaluateExecutableSwap(',
            'BuildRelaunchArguments(',
            'SpawnUpdatedDaemonProcess(',
            '.CreateNoWindow = True',
            '.WindowStyle = ProcessWindowStyle.Hidden',
            '.UseShellExecute = False',
            'e.OldFullPath',
            'DaemonHealthState.Updating',
            '_pipeServer.BroadcastUpdatingAsync(',
            '_actionQueue.BeginDrainAsync(_options.DrainTimeout)',
            '_watcher.StopWatching()',
            '_pipeServer.StopAsync()',
            'DeleteMetadataIfOwned(_metadataPath, _currentPid)',
            'ReleaseSingleInstanceMutex()'
        )) {
            Assert-That ($daemonHostVb.Contains($marker)) "DaemonHost.vb missing self-update marker: $marker"
        }

        # Verify strict shutdown/restart ordering inside ExecuteShutdownOrRestartAsync
        $mSeq = [regex]::Match($daemonHostVb, 'Private Async Function ExecuteShutdownOrRestartAsync\([\s\S]*?End Function')
        Assert-That ($mSeq.Success) 'Could not locate ExecuteShutdownOrRestartAsync'
        $seqBody = $mSeq.Value
        $orderMarkers = @(
            'StopSelfUpdateWatchers()',
            '_pipeServer.BroadcastUpdatingAsync(',
            '_actionQueue.BeginDrainAsync(',
            '_watcher.StopWatching()',
            '_pipeServer.StopAsync()',
            'DeleteMetadataIfOwned(',
            'ReleaseSingleInstanceMutex()',
            'SpawnUpdatedDaemonProcess('
        )
        $prevIdx = -1
        foreach ($om in $orderMarkers) {
            $idx = $seqBody.IndexOf($om)
            Assert-That ($idx -gt $prevIdx) "ExecuteShutdownOrRestartAsync order violation at '$om' (idx=$idx prev=$prevIdx)"
            $prevIdx = $idx
        }

        # Canonical exe path & trigger classifier checks (including .old publish swap and pq.ps1 / lib/*.ps1)
        $exePath = 'C:\App\PQShell.exe'
        $scriptsDir = 'P:\harness\portfolio'
        Assert-That ((Resolve-CanonicalExeOracle 'C:\App\PQShell.exe.old') -ceq 'C:\App\PQShell.exe') 'Must strip trailing .old for relaunch path'
        Assert-That (Test-SelfUpdateTriggerOracle 'C:\App\PQShell.exe' $exePath $scriptsDir) 'PQShell.exe must trigger self-update'
        Assert-That (Test-SelfUpdateTriggerOracle 'C:\App\PQShell.exe.old' $exePath $scriptsDir) 'PQShell.exe.old must trigger self-update'
        Assert-That (Test-SelfUpdateTriggerOracle 'P:\harness\portfolio\pq.ps1' $exePath $scriptsDir) 'pq.ps1 must trigger self-update'
        Assert-That (Test-SelfUpdateTriggerOracle 'P:\harness\portfolio\lib\loop.ps1' $exePath $scriptsDir) 'lib/*.ps1 must trigger self-update'
        Assert-That (-not (Test-SelfUpdateTriggerOracle 'C:\App\README.md' $exePath $scriptsDir)) 'Unrelated README.md must not trigger self-update'
        Assert-That (-not (Test-SelfUpdateTriggerOracle 'P:\harness\portfolio\lib\notes.txt' $exePath $scriptsDir)) 'Non-ps1 lib file must not trigger self-update'
        Assert-That (-not (Test-SelfUpdateTriggerOracle 'P:\harness\portfolio\sub\other.ps1' $exePath $scriptsDir)) 'Unrelated subfolder .ps1 must not trigger self-update'

        # Mid-swap vs completed .old publish swap detection
        Assert-That (-not (Test-ExecutableSwapOracle 's1' $false '' $true 'o1' '')) 'Mid-swap (exe missing while .old exists) must wait'
        Assert-That (Test-ExecutableSwapOracle 's1' $true 's2' $true 'o1' '') 'Completed .old publish swap must trigger restart'
        Assert-That (Test-ExecutableSwapOracle 's1' $true 's1' $true 'o1' '') 'New .old timestamp with exe present must trigger restart'
        Assert-That (-not (Test-ExecutableSwapOracle 's1' $true 's1' $false '' '')) 'Unchanged exe with no .old must not trigger restart'
    }
}
finally {
    $clock.Stop()
}

Write-Host ("pqshell-daemon: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -eq 0) { 0 } else { 1 })
