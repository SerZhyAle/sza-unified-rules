#requires -Version 7.0
<#
.SYNOPSIS
    Hold a portfolio `build` resource token only while one command runs (TASK-FLOW 0.91 section 66).

.DESCRIPTION
    Claims `<SZA_PORTFOLIO_ROOT>\resources\build\<repo>__<id>.json` under the shared portfolio state lock
    (`Invoke-PqStateLock`), runs the given command, releases the token in `finally`, and exits with the
    command's exit code.

    Identity comes from the environment:
      SZA_PQ_PERMIT_OWNER_PID  - PID recorded on the token so the dispatcher's end-of-pass cleanup covers a killed pass
      SZA_PQ_PERMIT_REPO       - portfolio repository key
      SZA_PQ_PERMIT_ID         - ticket id
      SZA_PQ_PERMIT_PASS       - pass id (optional)

    Behaviour:
      - If the drive of the working folder or of a build cache is below `diskGuard.stopBuildFreeGb` (safety-net.json,
        default 10), runs nothing and exits 3 with the drive, free GB and threshold on stderr (with or without identity).
      - If owner PID, repo, or id is absent (or owner PID is not a positive integer), runs the command with no token.
      - If a live `build` token for the same repo and id already exists (e.g. a dispatcher reservation), runs the
        command without claiming, releasing, or emitting acquire/release events.
      - State lock contention shares the permit deadline. On timeout, reports the holder PID when available.
      - If live tokens reach `resources.build` (default 3), waits up to -WaitSec (default 600), then exits 3 with
        a named reason on stderr.
      - Emits `resource.acquire`, `resource.release` (including stale clears), and `resource.wait` (deduplicated per
        held/cap change) through the portfolio event log using writer `cli` (PID-suffixed file name per rule 54).

.PARAMETER WaitSec
    Maximum seconds to wait for a free `build` permit before exiting 3. Default 600.

.PARAMETER FilePath
    Optional executable or script path when not supplied positionally.

.PARAMETER ArgumentList
    Optional argument array paired with -FilePath.

.PARAMETER Rest
    Positional command and arguments (a leading `--` separator is stripped).

.EXAMPLE
    pwsh -NoProfile -File tools/harness/portfolio/with-build-permit.ps1 -WaitSec 600 -- dotnet build app.csproj
    pwsh -NoProfile -File tools/harness/portfolio/with-build-permit.ps1 pwsh -NoProfile -Command "exit 0"

.Exit codes
    <cmd>  wrapped command's exit code
    2      invalid invocation (no command, invalid segment name, or command could not start)
    3      build permit busy past -WaitSec, owner PID is not running, or a drive is below diskGuard.stopBuildFreeGb
#>
# Parse arguments manually without [CmdletBinding()]/[Parameter()] so `--`, `-Command`, `-Verbose`,
# and every flag belonging to the wrapped command pass through verbatim without PowerShell binding collisions.
$WaitSec = 600
$FilePath = ''
$argList = [Collections.Generic.List[string]]::new()
$restList = [Collections.Generic.List[string]]::new()
$argIdx = 0
while ($argIdx -lt $args.Count) {
    $tok = [string]$args[$argIdx]
    if ($tok -ceq '--') {
        for ($j = $argIdx + 1; $j -lt $args.Count; $j++) { $restList.Add([string]$args[$j]) }
        break
    }
    elseif ($tok -ieq '-Help' -or $tok -ieq '-h' -or $tok -ieq '--help') {
        . (Join-Path $PSScriptRoot '../_help.ps1')
        Show-SzaHelp $PSCommandPath
        exit 0
    }
    elseif ($tok -ieq '-WaitSec') {
        $argIdx++
        if ($argIdx -ge $args.Count -or -not [int]::TryParse([string]$args[$argIdx], [ref]$WaitSec)) {
            [Console]::Error.WriteLine('with-build-permit: -WaitSec requires an integer value')
            exit 2
        }
    }
    elseif ($tok -ieq '-FilePath') {
        $argIdx++
        if ($argIdx -ge $args.Count) {
            [Console]::Error.WriteLine('with-build-permit: -FilePath requires a value')
            exit 2
        }
        $FilePath = [string]$args[$argIdx]
    }
    elseif ($tok -ieq '-ArgumentList') {
        $argIdx++
        if ($argIdx -ge $args.Count) {
            [Console]::Error.WriteLine('with-build-permit: -ArgumentList requires a value')
            exit 2
        }
        if ($args[$argIdx] -is [array]) {
            foreach ($x in $args[$argIdx]) { $argList.Add([string]$x) }
        }
        else {
            $argList.Add([string]$args[$argIdx])
        }
    }
    else {
        for ($j = $argIdx; $j -lt $args.Count; $j++) { $restList.Add([string]$args[$j]) }
        break
    }
    $argIdx++
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-PermitError([string]$Message) {
    [Console]::Error.WriteLine("with-build-permit: $Message")
}

$cmdArgsList = [Collections.Generic.List[string]]::new()
if (-not [string]::IsNullOrEmpty($FilePath)) {
    $cmdExe = $FilePath
    foreach ($x in $argList) { $cmdArgsList.Add($x) }
    foreach ($x in $restList) { $cmdArgsList.Add($x) }
}
elseif ($restList.Count -gt 0) {
    $cmdExe = $restList[0]
    for ($j = 1; $j -lt $restList.Count; $j++) { $cmdArgsList.Add($restList[$j]) }
}
else {
    Write-PermitError 'no command specified'
    exit 2
}

function Invoke-PermitCommand([string]$Executable, [Collections.Generic.List[string]]$Arguments, [ref]$ExitCode) {
    $global:LASTEXITCODE = 0
    $prevEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        if ($Arguments.Count -gt 0) {
            [string[]]$arr = $Arguments.ToArray()
            & $Executable @arr
        }
        else {
            & $Executable
        }
        $ok = $?
        $rawCode = $LASTEXITCODE
        if ($null -ne $rawCode -and $rawCode -ne 0) { $ExitCode.Value = [int]$rawCode; return }
        if (-not $ok) { $ExitCode.Value = 1; return }
        $ExitCode.Value = 0
    }
    catch {
        Write-PermitError "failed to run '$Executable': $($_.Exception.Message)"
        $ExitCode.Value = 2
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
}

# CANONR-1331: no build starts while the drive of the working folder or of a build cache is below stopBuildFreeGb. Same
# exit code as a busy permit: a wait, not a failure. A guard that itself fails holds nothing.
$diskReason = & {
    Set-StrictMode -Off
    try {
        . (Join-Path $PSScriptRoot 'lib/paths.ps1')
        . (Join-Path $PSScriptRoot 'lib/safety-net.ps1')
        $hold = Get-PqDiskBuildHold ((Get-Location).ProviderPath) (Get-PqSafetyNetConfig)
        if ($null -ne $hold) { Format-PqDiskHold $hold }
    }
    catch { }
}
if ($diskReason) {
    Write-PermitError $diskReason
    exit 3
}

# Read identity from environment; without it, run the command with no token.
$ownerPidRaw = [string]$env:SZA_PQ_PERMIT_OWNER_PID
$repoKey = [string]$env:SZA_PQ_PERMIT_REPO
$ticketId = [string]$env:SZA_PQ_PERMIT_ID
$passId = [string]$env:SZA_PQ_PERMIT_PASS

$ownerPid = 0
$hasIdentity = (
    -not [string]::IsNullOrWhiteSpace($ownerPidRaw) -and
    [int]::TryParse($ownerPidRaw.Trim(), [ref]$ownerPid) -and
    $ownerPid -gt 0 -and
    -not [string]::IsNullOrWhiteSpace($repoKey) -and
    -not [string]::IsNullOrWhiteSpace($ticketId)
)

if (-not $hasIdentity) {
    $code = 0
    Invoke-PermitCommand -Executable $cmdExe -Arguments $cmdArgsList -ExitCode ([ref]$code)
    exit $code
}

$lib = Join-Path $PSScriptRoot 'lib'
. (Join-Path $lib 'paths.ps1')
. (Join-Path $lib 'events.ps1')
. (Join-Path $lib 'ledger-watch.ps1')
. (Join-Path $lib 'loop.ps1')
. (Join-Path $lib 'resources.ps1')

function Get-PqBuildPermitCap {
    $defaultCap = 3
    try {
        $regPath = Get-PqPath -Kind registry
        if (-not (Test-SzaFileDoPath -Path $regPath -PathType Leaf -DotNet)) { return $defaultCap }
        $bytes = Read-SzaFileDoBytes -Path $regPath
        $text = [Text.UTF8Encoding]::new($false).GetString($bytes)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $doc = ConvertFrom-Json -InputObject $text -DateKind String -NoEnumerate
        $res = Get-PqValue $doc 'resources'
        $val = Get-PqValue $res 'build' $null
        if ($null -eq $val) { return $defaultCap }
        return [int]$val
    }
    catch { return $defaultCap }
}

function Request-PqBuildPermitOnce {
    param(
        [Parameter(Mandatory)][int]$OwnerPid,
        [AllowNull()][string]$OwnerStartedAt,
        [Parameter(Mandatory)][string]$RepoKey,
        [Parameter(Mandatory)][string]$TicketId,
        [AllowEmptyString()][string]$PassId,
        [Parameter(Mandatory)][int]$Cap,
        [Nullable[DateTimeOffset]]$PermitDeadline
    )
    $tokenFile = Get-PqPath -Kind resourceToken -Token 'build' -Repo $RepoKey -Id $TicketId
    $hostBuildHolders = @()
    if ((Test-PqResourcesFileDoSupported) -and (Test-PqFileDoLeaseDirMatches)) {
        try {
            $resSnap = Get-SzaFileDoSessionResources
            $hostBuildHolders = @(Get-PqFileDoSlotHolders -Snapshot $resSnap -SlotName 'build')
        }
        catch { $hostBuildHolders = @() }
    }
    $permitSessionId = ([string]$env:SZA_AGENT_ID).Trim()
    return (Invoke-PqStateLock -PermitDeadline $PermitDeadline -Body {
            $stale = [Collections.Generic.List[string]]::new()
            $h = Get-PqResourceHeld -Token 'build' -ClearStale
            foreach ($s in @($h.stale)) { $stale.Add("build/$s") }
            $heldNow = Get-PqUnifiedResourceHeldCount -Token 'build' -LiveTokens @($h.live) -HostHolders $hostBuildHolders
            $sameTicket = @($h.live | Where-Object {
                    (Get-PqValue $_ 'repo') -ceq $RepoKey -and (Get-PqValue $_ 'id') -ceq $TicketId
                })
            if ($sameTicket.Count -gt 0) {
                return @{
                    state     = 'passthrough'
                    tokenFile = $tokenFile
                    held      = $heldNow
                    cap       = $Cap
                    stale     = @($stale)
                }
            }
            if ($heldNow -ge $Cap) {
                $holders = @(
                    foreach ($live in $h.live) { "$(Get-PqValue $live 'repo'):$(Get-PqValue $live 'id')" }
                    foreach ($slot in $hostBuildHolders) {
                        $session = Get-PqValue $slot 'sessionId'
                        if (-not $session) { $session = Get-PqValue $slot 'id' }
                        if ($session) { "session $session" }
                    }
                )
                return @{
                    state     = 'busy'
                    holders   = $holders -join ', '
                    tokenFile = $tokenFile
                    held      = $heldNow
                    cap       = $Cap
                    stale     = @($stale)
                }
            }
            $dir = Split-Path -Parent $tokenFile
            New-SzaFileDoDirectory -Path $dir -Permanent
            $obj = [ordered]@{
                token     = 'build'
                repo      = $RepoKey
                id        = $TicketId
                pid       = $OwnerPid
                procStart = $OwnerStartedAt
                pass      = $PassId
                at        = [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
            }
            if ($permitSessionId) { $obj.sessionId = $permitSessionId }
            $tmp = "$tokenFile.$PID.tmp"
            Set-SzaFileDoText -Path $tmp -Content ($obj | ConvertTo-Json -Compress) -Replace
            Move-SzaFileDoReplace -Source $tmp -Destination $tokenFile
            $heldAfter = Get-PqUnifiedResourceHeldCount -Token 'build' -LiveTokens @((Get-PqResourceHeld -Token 'build').live) -HostHolders $hostBuildHolders
            return @{
                state     = 'acquired'
                tokenFile = $tokenFile
                held      = $heldAfter
                cap       = $Cap
                stale     = @($stale)
            }
        })
}

function Release-PqBuildPermit {
    param(
        [Parameter(Mandatory)][string]$TokenFile,
        [Parameter(Mandatory)][int]$OwnerPid,
        [AllowNull()][string]$OwnerStartedAt,
        [AllowEmptyString()][string]$PassId,
        [Parameter(Mandatory)][int]$Cap
    )
    return (Invoke-PqStateLock {
            $removed = $false
            try {
                $state = Read-PqState $TokenFile
                $matchesOwner = (
                    $null -ne $state -and
                    [int](Get-PqValue $state 'pid' 0) -eq $OwnerPid -and
                    [string](Get-PqValue $state 'procStart' '') -ceq [string]$OwnerStartedAt -and
                    [string](Get-PqValue $state 'pass' '') -ceq [string]$PassId
                )
                if ($matchesOwner) {
                    Remove-SzaFileDoItem -Path $TokenFile -Permanent -NoUndo -IgnoreErrors
                    $removed = $true
                }
            }
            catch { }
            $heldAfter = @((Get-PqResourceHeld -Token 'build').live).Count
            return @{ removed = $removed; held = $heldAfter; cap = $Cap }
        })
}

try {
    $null = Get-PqPath -Kind resourceToken -Token 'build' -Repo $repoKey -Id $ticketId
}
catch {
    Write-PermitError $_.Exception.Message
    exit 2
}

$ownerStartInfo = Get-SzaFileDoProcessStart -ProcessId $ownerPid
if ($null -eq $ownerStartInfo) {
    Write-PermitError "owner pid $ownerPid is not running"
    exit 3
}
$ownerStartedAt = if ($null -ne $ownerStartInfo.Utc) { $ownerStartInfo.Utc.ToString('o') } else { $null }

$runId = if ($passId -match '^(?<run>.+)\.\d+$') { $Matches['run'] } else { $null }
$cap = Get-PqBuildPermitCap
$waitLimit = [Math]::Max(0, $WaitSec)
$pollMs = 50
$deadline = [DateTimeOffset]::UtcNow.AddSeconds($waitLimit)
$waitState = @{}
$log = $null
$acquired = $false
$tokenFile = $null
$cmdExit = 0

function Get-PermitLog {
    if ($null -eq $script:log) {
        $script:log = Open-PqLog -Writer cli -Run $runId
    }
    return $script:log
}

try {
    while ($true) {
        try {
            $req = Request-PqBuildPermitOnce -OwnerPid $ownerPid -OwnerStartedAt $ownerStartedAt -RepoKey $repoKey -TicketId $ticketId -PassId $passId -Cap $cap -PermitDeadline $deadline
        }
        catch [TimeoutException] {
            if ($_.Exception.Message -notlike 'PortfolioStateBusy:*') { throw }
            Write-PermitError "build not started for ${repoKey}:$ticketId after ${waitLimit}s - $($_.Exception.Message)"
            $cmdExit = 3
            break
        }
        foreach ($sk in @($req.stale)) {
            $null = Write-PqEvent -Log (Get-PermitLog) -Ev 'resource.release' -Run $runId -D ([ordered]@{
                    resource = ($sk -split '/')[0]
                    verify   = 'build'
                    held     = [int]$req.held
                    cap      = [int]$req.cap
                    stale    = $sk
                })
        }
        if ($req.state -ceq 'passthrough') {
            $tokenFile = $req.tokenFile
            $acquired = $false
            break
        }
        if ($req.state -ceq 'acquired') {
            $tokenFile = $req.tokenFile
            $acquired = $true
            $null = Write-PqEvent -Log (Get-PermitLog) -Ev 'resource.acquire' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -D ([ordered]@{
                    resource = 'build'
                    verify   = 'build'
                    held     = [int]$req.held
                    cap      = [int]$req.cap
                })
            break
        }
        $tk = "${repoKey}:$ticketId"
        if (Test-PqResourceWaitEventDue -State $waitState -TicketKey $tk -Why 'resource' -Resource 'build' -Verify 'build' -Held ([int]$req.held) -Cap ([int]$req.cap)) {
            $null = Write-PqEvent -Log (Get-PermitLog) -Ev 'resource.wait' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -D ([ordered]@{
                    resource = 'build'
                    verify   = 'build'
                    held     = [int]$req.held
                    cap      = [int]$req.cap
                })
        }
        $remainingMs = ($deadline - [DateTimeOffset]::UtcNow).TotalMilliseconds
        if ($remainingMs -le 0) {
            $holders = if ($req.holders) { $req.holders } else { 'unknown' }
            Write-PermitError "build not started: build permit busy for $tk ($($req.held) of $($req.cap) held) after ${waitLimit}s (holders: $holders)"
            $cmdExit = 3
            break
        }
        $sleepMs = [int][Math]::Min([double]$pollMs, [Math]::Ceiling($remainingMs))
        $pollMs = [Math]::Min(1000, $pollMs * 2)
        if ($sleepMs -gt 0) { [Threading.Thread]::Sleep($sleepMs) }
    }

    if ($cmdExit -ne 3) {
        Invoke-PermitCommand -Executable $cmdExe -Arguments $cmdArgsList -ExitCode ([ref]$cmdExit)
    }
}
finally {
    if ($acquired -and $tokenFile) {
        $rel = Release-PqBuildPermit -TokenFile $tokenFile -OwnerPid $ownerPid -OwnerStartedAt $ownerStartedAt -PassId $passId -Cap $cap
        if ($rel.removed) {
            $null = Write-PqEvent -Log (Get-PermitLog) -Ev 'resource.release' -Run $runId -Repo $repoKey -Id $ticketId -Pass $passId -D ([ordered]@{
                    resource = 'build'
                    verify   = 'build'
                    held     = [int]$rel.held
                    cap      = [int]$rel.cap
                })
        }
    }
    if ($null -ne $log) { Close-PqLog -Log $log }
}

exit $cmdExit
