<#
    What one launched child used (S0037, TASK-FLOW rule 23).

    Dot-sourced by run-spec-queue.ps1. One question, answered from files on disk after the child is gone: how many
    tokens did its session and its subagents use, and what is that at list price? (Get-PassUsage)
    It never invents a value: an answer that cannot be read is $null (absent in the journal row), never zero or a
    guess. The built disclosure of TASK-FLOW 0.20 was withdrawn in 0.36 (S0135): pq report counts what was closed
    without a build from the ledgers. #>

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

function Get-PassJsonProperty($Object, [string] $Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Read-PassPriceSnapshot {
    param([string] $Path = (Join-Path $PSScriptRoot 'model-prices.json'))
    try { return (Get-SzaFileDoText -Path $Path | ConvertFrom-Json -ErrorAction Stop) }
    catch {
        if ($Path -eq (Join-Path $PSScriptRoot 'model-prices.json')) {
            $fallback = Join-Path $PSScriptRoot 'claude-prices.json'
            try { return (Get-SzaFileDoText -Path $fallback | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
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
    if (-not $TranscriptPath -or -not (Test-SzaFileDoPath -Path $TranscriptPath -PathType Leaf)) { return $null }
    $files = [Collections.Generic.List[string]]::new()
    $files.Add($TranscriptPath)
    $sessionDir = Join-Path (Split-Path -Parent $TranscriptPath) ([IO.Path]::GetFileNameWithoutExtension($TranscriptPath))
    $subDir = Join-Path $sessionDir 'subagents'
    if (Test-SzaFileDoPath -Path $subDir -PathType Container) {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $subDir -Filter '*.jsonl' -Recurse)) { $files.Add($f.FullName) }
    }

    $complete = $true
    $hasDroppedOrCorrupt = $false
    $requests = [ordered]@{}
    Add-SzaFileDoTextCache -Path ([string[]]@($files))
    foreach ($file in $files) {
        $lines = $null
        try {
            $lines = (Get-SzaFileDoText -Path $file -PreserveEol) -split "`r?`n"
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

function Get-ClaudeStreamJsonPassUsage {
    <#
        Token usage of one Claude-family session (claude, claude-api, zai) read from its captured
        FileDO session host `claude-stream-json` NDJSON log without reading CLI-private transcript files.
        Deduplicates `assistant` records identically to Get-PassUsage (requestId -> message.id -> uuid ->
        timestamp+model+output), keeping 5m/1h cache_creation splits and skipping `<synthetic>` models.
        Falls back to `result.modelUsage` / `result.usage` when no `assistant` usage records exist.
        Returns $null when absent or empty: unknown, never zero.
    #>
    param(
        [string] $LogBody,
        [string] $Model = '',
        [string] $SessionId = '',
        $Snapshot = (Read-PassPriceSnapshot)
    )
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $null }
    $detectedSessionId = ''
    $initModel = ''
    $complete = $true
    $hasDroppedOrCorrupt = $false
    $requests = [ordered]@{}
    $resultRecords = [Collections.Generic.List[object]]::new()

    foreach ($rawLine in ($LogBody -split "`r?`n")) {
        $line = ($rawLine -replace '^\[(stdout|stderr)\]\s*', '').Trim()
        if (-not $line -or -not $line.StartsWith('{')) { continue }
        $rec = $null
        try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($null -eq $rec) { continue }
        $recType = [string](Get-PassJsonProperty $rec 'type')
        $sid = [string](Get-PassJsonProperty $rec 'session_id')
        if (-not [string]::IsNullOrWhiteSpace($sid)) { $detectedSessionId = $sid }

        if ($recType -ceq 'system') {
            $sm = [string](Get-PassJsonProperty $rec 'model')
            if (-not [string]::IsNullOrWhiteSpace($sm) -and $sm -cne '<synthetic>') { $initModel = $sm }
            continue
        }

        if ($recType -ceq 'assistant') {
            $msg = Get-PassJsonProperty $rec 'message'
            $u = Get-PassJsonProperty $msg 'usage'
            if ($null -eq $u) { continue }
            $recModel = [string](Get-PassJsonProperty $msg 'model')
            if ($recModel -eq '<synthetic>') { continue }
            if (-not $recModel) { $recModel = if ($initModel) { $initModel } else { $Model } }
            $rid = [string](Get-PassJsonProperty $rec 'requestId')
            if ([string]::IsNullOrWhiteSpace($rid)) {
                $complete = $false
                $mid = [string](Get-PassJsonProperty $msg 'id')
                $uuid = [string](Get-PassJsonProperty $rec 'uuid')
                if (-not [string]::IsNullOrWhiteSpace($mid)) {
                    $rid = 'msg:' + $mid
                }
                elseif (-not [string]::IsNullOrWhiteSpace($uuid)) {
                    $rid = 'uuid:' + $uuid
                }
                else {
                    $ts = [string](Get-PassJsonProperty $rec 'timestamp')
                    $outTok = [int64](Get-PassJsonProperty $u 'output_tokens')
                    if (-not [string]::IsNullOrWhiteSpace($ts)) {
                        $rid = "ts:$ts|$recModel|$outTok"
                    }
                    else {
                        $hasDroppedOrCorrupt = $true
                        continue
                    }
                }
            }
            $cc = Get-PassJsonProperty $u 'cache_creation'
            $cur = [ordered]@{
                model           = $recModel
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
            }
            else {
                $requests[$rid] = $cur
            }
            continue
        }

        if ($recType -ceq 'result') {
            $resultRecords.Add($rec)
        }
    }

    $finalSession = if (-not [string]::IsNullOrWhiteSpace($detectedSessionId)) { $detectedSessionId } else { [string]$SessionId }

    if ($requests.Count -gt 0) {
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
        if (-not [string]::IsNullOrWhiteSpace($finalSession)) { $usage.session = $finalSession }
        $canPrice = ($priced -and -not $hasDroppedOrCorrupt -and $requests.Count -gt 0)
        return [ordered]@{
            usage     = $usage
            costUsd   = $(if ($canPrice) { [Math]::Round($cost, 4) } else { $null })
            priceAsOf = $(if ($canPrice) { [string]$Snapshot.priceAsOf } else { $null })
        }
    }

    if ($resultRecords.Count -eq 0) { return $null }

    $sum = [ordered]@{ input = [int64]0; output = [int64]0; cacheRead = [int64]0; cacheWrite = [int64]0 }
    $models = [Collections.Generic.List[string]]::new()
    $turns = 0
    $sawAnyUsage = $false
    $cost = 0.0
    $priced = ($null -ne $Snapshot)
    $cliCost = 0.0
    $hasCliCost = $false

    foreach ($rec in $resultRecords) {
        $numTurns = [int](Get-PassJsonProperty $rec 'num_turns')
        $turns += if ($numTurns -gt 0) { $numTurns } else { 1 }
        $tcUsd = Get-PassJsonProperty $rec 'total_cost_usd'
        if ($null -eq $tcUsd) { $tcUsd = Get-PassJsonProperty $rec 'cost_usd' }
        if ($null -ne $tcUsd) {
            $parsedTc = 0.0
            if ([double]::TryParse([string]$tcUsd, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedTc) -and [double]::IsFinite($parsedTc) -and $parsedTc -gt 0) {
                $cliCost += $parsedTc
                $hasCliCost = $true
            }
        }

        $mu = Get-PassJsonProperty $rec 'modelUsage'
        if ($null -ne $mu -and @($mu.PSObject.Properties).Count -gt 0) {
            foreach ($mp in $mu.PSObject.Properties) {
                $mName = [string]$mp.Name
                $mv = $mp.Value
                if ($null -eq $mv -or $mName -eq '<synthetic>') { continue }
                $inVal = Get-PassJsonProperty $mv 'inputTokens'; if ($null -eq $inVal) { $inVal = Get-PassJsonProperty $mv 'input_tokens' }
                $outVal = Get-PassJsonProperty $mv 'outputTokens'; if ($null -eq $outVal) { $outVal = Get-PassJsonProperty $mv 'output_tokens' }
                $crVal = Get-PassJsonProperty $mv 'cacheReadInputTokens'; if ($null -eq $crVal) { $crVal = Get-PassJsonProperty $mv 'cache_read_input_tokens' }
                $cwVal = Get-PassJsonProperty $mv 'cacheCreationInputTokens'; if ($null -eq $cwVal) { $cwVal = Get-PassJsonProperty $mv 'cache_creation_input_tokens' }
                $inTok = [int64]$inVal
                $outTok = [int64]$outVal
                $crTok = [int64]$crVal
                $cwTok = [int64]$cwVal
                $sawAnyUsage = $true
                $sum.input += $inTok
                $sum.output += $outTok
                $sum.cacheRead += $crTok
                $sum.cacheWrite += $cwTok
                if ($mName -and -not $models.Contains($mName)) { $models.Add($mName) }
                if ($priced) {
                    $cc = Get-PassJsonProperty $mv 'cache_creation'
                    $reqObj = [ordered]@{
                        model           = $mName
                        input           = $inTok
                        output          = $outTok
                        cacheRead       = $crTok
                        cacheWrite      = $cwTok
                        cacheWrite5m    = [int64](Get-PassJsonProperty $cc 'ephemeral_5m_input_tokens')
                        cacheWrite1h    = [int64](Get-PassJsonProperty $cc 'ephemeral_1h_input_tokens')
                        cacheWriteSplit = ($null -ne $cc)
                        speed           = 'standard'
                        geo             = 'global'
                    }
                    $c = Get-PassRequestCost -Snapshot $Snapshot -Request $reqObj
                    if ($null -eq $c) { $priced = $false } else { $cost += $c }
                }
                if (-not $hasCliCost) {
                    $muCost = Get-PassJsonProperty $mv 'costUSD'
                    if ($null -ne $muCost) {
                        $parsedMu = 0.0
                        if ([double]::TryParse([string]$muCost, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedMu) -and [double]::IsFinite($parsedMu) -and $parsedMu -gt 0) {
                            $cliCost += $parsedMu
                            $hasCliCost = $true
                        }
                    }
                }
            }
            continue
        }

        $u = Get-PassJsonProperty $rec 'usage'
        if ($null -ne $u) {
            $sawAnyUsage = $true
            $inTok = [int64](Get-PassJsonProperty $u 'input_tokens')
            $outTok = [int64](Get-PassJsonProperty $u 'output_tokens')
            $crTok = [int64](Get-PassJsonProperty $u 'cache_read_input_tokens')
            $cwTok = [int64](Get-PassJsonProperty $u 'cache_creation_input_tokens')
            $cc = Get-PassJsonProperty $u 'cache_creation'
            $rModel = if ($initModel) { $initModel } else { [string]$Model }
            $sum.input += $inTok
            $sum.output += $outTok
            $sum.cacheRead += $crTok
            $sum.cacheWrite += $cwTok
            if ($rModel -and -not $models.Contains($rModel)) { $models.Add($rModel) }
            if ($priced) {
                $reqObj = [ordered]@{
                    model           = $rModel
                    input           = $inTok
                    output          = $outTok
                    cacheRead       = $crTok
                    cacheWrite      = $cwTok
                    cacheWrite5m    = [int64](Get-PassJsonProperty $cc 'ephemeral_5m_input_tokens')
                    cacheWrite1h    = [int64](Get-PassJsonProperty $cc 'ephemeral_1h_input_tokens')
                    cacheWriteSplit = ($null -ne $cc)
                    speed           = [string](Get-PassJsonProperty $u 'speed')
                    geo             = [string](Get-PassJsonProperty $u 'inference_geo')
                }
                $c = Get-PassRequestCost -Snapshot $Snapshot -Request $reqObj
                if ($null -eq $c) { $priced = $false } else { $cost += $c }
            }
        }
    }

    if (-not $sawAnyUsage) { return $null }
    if (($sum.input + $sum.output + $sum.cacheRead + $sum.cacheWrite) -le 0 -and $turns -le 0) { return $null }
    $usage = [ordered]@{
        model      = ($models -join '+')
        input      = $sum.input
        output     = $sum.output
        cacheRead  = $sum.cacheRead
        cacheWrite = $sum.cacheWrite
        requests   = $turns
        complete   = $false
    }
    if (-not [string]::IsNullOrWhiteSpace($finalSession)) { $usage.session = $finalSession }

    $allClaudeModels = $true
    foreach ($m in $models) {
        if (-not [string]::IsNullOrWhiteSpace($m) -and $m -notmatch '^claude-') {
            $allClaudeModels = $false
            break
        }
    }
    if ($priced -and ($sum.input + $sum.output + $sum.cacheRead + $sum.cacheWrite) -gt 0) {
        return [ordered]@{
            usage     = $usage
            costUsd   = [Math]::Round($cost, 4)
            priceAsOf = [string]$Snapshot.priceAsOf
        }
    }
    if ($hasCliCost -and $allClaudeModels) {
        return [ordered]@{
            usage     = $usage
            costUsd   = [Math]::Round($cliCost, 4)
            priceAsOf = $null
        }
    }
    return [ordered]@{
        usage     = $usage
        costUsd   = $null
        priceAsOf = $null
    }
}

function Get-CodexJsonRpcPassUsage {
    <#
        Token usage of one Codex app-server session read from its captured FileDO session host JSON-RPC log.
        Strips optional `[stdout]` / `[stderr]` stream prefixes, reads `thread/tokenUsage/updated` notifications
        (supporting both camelCase and snake_case token keys), deduplicates repeated cumulative totals, keeps
        cached tokens separate from `input` (matching Get-CodexPassUsage), and prices from the local snapshot.
        Returns $null when no tokenUsage notification is present: unknown, never zero.
    #>
    param(
        [string] $LogBody,
        [string] $Model = '',
        $Snapshot = (Read-PassPriceSnapshot)
    )
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $null }
    $threadId = ''
    $detectedModel = ''
    $total = $null
    $seen = [Collections.Generic.HashSet[int64]]::new()
    foreach ($rawLine in ($LogBody -split "`r?`n")) {
        $line = $rawLine -replace '^\[(stdout|stderr)\]\s*', ''
        $line = $line.Trim()
        if (-not $line -or -not $line.StartsWith('{')) { continue }
        $rec = $null
        try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($null -eq $rec) { continue }
        $params = Get-PassJsonProperty $rec 'params'
        $result = Get-PassJsonProperty $rec 'result'
        if ($null -ne $params) {
            $pt = [string](Get-PassJsonProperty $params 'threadId')
            if (-not $pt) { $pt = [string](Get-PassJsonProperty $params 'thread_id') }
            if (-not $pt) { $pt = [string](Get-PassJsonProperty (Get-PassJsonProperty $params 'thread') 'id') }
            if ($pt) { $threadId = $pt }
            $pm = [string](Get-PassJsonProperty $params 'model')
            if (-not $pm) { $pm = [string](Get-PassJsonProperty (Get-PassJsonProperty $params 'thread') 'model') }
            if ($pm) { $detectedModel = $pm }
        }
        if ($null -ne $result) {
            $rt = [string](Get-PassJsonProperty (Get-PassJsonProperty $result 'thread') 'id')
            if (-not $rt) { $rt = [string](Get-PassJsonProperty $result 'threadId') }
            if ($rt) { $threadId = $rt }
            $rm = [string](Get-PassJsonProperty $result 'model')
            if (-not $rm) { $rm = [string](Get-PassJsonProperty (Get-PassJsonProperty $result 'thread') 'model') }
            if ($rm) { $detectedModel = $rm }
        }
        $method = [string](Get-PassJsonProperty $rec 'method')
        if ($method -cne 'thread/tokenUsage/updated' -or $null -eq $params) { continue }
        $usageObj = Get-PassJsonProperty $params 'tokenUsage'
        $totalObj = if ($null -ne $usageObj) { Get-PassJsonProperty $usageObj 'total' } else { Get-PassJsonProperty $params 'total' }
        if ($null -eq $totalObj) { continue }

        $rawInVal = Get-PassJsonProperty $totalObj 'inputTokens'
        if ($null -eq $rawInVal) { $rawInVal = Get-PassJsonProperty $totalObj 'input_tokens' }
        $rawIn = [int64]$rawInVal

        $crVal = Get-PassJsonProperty $totalObj 'cachedInputTokens'
        if ($null -eq $crVal) { $crVal = Get-PassJsonProperty $totalObj 'cached_input_tokens' }
        $cr = [int64]$crVal

        $cwVal = Get-PassJsonProperty $totalObj 'cacheWriteInputTokens'
        if ($null -eq $cwVal) { $cwVal = Get-PassJsonProperty $totalObj 'cache_write_input_tokens' }
        $cw = [int64]$cwVal

        $outVal = Get-PassJsonProperty $totalObj 'outputTokens'
        if ($null -eq $outVal) { $outVal = Get-PassJsonProperty $totalObj 'output_tokens' }
        $out = [int64]$outVal

        $totVal = Get-PassJsonProperty $totalObj 'totalTokens'
        if ($null -eq $totVal) { $totVal = Get-PassJsonProperty $totalObj 'total_tokens' }
        $tot = [int64]$totVal
        if ($tot -le 0) { $tot = $rawIn + $out }

        $total = [ordered]@{
            input      = $rawIn
            cacheRead  = $cr
            cacheWrite = $cw
            output     = $out
            total      = $tot
        }
        $null = $seen.Add($tot)
    }
    if ($null -eq $total) { return $null }
    $finalModel = if ($detectedModel) { $detectedModel } else { [string]$Model }
    $usage = [ordered]@{
        model      = $finalModel
        input      = [Math]::Max([int64]0, $total.input - $total.cacheRead - $total.cacheWrite)
        output     = $total.output
        cacheRead  = $total.cacheRead
        cacheWrite = $total.cacheWrite
        requests   = $seen.Count
        complete   = $false
    }
    if (-not [string]::IsNullOrWhiteSpace($threadId)) { $usage.session = $threadId }
    $cost = Get-PassAggregateCost -Snapshot $Snapshot -Model $finalModel -InputTokens $usage.input -OutputTokens $usage.output -CacheRead $usage.cacheRead -CacheWrite $usage.cacheWrite
    return [ordered]@{
        usage     = $usage
        costUsd   = $(if ($null -ne $cost) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($null -ne $cost) { [string]$Snapshot.priceAsOf } else { $null })
    }
}

function Get-CodexPassUsage {
    <#
        Token usage of one `codex exec` child. The log prints one bare total ("tokens used"), which does not
        split input from output, so the header's session id is read from the captured output and the split comes
        from the last token_count record of that session's rollout file. The rollout carries no request id, so
        the figure is complete=false (rule 23), and there is no price. $null when the output is not codex's or
        the rollout cannot be read: unknown, never zero. Subagent sessions have their own rollouts and are not
        counted. When the `codex exec` banner is absent, falls back to Get-CodexJsonRpcPassUsage for host logs.
    #>
    param(
        [string] $LogBody,
        [string] $SessionsRoot = $(Join-Path $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }) 'sessions'),
        $Snapshot = (Read-PassPriceSnapshot),
        [string] $Model = ''
    )
    # Anchored on the banner: the child's own answer and tool output may quote a "session id:" line.
    $header = [regex]::Match([string]$LogBody, '(?m)^OpenAI Codex v[^\n]*\n(?:(?!session id:)[^\n]*\n){0,15}?session id: ([0-9a-fA-F-]{36})\s*$')
    if (-not $header.Success) {
        return (Get-CodexJsonRpcPassUsage -LogBody $LogBody -Model $Model -Snapshot $Snapshot)
    }
    if (-not (Test-SzaFileDoPath -Path $SessionsRoot -PathType Container)) { return $null }
    $id = $header.Groups[1].Value
    $file = $null
    try {
        foreach ($f in @(Get-SzaFileDoChildFiles -Path $SessionsRoot -Filter "rollout-*-$id.jsonl" -Recurse)) {
            $file = $f.FullName
            break
        }
    } catch { return $null }
    if ($null -eq $file) { return $null }
    $total = $null
    $model = ''
    $seen = [Collections.Generic.HashSet[int64]]::new()
    foreach ($line in Get-SzaFileDoTextLines -Path $file) {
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
    if (-not (Test-SzaFileDoPath -Path $BrainRoot -PathType Container)) { return $null }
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
    # One recursive listing for every session; only brain/<conversation>/.system_generated/logs counts.
    $brain = ConvertTo-SzaFileDoFullPath $BrainRoot
    foreach ($info in (Get-SzaFileDoChildFiles -Path $BrainRoot -Filter 'transcript_full.jsonl' -Recurse -IncludeHidden)) {
        if ($info.LastWriteTimeUtc -lt $from) { continue }
        $file = $info.FullName
        $parts = [IO.Path]::GetRelativePath($brain, $file).Replace('\', '/').Split('/')
        if ($parts.Count -ne 4 -or $parts[1] -ne '.system_generated' -or $parts[2] -ne 'logs') { continue }
        $dir = Join-Path $brain $parts[0]
        try {
            $head = @(Get-SzaFileDoTextLines -Path $file -Head 1)
            $first = $head | ConvertFrom-Json -ErrorAction Stop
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
            foreach ($line in @(Get-SzaFileDoTextLines -Path $file | Select-Object -Skip 1)) {
                if ($line -notmatch '"input_tokens"') { continue }
                try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
                if ($null -ne (Get-PassJsonProperty $rec 'input_tokens')) { $records.Add($rec) }
            }
            $entry = @{ id = Split-Path -Leaf $dir; records = $records }
            if ($matchedSession) { $bySession.Add($entry) }
            else { $byFallback.Add($entry) }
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
    $python = Find-SzaFileDoProgram -Name python
    if ($null -eq $python) { return $null }
    $epoch = [DateTimeOffset]::new($Since.ToUniversalTime()).ToUnixTimeSeconds()
    $arguments = @((Join-Path $PSScriptRoot 'store_usage.py'), '--store', $Store, '--since', [string]$epoch)
    if ($SessionId) { $arguments += @('--session', $SessionId) }
    if ($TicketId) { $arguments += @('--ticket', $TicketId) }
    if ($RepoRoot) { $arguments += @('--repo', $RepoRoot) }
    $text = (& $python @arguments 2>$null) -join "`n"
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

function Get-AcpJsonRpcPassUsage {
    <#
        Token usage of one ACP stdio session (agy acp, vibe-acp) read from its captured FileDO session host JSON-RPC log.
        Strips optional `[stdout]` / `[stderr]` stream prefixes, reads `session/update` (`usage_update` with `_meta` or
        direct/nested usage counters) and `session/prompt` response `result.usage` + `result.stopReason`.
        Reconciles uncached vs cached-inclusive `inputTokens` via `totalTokens`, sums multi-turn prompt results, takes the
        max per field against cumulative `usage_update` counters, and prices from the local snapshot.
        Returns $null when no positive token usage or request count is present: unknown, never zero.
    #>
    param(
        [string] $LogBody,
        [string] $Model = '',
        $Snapshot = (Read-PassPriceSnapshot)
    )
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $null }
    $sessionId = ''
    $detectedModel = ''
    $stopReason = ''

    $updSeen = $false
    $updIn = [int64]0; $updOut = [int64]0; $updCr = [int64]0; $updCw = [int64]0; $updReqs = 0
    $updTotals = [Collections.Generic.HashSet[int64]]::new()

    $promptByKey = [ordered]@{}
    $anonPromptSeq = 0

    $readModelFromConfigOptions = {
        param($Options)
        foreach ($opt in @($Options)) {
            if ($null -eq $opt) { continue }
            $oid = [string](Get-PassJsonProperty $opt 'id')
            if (-not $oid) { $oid = [string](Get-PassJsonProperty $opt 'configId') }
            if ($oid -ceq 'model') {
                $val = [string](Get-PassJsonProperty $opt 'currentValue')
                if (-not $val) { $val = [string](Get-PassJsonProperty $opt 'value') }
                if ($val) { return $val }
            }
        }
        return ''
    }

    $parseUsageObj = {
        param($UsageObj)
        if ($null -eq $UsageObj) { return $null }
        $inVal = Get-PassJsonProperty $UsageObj 'inputTokens'
        if ($null -eq $inVal) { $inVal = Get-PassJsonProperty $UsageObj 'input_tokens' }
        $outVal = Get-PassJsonProperty $UsageObj 'outputTokens'
        if ($null -eq $outVal) { $outVal = Get-PassJsonProperty $UsageObj 'output_tokens' }
        $thoughtVal = Get-PassJsonProperty $UsageObj 'thoughtTokens'
        if ($null -eq $thoughtVal) { $thoughtVal = Get-PassJsonProperty $UsageObj 'thought_tokens' }
        $crVal = Get-PassJsonProperty $UsageObj 'cachedReadTokens'
        if ($null -eq $crVal) { $crVal = Get-PassJsonProperty $UsageObj 'cached_read_tokens' }
        if ($null -eq $crVal) { $crVal = Get-PassJsonProperty $UsageObj 'cachedTokens' }
        $cwVal = Get-PassJsonProperty $UsageObj 'cachedWriteTokens'
        if ($null -eq $cwVal) { $cwVal = Get-PassJsonProperty $UsageObj 'cached_write_tokens' }
        if ($null -eq $cwVal) { $cwVal = Get-PassJsonProperty $UsageObj 'cacheWriteTokens' }
        $totVal = Get-PassJsonProperty $UsageObj 'totalTokens'
        if ($null -eq $totVal) { $totVal = Get-PassJsonProperty $UsageObj 'total_tokens' }

        $inTok = if ($null -ne $inVal) { [int64]$inVal } else { [int64]0 }
        $outTok = if ($null -ne $outVal) { [int64]$outVal } else { [int64]0 }
        $thoughtTok = if ($null -ne $thoughtVal) { [int64]$thoughtVal } else { [int64]0 }
        $crTok = if ($null -ne $crVal) { [int64]$crVal } else { [int64]0 }
        $cwTok = if ($null -ne $cwVal) { [int64]$cwVal } else { [int64]0 }
        $totTok = if ($null -ne $totVal) { [int64]$totVal } else { [int64]0 }
        if (($inTok + $outTok + $thoughtTok + $crTok + $cwTok + $totTok) -le 0) { return $null }

        $uncached = if (($crTok + $cwTok) -gt 0 -and $totTok -gt 0 -and (($inTok + $outTok + $thoughtTok) -eq $totTok -or ($inTok + $outTok) -eq $totTok)) {
            [Math]::Max([int64]0, $inTok - $crTok - $cwTok)
        } else {
            $inTok
        }
        $outTotal = if ($thoughtTok -gt 0 -and $totTok -gt 0 -and (($inTok + $outTok + $thoughtTok) -eq $totTok -or ($inTok + $crTok + $cwTok + $outTok + $thoughtTok) -eq $totTok)) {
            $outTok + $thoughtTok
        } else {
            $outTok
        }
        return [ordered]@{ input = $uncached; output = $outTotal; cacheRead = $crTok; cacheWrite = $cwTok; total = $totTok }
    }

    foreach ($rawLine in ($LogBody -split "`r?`n")) {
        $line = ($rawLine -replace '^\[(stdout|stderr)\]\s*', '').Trim()
        if (-not $line -or -not $line.StartsWith('{')) { continue }
        $rec = $null
        try { $rec = $line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        if ($null -eq $rec) { continue }
        $method = [string](Get-PassJsonProperty $rec 'method')
        $params = Get-PassJsonProperty $rec 'params'
        $result = Get-PassJsonProperty $rec 'result'

        if ($method -ceq 'session/update' -and $null -ne $params) {
            $psid = [string](Get-PassJsonProperty $params 'sessionId')
            if (-not $psid) { $psid = [string](Get-PassJsonProperty $params 'session_id') }
            if ($psid) { $sessionId = $psid }
            $upd = Get-PassJsonProperty $params 'update'
            if ($null -eq $upd) { $upd = $params }
            $kind = [string](Get-PassJsonProperty $upd 'sessionUpdate')
            if ($kind -ceq 'config_option_update') {
                $cm = & $readModelFromConfigOptions (Get-PassJsonProperty $upd 'configOptions')
                if ($cm) { $detectedModel = $cm }
                continue
            }
            if ($kind -ceq 'usage_update') {
                $meta = Get-PassJsonProperty $upd '_meta'
                if ($null -ne $meta) {
                    $pTok = [int64](Get-PassJsonProperty $meta 'promptTokens')
                    $cTok = [int64](Get-PassJsonProperty $meta 'completionTokens')
                    $crTok = [int64](Get-PassJsonProperty $meta 'cachedTokens')
                    $cwVal = Get-PassJsonProperty $meta 'cachedWriteTokens'
                    if ($null -eq $cwVal) { $cwVal = Get-PassJsonProperty $meta 'cacheWriteTokens' }
                    $cwTok = if ($null -ne $cwVal) { [int64]$cwVal } else { [int64]0 }
                    $steps = [int](Get-PassJsonProperty $meta 'steps')
                    $tot = [int64](Get-PassJsonProperty $meta 'totalTokens')
                    if (($pTok + $cTok + $crTok + $cwTok + $tot) -gt 0) {
                        $updSeen = $true
                        $uncached = [Math]::Max([int64]0, $pTok - $crTok - $cwTok)
                        $updIn = [Math]::Max($updIn, $uncached)
                        $updOut = [Math]::Max($updOut, $cTok)
                        $updCr = [Math]::Max($updCr, $crTok)
                        $updCw = [Math]::Max($updCw, $cwTok)
                        if ($tot -gt 0) { $null = $updTotals.Add($tot) }
                        $updReqs = [Math]::Max($updReqs, [Math]::Max(1, $(if ($steps -gt 0) { $steps } else { $updTotals.Count })))
                    }
                }
                $directUsageObj = Get-PassJsonProperty $upd 'usage'
                if ($null -eq $directUsageObj) { $directUsageObj = $upd }
                $parsedUpd = & $parseUsageObj $directUsageObj
                if ($null -ne $parsedUpd) {
                    $updSeen = $true
                    $updIn = [Math]::Max($updIn, $parsedUpd.input)
                    $updOut = [Math]::Max($updOut, $parsedUpd.output)
                    $updCr = [Math]::Max($updCr, $parsedUpd.cacheRead)
                    $updCw = [Math]::Max($updCw, $parsedUpd.cacheWrite)
                    if ($parsedUpd.total -gt 0) { $null = $updTotals.Add($parsedUpd.total) }
                    $updReqs = [Math]::Max($updReqs, [Math]::Max(1, $updTotals.Count))
                }
            }
            continue
        }

        if (-not $method -and $null -ne $result) {
            $rsid = [string](Get-PassJsonProperty $result 'sessionId')
            if (-not $rsid) { $rsid = [string](Get-PassJsonProperty $result 'session_id') }
            if ($rsid) { $sessionId = $rsid }
            $rm = [string](Get-PassJsonProperty $result 'model')
            if (-not $rm) { $rm = & $readModelFromConfigOptions (Get-PassJsonProperty $result 'configOptions') }
            if ($rm) { $detectedModel = $rm }
            $sr = [string](Get-PassJsonProperty $result 'stopReason')
            if ($sr) { $stopReason = $sr }
            $ru = Get-PassJsonProperty $result 'usage'
            $parsedRes = & $parseUsageObj $ru
            if ($null -ne $parsedRes) {
                $idProp = Get-PassJsonProperty $rec 'id'
                $key = if ($null -ne $idProp -and -not [string]::IsNullOrWhiteSpace([string]$idProp)) {
                    "id:$idProp"
                } else {
                    $anonPromptSeq++
                    "anon:$anonPromptSeq"
                }
                $promptByKey[$key] = $parsedRes
            }
        }
    }

    $pIn = [int64]0; $pOut = [int64]0; $pCr = [int64]0; $pCw = [int64]0
    foreach ($pr in $promptByKey.Values) {
        $pIn += $pr.input
        $pOut += $pr.output
        $pCr += $pr.cacheRead
        $pCw += $pr.cacheWrite
    }
    $pReqs = $promptByKey.Count

    $finalIn = [Math]::Max($updIn, $pIn)
    $finalOut = [Math]::Max($updOut, $pOut)
    $finalCr = [Math]::Max($updCr, $pCr)
    $finalCw = [Math]::Max($updCw, $pCw)
    $finalReqs = [Math]::Max($updReqs, $pReqs)

    if (-not $updSeen -and $pReqs -eq 0) { return $null }
    if (($finalIn + $finalOut + $finalCr + $finalCw) -le 0 -and $finalReqs -le 0) { return $null }

    $finalModel = if ($detectedModel) { $detectedModel } else { [string]$Model }
    $usage = [ordered]@{
        model      = $finalModel
        input      = $finalIn
        output     = $finalOut
        cacheRead  = $finalCr
        cacheWrite = $finalCw
        requests   = $finalReqs
        complete   = $false
    }
    if (-not [string]::IsNullOrWhiteSpace($sessionId)) { $usage.session = $sessionId }
    $cost = Get-PassAggregateCost -Snapshot $Snapshot -Model $finalModel -InputTokens $finalIn -OutputTokens $finalOut -CacheRead $finalCr -CacheWrite $finalCw
    $out = [ordered]@{
        usage     = $usage
        costUsd   = $(if ($null -ne $cost) { [Math]::Round($cost, 4) } else { $null })
        priceAsOf = $(if ($null -ne $cost) { [string]$Snapshot.priceAsOf } else { $null })
    }
    if (-not [string]::IsNullOrWhiteSpace($stopReason)) { $out.stopReason = $stopReason }
    return $out
}

function Get-MistralPassUsage {
    <#
        Token usage of one Mistral Vibe ACP child, read from the `[vibe] USAGE {...}` footer emitted by
        portfolio/vibe-acp-pass.ps1. Falls back to Get-AcpJsonRpcPassUsage when running via the FileDO
        acp-stdio session host. Marked complete=false because ACP does not guarantee subagent or per-call
        request-id parity. Returns $null when absent or zero.
    #>
    param(
        [string] $LogBody,
        [string] $Model = '',
        $Snapshot = (Read-PassPriceSnapshot)
    )
    if ([string]::IsNullOrWhiteSpace($LogBody)) { return $null }
    $matches = [regex]::Matches($LogBody, '(?m)^\[vibe\] USAGE (\{[^\r\n]+\})\s*$')
    if ($matches.Count -eq 0) {
        return (Get-AcpJsonRpcPassUsage -LogBody $LogBody -Model $Model -Snapshot $Snapshot)
    }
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
