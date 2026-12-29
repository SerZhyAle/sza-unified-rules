#requires -Version 7.0
<#
.SYNOPSIS
    Work on the owner's Windows computers over SSH: list them, check them, run PowerShell there, copy files both ways.

.DESCRIPTION
    The catalog is <portfolio root>\stage.json (or -Config, or SZA_STAGE_CONFIG). It has two lists:

        "stages": the test pool of windows-stage.ps1 - free to break, reboot and rescale;
        "hosts":  computers in real use, never picked for a UI test and never set up or rebooted by a tool:
            {"name":"<id>","ssh":"<alias>","leaseKey":"node:<id>","role":"<text>","restart":false,
             "readOnly":["D:/Media"],"note":"<text>"}

    This tool reads both lists; every other reader of the file reads `stages` alone. A stage entry may carry `role`,
    `restart`, `readOnly` and `note` too. `ssh` is a host alias of the SSH client configuration with key authentication.

    A command runs in an SSH session: administrator rights of the SSH user, no desktop. A window, a screenshot or a UI
    check belongs to windows-stage.ps1.

.PARAMETER Verb
    list          - the catalog; contacts nobody.
    sync-settings - merge `stages` and `hosts` from stage.json into FileDO's cli-settings.json (FILEDO_STATE_DIR or
                    %LOCALAPPDATA%\FileDO\state), preserving unrelated settings and other host entries; contacts nobody.
                    Also sets devices.leasesDir to the harness lease store when it is absent, so a FileDO with the
                    lease commands shares that store; another value stays and is reported.
                    Bare drive-letter readOnly entries ("D:") are normalized to drive roots ("D:/"). Note: under
                    unresolved filedo:FILEDO-1822, an empty optical drive root in readOnly (not-ready DriveType 5) is
                    kept intact so read-only protection is not weakened, and may fail closed on remote FileDO writes
                    until FileDO ships that fix.
    check         - read-only: does the computer answer, who am I there, Windows, uptime, free disk, tools on PATH, FileDO build. Takes no
                    lease and leaves a computer another session holds alone. Without -Name, every computer.
    run           - run -Command or the script -File in PowerShell on -Name, print its output, report its exit code.
    push          - copy the local -Path items into the folder -To of -Name via filedo copy --to-host (automatic scp
                    fallback with a one-line stderr reason).
    pull          - copy the -Path items of -Name into the local folder -To via filedo copy --from-host (automatic scp
                    fallback with a one-line stderr reason).

.PARAMETER Name
    The computer: its `name`, `ssh` or `leaseKey`, case-insensitive.

.PARAMETER Command
    PowerShell text for run. It may have several lines and any quotes: it travels as a file, not as an argument.

.PARAMETER File
    A local script for run, sent as text; a param() block and Windows PowerShell 5.1 syntax work, script arguments do not.

.PARAMETER Path
    push and pull: the items to copy, comma separated. Remote paths are absolute, with a drive letter.

.PARAMETER To
    push: the absolute remote folder, created when missing. pull: the local folder, default the current one.

.PARAMETER Shell
    run: powershell (Windows PowerShell 5.1, always there) or pwsh; default powershell.

.PARAMETER NoLease
    run, pull: take no lease, for a step that only reads. A computer another session holds is still refused.

.PARAMETER Hold
    Keep the lease after the call, for a series; end it with device-lease.ps1 -Verb Release -Id <leaseKey>.

.PARAMETER AllowRestart
    Let a command that restarts, shuts down or puts to sleep the computer through although its entry says
    "restart": false. Only on the owner's word for that computer.

.PARAMETER Reason
    Free text kept in the lease and shown by device-lease Status; name the ticket.

.PARAMETER Holder
    Optional label inside the session (see device-lease.ps1), default SZA_DEVICE_HOLDER.

.PARAMETER Config
    Override the path to stage.json (same as SZA_STAGE_CONFIG).

.PARAMETER Json
    list, check, sync-settings: machine-readable output.

.EXAMPLE
    pwsh -NoProfile -File <harness>/devices/windows-host.ps1 run -Name W25 -NoLease -Command "Get-Service sshd"

.NOTES
    Exit codes: 0 done; 1 the command failed on the computer (its exit code is printed); 2 could not do it - no catalog,
    unknown name, unreachable, refused path or restart; 3 another session, or the owner's hold, has the computer.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('list', 'check', 'run', 'push', 'pull', 'sync-settings')][string]$Verb,
    [Parameter(Position = 1)][string]$Name = '',
    [string]$Command = '',
    [string]$File = '',
    [string[]]$Path = @(),
    [string]$To = '',
    [ValidateSet('powershell', 'pwsh')][string]$Shell = 'powershell',
    [switch]$NoLease,
    [switch]$Hold,
    [switch]$AllowRestart,
    [string]$Reason = 'windows-host',
    [string]$Holder = '',
    [string]$Config = '',
    [switch]$Json,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '_device-lease.ps1')
. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')

$sshExe = if ($env:SZA_STAGE_SSH) { $env:SZA_STAGE_SSH } else { 'ssh' }
$scpExe = if ($env:SZA_STAGE_SCP) { $env:SZA_STAGE_SCP } else { 'scp' }
$sshOptions = @('-n', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'ServerAliveInterval=15')
$scpOptions = @('-q', '-r', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8')
$restartPattern = '(?i)\b(Restart-Computer|Stop-Computer|shutdown(\.exe)?["'']?\s+[/-](r|s|p|g|sg|h|hybrid|o|fw)\b|filedo(\.exe)?["'']?\s+power\s([^\r\n;|]*?\s)?(shutdown|restart|sleep|hibernate)\b)'

function Stop-Host([int]$Code, [string]$Message) {
    [Console]::Error.WriteLine("windows-host: $Message")
    exit $Code
}

function Get-HostCatalog {
    $file = if ($Config) { $Config } elseif ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    if (-not (Test-SzaFileDoPath -Path $file)) { Stop-Host 2 "no catalog: write $file (see -Help)" }
    try { $raw = (Get-SzaFileDoText -Path $file) | ConvertFrom-Json }
    catch { Stop-Host 2 "$file is not valid JSON: $($_.Exception.Message)" }
    $lists = [ordered]@{ stage = @(); host = @() }
    if ($raw -is [array]) { $lists.stage = @($raw) }
    elseif ($raw) {
        $stages = Get-DeviceLeaseNodeProperty $raw 'stages'
        if ($null -ne $stages) { $lists.stage = @($stages) }
        elseif (Get-DeviceLeaseNodeProperty $raw 'ssh') { $lists.stage = @($raw) }
        $hosts = Get-DeviceLeaseNodeProperty $raw 'hosts'
        if ($null -ne $hosts) { $lists.host = @($hosts) }
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($kind in $lists.Keys) {
        foreach ($item in $lists[$kind]) {
            $ssh = [string](Get-DeviceLeaseNodeProperty $item 'ssh')
            $key = [string](Get-DeviceLeaseNodeProperty $item 'leaseKey')
            $label = [string](Get-DeviceLeaseNodeProperty $item 'name')
            if (-not $label) { $label = $ssh }
            if ($ssh -notmatch '^[A-Za-z0-9][A-Za-z0-9_.@-]*$') { Stop-Host 2 "${file}: 'ssh' of '$label' must be a plain SSH host alias" }
            if (-not (Test-DeviceLeaseId $key)) { Stop-Host 2 "${file}: 'leaseKey' of '$label' must be a lease key such as node:<id>" }
            if (-not $seen.Add($label) -or -not $seen.Add($key)) { Stop-Host 2 "${file}: '$label' or its leaseKey is there twice" }
            $restart = Get-DeviceLeaseNodeProperty $item 'restart'
            [pscustomobject]@{
                name     = $label
                kind     = $kind
                ssh      = $ssh
                leaseKey = $key
                vm       = [string](Get-DeviceLeaseNodeProperty $item 'vm')
                role     = [string](Get-DeviceLeaseNodeProperty $item 'role')
                # A stage may be restarted unless it says no; a host may not unless it says yes.
                restart  = if ($null -ne $restart) { [bool]$restart } else { $kind -eq 'stage' }
                readOnly = @(@(Get-DeviceLeaseNodeProperty $item 'readOnly') | Where-Object { $_ } | ForEach-Object { ([string]$_).Replace('\', '/').TrimEnd('/') })
                note     = [string](Get-DeviceLeaseNodeProperty $item 'note')
            }
        }
    }
}

function Resolve-FileDoSettingsPath {
    $stateDir = if (-not [string]::IsNullOrWhiteSpace($env:FILEDO_STATE_DIR)) {
        $env:FILEDO_STATE_DIR.Trim()
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        Join-Path $env:LOCALAPPDATA 'FileDO\state'
    }
    else {
        Stop-Host 2 'cannot resolve FileDO state folder: set FILEDO_STATE_DIR or LOCALAPPDATA'
    }
    return [pscustomobject]@{
        StateDir     = $stateDir
        SettingsPath = Join-Path $stateDir 'cli-settings.json'
    }
}

function ConvertTo-FileDoReadOnly([string[]]$Folders) {
    $out = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $normalizedRoots = 0
    foreach ($raw in $Folders) {
        $p = ([string]$raw).Trim().Replace('\', '/').TrimEnd('/')
        if (-not $p) { continue }
        # FileDO treats bare "D:" as drive-relative; append "/" for a drive root (filedo:FILEDO-1822).
        if ($p -match '^[A-Za-z]:$') {
            $p = $p.ToUpperInvariant() + '/'
        }
        elseif ($p -match '^([A-Za-z]):/') {
            $p = $Matches[1].ToUpperInvariant() + $p.Substring(1)
        }
        if ($seen.Add($p)) {
            $out.Add($p)
            if ($p.EndsWith(':/')) { $normalizedRoots++ }
        }
    }
    return [pscustomobject]@{
        Folders         = @($out)
        NormalizedRoots = $normalizedRoots
    }
}

function New-FileDoHostObject($Entry, [string[]]$ReadOnly) {
    $obj = [ordered]@{
        name = [string]$Entry.name
        ssh  = [string]$Entry.ssh
        kind = 'windows'
    }
    if ($ReadOnly.Count -gt 0) {
        $obj['readOnly'] = [string[]]$ReadOnly
    }
    return [pscustomobject]$obj
}

function Test-FileDoHostEqual($Existing, $Desired) {
    $props = @($Existing.PSObject.Properties)
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $props) { [void]$keys.Add($p.Name) }
    $allowed = @('name', 'ssh', 'kind', 'readOnly')
    foreach ($k in $keys) {
        if ($k -notin $allowed) { return $false }
    }
    $exName = [string](Get-DeviceLeaseNodeProperty $Existing 'name')
    $exSsh = [string](Get-DeviceLeaseNodeProperty $Existing 'ssh')
    $exKindRaw = [string](Get-DeviceLeaseNodeProperty $Existing 'kind')
    $exKind = if ([string]::IsNullOrWhiteSpace($exKindRaw)) { 'windows' } else { $exKindRaw.Trim().ToLowerInvariant() }
    if ($exName -cne $Desired.name -or $exSsh -cne $Desired.ssh -or $exKind -cne 'windows') { return $false }
    $hasDesiredRo = $null -ne $Desired.PSObject.Properties['readOnly']
    $exRoProp = $Existing.PSObject.Properties | Where-Object { $_.Name -ieq 'readOnly' } | Select-Object -First 1
    $exRo = @(if ($exRoProp -and $null -ne $exRoProp.Value) { $exRoProp.Value | ForEach-Object { [string]$_ } })
    $wantRo = @(if ($hasDesiredRo) { $Desired.readOnly | ForEach-Object { [string]$_ } })
    if ($exRo.Count -ne $wantRo.Count) { return $false }
    if ($hasDesiredRo -and -not $exRoProp) { return $false }
    if (-not $hasDesiredRo -and $exRoProp -and $null -ne $exRoProp.Value) { return $false }
    for ($i = 0; $i -lt $wantRo.Count; $i++) {
        if ($exRo[$i] -cne $wantRo[$i]) { return $false }
    }
    return $true
}

# devices.leasesDir points FileDO at this harness's lease store (DEVICE-LEASE). Written only when absent: @{ dir; state },
# state 'added', 'unchanged', or 'preserved' for another folder, which keeps the lease steps off FileDO.
function Set-FileDoLeaseStore([Collections.IDictionary]$Root, [string]$SettingsPath) {
    $key = $Root.Keys | Where-Object { $_ -ieq 'devices' } | Select-Object -First 1
    if (-not $key) { $key = 'devices' }
    $devices = $Root[$key]
    if ($null -eq $devices) { $devices = [pscustomobject]@{} }
    elseif ($devices -isnot [Management.Automation.PSCustomObject]) {
        Stop-Host 2 "${SettingsPath}: '$key' must be a JSON object; refusing to overwrite"
    }
    $match = Get-DeviceFileDoStoreMatch ([pscustomobject]@{ devices = $devices })
    if ($match -ne 'none') {
        $state = if ($match -eq 'match') { 'unchanged' } else { 'preserved' }
        return @{ dir = [string](Get-DeviceLeaseNodeProperty $devices 'leasesDir'); state = $state }
    }
    $dir = [IO.Path]::GetFullPath((Get-DeviceLeaseDir))
    $blank = $devices.PSObject.Properties | Where-Object { $_.Name -ieq 'leasesDir' } | Select-Object -First 1
    if ($blank) { $blank.Value = $dir }
    else { $devices | Add-Member -NotePropertyName leasesDir -NotePropertyValue $dir }
    $Root[$key] = $devices
    return @{ dir = $dir; state = 'added' }
}

function Sync-FileDoHostSettings([object[]]$Catalog) {
    $catalogPath = if ($Config) { $Config } elseif ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    $target = Resolve-FileDoSettingsPath
    $settingsPath = $target.SettingsPath
    $exists = Test-SzaFileDoPath -Path $settingsPath -PathType Leaf
    $root = [ordered]@{}
    $hostsKey = 'hosts'
    $existingHosts = [Collections.Generic.List[object]]::new()

    if ($exists) {
        $rawText = Get-SzaFileDoText -Path $settingsPath
        if ($rawText.Length -gt 0 -and $rawText[0] -eq [char]0xFEFF) { $rawText = $rawText.Substring(1) }
        $trimmed = $rawText.Trim()
        if (-not $trimmed.StartsWith('{')) {
            Stop-Host 2 "${settingsPath}: expected a JSON object; refusing to overwrite"
        }
        try { $parsed = $trimmed | ConvertFrom-Json -ErrorAction Stop }
        catch { Stop-Host 2 "${settingsPath} is not valid JSON; refusing to overwrite: $($_.Exception.Message)" }
        if ($null -eq $parsed -or $parsed -is [array] -or $parsed -isnot [Management.Automation.PSCustomObject]) {
            Stop-Host 2 "${settingsPath}: expected a JSON object; refusing to overwrite"
        }
        foreach ($prop in $parsed.PSObject.Properties) {
            if ($prop.Name -ieq 'hosts') {
                $hostsKey = $prop.Name
                if ($null -ne $prop.Value) {
                    if ($prop.Value -isnot [array]) {
                        Stop-Host 2 "${settingsPath}: '$($prop.Name)' must be an array; refusing to overwrite"
                    }
                    foreach ($h in $prop.Value) {
                        if ($null -eq $h -or $h -is [array] -or $h -isnot [Management.Automation.PSCustomObject]) {
                            Stop-Host 2 "${settingsPath}: every entry in '$($prop.Name)' must be a JSON object; refusing to overwrite"
                        }
                        $existingHosts.Add($h)
                    }
                }
                $root[$prop.Name] = @()
            }
            else {
                $root[$prop.Name] = $prop.Value
            }
        }
    }

    $desiredByName = [ordered]@{}
    $normalizedRoots = 0
    foreach ($entry in $Catalog) {
        $ro = ConvertTo-FileDoReadOnly $entry.readOnly
        $normalizedRoots += $ro.NormalizedRoots
        $desiredByName[$entry.name.ToLowerInvariant()] = New-FileDoHostObject $entry $ro.Folders
    }

    $merged = [Collections.Generic.List[object]]::new()
    $matched = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $added = 0; $updated = 0; $unchanged = 0; $preserved = 0

    foreach ($item in $existingHosts) {
        $itemName = ([string](Get-DeviceLeaseNodeProperty $item 'name')).Trim()
        $itemKindRaw = [string](Get-DeviceLeaseNodeProperty $item 'kind')
        $itemKind = if ([string]::IsNullOrWhiteSpace($itemKindRaw)) { 'windows' } else { $itemKindRaw.Trim().ToLowerInvariant() }
        $key = $itemName.ToLowerInvariant()
        if ($itemName -and $desiredByName.Contains($key)) {
            if ($itemKind -ne 'windows') {
                Stop-Host 2 "${settingsPath}: host '$itemName' already exists with kind '$itemKind'; refusing to overwrite"
            }
            $want = $desiredByName[$key]
            [void]$matched.Add($key)
            if (Test-FileDoHostEqual $item $want) {
                $unchanged++
                $merged.Add($item)
            }
            else {
                $updated++
                $merged.Add($want)
            }
        }
        else {
            $preserved++
            $merged.Add($item)
        }
    }

    foreach ($key in $desiredByName.Keys) {
        if (-not $matched.Contains($key)) {
            $added++
            $merged.Add($desiredByName[$key])
        }
    }

    $lease = Set-FileDoLeaseStore $root $settingsPath
    $changed = (-not $exists) -or ($added -gt 0) -or ($updated -gt 0) -or ($lease.state -eq 'added')
    if ($changed) {
        $root[$hostsKey] = $merged.ToArray()
        # Write via .NET atomic replace: FileDO write-text refuses targets inside its own data folder (exit 12).
        [void][IO.Directory]::CreateDirectory($target.StateDir)
        $json = (ConvertTo-Json -InputObject $root -Depth 10) + "`n"
        $tmpFile = Join-Path $target.StateDir ('.cli-settings-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
        try {
            [IO.File]::WriteAllText($tmpFile, $json, [Text.UTF8Encoding]::new($false))
            [IO.File]::Move($tmpFile, $settingsPath, $true)
        }
        finally {
            if ([IO.File]::Exists($tmpFile)) { [IO.File]::Delete($tmpFile) }
        }
    }

    return [pscustomobject]@{
        settingsPath    = $settingsPath
        catalogPath     = $catalogPath
        changed         = $changed
        added           = $added
        updated         = $updated
        unchanged       = $unchanged
        preserved       = $preserved
        normalizedRoots = $normalizedRoots
        total           = $merged.Count
        leasesDir       = $lease.dir
        leasesDirState  = $lease.state
    }
}

# Why this session may not touch the computer now, or $null.
function Get-HostBlock($Entry) {
    $ownerHold = Get-DeviceOwnerHold $Entry.leaseKey
    if ($null -ne $ownerHold) { return "owner hold ($($ownerHold.reason))" }
    $status = Invoke-DeviceLease -Verb Status -Id $Entry.leaseKey -Holder $Holder
    $foreign = @(@($status.Data) | Where-Object { $_ -and -not $_.mine })
    if ($foreign.Count -gt 0) { return "held by another session: $($status.Text)" }
    return $null
}

function Test-HostLeaseMine($Entry) {
    $status = Invoke-DeviceLease -Verb Status -Id $Entry.leaseKey -Holder $Holder
    return [bool](@(@($status.Data) | Where-Object { $_ -and $_.mine }).Count -gt 0)
}

# Runs PowerShell text on the computer and writes its output to the pipeline; the exit code lands in $script:remoteExit.
# The text goes as a file in the SSH user's home folder: an inline command would meet cmd on one computer and PowerShell
# on the next, and `powershell -Command -` silently drops a multi-line block that no empty line follows.
function Invoke-HostScript($Entry, [string]$Text, [string]$ShellName) {
    $leaf = 'sza-host-{0}.ps1' -f [guid]::NewGuid().ToString('N').Substring(0, 12)
    $local = Join-Path ([IO.Path]::GetTempPath()) $leaf
    $body = @"
Remove-Item -LiteralPath `$PSCommandPath -Force
[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)
`$OutputEncoding = [Console]::OutputEncoding
`$ProgressPreference = 'SilentlyContinue'
`$global:LASTEXITCODE = 0
& {
$Text
`$script:SzaHostOk = `$?
}
if (`$script:SzaHostOk) { exit 0 }
if (`$LASTEXITCODE) { exit `$LASTEXITCODE }
exit 1
"@
    try {
        Set-SzaFileDoText -Path $local -Content $body -Replace -Bom
        $copied = @(& $scpExe @scpOptions $local "$($Entry.ssh):$leaf" 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0) { $script:remoteExit = 255; return $copied }
        & $sshExe @sshOptions $Entry.ssh $ShellName -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $leaf 2>&1 | ForEach-Object { "$_" }
        $script:remoteExit = $LASTEXITCODE
        # A script that did not start (a syntax error, no pwsh) has not removed itself.
        if ($script:remoteExit -notin 0, 255) {
            $null = & $sshExe @sshOptions $Entry.ssh powershell -NoProfile -NonInteractive -Command "Remove-Item -Force -ErrorAction SilentlyContinue -LiteralPath $leaf" 2>&1
        }
    }
    finally { Remove-SzaFileDoItem -Path $local -Permanent -NoUndo -IgnoreErrors }
}

function Stop-HostUnreachable($Entry, [string[]]$Lines) {
    $hint = if ($Entry.vm) { "; a sleeping VM is started by windows-stage.ps1 up -Stage $($Entry.name)" } else { '' }
    Stop-Host 2 "[$($Entry.name)] no SSH answer$hint. $(($Lines | Select-Object -Last 3) -join ' | ')"
}

function Assert-RemotePath([string]$Remote) {
    if ($Remote -notmatch '^[A-Za-z]:/' -or $Remote -match '(^|/)\.\.(/|$)' -or $Remote -match "['`"``$]") {
        Stop-Host 2 "'$Remote' must be an absolute remote path with a drive letter, without '..', quotes or `$"
    }
}

function Write-HostFileDoFallback($Entry, [string]$Op, [string]$Reason) {
    [Console]::Error.WriteLine("windows-host: [$($Entry.name)] $Op fell back to scp ($Reason)")
}

# Match the catalog entry against FileDO's cli-settings.json (written by sync-settings):
# prefer a Windows entry with matching name, then matching ssh alias (or name == ssh).
# Returns configured=$null when cli-settings.json is absent/unreadable so FileDO itself runs or refuses.
function Resolve-FileDoHostAlias($Entry) {
    $stateDir = if (-not [string]::IsNullOrWhiteSpace($env:FILEDO_STATE_DIR)) {
        $env:FILEDO_STATE_DIR.Trim()
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        Join-Path $env:LOCALAPPDATA 'FileDO\state'
    }
    else {
        return @{ configured = $null; name = [string]$Entry.name; reason = '' }
    }
    $settingsPath = Join-Path $stateDir 'cli-settings.json'
    if (-not (Test-SzaFileDoPath -Path $settingsPath -PathType Leaf)) {
        return @{ configured = $null; name = [string]$Entry.name; reason = '' }
    }
    try {
        $rawText = Get-SzaFileDoText -Path $settingsPath
        if ($rawText.Length -gt 0 -and $rawText[0] -eq [char]0xFEFF) { $rawText = $rawText.Substring(1) }
        $parsed = $rawText.Trim() | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $parsed -or $parsed -is [array] -or $parsed -isnot [Management.Automation.PSCustomObject]) {
            return @{ configured = $null; name = [string]$Entry.name; reason = '' }
        }
        $hostsProp = $parsed.PSObject.Properties | Where-Object { $_.Name -ieq 'hosts' } | Select-Object -First 1
        $hostList = if ($hostsProp -and $null -ne $hostsProp.Value) { @($hostsProp.Value) } else { @() }
        if ($hostList.Count -eq 0) {
            return @{ configured = $false; name = ''; reason = "refused: host '$($Entry.name)' is not configured in $settingsPath" }
        }
        $sshMatch = $null
        foreach ($h in $hostList) {
            if ($null -eq $h -or $h -isnot [Management.Automation.PSCustomObject]) { continue }
            $hKindRaw = [string](Get-DeviceLeaseNodeProperty $h 'kind')
            $hKind = if ([string]::IsNullOrWhiteSpace($hKindRaw)) { 'windows' } else { $hKindRaw.Trim().ToLowerInvariant() }
            if ($hKind -ne 'windows') { continue }
            $hName = ([string](Get-DeviceLeaseNodeProperty $h 'name')).Trim()
            $hSsh = ([string](Get-DeviceLeaseNodeProperty $h 'ssh')).Trim()
            if (-not $hName) { continue }
            if ($hName -ieq $Entry.name) {
                return @{ configured = $true; name = $hName; reason = '' }
            }
            if (-not $sshMatch -and ($hSsh -ieq $Entry.ssh -or $hName -ieq $Entry.ssh)) {
                $sshMatch = $hName
            }
        }
        if ($sshMatch) {
            return @{ configured = $true; name = $sshMatch; reason = '' }
        }
        return @{ configured = $false; name = ''; reason = "refused: host '$($Entry.name)' is not configured in $settingsPath" }
    }
    catch {
        return @{ configured = $null; name = [string]$Entry.name; reason = '' }
    }
}

function Test-HostFileDoCopyReady([string]$HostFlag) {
    if ($env:FILEDO_CLI_DISABLE -eq '1') {
        return @{ ok = $false; reason = 'not running: FILEDO_CLI_DISABLE=1' }
    }
    if ((-not [string]::IsNullOrWhiteSpace($env:SZA_STAGE_SSH) -or -not [string]::IsNullOrWhiteSpace($env:SZA_STAGE_SCP)) -and [string]::IsNullOrWhiteSpace($env:FILEDO_CLI_EXE)) {
        return @{ ok = $false; reason = 'refused: SZA_STAGE_SSH/SZA_STAGE_SCP override is active' }
    }
    $cli = Resolve-SzaFileDoCli
    if ($null -eq $cli) {
        $probeReason = Get-SzaFileDoFallbackReason 'filedo not found'
        return @{ ok = $false; reason = "not running: $probeReason" }
    }
    if (-not (Test-SzaFileDoCliOperation 'copy')) {
        return @{ ok = $false; reason = "no matching command: filedo lacks 'copy'" }
    }
    if (Test-SzaFileDoCliOption -Operation 'copy' -Option $HostFlag) {
        return @{ ok = $true; reason = '' }
    }
    # FileDO omits cross-host flags from `commands --compact --json`; probe `copy --help` (~6 ms) before invoking.
    try {
        $helpLines = @(Invoke-SzaFileDoExe -Exe $cli.Exe -Arguments @('copy', '--help'))
        $helpExit = $LASTEXITCODE
        $helpText = $helpLines -join "`n"
        if ($helpExit -eq 0 -and $helpText -match "(?m)(?:^|\s)$([regex]::Escape($HostFlag))(?:[\s,=]|$)") {
            return @{ ok = $true; reason = '' }
        }
    }
    catch {
        return @{ ok = $false; reason = "no matching command: failed to probe filedo copy flags ($($_.Exception.Message))" }
    }
    return @{ ok = $false; reason = "no matching command: filedo copy lacks '$HostFlag'" }
}

function Get-HostFileDoErrorText($Response) {
    if ($null -ne $Response -and $null -ne $Response.Json) {
        if ($Response.Json.PSObject.Properties['message'] -and $Response.Json.message) {
            return [string]$Response.Json.message
        }
        if ($Response.Json.PSObject.Properties['reason'] -and $Response.Json.reason) {
            return [string]$Response.Json.reason
        }
    }
    if ($null -ne $Response -and $Response.Raw) { return [string]$Response.Raw }
    return 'no JSON response'
}

function Invoke-HostFileDoTransfer($Entry, [ValidateSet('push', 'pull')][string]$Op, [string[]]$Sources, [string]$DestFolder) {
    $hostFlag = if ($Op -eq 'push') { '--to-host' } else { '--from-host' }
    $ready = Test-HostFileDoCopyReady -HostFlag $hostFlag
    if (-not $ready.ok) { return @{ done = $false; reason = $ready.reason } }
    $alias = Resolve-FileDoHostAlias $Entry
    if ($alias.configured -eq $false) { return @{ done = $false; reason = $alias.reason } }

    $normSources = @($Sources | ForEach-Object {
            if ($_ -match '^[A-Za-z]:[\\/]?$') { $_ } else { $_.TrimEnd('\', '/') }
        })
    # Trailing '/' forces FileDO folder-destination mode even for a single source file.
    $destArg = $DestFolder.Replace('\', '/').TrimEnd('/') + '/'
    $argsList = [Collections.Generic.List[string]]::new()
    [void]$argsList.Add('copy')
    [void]$argsList.Add($hostFlag)
    [void]$argsList.Add($alias.name)
    foreach ($s in $normSources) { [void]$argsList.Add($s) }
    [void]$argsList.Add($destArg)
    [void]$argsList.Add('replace')

    $res = Invoke-SzaFileDoJson -Operation 'copy' `
        -Arguments $argsList.ToArray() `
        -AllowExitCodes @(0, 1, 2, 10, 11, 12, 13, 14, 15, 16) `
        -Step "host-$Op"
    $jsonStatus = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['status']) { [string]$res.Json.status } else { '' }
    $jsonReason = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['reason']) { [string]$res.Json.reason } else { '' }
    $remoteState = if ($null -ne $res.Json -and $res.Json.PSObject.Properties['data'] -and $res.Json.data -and $res.Json.data.PSObject.Properties['remoteState']) { [string]$res.Json.data.remoteState } else { '' }

    if ($res.Available -and $res.Ok -and $res.ExitCode -eq 0 -and $jsonStatus -ne 'unknown' -and $remoteState -ne 'unknown') {
        return @{ done = $true; reason = '' }
    }

    $msg = Get-HostFileDoErrorText $res
    if ($jsonStatus -eq 'unknown' -or $remoteState -eq 'unknown' -or $msg -match '(?i)(?:remote\s+)?state is unknown|was not retried|did not retry') {
        Stop-Host 1 "[$($Entry.name)] $Op state is unknown via FileDO ($msg); inspect target before retrying"
    }
    if ($jsonReason -eq 'read-only') {
        Stop-Host 2 "[$($Entry.name)] $Op refused by FileDO read-only folder ($msg)"
    }
    if ($res.ExitCode -in @(1, 12, 13, 14, 16) -or ($res.ExitCode -eq 11 -and $msg -match '(?i)does not exist on ')) {
        Stop-Host 1 "[$($Entry.name)] $Op failed via FileDO (exit $($res.ExitCode)): $msg"
    }
    if (-not $res.Available) {
        return @{ done = $false; reason = "no matching command: filedo lacks 'copy'" }
    }
    if ($res.ExitCode -eq 10 -and $msg -match '(?i)unknown option|unknown flag|unrecognized|not supported for command|is not supported with') {
        return @{ done = $false; reason = "no matching command: $msg" }
    }
    if ($res.ExitCode -in @(2, 11) -and $msg -match '(?i)unknown command|no xfer|unsupported protocol|does not support') {
        return @{ done = $false; reason = "no matching command: $msg" }
    }
    if ($res.ExitCode -eq 10 -or $msg -match '(?i)could not verify read-only folders') {
        return @{ done = $false; reason = "refused: $msg" }
    }
    return @{ done = $false; reason = "not running: $msg" }
}

# Share this Windows PowerShell 5.1 probe with the remote session. Store aliases lack PE metadata.
$versionProbe = {
    $exe = Get-Command filedo.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { return '' }
    # Portable builds expose YY.M.D.HHmm even before the version command existed.
    if ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe.Source).ProductVersion -match '^(\d{2})\.(\d{1,2})\.(\d{1,2})\.(\d{1,4})$') {
        return '{0:D2}{1:D2}{2:D2}{3:D4}' -f [int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4]
    }
    try {
        $reply = & $exe.Source version --json 2>$null | ConvertFrom-Json -ErrorAction Stop
        if ($LASTEXITCODE -eq 0 -and $reply.data.version -match '^\d{10}$') { return [string]$reply.data.version }
    }
    catch { Write-Verbose "FileDO version unavailable: $_" }
    return ''
}

$probeScript = '$filedoVersion = [string](& {' + $versionProbe.ToString() + '})' + [Environment]::NewLine + @'
$os = Get-CimInstance Win32_OperatingSystem
$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$disks = [ordered]@{}
Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { $disks[$_.DeviceID] = [math]::Round($_.FreeSpace / 1GB, 1) }
$tools = @('pwsh', 'git', 'dotnet', 'python', 'node', 'go', 'winget', 'filedo') | Where-Object { Get-Command $_ -CommandType Application -ErrorAction SilentlyContinue }
$answer = [ordered]@{
    computer = $env:COMPUTERNAME; user = $env:USERNAME
    admin = $me.IsInRole([Security.Principal.SecurityIdentifier]'S-1-5-32-544')
    windows = "$($os.Caption) $($os.Version)"; uptimeHours = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1)
    freeGB = $disks; tools = @($tools); filedoVersion = $filedoVersion
}
'SZA-HOST-RESULT ' + (ConvertTo-Json -InputObject $answer -Compress -Depth 4)
'@

$Holder = Resolve-DeviceLeaseHolder $Holder
if (-not (Test-DeviceLeaseHolder $Holder)) { Stop-Host 2 "-Holder '$Holder' must be a plain label (letters, digits and . _ : -, at most 64)" }
$catalog = @(Get-HostCatalog)

if ($Verb -eq 'list') {
    if ($Json) { ConvertTo-Json -InputObject $catalog -Depth 4; exit 0 }
    foreach ($entry in $catalog) {
        $limits = @(if (-not $entry.restart) { 'no restart' }; if ($entry.readOnly.Count) { "read only: $($entry.readOnly -join ', ')" })
        Write-Output ("{0,-10} {1,-5} ssh {2,-10} {3}{4}" -f $entry.name, $entry.kind, $entry.ssh, $entry.role, $(if ($limits) { " [$($limits -join '; ')]" } else { '' }))
        if ($entry.note) { Write-Output "           $($entry.note)" }
    }
    exit 0
}

if ($Verb -eq 'sync-settings') {
    $summary = Sync-FileDoHostSettings $catalog
    if ($Json) { ConvertTo-Json -InputObject $summary -Compress -Depth 4; exit 0 }
    $note = if ($summary.normalizedRoots -gt 0) { ", normalized $($summary.normalizedRoots) drive root(s)" } else { '' }
    Write-Output ("windows-host: sync-settings {0}: added {1}, updated {2}, unchanged {3}, preserved {4}{5}" -f $summary.settingsPath, $summary.added, $summary.updated, $summary.unchanged, $summary.preserved, $note)
    $leaseNote = @{ added = 'added'; unchanged = 'already set'; preserved = 'another folder, left as is; lease steps stay local' }[$summary.leasesDirState]
    Write-Output "windows-host: devices.leasesDir $($summary.leasesDir) ($leaseNote)"
    exit 0
}

if ($Verb -eq 'check' -and -not $Name) {
    $self = $PSCommandPath
    $results = @($catalog | ForEach-Object -ThrottleLimit 8 -Parallel {
            $errors = & { & $using:self check -Name $_.name -Holder $using:Holder -Config $using:Config -Json:$using:Json } 2>&1
            [pscustomobject]@{ name = $_.name; code = $LASTEXITCODE; lines = @($errors | ForEach-Object { "$_" }) }
        })
    $order = @($catalog | ForEach-Object name)
    $results = @($results | Sort-Object { $order.IndexOf($_.name) })
    if ($Json) { Write-Output ('[' + (@($results | ForEach-Object { $_.lines -join '' }) -join ',') + ']') }
    else { $results | ForEach-Object { $_.lines } }
    exit $(if (@($results | Where-Object code -eq 0).Count) { 0 } else { 2 })
}

if (-not $Name) { Stop-Host 2 "$Verb needs -Name (configured: $(($catalog | ForEach-Object name) -join ', '))" }
$entry = @($catalog | Where-Object { $_.name -ieq $Name -or $_.ssh -ieq $Name -or $_.leaseKey -ieq $Name })[0]
if (-not $entry) { Stop-Host 2 "unknown computer '$Name' (configured: $(($catalog | ForEach-Object name) -join ', '))" }

if ($Verb -eq 'check') {
    $row = [ordered]@{ name = $entry.name; kind = $entry.kind; state = 'ready' }
    $code = 0
    $block = Get-HostBlock $entry
    if ($block) { $row.state = 'held'; $row.detail = $block; $code = 3 }
    else {
        $lines = @(Invoke-HostScript $entry $probeScript 'powershell')
        $line = $lines | Where-Object { $_.StartsWith('SZA-HOST-RESULT ') } | Select-Object -Last 1
        if ($line) {
            foreach ($p in ($line.Substring('SZA-HOST-RESULT '.Length) | ConvertFrom-Json).PSObject.Properties) { $row[$p.Name] = $p.Value }
            $row.localFiledoVersion = & $versionProbe
            $row.filedoOlder = $null
            if ($row.filedoVersion -match '^\d{10}$' -and $row.localFiledoVersion) {
                $row.filedoOlder = [long]$row.filedoVersion -lt [long]$row.localFiledoVersion
            }
        }
        else {
            $row.state = 'unreachable'; $code = 2
            $row.detail = if ($entry.vm) { 'no SSH answer: the VM is asleep or off (windows-stage.ps1 up)' } else { "no SSH answer: $(($lines | Select-Object -Last 2) -join ' | ')" }
        }
    }
    if ($Json) { Write-Output (ConvertTo-Json -InputObject $row -Compress -Depth 5); exit $code }
    if ($code -ne 0) { Write-Output "windows-host: [$($entry.name)] $($row.state): $($row.detail)"; exit $code }
    $free = @($row.freeGB.PSObject.Properties | ForEach-Object { "$($_.Name) $($_.Value)" }) -join ', '
    $build = if ($row.filedoVersion) { $row.filedoVersion } elseif ('filedo' -in $row.tools) { 'unknown' } else { 'missing' }
    if ($row.filedoOlder) { $build += " (older than local $($row.localFiledoVersion))" }
    Write-Output "windows-host: [$($entry.name)] ready: $($row.user)$(if ($row.admin) { ' (administrator)' } else { ' (NOT administrator)' }), $($row.windows), up $($row.uptimeHours) h, free GB $free, tools $(@($row.tools) -join ' '), FileDO $build"
    exit 0
}

# Everything that can be refused is refused before the computer or the lease is touched.
# `pwsh -File` hands a list over as one string, so -Path splits on a comma.
$Path = @($Path -split ',' | ForEach-Object Trim | Where-Object { $_ })
$text = ''
if ($Verb -eq 'run') {
    if ([bool]$Command -eq [bool]$File) { Stop-Host 2 'run needs -Command or -File, one of them' }
    if ($File -and -not (Test-SzaFileDoPath -Path $File)) { Stop-Host 2 "not found: $File" }
    $text = if ($File) { Get-SzaFileDoText -Path $File } else { $Command }
    if (-not $entry.restart -and -not $AllowRestart -and $text -match $restartPattern) {
        Stop-Host 2 "[$($entry.name)] is in real use and may not be restarted or shut down ('$($Matches[0])'); -AllowRestart only on the owner's word"
    }
}
else {
    if ($Path.Count -eq 0) { Stop-Host 2 "$Verb needs -Path" }
    if ($Verb -eq 'push') {
        $To = $To.Replace('\', '/').TrimEnd('/')
        if ($To -match '^[A-Za-z]:$') { $To += '/' }
        Assert-RemotePath $To
        foreach ($folder in $entry.readOnly) {
            if ("$($To.TrimEnd('/'))/".StartsWith("$folder/", [StringComparison]::OrdinalIgnoreCase)) { Stop-Host 2 "[$($entry.name)] $folder is the owner's data, read only" }
        }
        foreach ($item in $Path) { if (-not (Test-SzaFileDoPath -Path $item)) { Stop-Host 2 "not found: $item" } }
    }
    else {
        $Path = @($Path | ForEach-Object { $_.Replace('\', '/') })
        foreach ($item in $Path) { Assert-RemotePath $item }
        $To = if ($To) { [IO.Path]::GetFullPath($To, (Get-Location).ProviderPath) } else { (Get-Location).ProviderPath }
    }
}

$block = Get-HostBlock $entry
if ($block) { Stop-Host 3 "[$($entry.name)] $block" }
$claimed = $false
if (-not $NoLease -or $Verb -eq 'push') {
    $mine = Test-HostLeaseMine $entry
    $claim = Invoke-DeviceLease -Verb Claim -Id $entry.leaseKey -Reason $Reason -Holder $Holder
    if ($claim.Exit -ne 0) { Stop-Host $(if ($claim.Exit -eq 3) { 3 } else { 2 }) "[$($entry.name)] $($claim.Text)" }
    $claimed = -not $mine -and -not $Hold
}
try {
    if ($Verb -eq 'run') {
        $script:remoteExit = 255
        $last = [Collections.Generic.Queue[string]]::new()
        Invoke-HostScript $entry $text $Shell | ForEach-Object { $_; $last.Enqueue($_); if ($last.Count -gt 3) { [void]$last.Dequeue() } }
        if ($script:remoteExit -eq 255) { Stop-HostUnreachable $entry $last.ToArray() }
        if ($script:remoteExit -ne 0) { Stop-Host 1 "[$($entry.name)] the command failed, exit $($script:remoteExit)" }
        exit 0
    }
    if ($Verb -eq 'push') {
        $sources = @($Path | ForEach-Object { [IO.Path]::GetFullPath($_, (Get-Location).ProviderPath) })
        $fd = Invoke-HostFileDoTransfer -Entry $entry -Op 'push' -Sources $sources -DestFolder $To
        if (-not $fd.done) {
            Write-HostFileDoFallback -Entry $entry -Op 'push' -Reason $fd.reason
            $made = @(Invoke-HostScript $entry "`$null = New-Item -ItemType Directory -Force -Path '$To'" 'powershell')
            if ($script:remoteExit -eq 255) { Stop-HostUnreachable $entry $made }
            if ($script:remoteExit -ne 0) { Stop-Host 1 "[$($entry.name)] cannot create ${To}: $($made -join ' ')" }
            $target = "$($entry.ssh):$To"
            $lines = @(& $scpExe @scpOptions @sources $target 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -ne 0) { Stop-Host 1 "[$($entry.name)] $Verb failed (scp exit $LASTEXITCODE): $($lines -join ' ')" }
        }
    }
    else {
        New-SzaFileDoDirectory -Path $To -Permanent
        $fd = Invoke-HostFileDoTransfer -Entry $entry -Op 'pull' -Sources $Path -DestFolder $To
        if (-not $fd.done) {
            Write-HostFileDoFallback -Entry $entry -Op 'pull' -Reason $fd.reason
            $sources = @($Path | ForEach-Object { "$($entry.ssh):$_" })
            $target = $To
            $lines = @(& $scpExe @scpOptions @sources $target 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -ne 0) { Stop-Host 1 "[$($entry.name)] $Verb failed (scp exit $LASTEXITCODE): $($lines -join ' ')" }
        }
    }
    Write-Output "windows-host: [$($entry.name)] $Verb done: $($Path -join ', ') -> $To"
    exit 0
}
finally {
    if ($claimed) { $null = Invoke-DeviceLease -Verb Release -Id $entry.leaseKey -Holder $Holder }
}
