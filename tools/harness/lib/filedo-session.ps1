#requires -Version 7.0
<#
.SYNOPSIS
    Portable client wrapper and readiness probe for FileDO managed sessions (TASK-FLOW 0.97 section 72).

.DESCRIPTION
    Dot-source this file; it defines functions only, sets no preference, and prints nothing.
    Wraps `filedo session start|list|status|output|message|interrupt|stop --json` plus a fast
    readiness probe `Test-SzaFileDoSessionHostReady`. Errors and fallback reasons are secret-safe.
    Carries zero hardcoded paths or product literals.
#>

if (-not (Test-Path -LiteralPath 'Function:\Find-SzaFileDoOnPath')) {
    . (Join-Path $PSScriptRoot 'filedo-cli.ps1')
}

function Get-SzaSessionProp {
    param([AllowNull()]$Object, [Parameter(Mandatory)][string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Test-SzaSessionProp {
    param([AllowNull()]$Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $false }
    if ($Object -is [Collections.IDictionary]) { return $Object.Contains($Name) }
    return $null -ne $Object.PSObject.Properties[$Name]
}

function Get-SzaSessionPropAny {
    param([AllowNull()]$Object, [Parameter(Mandatory)][string[]]$Names, $Default = $null)
    if ($null -eq $Object) { return $Default }
    foreach ($name in $Names) {
        if (Test-SzaSessionProp -Object $Object -Name $name) {
            return (Get-SzaSessionProp -Object $Object -Name $name $Default)
        }
    }
    return $Default
}

function ConvertTo-SzaOptionalLong {
    param([AllowNull()]$Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [uint32] -or $Value -is [uint64] -or $Value -is [int16] -or $Value -is [byte]) {
        if ($Value -is [uint64] -and $Value -gt [uint64][long]::MaxValue) { return $null }
        return [long]$Value
    }
    if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        $d = [double]$Value
        if (-not [double]::IsFinite($d) -or [Math]::Floor($d) -ne $d) { return $null }
        if ($d -lt [double][long]::MinValue -or $d -gt [double][long]::MaxValue) { return $null }
        return [long]$d
    }
    if ($Value -is [string]) {
        $parsed = 0L
        if ([long]::TryParse($Value.Trim(), [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            return $parsed
        }
    }
    return $null
}

function ConvertTo-SzaOptionalDouble {
    param([AllowNull()]$Value)
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [uint32] -or $Value -is [uint64] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        $d = [double]$Value
        if (-not [double]::IsFinite($d)) { return $null }
        return $d
    }
    if ($Value -is [string]) {
        $parsed = 0.0
        if ([double]::TryParse($Value.Trim(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -and [double]::IsFinite($parsed)) {
            return $parsed
        }
    }
    return $null
}

function Get-SzaFileDoManifestOps {
    param([AllowNull()]$Manifest)
    $ops = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($null -eq $Manifest) { return $ops }
    foreach ($fam in @(Get-SzaSessionProp -Object $Manifest -Name 'families' @())) {
        if ($null -eq $fam) { continue }
        foreach ($op in @(Get-SzaSessionProp -Object $fam -Name 'operations' @())) {
            $opName = [string](Get-SzaSessionProp -Object $op -Name 'name' '')
            if ($opName) { [void]$ops.Add($opName) }
        }
    }
    foreach ($cmd in @(Get-SzaSessionProp -Object $Manifest -Name 'commands' @())) {
        $cmdName = [string](Get-SzaSessionProp -Object $cmd -Name 'name' '')
        if ($cmdName) { [void]$ops.Add($cmdName) }
    }
    return $ops
}

function ConvertFrom-SzaMemoryFloorDetail {
    param(
        [AllowNull()]$Detail,
        [string]$FallbackError = '',
        [string[]]$Secrets = @()
    )
    $rawStatus = ([string](Get-SzaSessionProp -Object $Detail -Name 'status' '')).Trim()
    $avail = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $Detail -Names @('availableMb', 'availableMB'))
    $total = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $Detail -Names @('totalMb', 'totalMB'))
    $floorRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $Detail -Names @('minFreeMemoryMb', 'minFreeMemoryMB'))
    $floor = if ($null -ne $floorRaw -and $floorRaw -ge 0) { [long]$floorRaw } else { 0L }
    $rawReason = ([string](Get-SzaSessionProp -Object $Detail -Name 'reason' '')).Trim()
    if (-not $rawReason) { $rawReason = $FallbackError.Trim() }

    $validNumbers = ($null -ne $avail -and $null -ne $total -and $avail -ge 0 -and $total -gt 0 -and $avail -le $total)
    if ($rawStatus -ceq 'unknown' -or -not $validNumbers) {
        $status = 'unknown'
        $avail = $null
        $total = $null
        if (-not $rawReason) {
            $rawReason = "cannot verify free memory floor ($floor MB): memory is unknown"
        }
    }
    else {
        $status = if ($rawStatus) { $rawStatus } else { 'below-floor' }
        if (-not $rawReason) {
            $rawReason = "available physical memory $avail MB of $total MB is below floor $floor MB"
        }
    }

    return [pscustomobject]@{
        status          = $status
        availableMb     = $avail
        totalMb         = $total
        minFreeMemoryMb = $floor
        reason          = (Protect-SzaFileDoSessionText -Text $rawReason -Secrets $Secrets)
    }
}

function Protect-SzaFileDoSessionText {
    param(
        [AllowNull()][AllowEmptyString()][string]$Text = '',
        [string[]]$Secrets = @()
    )
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $out = $Text
    if ($Secrets -and $Secrets.Count -gt 0) {
        $ordered = @($Secrets | Where-Object { -not [string]::IsNullOrEmpty($_) } | Sort-Object -Property Length -Descending -Unique)
        foreach ($secret in $ordered) {
            $out = $out.Replace($secret, '***')
        }
    }
    $out = [regex]::Replace($out, '(?i)\b(Bearer\s+)\S+', '$1***')
    $out = [regex]::Replace($out, '\bsk-[A-Za-z0-9_-]{8,}', '***')
    $out = [regex]::Replace($out, '\bAIza[A-Za-z0-9_-]{12,}', '***')
    $out = [regex]::Replace($out, '\bgh[pousr]_[A-Za-z0-9_]{12,}', '***')
    $out = [regex]::Replace($out, '(?i)\b([A-Za-z0-9_]*(?:token|secret|password|passwd|apikey|api_key|privatekey|private_key|authorization|credential|cookie|bearer)[A-Za-z0-9_]*)=([^\s"''`]+)', '$1=***')
    return $out
}

function Resolve-SzaFileDoSessionExe {
    param([string]$FileDoPath = '')
    if (-not [string]::IsNullOrWhiteSpace($FileDoPath)) {
        if ([IO.File]::Exists($FileDoPath)) {
            return [pscustomobject]@{ ok = $true; exe = [IO.Path]::GetFullPath($FileDoPath); reason = ''; error = '' }
        }
        return [pscustomobject]@{ ok = $false; exe = $FileDoPath; reason = 'exe-missing'; error = "filedo executable not found: $FileDoPath" }
    }
    if ([Environment]::GetEnvironmentVariable('FILEDO_CLI_DISABLE') -eq '1') {
        return [pscustomobject]@{ ok = $false; exe = ''; reason = 'disabled'; error = 'FILEDO_CLI_DISABLE is set' }
    }
    $candidates = [Collections.Generic.List[string]]::new()
    $envExe = [Environment]::GetEnvironmentVariable('FILEDO_CLI_EXE')
    if (-not [string]::IsNullOrWhiteSpace($envExe)) { [void]$candidates.Add($envExe) }
    $onPath = Find-SzaFileDoOnPath
    if (-not [string]::IsNullOrWhiteSpace($onPath)) { [void]$candidates.Add($onPath) }
    $deliveryRoot = [Environment]::GetEnvironmentVariable('SZA_DELIVERY_ROOT')
    if (-not [string]::IsNullOrWhiteSpace($deliveryRoot)) {
        [void]$candidates.Add([IO.Path]::Combine($deliveryRoot, 'filedo.exe'))
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and [IO.File]::Exists($candidate)) {
            return [pscustomobject]@{ ok = $true; exe = [IO.Path]::GetFullPath($candidate); reason = ''; error = '' }
        }
    }
    return [pscustomobject]@{ ok = $false; exe = ''; reason = 'exe-missing'; error = 'filedo executable not found' }
}

function Invoke-SzaFileDoSessionRaw {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [string[]]$Secrets = @()
    )
    $rawLines = @()
    $exitCode = -1
    try {
        if ($Exe.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) {
            $global:LASTEXITCODE = 0
            $rawLines = @(& $Exe @Arguments 2>&1 | ForEach-Object { [string]$_ })
            $exitCode = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }
        }
        else {
            $global:LASTEXITCODE = 0
            $rawLines = @(Invoke-SzaFileDoExe -Exe $Exe -Arguments $Arguments | ForEach-Object { [string]$_ })
            $exitCode = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }
        }
    }
    catch {
        $safeMsg = Protect-SzaFileDoSessionText -Text $_.Exception.Message -Secrets $Secrets
        return [pscustomobject]@{
            ok       = $false
            exe      = $Exe
            exitCode = -1
            json     = $null
            data     = $null
            reason   = 'invoke-failed'
            error    = $safeMsg
            raw      = ''
        }
    }

    $lastLine = ''
    for ($i = $rawLines.Count - 1; $i -ge 0; $i--) {
        $trimmed = ([string]$rawLines[$i]).Trim()
        if ($trimmed) { $lastLine = $trimmed; break }
    }
    $rawText = if ($rawLines.Count -gt 0) { [string]::Join("`n", $rawLines) } else { '' }
    $json = $null
    $parseErr = ''
    if ($lastLine -and $lastLine.StartsWith('{')) {
        try {
            $json = ConvertFrom-Json -InputObject $lastLine -DateKind String
        }
        catch {
            $parseErr = $_.Exception.Message
        }
    }
    elseif ($lastLine) {
        $parseErr = "non-JSON output: $lastLine"
    }
    else {
        $parseErr = 'empty output'
    }

    $data = Get-SzaSessionProp -Object $json -Name 'data'
    $status = [string](Get-SzaSessionProp -Object $json -Name 'status' '')
    $verdict = [string](Get-SzaSessionProp -Object $json -Name 'verdict' '')
    $reason = [string](Get-SzaSessionProp -Object $json -Name 'reason' '')
    if (-not $reason) { $reason = [string](Get-SzaSessionProp -Object $data -Name 'reason' '') }
    if (-not $reason) { $reason = [string](Get-SzaSessionProp -Object $json -Name 'errorCode' '') }
    $errText = [string](Get-SzaSessionProp -Object $json -Name 'error' '')
    if (-not $errText) { $errText = [string](Get-SzaSessionProp -Object $json -Name 'message' '') }
    if (-not $errText -and $parseErr) { $errText = $parseErr }

    $ok = ($exitCode -eq 0 -and $null -ne $json -and $status -cne 'error' -and $status -cne 'refused' -and $verdict -cne 'Refused')
    if (-not $ok) {
        if (-not $reason) {
            if ($errText -match '(?i)unknown profile') { $reason = 'unknown-profile' }
            elseif ($errText -match '(?i)disabled') { $reason = 'host-disabled' }
            elseif ($exitCode -ne 0) { $reason = "exit-$exitCode" }
            else { $reason = 'invalid-response' }
        }
        if (-not $errText) { $errText = "filedo command failed (exit $exitCode)" }
    }
    else {
        $errText = ''
    }

    return [pscustomobject]@{
        ok       = $ok
        exe      = $Exe
        exitCode = $exitCode
        json     = $json
        data     = $data
        reason   = (Protect-SzaFileDoSessionText -Text $reason -Secrets $Secrets)
        error    = (Protect-SzaFileDoSessionText -Text $errText -Secrets $Secrets)
        raw      = $rawText
    }
}

function Test-SzaFileDoSessionHostReady {
    param(
        [string]$FileDoPath = '',
        [string]$Profile = '',
        [string]$SettingsPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{
            ok          = $false
            exe         = $resolved.exe
            reason      = $resolved.reason
            error       = $resolved.error
            hostRunning = $false
        }
    }
    $exe = $resolved.exe

    $probe = Invoke-SzaFileDoSessionRaw -Exe $exe -Arguments @('commands', '--compact', '--json')
    if (-not $probe.ok -and $probe.exitCode -eq 10) {
        $probe = Invoke-SzaFileDoSessionRaw -Exe $exe -Arguments @('commands', '--json')
    }
    if (-not $probe.ok) {
        return [pscustomobject]@{
            ok          = $false
            exe         = $exe
            reason      = 'probe-failed'
            error       = $probe.error
            hostRunning = $false
        }
    }

    $ops = Get-SzaFileDoManifestOps -Manifest $probe.json
    if (-not ($ops.Contains('session start') -or $ops.Contains('session'))) {
        return [pscustomobject]@{
            ok          = $false
            exe         = $exe
            reason      = 'too-old'
            error       = 'filedo build does not support session subcommands'
            hostRunning = $false
        }
    }

    $cfgPath = $SettingsPath
    if ([string]::IsNullOrWhiteSpace($cfgPath)) {
        $stateDir = [Environment]::GetEnvironmentVariable('FILEDO_STATE_DIR')
        if (-not [string]::IsNullOrWhiteSpace($stateDir)) {
            $candidateCfg = [IO.Path]::Combine($stateDir, 'cli-settings.json')
            if ([IO.File]::Exists($candidateCfg)) { $cfgPath = $candidateCfg }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($cfgPath) -and [IO.File]::Exists($cfgPath)) {
        try {
            $cfgText = [IO.File]::ReadAllText($cfgPath, [Text.UTF8Encoding]::new($false))
            $cfg = ConvertFrom-Json -InputObject $cfgText -DateKind String
            $sessions = Get-SzaSessionProp -Object $cfg -Name 'sessions'
            $enabled = Get-SzaSessionProp -Object $sessions -Name 'enabled' $false
            if ($null -eq $sessions -or $enabled -ne $true) {
                return [pscustomobject]@{
                    ok          = $false
                    exe         = $exe
                    reason      = 'host-disabled'
                    error       = 'session host is disabled in cli-settings.json'
                    hostRunning = $false
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($Profile)) {
                $profiles = Get-SzaSessionProp -Object $sessions -Name 'profiles'
                if ($null -ne $profiles -and -not (Test-SzaSessionProp -Object $profiles -Name $Profile)) {
                    return [pscustomobject]@{
                        ok          = $false
                        exe         = $exe
                        reason      = 'unknown-profile'
                        error       = "session profile '$Profile' is not configured in cli-settings.json"
                        hostRunning = $false
                    }
                }
            }
        }
        catch {
            return [pscustomobject]@{
                ok          = $false
                exe         = $exe
                reason      = 'host-refused'
                error       = (Protect-SzaFileDoSessionText -Text "cannot read cli-settings.json: $($_.Exception.Message)")
                hostRunning = $false
            }
        }
    }

    $listRes = Invoke-SzaFileDoSessionRaw -Exe $exe -Arguments @('session', 'list', '--json')
    if (-not $listRes.ok) {
        $reason = if ($listRes.reason -ceq 'disabled') { 'host-disabled' }
                  elseif ($listRes.reason) { $listRes.reason }
                  else { 'host-refused' }
        return [pscustomobject]@{
            ok          = $false
            exe         = $exe
            reason      = $reason
            error       = $listRes.error
            hostRunning = $false
        }
    }
    if ((Test-SzaSessionProp -Object $listRes.data -Name 'enabled') -and (Get-SzaSessionProp -Object $listRes.data -Name 'enabled') -eq $false) {
        return [pscustomobject]@{
            ok          = $false
            exe         = $exe
            reason      = 'host-disabled'
            error       = 'session host reported disabled'
            hostRunning = $false
        }
    }

    return [pscustomobject]@{
        ok          = $true
        exe         = $exe
        reason      = ''
        error       = ''
        hostRunning = [bool](Get-SzaSessionProp -Object $listRes.data -Name 'hostRunning' $false)
    }
}

function Start-SzaFileDoSession {
    param(
        [Parameter(Mandatory)][string]$Profile,
        [string]$Cwd = '',
        [string]$Prompt = '',
        [string]$Title = '',
        [string]$Model = '',
        [Collections.IDictionary]$Env = $null,
        [string[]]$Slots = @(),
        [string]$Wait = '',
        [string]$Sender = '',
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; status = 'error'; session = $null; slotFull = $null; memoryFloor = $null; reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $argv = [Collections.Generic.List[string]]::new()
    [void]$argv.Add('session')
    [void]$argv.Add('start')
    [void]$argv.Add('--profile')
    [void]$argv.Add($Profile)
    if (-not [string]::IsNullOrWhiteSpace($Cwd)) { [void]$argv.Add('--cwd'); [void]$argv.Add($Cwd) }
    if (-not [string]::IsNullOrEmpty($Prompt)) { [void]$argv.Add('--prompt'); [void]$argv.Add($Prompt) }
    if (-not [string]::IsNullOrEmpty($Title)) { [void]$argv.Add('--title'); [void]$argv.Add($Title) }
    if (-not [string]::IsNullOrWhiteSpace($Model)) { [void]$argv.Add('--model'); [void]$argv.Add($Model) }
    $secrets = [Collections.Generic.List[string]]::new()
    if ($null -ne $Env) {
        foreach ($key in $Env.Keys) {
            $val = [string]$Env[$key]
            $kStr = [string]$key
            if ($val.Length -ge 4 -and $kStr -notmatch '^(?i)SZA_(PASS_|PQ_)' -and $kStr -match '(?i)(token|secret|key|passwd|password|auth|cookie|credential)') {
                [void]$secrets.Add($val)
            }
            [void]$argv.Add('--env')
            [void]$argv.Add("${kStr}=$val")
        }
    }
    if ($Slots -and $Slots.Count -gt 0) {
        foreach ($slot in $Slots) {
            if (-not [string]::IsNullOrWhiteSpace($slot)) { [void]$argv.Add('--slot'); [void]$argv.Add($slot) }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($Wait)) { [void]$argv.Add('--wait'); [void]$argv.Add($Wait) }
    if (-not [string]::IsNullOrWhiteSpace($Sender)) { [void]$argv.Add('--sender'); [void]$argv.Add($Sender) }
    [void]$argv.Add('--json')

    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments $argv.ToArray() -Secrets $secrets.ToArray()
    if (-not $res.ok) {
        $hasMemFloor = ($res.reason -ceq 'memory-floor') -or (Test-SzaSessionProp -Object $res.data -Name 'memoryFloor')
        if ($hasMemFloor) {
            $mfRaw = Get-SzaSessionProp -Object $res.data -Name 'memoryFloor'
            $mf = ConvertFrom-SzaMemoryFloorDetail -Detail $mfRaw -FallbackError $res.error -Secrets $secrets.ToArray()
            return [pscustomobject]@{ ok = $false; exe = $res.exe; exitCode = $res.exitCode; status = 'memory-floor'; session = $null; slotFull = $null; memoryFloor = $mf; reason = 'memory-floor'; error = $mf.reason; data = $res.data }
        }
        return [pscustomobject]@{ ok = $false; exe = $res.exe; exitCode = $res.exitCode; status = 'error'; session = $null; slotFull = $null; memoryFloor = $null; reason = $res.reason; error = $res.error; data = $res.data }
    }
    $startStatus = [string](Get-SzaSessionProp -Object $res.data -Name 'status' 'started')
    if ($startStatus -ceq 'slot-full') {
        $slotFull = Get-SzaSessionProp -Object $res.data -Name 'slotFull'
        return [pscustomobject]@{ ok = $false; exe = $res.exe; exitCode = $res.exitCode; status = 'slot-full'; session = $null; slotFull = $slotFull; memoryFloor = $null; reason = 'slot-full'; error = (Protect-SzaFileDoSessionText -Text ([string](Get-SzaSessionProp -Object $res.json -Name 'summary' 'slot full')) -Secrets $secrets.ToArray()); data = $res.data }
    }
    $session = Get-SzaSessionProp -Object $res.data -Name 'session'
    return [pscustomobject]@{ ok = $true; exe = $res.exe; exitCode = $res.exitCode; status = $startStatus; session = $session; slotFull = $null; memoryFloor = $null; reason = ''; error = ''; data = $res.data }
}

function Get-SzaFileDoSessions {
    param(
        [switch]$All,
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; hostRunning = $false; sessions = @(); reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $argv = [Collections.Generic.List[string]]::new()
    [void]$argv.Add('session')
    [void]$argv.Add('list')
    if ($All) { [void]$argv.Add('--all') }
    [void]$argv.Add('--json')
    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments $argv.ToArray()
    $sessions = @(Get-SzaSessionProp -Object $res.data -Name 'sessions' @())
    return [pscustomobject]@{
        ok          = $res.ok
        exe         = $res.exe
        exitCode    = $res.exitCode
        hostRunning = [bool](Get-SzaSessionProp -Object $res.data -Name 'hostRunning' $false)
        sessions    = $sessions
        reason      = $res.reason
        error       = $res.error
        data        = $res.data
    }
}

function Get-SzaFileDoSessionStatus {
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; session = $null; providerSessionId = ''; messages = @(); reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments @('session', 'status', $SessionId, '--json')
    return [pscustomobject]@{
        ok                = $res.ok
        exe               = $res.exe
        exitCode          = $res.exitCode
        session           = (Get-SzaSessionProp -Object $res.data -Name 'session')
        providerSessionId = [string](Get-SzaSessionProp -Object $res.data -Name 'providerSessionId' '')
        messages          = @(Get-SzaSessionProp -Object $res.data -Name 'messages' @())
        reason            = $res.reason
        error             = $res.error
        data              = $res.data
    }
}

function Get-SzaFileDoSessionOutput {
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [long]$Offset = 0,
        [int]$MaxBytes = 0,
        [string]$Follow = '',
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; id = $SessionId; text = ''; offset = $Offset; nextOffset = $Offset; totalSize = 0L; eof = $false; done = $false; state = ''; logPath = ''; reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $argv = [Collections.Generic.List[string]]::new()
    [void]$argv.Add('session')
    [void]$argv.Add('output')
    [void]$argv.Add($SessionId)
    if ($PSBoundParameters.ContainsKey('Offset')) { [void]$argv.Add('--offset'); [void]$argv.Add([string]$Offset) }
    if ($MaxBytes -gt 0) { [void]$argv.Add('--max-bytes'); [void]$argv.Add([string]$MaxBytes) }
    if (-not [string]::IsNullOrWhiteSpace($Follow)) { [void]$argv.Add('--follow'); [void]$argv.Add($Follow) }
    [void]$argv.Add('--json')

    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments $argv.ToArray()
    return [pscustomobject]@{
        ok         = $res.ok
        exe        = $res.exe
        exitCode   = $res.exitCode
        id         = [string](Get-SzaSessionProp -Object $res.data -Name 'id' $SessionId)
        text       = [string](Get-SzaSessionProp -Object $res.data -Name 'data' '')
        offset     = [long](Get-SzaSessionProp -Object $res.data -Name 'offset' $Offset)
        nextOffset = [long](Get-SzaSessionProp -Object $res.data -Name 'nextOffset' $Offset)
        totalSize  = [long](Get-SzaSessionProp -Object $res.data -Name 'totalSize' 0L)
        eof        = [bool](Get-SzaSessionProp -Object $res.data -Name 'eof' $false)
        done       = [bool](Get-SzaSessionProp -Object $res.data -Name 'done' $false)
        state      = [string](Get-SzaSessionProp -Object $res.data -Name 'state' '')
        logPath    = [string](Get-SzaSessionProp -Object $res.data -Name 'logPath' '')
        reason     = $res.reason
        error      = $res.error
        data       = $res.data
    }
}

function Send-SzaFileDoSessionMessage {
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [Parameter(Mandatory)][string]$Text,
        [string]$Sender = '',
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; id = $SessionId; state = ''; record = $null; reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $argv = [Collections.Generic.List[string]]::new()
    [void]$argv.Add('session')
    [void]$argv.Add('message')
    [void]$argv.Add($SessionId)
    [void]$argv.Add('--text')
    [void]$argv.Add($Text)
    if (-not [string]::IsNullOrWhiteSpace($Sender)) { [void]$argv.Add('--sender'); [void]$argv.Add($Sender) }
    [void]$argv.Add('--json')

    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments $argv.ToArray()
    return [pscustomobject]@{
        ok       = $res.ok
        exe      = $res.exe
        exitCode = $res.exitCode
        id       = [string](Get-SzaSessionProp -Object $res.data -Name 'id' $SessionId)
        state    = [string](Get-SzaSessionProp -Object $res.data -Name 'state' '')
        record   = (Get-SzaSessionProp -Object $res.data -Name 'record')
        reason   = $res.reason
        error    = $res.error
        data     = $res.data
    }
}

function Invoke-SzaFileDoSessionInterrupt {
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; id = $SessionId; supported = $false; state = ''; reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments @('session', 'interrupt', $SessionId, '--json')
    return [pscustomobject]@{
        ok        = $res.ok
        exe       = $res.exe
        exitCode  = $res.exitCode
        id        = [string](Get-SzaSessionProp -Object $res.data -Name 'id' $SessionId)
        supported = [bool](Get-SzaSessionProp -Object $res.data -Name 'supported' $false)
        state     = [string](Get-SzaSessionProp -Object $res.data -Name 'state' '')
        reason    = $res.reason
        error     = $res.error
        data      = $res.data
    }
}

function Stop-SzaFileDoSession {
    param(
        [Parameter(Mandatory)][string]$SessionId,
        [string]$Grace = '',
        [string]$FileDoPath = ''
    )
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{ ok = $false; exe = $resolved.exe; exitCode = -1; session = $null; reason = $resolved.reason; error = $resolved.error; data = $null }
    }
    $argv = [Collections.Generic.List[string]]::new()
    [void]$argv.Add('session')
    [void]$argv.Add('stop')
    [void]$argv.Add($SessionId)
    if (-not [string]::IsNullOrWhiteSpace($Grace)) { [void]$argv.Add('--grace'); [void]$argv.Add($Grace) }
    [void]$argv.Add('--json')

    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments $argv.ToArray()
    return [pscustomobject]@{
        ok       = $res.ok
        exe      = $res.exe
        exitCode = $res.exitCode
        session  = (Get-SzaSessionProp -Object $res.data -Name 'session')
        reason   = $res.reason
        error    = $res.error
        data     = $res.data
    }
}

function Test-SzaFileDoSessionResourcesSupported {
    param([string]$FileDoPath = '')
    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{
            ok        = $false
            exe       = $resolved.exe
            supported = $false
            reason    = $resolved.reason
            error     = $resolved.error
        }
    }
    $exe = $resolved.exe
    $probe = Invoke-SzaFileDoSessionRaw -Exe $exe -Arguments @('commands', '--compact', '--json')
    if (-not $probe.ok -and $probe.exitCode -eq 10) {
        $probe = Invoke-SzaFileDoSessionRaw -Exe $exe -Arguments @('commands', '--json')
    }
    if (-not $probe.ok) {
        return [pscustomobject]@{
            ok        = $false
            exe       = $exe
            supported = $false
            reason    = 'probe-failed'
            error     = $probe.error
        }
    }
    $ops = Get-SzaFileDoManifestOps -Manifest $probe.json
    if (-not $ops.Contains('session resources')) {
        return [pscustomobject]@{
            ok        = $false
            exe       = $exe
            supported = $false
            reason    = 'too-old'
            error     = 'filedo build does not support session resources'
        }
    }
    return [pscustomobject]@{
        ok        = $true
        exe       = $exe
        supported = $true
        reason    = ''
        error     = ''
    }
}

function Get-SzaFileDoSessionResources {
    param([string]$FileDoPath = '')
    $makeUnknownMemory = {
        param([long]$FloorMb = 0L, [string]$Err = 'physical memory could not be read')
        return [pscustomobject]@{
            status          = 'unknown'
            availableMb     = $null
            totalMb         = $null
            minFreeMemoryMb = $FloorMb
            error           = (Protect-SzaFileDoSessionText -Text $Err)
        }
    }
    $makeUnknownCpu = {
        param([string]$Err = 'CPU utilization could not be read')
        return [pscustomobject]@{
            status   = 'unknown'
            percent  = $null
            sampleMs = $null
            error    = (Protect-SzaFileDoSessionText -Text $Err)
        }
    }

    $resolved = Resolve-SzaFileDoSessionExe -FileDoPath $FileDoPath
    if (-not $resolved.ok) {
        return [pscustomobject]@{
            ok            = $false
            exe           = $resolved.exe
            exitCode      = -1
            hostRunning   = $false
            hostStatus    = 'unknown'
            hostPid       = 0
            hostError     = (Protect-SzaFileDoSessionText -Text $resolved.error)
            memory        = (& $makeUnknownMemory 0L $resolved.error)
            cpu           = (& $makeUnknownCpu $resolved.error)
            slotsStatus   = 'unknown'
            slotsError    = (Protect-SzaFileDoSessionText -Text $resolved.error)
            slots         = @()
            devicesStatus = 'unknown'
            devicesError  = (Protect-SzaFileDoSessionText -Text $resolved.error)
            leasesStatus  = 'unknown'
            adbStatus     = 'unknown'
            devices       = @()
            reason        = $resolved.reason
            error         = $resolved.error
            data          = $null
        }
    }

    $res = Invoke-SzaFileDoSessionRaw -Exe $resolved.exe -Arguments @('session', 'resources', '--json')
    if (-not $res.ok -or $null -eq $res.data) {
        $errMsg = if ($res.error) { $res.error } else { 'session resources returned no data' }
        $safeErr = Protect-SzaFileDoSessionText -Text $errMsg
        return [pscustomobject]@{
            ok            = $false
            exe           = $res.exe
            exitCode      = $res.exitCode
            hostRunning   = $false
            hostStatus    = 'unknown'
            hostPid       = 0
            hostError     = $safeErr
            memory        = (& $makeUnknownMemory 0L $safeErr)
            cpu           = (& $makeUnknownCpu $safeErr)
            slotsStatus   = 'unknown'
            slotsError    = $safeErr
            slots         = @()
            devicesStatus = 'unknown'
            devicesError  = $safeErr
            leasesStatus  = 'unknown'
            adbStatus     = 'unknown'
            devices       = @()
            reason        = $res.reason
            error         = $safeErr
            data          = $res.data
        }
    }

    $d = $res.data
    $memObj = Get-SzaSessionProp -Object $d -Name 'memory'
    $floorRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $memObj -Names @('minFreeMemoryMb', 'minFreeMemoryMB'))
    $floorMb = if ($null -ne $floorRaw -and $floorRaw -ge 0) { [long]$floorRaw } else { 0L }
    $memStatusRaw = ([string](Get-SzaSessionProp -Object $memObj -Name 'status' '')).Trim()
    $availMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $memObj -Names @('availableMb', 'availableMB'))
    $totalMb = ConvertTo-SzaOptionalLong (Get-SzaSessionPropAny -Object $memObj -Names @('totalMb', 'totalMB'))
    $memErrRaw = ([string](Get-SzaSessionProp -Object $memObj -Name 'error' '')).Trim()
    if ($memStatusRaw -ceq 'ok' -and $null -ne $availMb -and $null -ne $totalMb -and $availMb -ge 0 -and $totalMb -gt 0 -and $availMb -le $totalMb) {
        $memory = [pscustomobject]@{
            status          = 'ok'
            availableMb     = [long]$availMb
            totalMb         = [long]$totalMb
            minFreeMemoryMb = $floorMb
            error           = ''
        }
    }
    else {
        $unknownErr = if ($memErrRaw) { $memErrRaw } elseif ($null -eq $memObj) { 'memory section missing' } else { 'physical memory could not be read' }
        $memory = & $makeUnknownMemory $floorMb $unknownErr
    }

    $cpuObj = Get-SzaSessionProp -Object $d -Name 'cpu'
    $cpuStatusRaw = ([string](Get-SzaSessionProp -Object $cpuObj -Name 'status' '')).Trim()
    $cpuPct = ConvertTo-SzaOptionalDouble (Get-SzaSessionProp -Object $cpuObj -Name 'percent')
    $cpuSampleMs = ConvertTo-SzaOptionalLong (Get-SzaSessionProp -Object $cpuObj -Name 'sampleMs')
    $cpuErrRaw = ([string](Get-SzaSessionProp -Object $cpuObj -Name 'error' '')).Trim()
    if ($cpuStatusRaw -ceq 'ok' -and $null -ne $cpuPct -and $cpuPct -ge 0 -and $cpuPct -le 100) {
        $cpu = [pscustomobject]@{
            status   = 'ok'
            percent  = [double]$cpuPct
            sampleMs = $cpuSampleMs
            error    = ''
        }
    }
    else {
        $unknownCpuErr = if ($cpuErrRaw) { $cpuErrRaw } else { 'CPU utilization could not be read' }
        $cpu = & $makeUnknownCpu $unknownCpuErr
    }

    $hostStatusRaw = ([string](Get-SzaSessionProp -Object $d -Name 'hostStatus' '')).Trim()
    $hostRunning = [bool](Get-SzaSessionProp -Object $d -Name 'hostRunning' $false)
    $hostStatus = if ($hostStatusRaw -cin @('running', 'stopped', 'unknown')) { $hostStatusRaw } elseif ($hostRunning) { 'running' } else { 'unknown' }
    $hostPidRaw = ConvertTo-SzaOptionalLong (Get-SzaSessionProp -Object $d -Name 'hostPid')
    $hostPid = if ($null -ne $hostPidRaw -and $hostPidRaw -gt 0) { [int]$hostPidRaw } else { 0 }
    $hostError = Protect-SzaFileDoSessionText -Text ([string](Get-SzaSessionProp -Object $d -Name 'hostError' ''))

    $slotsStatusRaw = ([string](Get-SzaSessionProp -Object $d -Name 'slotsStatus' '')).Trim()
    $slotsStatus = if ($slotsStatusRaw -ceq 'ok') { 'ok' } else { 'unknown' }
    $slotsError = Protect-SzaFileDoSessionText -Text ([string](Get-SzaSessionProp -Object $d -Name 'slotsError' ''))
    $slots = @(Get-SzaSessionProp -Object $d -Name 'slots' @())

    $devicesStatusRaw = ([string](Get-SzaSessionProp -Object $d -Name 'devicesStatus' '')).Trim()
    $devicesStatus = if ($devicesStatusRaw -ceq 'ok') { 'ok' } else { 'unknown' }
    $devicesError = Protect-SzaFileDoSessionText -Text ([string](Get-SzaSessionProp -Object $d -Name 'devicesError' ''))
    $leasesStatus = ([string](Get-SzaSessionProp -Object $d -Name 'leasesStatus' 'unknown')).Trim()
    if (-not $leasesStatus) { $leasesStatus = 'unknown' }
    $adbStatus = ([string](Get-SzaSessionProp -Object $d -Name 'adbStatus' 'unknown')).Trim()
    if (-not $adbStatus) { $adbStatus = 'unknown' }
    $devices = @(Get-SzaSessionProp -Object $d -Name 'devices' @())

    return [pscustomobject]@{
        ok            = $true
        exe           = $res.exe
        exitCode      = $res.exitCode
        hostRunning   = $hostRunning
        hostStatus    = $hostStatus
        hostPid       = $hostPid
        hostError     = $hostError
        memory        = $memory
        cpu           = $cpu
        slotsStatus   = $slotsStatus
        slotsError    = $slotsError
        slots         = $slots
        devicesStatus = $devicesStatus
        devicesError  = $devicesError
        leasesStatus  = $leasesStatus
        adbStatus     = $adbStatus
        devices       = $devices
        reason        = ''
        error         = ''
        data          = $d
    }
}
