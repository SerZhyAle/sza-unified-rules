<#
    What one launched child used (S0037, TASK-FLOW rule 23).

    Dot-sourced by run-spec-queue.ps1. One question, answered from files on disk after the child is gone: how many
    tokens did its session and its subagents use, and what is that at list price? (Get-PassUsage)
    It never invents a value: an answer that cannot be read is $null (absent in the journal row), never zero or a
    guess. The built disclosure of TASK-FLOW 0.20 was withdrawn in 0.36 (S0135): pq report counts what was closed
    without a build from the ledgers. #>

function Get-PassJsonProperty($Object, [string] $Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Read-PassPriceSnapshot {
    param([string] $Path = (Join-Path $PSScriptRoot 'model-prices.json'))
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop) }
    catch {
        if ($Path -eq (Join-Path $PSScriptRoot 'model-prices.json')) {
            $fallback = Join-Path $PSScriptRoot 'claude-prices.json'
            try { return (Get-Content -LiteralPath $fallback -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
        }
        return $null
    }
}

function Get-PassModelRates($Snapshot, [string] $Model) {
    # The longest model-id prefix wins, so claude-opus-5-5 is never priced as claude-opus-5.
    if ($null -eq $Snapshot -or [string]::IsNullOrWhiteSpace($Model)) { return $null }
    $best = $null
    foreach ($p in @($Snapshot.models.PSObject.Properties)) {
        if ($Model -eq $p.Name -or $Model.StartsWith($p.Name + '-', [StringComparison]::OrdinalIgnoreCase) -or
            $Model.StartsWith($p.Name + '@', [StringComparison]::OrdinalIgnoreCase)) {
            if ($null -eq $best -or $p.Name.Length -gt $best.Name.Length) { $best = $p }
        }
    }
    if ($null -eq $best) { return $null }
    return $best.Value
}

function Get-PassRequestCost {
    <# List price of one request in USD, or $null when any rate it needs is unknown. #>
    param($Snapshot, $Request)
    $rates = Get-PassModelRates $Snapshot $Request.model
    if ($null -eq $rates) { return $null }
    if ($Request.speed -and $Request.speed -ne 'standard') { return $null }
    $geo = 1.0
    if ($Request.geo -eq 'us') {
        $mult = Get-PassJsonProperty $Snapshot 'usGeoMultiplier'
        if ($null -eq $mult) { return $null }
        $geo = [double]$mult
    }
    elseif ($Request.geo -and $Request.geo -notin @('global', 'not_available')) { return $null }
    $promptTokens = $Request.input + $Request.cacheRead + $Request.cacheWrite
    $over = Get-PassJsonProperty $rates 'longPromptOver'
    if ($null -ne $over -and $promptTokens -gt [double]$over) {
        $longRates = Get-PassJsonProperty $rates 'long'
        if ($null -eq $longRates) { return $null }
        $rates = $longRates
    }
    $inRate = Get-PassJsonProperty $rates 'input'
    $outRate = Get-PassJsonProperty $rates 'output'
    if ($null -eq $inRate -or $null -eq $outRate) { return $null }
    $crRate = Get-PassJsonProperty $rates 'cacheRead'
    if ($Request.cacheRead -gt 0 -and $null -eq $crRate) { return $null }
    $cwCost = 0.0
    if ($Request.cacheWrite -gt 0) {
        $cwFlat = Get-PassJsonProperty $rates 'cacheWrite'
        if ($Request.cacheWriteSplit) {
            $r5 = Get-PassJsonProperty $rates 'cacheWrite5m'
            $r1 = Get-PassJsonProperty $rates 'cacheWrite1h'
            if ($Request.cacheWrite5m -gt 0) {
                if ($null -ne $r5) { $cwCost += $Request.cacheWrite5m * [double]$r5 }
                elseif ($null -ne $cwFlat) { $cwCost += $Request.cacheWrite5m * [double]$cwFlat }
                else { return $null }
            }
            if ($Request.cacheWrite1h -gt 0) {
                if ($null -ne $r1) { $cwCost += $Request.cacheWrite1h * [double]$r1 }
                elseif ($null -ne $cwFlat) { $cwCost += $Request.cacheWrite1h * [double]$cwFlat }
                else { return $null }
            }
        } else {
            if ($null -ne $cwFlat) { $cwCost += $Request.cacheWrite * [double]$cwFlat }
            else { return $null }
        }
    }
    $crCost = if ($Request.cacheRead -gt 0) { $Request.cacheRead * [double]$crRate } else { 0.0 }
    $usd = ($Request.input * [double]$inRate + $Request.output * [double]$outRate + $crCost + $cwCost) / 1000000.0
    return $usd * $geo
}

function Get-PassAggregateCost {
    <# List price of an aggregated token count in USD, or $null when any rate it needs is unknown. #>
    param(
        $Snapshot,
        [string] $Model,
        [int64] $InputTokens,
        [int64] $OutputTokens,
        [int64] $CacheRead = 0,
        [int64] $CacheWrite = 0
    )
    if ($null -eq $Snapshot -or [string]::IsNullOrWhiteSpace($Model)) { return $null }
    $req = [ordered]@{
        model           = $Model
        input           = $InputTokens
        output          = $OutputTokens
        cacheRead       = $CacheRead
        cacheWrite      = $CacheWrite
        cacheWrite5m    = [int64]0
        cacheWrite1h    = [int64]0
        cacheWriteSplit = $false
        speed           = 'standard'
        geo             = 'global'
    }
    return (Get-PassRequestCost -Snapshot $Snapshot -Request $req)
}

function Get-PassUsage {
    <#
        Token usage of one launched session: its transcript plus every subagent file under
        <session-id>/subagents/, counted once per distinct requestId (the CLI repeats one response's usage on
        each of its content blocks; the largest value seen per field is kept, as tools/mine-agent-transcripts.py
        does). Returns @{ usage; costUsd; priceAsOf }, or $null when there is no transcript to read - the row
        then carries no usage, which reads as unknown.
    #>
    param([string] $TranscriptPath, [string] $SessionId, $Snapshot = (Read-PassPriceSnapshot))
    if (-not $TranscriptPath -or -not (Test-Path -LiteralPath $TranscriptPath -PathType Leaf)) { return $null }
    $files = [Collections.Generic.List[string]]::new()
    $files.Add($TranscriptPath)
    $sessionDir = Join-Path (Split-Path -Parent $TranscriptPath) ([IO.Path]::GetFileNameWithoutExtension($TranscriptPath))
    $subDir = Join-Path $sessionDir 'subagents'
    if (Test-Path -LiteralPath $subDir -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $subDir -Filter '*.jsonl' -File -Recurse -ErrorAction SilentlyContinue)) { $files.Add($f.FullName) }
    }

    $complete = $true
    $hasDroppedOrCorrupt = $false
    $requests = [ordered]@{}
    foreach ($file in $files) {
        $lines = $null
        try {
            $stream = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite')
            try { $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8); $lines = $reader.ReadToEnd() -split "`r?`n"; $reader.Dispose() }
            finally { $stream.Dispose() }
        } catch { $complete = $false; $hasDroppedOrCorrupt = $true; continue }
        foreach ($line in $lines) {
            if ($line -notmatch '"usage"' -or $line -notmatch '"type"\s*:\s*"assistant"') { continue }
            $rec = $null
            try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { $complete = $false; $hasDroppedOrCorrupt = $true; continue }
            if ([string](Get-PassJsonProperty $rec 'type') -ne 'assistant') { continue }
            $msg = Get-PassJsonProperty $rec 'message'
            $u = Get-PassJsonProperty $msg 'usage'
            if ($null -eq $u) { continue }
            $model = [string](Get-PassJsonProperty $msg 'model')
            if ($model -eq '<synthetic>') { continue }
            $rid = [string](Get-PassJsonProperty $rec 'requestId')
            if ([string]::IsNullOrWhiteSpace($rid)) {
                $complete = $false
                $mid = [string](Get-PassJsonProperty $msg 'id')
                if (-not [string]::IsNullOrWhiteSpace($mid)) {
                    $rid = 'msg:' + $mid
                } else {
                    $ts = [string](Get-PassJsonProperty $rec 'timestamp')
                    $outTok = [int64](Get-PassJsonProperty $u 'output_tokens')
                    if (-not [string]::IsNullOrWhiteSpace($ts)) {
                        $rid = "ts:$ts|$model|$outTok"
                    } else {
                        $hasDroppedOrCorrupt = $true
                        continue
                    }
                }
            }
            $cc = Get-PassJsonProperty $u 'cache_creation'
            $cur = [ordered]@{
                model           = $model
                input           = [int64](Get-PassJsonProperty $u 'input_tokens')
                output          = [int64](Get-PassJsonProperty $u 'output_tokens')
                cacheRead       = [int64](Get-PassJsonProperty $u 'cache_read_input_tokens')
                cacheWrite      = [int64](Get-PassJsonProperty $u 'cache_creation_input_tokens')
                cacheWrite5m    = [int64](Get-PassJsonProperty $cc 'ephemeral_5m_input_tokens')
                cacheWrite1h    = [int64](Get-PassJsonProperty $cc 'ephemeral_1h_input_tokens')
                cacheWriteSplit = ($null -ne $cc)
                speed           = [string](Get-PassJsonProperty $u 'speed')
                geo             = [string](Get-PassJsonProperty $u 'inference_geo')
            }
            if ($requests.Contains($rid)) {
                $prev = $requests[$rid]
                foreach ($k in @('input', 'output', 'cacheRead', 'cacheWrite', 'cacheWrite5m', 'cacheWrite1h')) {
                    if ($cur[$k] -gt $prev[$k]) { $prev[$k] = $cur[$k] }
                }
                if ($cur.cacheWriteSplit) { $prev.cacheWriteSplit = $true }
            } else {
                $requests[$rid] = $cur
            }
        }
    }

    $sum = [ordered]@{ input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite = [int64]0 }
    $models = [Collections.Generic.List[string]]::new()
    $cost = 0.0
    $priced = ($null -ne $Snapshot)
    foreach ($r in $requests.Values) {
        foreach ($k in @($sum.Keys)) { $sum[$k] += $r[$k] }
        if ($r.model -and -not $models.Contains($r.model)) { $models.Add($r.model) }
        if ($priced) {
            $c = Get-PassRequestCost -Snapshot $Snapshot -Request $r
            if ($null -eq $c) { $priced = $false } else { $cost += $c }
        }
    }
    $usage = [ordered]@{
        model      = ($models -join '+')
        input      = $sum.input
        output     = $sum.output
        cacheRead  = $sum.cacheRead
        cacheWrite = $sum.cacheWrite
        requests   = $requests.Count
        complete   = $complete
    }
    if ($SessionId) { $usage.session = $SessionId }
    $canPrice = ($priced -and -not $hasDroppedOrCorrupt -and $requests.Count -gt 0)
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($canPrice) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($canPrice) { [string]$Snapshot.priceAsOf } else { $null })
    }
}

function Get-CodexPassUsage {
    <#
        Token usage of one `codex exec` child. The log prints one bare total ("tokens used"), which does not
        split input from output, so the header's session id is read from the captured output and the split comes
        from the last token_count record of that session's rollout file. The rollout carries no request id, so
        the figure is complete=false (rule 23), and there is no price. $null when the output is not codex's or
        the rollout cannot be read: unknown, never zero. Subagent sessions have their own rollouts and are not
        counted.
    #>
    param(
        [string] $LogBody,
        [string] $SessionsRoot = $(Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }) 'sessions'),
        $Snapshot = (Read-PassPriceSnapshot)
    )
    # Anchored on the banner: the child's own answer and tool output may quote a "session id:" line.
    $header = [regex]::Match([string]$LogBody, '(?m)^OpenAI Codex v[^\n]*\n(?:(?!session id:)[^\n]*\n){0,15}?session id: ([0-9a-fA-F-]{36})\s*$')
    if (-not $header.Success -or -not (Test-Path -LiteralPath $SessionsRoot -PathType Container)) { return $null }
    $id = $header.Groups[1].Value
    $file = $null
    try {
        $opts = [System.IO.EnumerationOptions]::new()
        $opts.RecurseSubdirectories = $true
        $opts.IgnoreInaccessible = $true
        foreach ($path in [System.IO.Directory]::EnumerateFiles($SessionsRoot, "rollout-*-$id.jsonl", $opts)) {
            $file = $path
            break
        }
    } catch { return $null }
    if ($null -eq $file) { return $null }
    $total = $null
    $model = ''
    $seen = [Collections.Generic.HashSet[int64]]::new()
    $stream = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite')
    try {
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -notmatch '"type"\s*:\s*"(token_count|turn_context)"') { continue }
            try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
            $payload = Get-PassJsonProperty $rec 'payload'
            if ([string](Get-PassJsonProperty $rec 'type') -eq 'turn_context') {
                $m = [string](Get-PassJsonProperty $payload 'model')
                if ($m) { $model = $m }
                continue
            }
            $t = Get-PassJsonProperty (Get-PassJsonProperty $payload 'info') 'total_token_usage'
            if ($null -eq $t) { continue }
            $total = $t
            $null = $seen.Add([int64](Get-PassJsonProperty $t 'total_tokens'))
        }
    } finally { $stream.Dispose() }
    if ($null -eq $total) { return $null }
    # Codex counts cached tokens inside input_tokens; this object keeps them apart, as for claude.
    $cacheRead = [int64](Get-PassJsonProperty $total 'cached_input_tokens')
    $cacheWrite = [int64](Get-PassJsonProperty $total 'cache_write_input_tokens')
    $usage = [ordered]@{
        model      = $model
        input      = [Math]::Max([int64]0, [int64](Get-PassJsonProperty $total 'input_tokens') - $cacheRead - $cacheWrite)
        output     = [int64](Get-PassJsonProperty $total 'output_tokens')
        cacheRead  = $cacheRead
        cacheWrite = $cacheWrite
        requests   = $seen.Count
        complete   = $false
        session    = $id
    }
    $cost = Get-PassAggregateCost -Snapshot $Snapshot -Model $model -InputTokens $usage.input -OutputTokens $usage.output -CacheRead $usage.cacheRead -CacheWrite $usage.cacheWrite
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($null -ne $cost) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($null -ne $cost) { [string]$Snapshot.priceAsOf } else { $null })
    }
}

function Get-GeminiPassUsage {
    <#
        Token usage of one `agy --print` child. Its output carries the answer only; the counts are on the model
        records of the session transcript, brain/<conversation>/.system_generated/logs/transcript_full.jsonl.
        The runner does not know the conversation id, so the session is matched first by the per-pass lease/session
        UUID injected into USER_INPUT by Add-PassIdentityPrompt (-SessionId), falling back to a user input made
        after the launch naming this ticket and this repository; none, or more than one, is unknown. Compaction
        records (type=CHECKPOINT with null/absent model) are priced at the nearest preceding model record of the
        same session. complete=false: helper calls and subagent sessions leave no record there.
    #>
    param(
        [string] $TicketId,
        [string] $RepoRoot,
        [datetime] $Since,
        [string] $BrainRoot = $(Join-Path $HOME '.gemini/antigravity-cli/brain'),
        $Snapshot = (Read-PassPriceSnapshot),
        [string] $SessionId = ''
    )
    if (-not (Test-Path -LiteralPath $BrainRoot -PathType Container)) { return $null }
    $hasSession = -not [string]::IsNullOrWhiteSpace($SessionId)
    $hasFallbackKey = (-not [string]::IsNullOrWhiteSpace($TicketId) -and -not [string]::IsNullOrWhiteSpace($RepoRoot))
    if (-not $hasSession -and -not $hasFallbackKey) { return $null }
    $from = $Since.ToUniversalTime().AddSeconds(-5)
    $sessionPattern = if ($hasSession) { '(?<![\w-])' + [regex]::Escape($SessionId) + '(?![\w-])' } else { '' }
    $idPattern = if (-not [string]::IsNullOrWhiteSpace($TicketId)) { '(?<![\w-])' + [regex]::Escape($TicketId) + '(?![\w-])' } else { '' }
    $rootPattern = if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) { [regex]::Escape($RepoRoot.Replace('\', '/').TrimEnd('/')) + '(?![\w-])' } else { '' }
    $otherIdentityPattern = '(?:reserved under id|session id for [^\s]+ is) ([0-9a-fA-F-]{36})(?![\w-])'
    $bySession = [Collections.Generic.List[object]]::new()
    $byFallback = [Collections.Generic.List[object]]::new()
    foreach ($dir in [IO.Directory]::EnumerateDirectories($BrainRoot)) {
        $file = Join-Path $dir '.system_generated/logs/transcript_full.jsonl'
        if (-not [IO.File]::Exists($file) -or [IO.File]::GetLastWriteTimeUtc($file) -lt $from) { continue }
        try {
            $stream = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite')
            try {
                $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
                $first = $reader.ReadLine() | ConvertFrom-Json -ErrorAction Stop
                if ([string](Get-PassJsonProperty $first 'type') -ne 'USER_INPUT') { continue }
                $created = Get-PassJsonProperty $first 'created_at'
                if ($null -eq $created -or ([datetime]$created).ToUniversalTime() -lt $from) { continue }
                $asked = ([string](Get-PassJsonProperty $first 'content')).Replace('\', '/')
                $matchedSession = ($hasSession -and $asked -match $sessionPattern)
                $matchedFallback = $false
                if (-not $matchedSession -and $hasFallbackKey -and $asked -match $idPattern -and $asked -match $rootPattern) {
                    if (-not $hasSession) {
                        $matchedFallback = $true
                    } else {
                        $idHit = [regex]::Match($asked, $otherIdentityPattern)
                        if (-not $idHit.Success -or $idHit.Groups[1].Value -ieq $SessionId) {
                            $matchedFallback = $true
                        }
                    }
                }
                if (-not $matchedSession -and -not $matchedFallback) { continue }
                $records = [Collections.Generic.List[object]]::new()
                while ($null -ne ($line = $reader.ReadLine())) {
                    if ($line -notmatch '"input_tokens"') { continue }
                    try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
                    if ($null -ne (Get-PassJsonProperty $rec 'input_tokens')) { $records.Add($rec) }
                }
                $entry = @{ id = Split-Path -Leaf $dir; records = $records }
                if ($matchedSession) { $bySession.Add($entry) }
                else { $byFallback.Add($entry) }
            } finally { $stream.Dispose() }
        } catch { continue }
    }
    if ($hasSession -and $bySession.Count -gt 0) { $found = $bySession } else { $found = $byFallback }
    if ($found.Count -ne 1 -or $found[0].records.Count -eq 0) { return $null }
    $sum = [ordered]@{ input = [int64]0; output = [int64]0; cacheRead = [int64]0 }
    $models = [Collections.Generic.List[string]]::new()
    $firstModel = ''
    foreach ($r0 in $found[0].records) {
        $m0 = [string](Get-PassJsonProperty $r0 'model')
        if (-not [string]::IsNullOrWhiteSpace($m0)) { $firstModel = $m0; break }
    }
    $lastModel = ''
    $cost = 0.0
    $priced = ($null -ne $Snapshot)
    $pricedRecords = 0
    foreach ($rec in $found[0].records) {
        # input_tokens already leaves the cached tokens out, as this object does.
        $inTok = [int64](Get-PassJsonProperty $rec 'input_tokens')
        $outTok = [int64](Get-PassJsonProperty $rec 'output_tokens')
        $crTok = [int64](Get-PassJsonProperty $rec 'cache_read_tokens')
        $sum.input += $inTok
        $sum.output += $outTok
        $sum.cacheRead += $crTok
        $recType = [string](Get-PassJsonProperty $rec 'type')
        $m = [string](Get-PassJsonProperty $rec 'model')
        if (-not [string]::IsNullOrWhiteSpace($m)) {
            $lastModel = $m
            if (-not $models.Contains($m)) { $models.Add($m) }
        }
        $priceModel = $m
        if ([string]::IsNullOrWhiteSpace($priceModel) -and $recType -ceq 'CHECKPOINT') {
            $priceModel = if ($lastModel) { $lastModel } else { $firstModel }
        }
        if ($priced) {
            if (-not [string]::IsNullOrWhiteSpace($priceModel)) {
                $c = Get-PassAggregateCost -Snapshot $Snapshot -Model $priceModel -InputTokens $inTok -OutputTokens $outTok -CacheRead $crTok
                if ($null -eq $c) { $priced = $false } else { $cost += $c; $pricedRecords++ }
            }
            elseif ($recType -cne 'CHECKPOINT') {
                continue
            }
        }
    }
    $usage = [ordered]@{
        model     = ($models -join '+')
        input     = $sum.input
        output    = $sum.output
        cacheRead = $sum.cacheRead
        requests  = $found[0].records.Count
        complete  = $false
        session   = $found[0].id
    }
    $canPrice = ($priced -and $pricedRecords -gt 0)
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($canPrice) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($canPrice) { [string]$Snapshot.priceAsOf } else { $null })
    }
}

function Get-StorePassUsage {
    <#
        Token usage of one OpenCode (`gemini-plan`) or Muse Code (`muse`) child. Neither prints totals to bill from:
        store_usage.py reads the CLI's own session store and matches the pass by its lease id, else by ticket,
        repository and launch time. complete=false. $null when python is missing or no session matches: unknown,
        never zero. A model without a list price has no cost.
    #>
    param(
        [ValidateSet('opencode', 'muse')] [string] $Store,
        [string] $TicketId,
        [string] $RepoRoot,
        [datetime] $Since,
        [string] $SessionId = '',
        $Snapshot = (Read-PassPriceSnapshot)
    )
    $python = Get-Command python -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $python) { return $null }
    $epoch = [DateTimeOffset]::new($Since.ToUniversalTime()).ToUnixTimeSeconds()
    $arguments = @((Join-Path $PSScriptRoot 'store_usage.py'), '--store', $Store, '--since', [string]$epoch)
    if ($SessionId) { $arguments += @('--session', $SessionId) }
    if ($TicketId) { $arguments += @('--ticket', $TicketId) }
    if ($RepoRoot) { $arguments += @('--repo', $RepoRoot) }
    $text = (& $python.Source @arguments 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($text)) { return $null }
    try { $rec = $text | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    $usage = [ordered]@{
        model      = [string](Get-PassJsonProperty $rec 'model')
        input      = [int64](Get-PassJsonProperty $rec 'input')
        output     = [int64](Get-PassJsonProperty $rec 'output')
        cacheRead  = [int64](Get-PassJsonProperty $rec 'cacheRead')
        cacheWrite = [int64](Get-PassJsonProperty $rec 'cacheWrite')
        requests   = [int](Get-PassJsonProperty $rec 'requests')
        complete   = $false
        session    = [string](Get-PassJsonProperty $rec 'session')
    }
    $cost = Get-PassAggregateCost -Snapshot $Snapshot -Model $usage.model -InputTokens $usage.input -OutputTokens $usage.output -CacheRead $usage.cacheRead -CacheWrite $usage.cacheWrite
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($null -ne $cost) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($null -ne $cost) { [string]$Snapshot.priceAsOf } else { $null })
    }
}

function Get-MistralPassUsage {
    <#
        Token usage of one Mistral Vibe ACP child, read from the `[vibe] USAGE {...}` footer emitted by
        portfolio/vibe-acp-pass.ps1. Marked complete=false because ACP does not guarantee subagent or per-call
        request-id parity. Returns $null when absent or zero.
    #>
    param(
        [string] $LogBody,
        $Snapshot = (Read-PassPriceSnapshot)
    )
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $null }
    $matches = [regex]::Matches($LogBody, '(?m)^\[vibe\] USAGE (\{[^\r\n]+\})\s*$')
    if ($matches.Count -eq 0) { return $null }
    $rawJson = $matches[$matches.Count - 1].Groups[1].Value
    $rec = $null
    try { $rec = $rawJson | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    if ($null -eq $rec) { return $null }
    $inTok = [int64](Get-PassJsonProperty $rec 'input')
    $outTok = [int64](Get-PassJsonProperty $rec 'output')
    $crTok = [int64](Get-PassJsonProperty $rec 'cacheRead')
    $cwTok = [int64](Get-PassJsonProperty $rec 'cacheWrite')
    $reqs = [int](Get-PassJsonProperty $rec 'requests')
    if (($inTok + $outTok + $crTok + $cwTok) -le 0 -and $reqs -le 0) { return $null }
    $model = [string](Get-PassJsonProperty $rec 'model')
    $session = [string](Get-PassJsonProperty $rec 'session')
    $usage = [ordered]@{
        model      = $model
        input      = $inTok
        output     = $outTok
        cacheRead  = $crTok
        cacheWrite = $cwTok
        requests   = $reqs
        complete   = $false
    }
    if (-not [string]::IsNullOrWhiteSpace($session)) { $usage.session = $session }
    $cost = Get-PassAggregateCost -Snapshot $Snapshot -Model $model -InputTokens $inTok -OutputTokens $outTok -CacheRead $crTok -CacheWrite $cwTok
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($null -ne $cost) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($null -ne $cost) { [string]$Snapshot.priceAsOf } else { $null })
    }
}
