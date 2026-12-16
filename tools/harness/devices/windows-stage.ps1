#requires -Version 7.0
<#
.SYNOPSIS
    Run Windows UI checks and screenshot captures in the desktop session of the stage machine, not on this PC.

.DESCRIPTION
    A Windows visual check - opening windows, driving input, UI Automation, screenshots - takes the desktop it runs on.
    This tool moves it to the stage machine (canon TESTING_AND_QA section 4, skill windows-stage): it copies the files
    over SSH, starts the command in the signed-in user's console session through a scheduled task (SSH alone has no
    desktop), waits for it and copies the outputs back. Build on this PC and push the built program with the scripts.

    The stage machine is named by <portfolio root>\stage.json (or -Config, or SZA_STAGE_CONFIG):

        {"ssh":"<alias>","leaseKey":"node:<id>","root":"C:/SzaStage","width":1920,"height":1080}

    `ssh` is a host alias of the SSH client configuration with key authentication; `root` is a folder on the stage
    without spaces. The stage needs a signed-in console session of the SSH user.

.PARAMETER Verb
    check   - read-only: reachable, signed-in session, screen size, PowerShell 7, free disk, lease holder.
    setup   - set the screen size and install PowerShell 7 and every -Package (winget id) that is missing.
    run     - push -Push (relative to -Base, layout kept), run -Command in the desktop session with the work folder as
              the current directory, copy -Pull back under -Out. A program the command starts keeps running.
    shot    - a PNG of the whole stage screen, or of the main window of -Process.
    release - give back the stage lease this session holds.

.PARAMETER Command
    The PowerShell command line of run, for example "& .\scripts\Capture.ps1 -OutDir out". The command's exit code is
    reported.

.PARAMETER Base
    The local folder the -Push paths are relative to; default the current folder.

.PARAMETER Push
    Files and folders to copy to the stage, keeping their path under -Base (an outside path lands under its leaf name).

.PARAMETER Pull
    Files and folders, relative to the work folder, to copy back under -Out.

.PARAMETER Out
    run: the folder the pulled items go to, default <Base>\temp\stage\<job>. shot: the PNG path.

.PARAMETER Work
    A named work folder on the stage that stays between calls; default a per-call folder removed after the call.

.PARAMETER Hold
    Keep the stage lease and the work folder after run, for a program left running for later shots.

.PARAMETER Shell
    run: pwsh or powershell (Windows PowerShell 5.1); default pwsh when the stage has it.

.PARAMETER Elevated
    run: with administrator rights, for an installer; default the signed-in user's ordinary rights.

.PARAMETER Package
    setup: winget ids of the runtimes a product needs. -Push, -Pull and -Package also take one comma or semicolon list.

.PARAMETER TimeoutSeconds
    The command is stopped after this long (default 900) and the call answers 2.

.NOTES
    Exit codes: 0 done (run: the command exited 0 and every -Pull item came back); 1 the command or the check failed;
    2 could not verify - not configured, unreachable, nobody signed in, time limit; 3 another session holds the lease.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('check', 'setup', 'run', 'shot', 'release')][string]$Verb,
    [string]$Command = '',
    [string]$Base = '',
    [string[]]$Push = @(),
    [string[]]$Pull = @(),
    [string]$Out = '',
    [string]$Work = '',
    [ValidateSet('', 'pwsh', 'powershell')][string]$Shell = '',
    [switch]$Elevated,
    [switch]$Hold,
    [string]$Process = '',
    [string[]]$Package = @(),
    [ValidateRange(10, 7200)][int]$TimeoutSeconds = 900,
    [int]$Tail = 60,
    [string]$Reason = 'windows-stage',
    [string]$Config = '',
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '_device-lease.ps1')
# Local copies and temp removal go through FileDO; the guest scripts below run on the stage and stay native.
. (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')

$sshExe = if ($env:SZA_STAGE_SSH) { $env:SZA_STAGE_SSH } else { 'ssh' }
$scpExe = if ($env:SZA_STAGE_SCP) { $env:SZA_STAGE_SCP } else { 'scp' }
$sshOptions = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'ServerAliveInterval=15')

# ---- guest scripts: Windows PowerShell 5.1 compatible, copied to the stage and run by path ----

# Runs over SSH (no desktop): prepares the work folder, runs job.ps1 in the console session, packs the outputs.
$driverScript = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$dir = $PSScriptRoot
function Write-Result($h) { Write-Output ('SZA-STAGE-RESULT ' + (ConvertTo-Json -InputObject $h -Compress)) }
try {
    $spec = Get-Content -LiteralPath (Join-Path $dir 'job.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Get-ChildItem -LiteralPath (Split-Path $dir -Parent) -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -gt 0 })) {
        Write-Result @{ state = 'no-session' }; return
    }
    # PowerShell 7 comes as an MSI under Program Files or as a package with an alias on the user's PATH.
    $pwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (-not (Test-Path -LiteralPath $pwsh)) { $pwsh = [string](Get-Command -Name pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
    $system = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $shell = [string]$spec.shell
    if (-not $shell) { if ($pwsh) { $shell = 'pwsh' } else { $shell = 'powershell' } }
    if ($shell -eq 'pwsh') {
        if (-not $pwsh) { Write-Result @{ state = 'no-pwsh' }; return }
        $exe = $pwsh
    }
    else { $exe = $system }
    Set-Content -LiteralPath (Join-Path $dir 'shell.txt') -Value $exe -Encoding UTF8

    $work = [string]$spec.work
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    foreach ($rel in @($spec.clear)) {
        if ($rel) {
            $target = Join-Path $work $rel
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
        }
        else { Get-ChildItem -LiteralPath $work -Force | Remove-Item -Recurse -Force }
    }
    if ($spec.push) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $dir 'push.zip'), $work)
    }

    $name = "sza-stage-$($spec.id)"
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument ('--headless "{0}" -NoProfile -ExecutionPolicy Bypass -File "{1}"' -f $system, (Join-Path $dir 'job.ps1'))
    $level = if ($spec.elevated) { 'Highest' } else { 'Limited' }
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel $level
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds ([int]$spec.timeout + 120))
    Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    $state = 'done'
    $done = Join-Path $dir 'exit.txt'
    $started = Join-Path $dir 'started.txt'
    try {
        Start-ScheduledTask -TaskName $name
        $begin = Get-Date
        while (-not (Test-Path -LiteralPath $done)) {
            $seconds = ((Get-Date) - $begin).TotalSeconds
            if ($seconds -gt [int]$spec.timeout) { $state = 'timeout'; break }
            if ($seconds -gt 30 -and -not (Test-Path -LiteralPath $started)) { $state = 'not-started'; break }
            Start-Sleep -Milliseconds 300
        }
        if ($state -eq 'timeout' -and (Test-Path -LiteralPath $started)) {
            $null = & taskkill.exe /T /F /PID (Get-Content -LiteralPath $started -Raw).Trim() 2>&1
        }
    }
    finally {
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    }

    $outDir = Join-Path $dir 'out'
    $pullDir = Join-Path $outDir 'pull'
    New-Item -ItemType Directory -Force -Path $pullDir | Out-Null
    $missing = @()
    foreach ($rel in @($spec.pull)) {
        if (-not $rel) { continue }
        $source = Join-Path $work $rel
        if (-not (Test-Path -LiteralPath $source)) { $missing += $rel; continue }
        $destination = Join-Path $pullDir $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $destination -Parent) | Out-Null
        Copy-Item -LiteralPath $source -Destination $destination -Recurse -Force
    }
    foreach ($log in 'log.txt', 'err.txt') {
        $path = Join-Path $dir $log
        if (Test-Path -LiteralPath $path) { Copy-Item -LiteralPath $path -Destination $outDir -ErrorAction SilentlyContinue }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($outDir, (Join-Path $dir 'out.zip'))
    $code = $null
    if (Test-Path -LiteralPath $done) { $code = [int](Get-Content -LiteralPath $done -Raw).Trim() }
    Write-Result @{ state = $state; exit = $code; missing = @($missing) }
}
catch { Write-Result @{ state = 'error'; message = "$_" } }
'@

# Runs in the console session: one child process for the command, its streams in files, its exit code recorded.
$jobScript = @'
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
Set-Content -LiteralPath (Join-Path $dir 'started.txt') -Value $PID
$code = 1
try {
    $exe = (Get-Content -LiteralPath (Join-Path $dir 'shell.txt') -Raw -Encoding UTF8).Trim()
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dir 'command.ps1')
    $child = Start-Process -FilePath $exe -ArgumentList $arguments -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $dir 'log.txt') -RedirectStandardError (Join-Path $dir 'err.txt')
    $null = $child.Handle
    $child.WaitForExit()
    $code = $child.ExitCode
}
catch { Add-Content -LiteralPath (Join-Path $dir 'err.txt') -Value "$_" -Encoding UTF8 }
Set-Content -LiteralPath (Join-Path $dir 'exit.tmp') -Value $code
Move-Item -LiteralPath (Join-Path $dir 'exit.tmp') -Destination (Join-Path $dir 'exit.txt') -Force
'@

$shotScript = @'
param([string]$Out = 'shot.png', [string]$Process = '')
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SzaShot {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attribute, out RECT r, int size);
}
"@
[void][SzaShot]::SetProcessDPIAware()
if ($Process) {
    $session = (Get-Process -Id $PID).SessionId
    $target = Get-Process -Name $Process -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -eq $session -and $_.MainWindowHandle -ne [IntPtr]::Zero } |
        Sort-Object StartTime -Descending | Select-Object -First 1
    if (-not $target) { "no window of process $Process on the stage"; exit 1 }
    $handle = $target.MainWindowHandle
    $window = New-Object SzaShot+RECT
    [void][SzaShot]::GetWindowRect($handle, [ref]$window)
    $frame = New-Object SzaShot+RECT
    if ([SzaShot]::DwmGetWindowAttribute($handle, 9, [ref]$frame, 16) -ne 0) { $frame = $window }
    $full = New-Object Drawing.Bitmap(($window.Right - $window.Left), ($window.Bottom - $window.Top))
    $graphics = [Drawing.Graphics]::FromImage($full)
    $hdc = $graphics.GetHdc()
    [void][SzaShot]::PrintWindow($handle, $hdc, 2)
    $graphics.ReleaseHdc($hdc)
    $graphics.Dispose()
    $crop = New-Object Drawing.Rectangle(($frame.Left - $window.Left), ($frame.Top - $window.Top), ($frame.Right - $frame.Left), ($frame.Bottom - $frame.Top))
    $bitmap = $full.Clone($crop, $full.PixelFormat)
    $full.Dispose()
}
else {
    $bitmap = New-Object Drawing.Bitmap([SzaShot]::GetSystemMetrics(0), [SzaShot]::GetSystemMetrics(1))
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen(0, 0, 0, 0, $bitmap.Size)
    $graphics.Dispose()
}
$bitmap.Save((Join-Path (Get-Location).Path $Out), [Drawing.Imaging.ImageFormat]::Png)
"shot: $($bitmap.Width)x$($bitmap.Height)"
$bitmap.Dispose()
'@

$setupScript = @'
param([int]$Width, [int]$Height, [string]$Packages = '')
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SzaDisplay {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)] public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll")] public static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE m);
  [DllImport("user32.dll")] public static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE m, IntPtr hwnd, int flags, IntPtr param);
}
"@
$failed = $false
$mode = New-Object SzaDisplay+DEVMODE
$mode.dmSize = [Runtime.InteropServices.Marshal]::SizeOf($mode)
[void][SzaDisplay]::EnumDisplaySettings([NullString]::Value, -1, [ref]$mode)
if ($mode.dmPelsWidth -eq $Width -and $mode.dmPelsHeight -eq $Height) { "display: ${Width}x$Height already" }
else {
    $mode.dmPelsWidth = $Width; $mode.dmPelsHeight = $Height; $mode.dmFields = 0x180000
    $result = [SzaDisplay]::ChangeDisplaySettingsEx([NullString]::Value, [ref]$mode, [IntPtr]::Zero, 1, [IntPtr]::Zero)
    if ($result -eq 0) { "display: set ${Width}x$Height" } else { "display: ${Width}x$Height refused ($result)"; $failed = $true }
}
$ids = @('Microsoft.PowerShell') + @($Packages -split ',' | Where-Object { $_ })
foreach ($id in $ids) {
    if ($id -eq 'Microsoft.PowerShell' -and (Get-Command -Name pwsh.exe -CommandType Application -ErrorAction SilentlyContinue)) { "${id}: present"; continue }
    $null = & winget list --id $id --exact --source winget --accept-source-agreements 2>&1
    if ($LASTEXITCODE -eq 0) { "${id}: present"; continue }
    $log = & winget install --id $id --exact --source winget --silent --accept-source-agreements --accept-package-agreements 2>&1
    if ($LASTEXITCODE -eq 0) { "${id}: installed" }
    else { "${id}: install failed (exit $LASTEXITCODE)"; @($log) | Select-Object -Last 5; $failed = $true }
}
if ($failed) { exit 1 }
'@

$checkScript = @'
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$session = Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -gt 0 } | Select-Object -First 1
$video = Get-CimInstance Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution } | Select-Object -First 1
$answer = @{
    computer = $env:COMPUTERNAME
    session  = if ($session) { $session.SessionId } else { 0 }
    width    = [int]$video.CurrentHorizontalResolution
    height   = [int]$video.CurrentVerticalResolution
    pwsh     = [bool]((Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')) -or (Get-Command -Name pwsh.exe -CommandType Application -ErrorAction SilentlyContinue))
    freeGB   = [math]::Round((Get-PSDrive -Name $env:SystemDrive.TrimEnd(':')).Free / 1GB, 1)
}
Write-Output ('SZA-STAGE-RESULT ' + (ConvertTo-Json -InputObject $answer -Compress))
'@

# ---- host side ----

function Stop-Stage([int]$Code, [string]$Message) {
    if ($Code -eq 0) { Write-Output $Message } else { [Console]::Error.WriteLine("windows-stage: $Message") }
    exit $Code
}

function Get-StageConfig {
    $path = if ($Config) { $Config } elseif ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    if (-not (Test-Path -LiteralPath $path)) { Stop-Stage 2 "no stage machine configured: write $path (see -Help)" }
    try { $cfg = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    catch { Stop-Stage 2 "$path is not valid JSON: $($_.Exception.Message)" }
    $root = ([string]$cfg.root).Replace('\', '/').TrimEnd('/')
    if (([string]$cfg.ssh) -notmatch '^[A-Za-z0-9][A-Za-z0-9_.@-]*$') { Stop-Stage 2 "${path}: 'ssh' must be a plain SSH host alias" }
    if (-not (Test-DeviceLeaseId ([string]$cfg.leaseKey))) { Stop-Stage 2 "${path}: 'leaseKey' must be a lease key such as node:<id>" }
    if ($root -notmatch '^[A-Za-z]:/[A-Za-z0-9_./-]+$') { Stop-Stage 2 "${path}: 'root' must be an absolute Windows folder without spaces" }
    return [pscustomobject]@{
        Ssh    = [string]$cfg.ssh
        Key    = [string]$cfg.leaseKey
        Root   = $root
        Width  = if ($cfg.width) { [int]$cfg.width } else { 1920 }
        Height = if ($cfg.height) { [int]$cfg.height } else { 1080 }
    }
}

function Invoke-StageSsh($Stage, [string[]]$Remote) {
    $lines = @(& $sshExe @sshOptions $Stage.Ssh @Remote 2>&1 | ForEach-Object { "$_" })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Lines = $lines }
}

function Copy-StageFile([string[]]$Source, [string]$Destination) {
    $lines = @(& $scpExe -q -o BatchMode=yes -o ConnectTimeout=8 @Source $Destination 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) { Stop-Stage 2 "copy failed (scp exit $LASTEXITCODE): $($lines -join ' ')" }
}

function Get-StageAnswer($Result) {
    $line = $Result.Lines | Where-Object { $_.StartsWith('SZA-STAGE-RESULT ') } | Select-Object -Last 1
    if (-not $line) { Stop-Stage 2 "the stage did not answer (ssh exit $($Result.Code)): $(($Result.Lines | Select-Object -Last 5) -join ' | ')" }
    return ($line.Substring('SZA-STAGE-RESULT '.Length) | ConvertFrom-Json)
}

function New-StageDirectory($Stage, [string]$Remote) {
    $result = Invoke-StageSsh $Stage @('powershell', '-NoProfile', '-Command', "New-Item -ItemType Directory -Force -Path $Remote")
    if ($result.Code -ne 0) { Stop-Stage 2 "the stage is unreachable (ssh exit $($result.Code)): $(($result.Lines | Select-Object -Last 3) -join ' | ')" }
}

# Zips the push items with their path under $BaseDir; returns the relative roots the stage clears before unpacking.
function New-StagePushZip([string]$ZipPath, [string]$BaseDir, [string[]]$Items) {
    $zip = [IO.Compression.ZipFile]::Open($ZipPath, [IO.Compression.ZipArchiveMode]::Create)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $roots = [Collections.Generic.List[string]]::new()
    try {
        foreach ($item in $Items) {
            $source = [IO.Path]::GetFullPath($item, $BaseDir)
            if (-not (Test-Path -LiteralPath $source)) { Stop-Stage 2 "push: not found: $item" }
            $relative = [IO.Path]::GetRelativePath($BaseDir, $source)
            if ($relative -eq '.') { $relative = '' }
            elseif ($relative -match '^\.\.([\\/]|$)' -or [IO.Path]::IsPathRooted($relative)) { $relative = Split-Path -Leaf $source }
            $roots.Add($relative)
            $isFile = Test-Path -LiteralPath $source -PathType Leaf
            $files = if ($isFile) { @($source) } else { [IO.Directory]::EnumerateFiles($source, '*', [IO.SearchOption]::AllDirectories) }
            foreach ($file in $files) {
                $name = if ($isFile) { $relative } else { Join-Path $relative ([IO.Path]::GetRelativePath($source, $file)) }
                $name = $name.Replace('\', '/')
                if ($seen.Add($name)) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file, $name) }
            }
        }
    }
    finally { $zip.Dispose() }
    return $roots.ToArray()
}

# One job on the stage: push, run in the console session, pull. Returns the driver's answer and the local job files.
function Invoke-StageJob {
    param($Stage, [string]$JobId, [string]$Line, [string]$BaseDir, [string[]]$PushItems, [string[]]$PullItems,
        [string]$WorkName, [string]$ShellName, [bool]$RunElevated, [bool]$Keep, [hashtable]$Extra = @{})

    $local = $localDir
    [void](New-Item -ItemType Directory -Force -Path $local)
    $remoteJob = "$($Stage.Root)/jobs/$JobId"
    $workPath = if ($WorkName) { "$($Stage.Root)/work/$WorkName" } else { "$remoteJob/work" }
    $utf8Bom = [Text.UTF8Encoding]::new($true)
    $files = [Collections.Generic.List[string]]::new()
    $write = {
        param([string]$Name, [string]$Text)
        $path = Join-Path $local $Name
        [IO.File]::WriteAllText($path, $Text, $utf8Bom)
        $files.Add($path)
    }

    $clear = @()
    if ($PushItems.Count -gt 0) {
        $zipPath = Join-Path $local 'push.zip'
        $clear = @(New-StagePushZip $zipPath $BaseDir $PushItems)
        $files.Add($zipPath)
    }
    foreach ($name in $Extra.Keys) { & $write $name $Extra[$name] }
    & $write 'driver.ps1' $driverScript
    & $write 'job.ps1' $jobScript
    $quotedWork = $workPath.Replace("'", "''")
    $quotedJob = $remoteJob.Replace("'", "''")
    $commandText = @"
[Console]::OutputEncoding = New-Object Text.UTF8Encoding(`$false)
`$OutputEncoding = [Console]::OutputEncoding
`$ProgressPreference = 'SilentlyContinue'
`$SzaStageJob = '$quotedJob'
Set-Location -LiteralPath '$quotedWork'
`$global:LASTEXITCODE = 0
$Line
if (`$?) { exit 0 }
if (`$LASTEXITCODE) { exit `$LASTEXITCODE }
exit 1
"@
    & $write 'command.ps1' $commandText
    $spec = [ordered]@{
        id = $JobId; shell = $ShellName; elevated = $RunElevated; timeout = $TimeoutSeconds; work = $workPath
        push = ($PushItems.Count -gt 0); clear = @($clear); pull = @($PullItems)
    }
    & $write 'job.json' ($spec | ConvertTo-Json -Depth 4)

    New-StageDirectory $Stage $remoteJob
    Copy-StageFile $files.ToArray() "$($Stage.Ssh):$remoteJob/"
    $answer = Get-StageAnswer (Invoke-StageSsh $Stage @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$remoteJob/driver.ps1"))

    $results = Join-Path $local 'out'
    if ($answer.state -in @('done', 'timeout', 'not-started')) {
        Copy-StageFile @("$($Stage.Ssh):$remoteJob/out.zip") (Join-Path $local 'out.zip')
        [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $local 'out.zip'), $results, $true)
    }
    if (-not $Keep) {
        [void](Invoke-StageSsh $Stage @('powershell', '-NoProfile', '-Command', "Remove-Item -Recurse -Force -ErrorAction SilentlyContinue -LiteralPath $remoteJob"))
    }
    return [pscustomobject]@{ Answer = $answer; Results = $results }
}

# Saves the job's logs under $LogDir and prints their tail.
function Show-StageLog($Job, [string]$LogDir) {
    foreach ($name in 'log.txt', 'err.txt') {
        $path = Join-Path $Job.Results $name
        if (-not (Test-Path -LiteralPath $path) -or (Get-Item -LiteralPath $path).Length -eq 0) { continue }
        [void](New-Item -ItemType Directory -Force -Path $LogDir)
        Copy-FileDoItem -Source $path -Destination $LogDir -Replace -Permanent
        Write-Output "--- stage $name (last $Tail lines, full: $(Join-Path $LogDir $name))"
        Get-Content -LiteralPath $path -Encoding utf8 -Tail $Tail
    }
}

# A job that did not run to its end is "could not verify".
function Assert-StageAnswer($Answer) {
    switch ($Answer.state) {
        'done' { return }
        'no-session' { Stop-Stage 2 'nobody is signed in at the stage console' }
        'no-pwsh' { Stop-Stage 2 'PowerShell 7 is not installed on the stage: run setup, or pass -Shell powershell' }
        'timeout' { Stop-Stage 2 "the command passed the time limit of $TimeoutSeconds s and was stopped" }
        'not-started' { Stop-Stage 2 'the task did not start: the console session belongs to another user' }
        default { Stop-Stage 2 "stage driver: $($Answer.message)" }
    }
}

$stage = Get-StageConfig
$baseDir = if ($Base) { [IO.Path]::GetFullPath($Base, (Get-Location).ProviderPath) } else { (Get-Location).ProviderPath }
$jobId = '{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), ([guid]::NewGuid().ToString('N').Substring(0, 6))
$stageTemp = Join-Path (Join-Path $baseDir 'temp') 'stage'
$localDir = Join-Path ([IO.Path]::GetTempPath()) "sza-stage-$jobId"

if ($Work -and $Work -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { Stop-Stage 2 "-Work '$Work' must be a plain folder name" }
# `pwsh -File` hands a list over as one string, so the list parameters split on , and ;.
$Push = @($Push -split '[,;]' | ForEach-Object Trim | Where-Object { $_ })
$Pull = @($Pull -split '[,;]' | ForEach-Object Trim | Where-Object { $_ })
$Package = @($Package -split '[,;]' | ForEach-Object Trim | Where-Object { $_ })
foreach ($item in $Pull) {
    if ([IO.Path]::IsPathRooted($item) -or $item -match '(^|[\\/])\.\.([\\/]|$)') { Stop-Stage 2 "-Pull '$item' must be relative to the work folder" }
}

if ($Verb -eq 'release') {
    $released = Invoke-DeviceLease -Verb Release -Id $stage.Key
    Write-Output $released.Text
    exit $released.Exit
}

if ($Verb -eq 'check') {
    $toolDir = "$($stage.Root)/tools"
    [void](New-Item -ItemType Directory -Force -Path $localDir)
    try {
        $script = Join-Path $localDir 'check.ps1'
        [IO.File]::WriteAllText($script, $checkScript, [Text.UTF8Encoding]::new($true))
        New-StageDirectory $stage $toolDir
        Copy-StageFile @($script) "$($stage.Ssh):$toolDir/check.ps1"
        $answer = Get-StageAnswer (Invoke-StageSsh $stage @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$toolDir/check.ps1"))
    }
    finally { Remove-FileDoItem -Path $localDir -Permanent -IgnoreErrors }
    $problems = @()
    if ($answer.session -le 0) { $problems += 'nobody is signed in at the console' }
    if ($answer.width -ne $stage.Width -or $answer.height -ne $stage.Height) { $problems += "screen is $($answer.width)x$($answer.height), not $($stage.Width)x$($stage.Height) (run setup)" }
    if (-not $answer.pwsh) { $problems += 'PowerShell 7 is missing (run setup)' }
    $holder = Invoke-DeviceLease -Verb Status -Id $stage.Key
    Write-Output "windows-stage: $($answer.computer) screen $($answer.width)x$($answer.height), session $($answer.session), free $($answer.freeGB) GB"
    Write-Output $holder.Text
    if ($problems.Count -gt 0) { Stop-Stage 1 ('not ready: ' + ($problems -join '; ')) }
    Stop-Stage 0 'windows-stage: ready'
}

if ($Verb -eq 'run' -and -not $Command) { Stop-Stage 2 'run needs -Command' }

# A screenshot only reads the stage, so it takes no lease.
$fresh = $false
if ($Verb -ne 'shot') {
    $claim = Invoke-DeviceLease -Verb Claim -Id $stage.Key -Reason $Reason
    if ($claim.Exit -eq 3) { Stop-Stage 3 $claim.Text }
    if ($claim.Exit -ne 0) { Stop-Stage 2 $claim.Text }
    $fresh = ($claim.Outcome -eq 'claimed')
}

$job = $null
$code = 0
try {
    if ($Verb -eq 'shot') {
        $target = if ($Out) { [IO.Path]::GetFullPath($Out, (Get-Location).ProviderPath) } else { Join-Path $stageTemp "shot-$jobId.png" }
        if ($Process -and $Process -notmatch '^[A-Za-z0-9_.-]+$') { Stop-Stage 2 "-Process '$Process' must be a plain process name" }
        $line = '& (Join-Path $SzaStageJob ''shot.ps1'') -Out shot.png'
        if ($Process) { $line += " -Process '$($Process -replace '\.exe$', '')'" }
        $job = Invoke-StageJob -Stage $stage -JobId $jobId -Line $line -BaseDir $baseDir -PushItems @() -PullItems @('shot.png') `
            -WorkName '' -ShellName 'powershell' -RunElevated $false -Keep $false -Extra @{ 'shot.ps1' = $shotScript }
        Assert-StageAnswer $job.Answer
        $picture = Join-Path (Join-Path $job.Results 'pull') 'shot.png'
        if ($job.Answer.exit -ne 0 -or -not (Test-Path -LiteralPath $picture)) {
            Show-StageLog $job (Join-Path $stageTemp $jobId)
            $code = 1
        }
        else {
            [void](New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target))
            Copy-FileDoItem -Source $picture -Destination $target -Replace -Permanent
            Write-Output "windows-stage: shot $target"
        }
    }
    elseif ($Verb -eq 'setup') {
        foreach ($id in $Package) { if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*$') { Stop-Stage 2 "-Package '$id' is not a winget id" } }
        $line = "& (Join-Path `$SzaStageJob 'setup.ps1') -Width $($stage.Width) -Height $($stage.Height) -Packages '$($Package -join ',')'"
        $job = Invoke-StageJob -Stage $stage -JobId $jobId -Line $line -BaseDir $baseDir -PushItems @() -PullItems @() `
            -WorkName '' -ShellName 'powershell' -RunElevated $true -Keep $false -Extra @{ 'setup.ps1' = $setupScript }
        Show-StageLog $job (Join-Path $stageTemp $jobId)
        Assert-StageAnswer $job.Answer
        $code = if ($job.Answer.exit -eq 0) { 0 } else { 1 }
        Write-Output "windows-stage: setup exit $($job.Answer.exit)"
    }
    else {
        $logDir = Join-Path $stageTemp $jobId
        $outDir = if ($Out) { [IO.Path]::GetFullPath($Out, (Get-Location).ProviderPath) } else { $logDir }
        $job = Invoke-StageJob -Stage $stage -JobId $jobId -Line $Command -BaseDir $baseDir -PushItems $Push -PullItems $Pull `
            -WorkName $Work -ShellName $Shell -RunElevated $Elevated.IsPresent -Keep $Hold.IsPresent
        Show-StageLog $job $logDir
        Assert-StageAnswer $job.Answer
        $pulled = @(Get-ChildItem -LiteralPath (Join-Path $job.Results 'pull') -Force -ErrorAction SilentlyContinue)
        if ($pulled.Count -gt 0) {
            Copy-FileDoItem -Source (Join-Path $job.Results 'pull') -Destination $outDir -Replace -Permanent
        }
        $missing = @($job.Answer.missing | Where-Object { $_ })
        if ($missing.Count -gt 0) { Write-Output "windows-stage: not produced on the stage: $($missing -join ', ')" }
        if ($job.Answer.exit -ne 0 -or $missing.Count -gt 0) { $code = 1 }
        $where = if ($pulled.Count -gt 0) { "; pulled into $outDir" } else { '' }
        Write-Output "windows-stage: command exit $($job.Answer.exit)$where"
    }
}
finally {
    Remove-FileDoItem -Path $localDir -Permanent -IgnoreErrors
    if ($fresh -and -not $Hold) { [void](Invoke-DeviceLease -Verb Release -Id $stage.Key) }
}
exit $code
