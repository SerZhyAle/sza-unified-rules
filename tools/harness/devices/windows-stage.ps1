#requires -Version 7.0
<#
.SYNOPSIS
    Run Windows UI checks and screenshot captures in the desktop session of the stage machine, not on this PC.

.DESCRIPTION
    A Windows visual check - opening windows, driving input, UI Automation, screenshots - takes the desktop it runs on.
    This tool moves it to the stage machine (canon TESTING_AND_QA section 4, skill windows-stage): it copies the files
    over SSH, starts the command in the signed-in user's console session through a scheduled task (SSH alone has no
    desktop), waits for it and copies the outputs back. Build on this PC and push the built program with the scripts.

    The stage machine is named by <portfolio root>\stage.json (or -Config, or SZA_STAGE_CONFIG). It holds either one
    stage object or a pool of stages:

        {"ssh":"<alias>","leaseKey":"node:<id>","root":"C:/SzaStage","width":1920,"height":1080,"vm":"<name>"}
        {"stages":[{"name":"<id>","ssh":"<alias>","leaseKey":"node:<id>","vm":"<name>"}, ...],"root":"C:/SzaStage","width":1920,"height":1080}

    A stage entry with `"byNameOnly": true` carries a person's live session (a signed-in browser): a pool never picks it
    without -Stage, and naming it prints a warning with the entry's `note` before anything runs on it.

    A bare JSON array of stage objects is also accepted. Pool entries inherit top-level `root`, `width` and `height`
    when omitted. `name` defaults to `ssh`. Without -Stage, a pool reuses the stage this session already holds, or
    claims the first free stage atomically (`-Any`). `ssh` is a host alias of the SSH client configuration with key
    authentication; `root` is a folder on the stage without spaces. Each stage needs a signed-in console session of
    the SSH user. `vm` is optional: the Hyper-V machine on this PC that is the stage. With it the tool starts a stage
    that is off (administrator rights, taken itself). Inside the stage an agent does what it needs with administrator
    rights and asks nobody.

.PARAMETER Verb
    check   - read-only: reachable, signed-in session, screen size, PowerShell 7, free disk, lease holder.
    up      - make the stage answer with a signed-in session: start its VM, reboot a guest left at the sign-in screen.
    setup   - set the screen size and the display scale (-Scale, default 100) and install PowerShell 7 and every
              -Package (winget id) that is missing. A changed scale reboots the stage and waits for the session.
    run     - push -Push (relative to -Base, layout kept), run -Command in the desktop session with the work folder as
              the current directory, copy -Pull back under -Out. A program the command starts keeps running.
    shot    - a PNG of the whole stage screen, or of the main window of -Process.
    release - put the stage to sleep and give back the lease this session holds.

    A stage under the owner's hold (a lease of its leaseKey with the session id 'owner-hold') is never contacted by any
    verb, check included: it is reported as skipped with the hold's reason. When no other stage is selected the call
    answers 3.

    A stage with a `vm` is saved when its lease ends - at release, and after a run or setup without -Hold - because an
    awake one holds this PC's memory. The next call wakes it with its session and programs in place. Use -Hold for
    several calls in a row, so it does not sleep and wake between them.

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
    Keep the stage lease and the work folder after run, for a program left running for later shots or for the next
    call. End the series with release.

.PARAMETER KeepRunning
    release, run, setup: do not put the stage to sleep: the owner is using it, or another session takes it next.

.PARAMETER Shell
    run: pwsh or powershell (Windows PowerShell 5.1); default pwsh when the stage has it.

.PARAMETER Elevated
    run: with administrator rights, for an installer; default the signed-in user's ordinary rights.

.PARAMETER Scale
    setup: the display scale in percent, default 100. setup without it puts the stage back after a scale check.

.PARAMETER Package
    setup: winget ids of the runtimes a product needs. -Push, -Pull and -Package also take one comma or semicolon list.

.PARAMETER TimeoutSeconds
    The command is stopped after this long (default 900) and the call answers 2.

.PARAMETER Reason
    Free text kept in the lease and shown by device-lease Status; name the scenario or the ticket.

.PARAMETER Stage
    Pick one stage from a configured pool (matches `name`, `ssh`, `vm`, or `leaseKey`, case-insensitive). When omitted,
    a pool reuses the stage this session already holds or claims the first free one.

.PARAMETER Config
    Override the path to stage.json (same as SZA_STAGE_CONFIG).

.PARAMETER Holder
    Optional label inside the session (see device-lease.ps1), default SZA_DEVICE_HOLDER. Subagents of one session with
    distinct labels take separate stages of a pool, and release drops only the caller's holder's stage.

.NOTES
    Exit codes: 0 done (run: the command exited 0 and every -Pull item came back); 1 the command or the check failed;
    2 could not verify - not configured, unreachable, nobody signed in, time limit, bad -Holder label; 3 another session,
    or another holder of this one, holds the lease; 4 release refused.
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Position = 0, Mandatory, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Help')]
    [ValidateSet('check', 'up', 'setup', 'run', 'shot', 'release')][string]$Verb,
    [string]$Command = '',
    [string]$Base = '',
    [string[]]$Push = @(),
    [string[]]$Pull = @(),
    [string]$Out = '',
    [string]$Work = '',
    [ValidateSet('', 'pwsh', 'powershell')][string]$Shell = '',
    [switch]$Elevated,
    [switch]$Hold,
    [switch]$KeepRunning,
    [string]$Process = '',
    [ValidateSet(100, 125, 150, 175, 200)][int]$Scale = 100,
    [string[]]$Package = @(),
    [ValidateRange(10, 7200)][int]$TimeoutSeconds = 900,
    [int]$Tail = 60,
    [string]$Reason = 'windows-stage',
    [string]$Stage = '',
    [string]$Config = '',
    [string]$Holder = '',
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($Help) { . (Join-Path $PSScriptRoot '../_help.ps1'); Show-SzaHelp $PSCommandPath; exit 0 }
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot '_device-lease.ps1')
# Local copies and temp removal go through FileDO; the guest scripts below run on the stage and stay native.
if (-not (Test-Path -LiteralPath 'Function:\Resolve-SzaFileDoCli')) { . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1') }

$sshExe = if ($env:SZA_STAGE_SSH) { $env:SZA_STAGE_SSH } else { 'ssh' }
$scpExe = if ($env:SZA_STAGE_SCP) { $env:SZA_STAGE_SCP } else { 'scp' }
$sshOptions = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'ServerAliveInterval=15')
# How long a started or rebooted stage may take to answer with a signed-in session.
$bootSeconds = 240

# ---- guest scripts: Windows PowerShell 5.1 compatible, copied to the stage and run by path ----
# Native on purpose: the guest has no FileDO, so these strings keep Get-Process, taskkill, ZipFile, Move-Item and
# Start-Sleep.

# Prefixed to the driver and the check: what the desktop really is, whoever is looking at it.
$desktopScript = @'
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class SzaWts {
  [StructLayout(LayoutKind.Sequential)] struct SessionInfo { public int Id; public IntPtr Station; public int State; }
  public class Session { public int Id; public int State; public int Flags; public int Protocol; public string Station; public string User; public int Width; public int Height; }
  [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WTSEnumerateSessionsW(IntPtr server, int reserved, int version, out IntPtr info, out int count);
  [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WTSQuerySessionInformationW(IntPtr server, int session, int infoClass, out IntPtr buffer, out int bytes);
  [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr memory);
  static IntPtr Query(int id, int infoClass, int size) {
    IntPtr buffer; int bytes;
    if (!WTSQuerySessionInformationW(IntPtr.Zero, id, infoClass, out buffer, out bytes)) return IntPtr.Zero;
    if (bytes < size) { WTSFreeMemory(buffer); return IntPtr.Zero; }
    return buffer;
  }
  static string Text(int id, int infoClass) {
    IntPtr b = Query(id, infoClass, 2);
    if (b == IntPtr.Zero) return "";
    string value = Marshal.PtrToStringUni(b); WTSFreeMemory(b); return value;
  }
  public static Session[] List() {
    IntPtr info; int count;
    if (!WTSEnumerateSessionsW(IntPtr.Zero, 0, 1, out info, out count)) throw new System.ComponentModel.Win32Exception();
    var list = new List<Session>();
    int step = Marshal.SizeOf(typeof(SessionInfo));
    for (int i = 0; i < count; i++) {
      var raw = (SessionInfo)Marshal.PtrToStructure(new IntPtr(info.ToInt64() + i * step), typeof(SessionInfo));
      var s = new Session { Id = raw.Id, State = raw.State, Flags = -1, User = Text(raw.Id, 5), Station = Text(raw.Id, 6) };
      if (s.Id == 0 || s.User.Length == 0) continue;
      IntPtr b = Query(s.Id, 16, 2);
      if (b != IntPtr.Zero) { s.Protocol = Marshal.ReadInt16(b); WTSFreeMemory(b); }
      b = Query(s.Id, 15, 8);
      if (b != IntPtr.Zero) { s.Width = Marshal.ReadInt32(b); s.Height = Marshal.ReadInt32(b, 4); WTSFreeMemory(b); }
      // WTSINFOEX: level, padding, then session id, state and flags (0 locked, 1 unlocked).
      b = Query(s.Id, 25, 20);
      if (b != IntPtr.Zero) { if (Marshal.ReadInt32(b) == 1) s.Flags = Marshal.ReadInt32(b, 16); WTSFreeMemory(b); }
      list.Add(s);
    }
    WTSFreeMemory(info);
    return list.ToArray();
  }
}
"@
function Get-SzaSession {
    $all = @([SzaWts]::List())
    $pick = @(@($all | Where-Object { $_.State -eq 0 }) + @($all | Where-Object { $_.State -eq 4 })) | Select-Object -First 1
    if (-not $pick) { return @{ session = 0; sessionState = 'none'; viewer = $false; clientWidth = 0; clientHeight = 0 } }
    $logon = Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $pick.Id }
    $state = if ($pick.State -eq 4) { 'disconnected' } elseif ($pick.Flags -eq 0 -or $logon) { 'locked' } else { 'active' }
    $viewer = $pick.State -eq 0 -and ($pick.Protocol -eq 2 -or $pick.Station -like 'RDP-*')
    return @{ session = $pick.Id; sessionState = $state; viewer = [bool]$viewer; clientWidth = $pick.Width; clientHeight = $pick.Height }
}
# SSH has no desktop, so a short headless task asks from inside the signed-in session; $null when it cannot.
function Get-SzaDisplay([string]$Dir) {
    $id = [guid]::NewGuid().ToString('N')
    $out = Join-Path $Dir "desktop-$id.txt"
    $quoted = $out.Replace("'", "''")
    $code = @(
        "Add-Type -Namespace Sza -Name Gdi -MemberDefinition '[DllImport(""user32.dll"")] public static extern bool SetProcessDPIAware(); [DllImport(""user32.dll"")] public static extern int GetSystemMetrics(int i); [DllImport(""user32.dll"")] public static extern System.IntPtr GetDC(System.IntPtr h); [DllImport(""gdi32.dll"")] public static extern int GetDeviceCaps(System.IntPtr dc, int i);'"
        '[void][Sza.Gdi]::SetProcessDPIAware()'
        '$text = ''{0} {1} {2}'' -f [Sza.Gdi]::GetSystemMetrics(0), [Sza.Gdi]::GetSystemMetrics(1), [Sza.Gdi]::GetDeviceCaps([Sza.Gdi]::GetDC([IntPtr]::Zero), 88)'
        "Set-Content -LiteralPath '$quoted.tmp' -Value `$text"
        "Move-Item -LiteralPath '$quoted.tmp' -Destination '$quoted'"
    ) -join "`n"
    $name = "sza-stage-desktop-$id"
    try {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
        $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -EncodedCommand $encoded"
        $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings -Force | Out-Null
        Start-ScheduledTask -TaskName $name
        $begin = Get-Date
        while (-not (Test-Path -LiteralPath $out)) {
            if (((Get-Date) - $begin).TotalSeconds -gt 15) { return $null }
            Start-Sleep -Milliseconds 200
        }
        $parts = (Get-Content -LiteralPath $out -Raw).Trim() -split ' '
        return @{ width = [int]$parts[0]; height = [int]$parts[1]; dpi = [int]$parts[2] }
    }
    catch { return $null }
    finally {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $out, "$out.tmp" -Force -ErrorAction SilentlyContinue
    }
}

'@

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
    $desktop = Get-SzaSession
    $refusal = if ($desktop.sessionState -in 'locked', 'disconnected') { "session-$($desktop.sessionState)" } elseif ($desktop.viewer) { 'viewer-attached' }
    if ($refusal) {
        $answer = @{ state = $refusal }
        $display = if ($desktop.sessionState -eq 'active') { Get-SzaDisplay $dir }
        if ($display) { $answer.width = $display.width; $answer.height = $display.height; $answer.dpi = $display.dpi }
        Write-Result $answer; return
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
  [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
  [DllImport("gdi32.dll")] public static extern int GetDeviceCaps(IntPtr hdc, int index);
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
$dpi = [SzaShot]::GetDeviceCaps([SzaShot]::GetDC([IntPtr]::Zero), 88)
"shot: $([SzaShot]::GetSystemMetrics(0))x$([SzaShot]::GetSystemMetrics(1)) at $([int]($dpi * 100 / 96))% (dpi $dpi)"
$bitmap.Dispose()
'@

$setupScript = @'
param([int]$Width, [int]$Height, [int]$Dpi = 96, [string]$Packages = '')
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
# The scale applies at the next sign-in: the host reboots the stage when the applied DPI differs.
# Pin Win8DpiScaling=1 even for 96 DPI so physical HiDPI panels (whose recommended scale is 150%) do not revert.
$desktop = 'HKCU:\Control Panel\Desktop'
Set-ItemProperty -LiteralPath $desktop -Name LogPixels -Value $Dpi -Type DWord
Set-ItemProperty -LiteralPath $desktop -Name Win8DpiScaling -Value 1 -Type DWord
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
$desktop = Get-SzaSession
$display = if ($desktop.sessionState -eq 'active') { Get-SzaDisplay $PSScriptRoot }
if (-not $display) {
    $width = $desktop.clientWidth; $height = $desktop.clientHeight
    if (-not $width -or -not $height) {
        $video = Get-CimInstance Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution } | Select-Object -First 1
        $width = [int]$video.CurrentHorizontalResolution; $height = [int]$video.CurrentVerticalResolution
    }
    $applied = (Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop\WindowMetrics' -ErrorAction SilentlyContinue).AppliedDPI
    $display = @{ width = $width; height = $height; dpi = if ($applied) { [int]$applied } else { 96 } }
}
$answer = @{
    dpi          = $display.dpi
    boot         = [string](Get-CimInstance Win32_OperatingSystem).LastBootUpTime.Ticks
    computer     = $env:COMPUTERNAME
    session      = $desktop.session
    sessionState = $desktop.sessionState
    viewer       = $desktop.viewer
    width        = $display.width
    height       = $display.height
    pwsh         = [bool]((Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')) -or (Get-Command -Name pwsh.exe -CommandType Application -ErrorAction SilentlyContinue))
    freeGB       = [math]::Round((Get-PSDrive -Name $env:SystemDrive.TrimEnd(':')).Free / 1GB, 1)
}
Write-Output ('SZA-STAGE-RESULT ' + (ConvertTo-Json -InputObject $answer -Compress))
'@

# ---- host side ----

function Stop-Stage([int]$Code, [string]$Message) {
    if ($Code -eq 0) { Write-Output $Message } else { [Console]::Error.WriteLine("windows-stage: $Message") }
    exit $Code
}

function ConvertTo-StageEntry($Cfg, [string]$Path, $Defaults) {
    $rawRoot = if ($Cfg.PSObject.Properties['root'] -and [string]$Cfg.root) { [string]$Cfg.root } elseif ($Defaults.Root) { [string]$Defaults.Root } else { '' }
    $root = $rawRoot.Replace('\', '/').TrimEnd('/')
    $ssh = if ($Cfg.PSObject.Properties['ssh']) { [string]$Cfg.ssh } else { '' }
    $leaseKey = if ($Cfg.PSObject.Properties['leaseKey']) { [string]$Cfg.leaseKey } else { '' }
    if ($ssh -notmatch '^[A-Za-z0-9][A-Za-z0-9_.@-]*$') { Stop-Stage 2 "${Path}: 'ssh' must be a plain SSH host alias" }
    if (-not (Test-DeviceLeaseId $leaseKey)) { Stop-Stage 2 "${Path}: 'leaseKey' must be a lease key such as node:<id>" }
    if ($root -notmatch '^[A-Za-z]:/[A-Za-z0-9_./-]+$') { Stop-Stage 2 "${Path}: 'root' must be an absolute Windows folder without spaces" }
    $vm = if ($Cfg.PSObject.Properties['vm'] -and $null -ne $Cfg.vm) { [string]$Cfg.vm } else { '' }
    if ($vm -and $vm -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { Stop-Stage 2 "${Path}: 'vm' must be a plain Hyper-V machine name" }
    $name = if ($Cfg.PSObject.Properties['name'] -and [string]$Cfg.name) { [string]$Cfg.name } else { $ssh }
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { Stop-Stage 2 "${Path}: 'name' must be a plain stage name" }
    $width = if ($Cfg.PSObject.Properties['width'] -and $Cfg.width) { [int]$Cfg.width } elseif ($Defaults.Width) { [int]$Defaults.Width } else { 1920 }
    $height = if ($Cfg.PSObject.Properties['height'] -and $Cfg.height) { [int]$Cfg.height } elseif ($Defaults.Height) { [int]$Defaults.Height } else { 1080 }
    $byName = [bool]($Cfg.PSObject.Properties['byNameOnly'] -and $Cfg.byNameOnly)
    $note = if ($Cfg.PSObject.Properties['note']) { [string]$Cfg.note } else { '' }
    return [pscustomobject]@{
        Name       = $name
        Vm         = $vm
        Ssh        = $ssh
        Key        = $leaseKey
        Root       = $root
        Width      = $width
        Height     = $height
        ByNameOnly = $byName
        Note       = $note
    }
}

function Get-StagePool {
    $path = if ($Config) { $Config } elseif ($env:SZA_STAGE_CONFIG) { $env:SZA_STAGE_CONFIG } else { Join-Path (Get-PqRoot) 'stage.json' }
    if (-not (Test-SzaFileDoPath -Path $path)) { Stop-Stage 2 "no stage machine configured: write $path (see -Help)" }
    try { $raw = (Get-SzaFileDoText -Path $path) | ConvertFrom-Json }
    catch { Stop-Stage 2 "$path is not valid JSON: $($_.Exception.Message)" }
    $defaults = @{ Root = ''; Width = 0; Height = 0 }
    $entries = @()
    if ($raw -is [array]) {
        $entries = @($raw)
        if ($entries.Count -eq 0) { Stop-Stage 2 "${path}: stage array must not be empty" }
    }
    elseif ($raw -and $raw.PSObject.Properties['stages']) {
        if ($raw.PSObject.Properties['root'] -and [string]$raw.root) { $defaults.Root = [string]$raw.root }
        if ($raw.PSObject.Properties['width'] -and $raw.width) { $defaults.Width = [int]$raw.width }
        if ($raw.PSObject.Properties['height'] -and $raw.height) { $defaults.Height = [int]$raw.height }
        $entries = @($raw.stages)
        if ($entries.Count -eq 0) { Stop-Stage 2 "${path}: 'stages' must be a non-empty array" }
    }
    else {
        $entries = @($raw)
    }
    $pool = [Collections.Generic.List[object]]::new()
    $seenNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $seenKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $entries) {
        if ($null -eq $item) { Stop-Stage 2 "${path}: stage entry must be an object" }
        $entry = ConvertTo-StageEntry $item $path $defaults
        if (-not $seenNames.Add($entry.Name)) { Stop-Stage 2 "${path}: duplicate stage name '$($entry.Name)'" }
        if (-not $seenKeys.Add($entry.Key)) { Stop-Stage 2 "${path}: duplicate stage leaseKey '$($entry.Key)'" }
        $pool.Add($entry)
    }
    return $pool.ToArray()
}

function Resolve-StageCandidates([object[]]$Pool, [string]$RequestedName) {
    if ([string]::IsNullOrWhiteSpace($RequestedName)) { return @($Pool) }
    $match = @($Pool | Where-Object {
            $_.Name -ieq $RequestedName -or $_.Ssh -ieq $RequestedName -or
            ($_.Vm -and $_.Vm -ieq $RequestedName) -or $_.Key -ieq $RequestedName
        })
    if ($match.Count -eq 0) {
        Stop-Stage 2 "unknown stage '$RequestedName' (configured: $(($Pool | ForEach-Object Name) -join ', '))"
    }
    return @($match[0])
}

function Find-OwnHeldStages([object[]]$Candidates) {
    $keys = @($Candidates | ForEach-Object Key)
    $st = Invoke-DeviceLease -Verb Status -Id $keys -Holder $Holder
    if ($st.Exit -ne 0 -or $null -eq $st.Data) { return @() }
    $mine = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($lease in @($st.Data)) {
        if ($lease.mine) { [void]$mine.Add([string]$lease.id) }
    }
    return @($Candidates | Where-Object { $mine.Contains($_.Key) })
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
    $make = @('powershell', '-NoProfile', '-Command', "New-Item -ItemType Directory -Force -Path $Remote")
    $result = Invoke-StageSsh $Stage $make
    # A screenshot holds no lease, so it never powers the stage.
    if ($result.Code -ne 0 -and $Stage.Vm -and $Verb -ne 'shot') {
        [void](Start-Stage $Stage)
        $result = Invoke-StageSsh $Stage $make
    }
    if ($result.Code -ne 0 -and $Stage.Vm -and $Verb -eq 'shot') { Stop-Stage 2 'the stage is unreachable, likely asleep: a shot never wakes it. Start the program with run -Hold, then shoot' }
    if ($result.Code -ne 0) { Stop-Stage 2 "the stage is unreachable (ssh exit $($result.Code)): $(($result.Lines | Select-Object -Last 3) -join ' | ')" }
}

# The read-only look at the stage; $null when it does not answer.
function Read-StageProbe($Stage) {
    $toolDir = "$($Stage.Root)/tools"
    $made = Invoke-StageSsh $Stage @('powershell', '-NoProfile', '-Command', "New-Item -ItemType Directory -Force -Path $toolDir")
    if ($made.Code -ne 0) { return $null }
    New-SzaFileDoDirectory -Path $localDir -Permanent
    $script = Join-Path $localDir 'check.ps1'
    Set-SzaFileDoText -Path $script -Content ($desktopScript + $checkScript) -Replace -Bom
    $null = & $scpExe -q -o BatchMode=yes -o ConnectTimeout=8 $script "$($Stage.Ssh):$toolDir/check.ps1" 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    $result = Invoke-StageSsh $Stage @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$toolDir/check.ps1")
    $line = $result.Lines | Where-Object { $_.StartsWith('SZA-STAGE-RESULT ') } | Select-Object -Last 1
    if (-not $line) { return $null }
    return ($line.Substring('SZA-STAGE-RESULT '.Length) | ConvertFrom-Json)
}

# Polls until the stage answers with a signed-in session, from a boot other than $OldBoot. At the time limit the
# last answer of such a boot is returned, or $null.
function Wait-Stage($Stage, [string]$OldBoot) {
    $deadline = (Get-Date).AddSeconds($bootSeconds)
    $last = $null
    while ($true) {
        $probe = Read-StageProbe $Stage
        if ($probe -and [string]$probe.boot -ne $OldBoot) {
            $last = $probe
            if ($probe.session -gt 0 -and (Get-SessionState $probe) -notin 'locked', 'disconnected') { return $probe }
        }
        if ((Get-Date) -ge $deadline) { return $last }
        Wait-SzaFileDoDuration -Duration '5s'
    }
}

# Native on purpose, not `filedo power restart`: a stage has no FileDO by default, and its power switch is off.
function Restart-StageGuest($Stage, [string]$OldBoot) {
    $result = Invoke-StageSsh $Stage @('shutdown', '/r', '/t', '3')
    if ($result.Code -ne 0) { Stop-Stage 2 "the stage refused to reboot (ssh exit $($result.Code)): $(($result.Lines | Select-Object -Last 3) -join ' | ')" }
    $probe = Wait-Stage $Stage $OldBoot
    if (-not $probe) { Stop-Stage 2 "the stage did not come back within $bootSeconds s after the reboot" }
    return $probe
}

# Starts or hard-restarts the stage's Hyper-V machine on this PC.
function Set-StageVm($Stage, [string]$Action) {
    if (-not (Test-Path -LiteralPath 'Function:\Invoke-StageVm')) { . (Join-Path $PSScriptRoot '_device-rest.ps1') }
    $answer = Invoke-StageVm -Vm $Stage.Vm -Action $Action
    if ($answer -ne 'ok') { Stop-Stage 2 "Hyper-V could not $Action VM $($Stage.Vm): $answer" }
}

# The stage answering with a signed-in session: starts its machine, reboots a guest left at the sign-in screen.
function Start-Stage($Stage) {
    $probe = Read-StageProbe $Stage
    if (-not $probe) {
        if (-not $Stage.Vm) { Stop-Stage 2 "the stage is unreachable and stage.json names no 'vm' to start" }
        Set-StageVm $Stage 'start'
        $probe = Wait-Stage $Stage ''
        if (-not $probe) {
            Set-StageVm $Stage 'restart'
            $probe = Wait-Stage $Stage ''
        }
        if (-not $probe) { Stop-Stage 2 "the stage is unreachable after a start and a restart of VM $($Stage.Vm)" }
    }
    if ($probe.session -le 0 -or (Get-SessionState $probe) -in 'locked', 'disconnected') { $probe = Restart-StageGuest $Stage ([string]$probe.boot) }
    if ($probe.session -le 0) { Stop-Stage 2 'nobody is signed in at the stage console after a reboot' }
    if ((Get-SessionState $probe) -in 'locked', 'disconnected') { Stop-Stage 2 "the stage session is still $(Get-SessionState $probe) after a reboot" }
    return $probe
}

# Zips the push items with their path under $BaseDir; returns the relative roots the stage clears before unpacking.
function New-StagePushZip([string]$ZipPath, [string]$BaseDir, [string[]]$Items) {
    # Entry name -> source; [ordered] compares names without case, the first source of a name wins.
    $entries = [ordered]@{}
    $roots = [Collections.Generic.List[string]]::new()
        $sources = @($Items | ForEach-Object { [IO.Path]::GetFullPath($_, $BaseDir) })
        $present = @(if ($sources.Count) { Test-SzaFileDoPaths -Path $sources })
        $leaf = @(if ($sources.Count) { Test-SzaFileDoPaths -Path $sources -PathType Leaf })
        $index = -1
        foreach ($item in $Items) {
            $index++
            $source = $sources[$index]
            if (-not $present[$index]) { Stop-Stage 2 "push: not found: $item" }
            $relative = [IO.Path]::GetRelativePath($BaseDir, $source)
            if ($relative -eq '.') { $relative = '' }
            elseif ($relative -match '^\.\.([\\/]|$)' -or [IO.Path]::IsPathRooted($relative)) { $relative = Split-Path -Leaf $source }
            $roots.Add($relative)
            $isFile = $leaf[$index]
            $files = if ($isFile) { @($source) } else { @(Get-SzaFileDoChildFiles -Path $source -Recurse -IncludeHidden | ForEach-Object FullName) }
            foreach ($file in $files) {
                $name = if ($isFile) { $relative } else { Join-Path $relative ([IO.Path]::GetRelativePath($source, $file)) }
                $name = $name.Replace('\', '/')
                if (-not $entries.Contains($name)) { $entries[$name] = $file }
            }
        }
    New-SzaFileDoZipFromMap -Destination $ZipPath -Entries $entries
    return $roots.ToArray()
}

# One job on the stage: push, run in the console session, pull. Returns the driver's answer and the local job files.
function Invoke-StageJob {
    param($Stage, [string]$JobId, [string]$Line, [string]$BaseDir, [string[]]$PushItems, [string[]]$PullItems,
        [string]$WorkName, [string]$ShellName, [bool]$RunElevated, [bool]$Keep, [hashtable]$Extra = @{})

    $local = $localDir
    New-SzaFileDoDirectory -Path $local -Permanent
    $remoteJob = "$($Stage.Root)/jobs/$JobId"
    $workPath = if ($WorkName) { "$($Stage.Root)/work/$WorkName" } else { "$remoteJob/work" }
    $files = [Collections.Generic.List[string]]::new()
    $write = {
        param([string]$Name, [string]$Text)
        $path = Join-Path $local $Name
        Set-SzaFileDoText -Path $path -Content $Text -Replace -Bom
        $files.Add($path)
    }

    $clear = @()
    if ($PushItems.Count -gt 0) {
        $zipPath = Join-Path $local 'push.zip'
        $clear = @(New-StagePushZip $zipPath $BaseDir $PushItems)
        $files.Add($zipPath)
    }
    foreach ($name in $Extra.Keys) { & $write $name $Extra[$name] }
    & $write 'driver.ps1' ($desktopScript + $driverScript)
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
        Expand-SzaFileDoZip -Path (Join-Path $local 'out.zip') -Destination $results -Replace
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
        $info = Get-SzaFileDoFileInfo -Path $path
        if ($null -eq $info -or $info.SizeBytes -eq 0) { continue }
        New-SzaFileDoDirectory -Path $LogDir -Permanent
        Copy-SzaFileDoItem -Source $path -Destination $LogDir -Replace -Permanent
        Write-Output "--- stage $name (last $Tail lines, full: $(Join-Path $LogDir $name))"
        if ($Tail -gt 0) { Get-SzaFileDoTextLines -Path $path -Tail $Tail }
    }
}

# Older answers carry neither property: an active session with no viewer.
function Get-SessionState($Answer) {
    if ($Answer.PSObject.Properties['sessionState'] -and $Answer.sessionState) { return [string]$Answer.sessionState }
    return 'active'
}
function Test-Viewer($Answer) { return [bool]($Answer.PSObject.Properties['viewer'] -and $Answer.viewer) }

function Get-StageProblems($Entry, $Answer) {
    if ($Answer.session -le 0) { 'nobody is signed in at the console' }
    $state = Get-SessionState $Answer
    if ($state -in 'locked', 'disconnected') { "the session is $state (run up)" }
    if (Test-Viewer $Answer) { 'a viewer is attached to the desktop (close it, then run up)' }
    if ($Answer.width -ne $Entry.Width -or $Answer.height -ne $Entry.Height) { "screen is $($Answer.width)x$($Answer.height), not $($Entry.Width)x$($Entry.Height) (run setup)" }
    if (-not $Answer.pwsh) { 'PowerShell 7 is missing (run setup)' }
    $percent = [int]([int]$Answer.dpi * 100 / 96)
    if ($percent -ne 100) { "scale is $percent%, not 100% (run setup)" }
}

function Format-StageLine($Entry, $Answer) {
    $percent = [int]([int]$Answer.dpi * 100 / 96)
    $state = Get-SessionState $Answer
    $extra = if ($state -in 'locked', 'disconnected') { ", session $state" } else { '' }
    if (Test-Viewer $Answer) { $extra += ', viewer attached' }
    return "windows-stage: [$($Entry.Name)] $($Answer.computer) screen $($Answer.width)x$($Answer.height) at $percent%, session $($Answer.session)$extra, free $($Answer.freeGB) GB"
}

# A job that did not run to its end is "could not verify".
function Assert-StageAnswer($Answer) {
    $size = if ($Answer.PSObject.Properties['width'] -and $Answer.width) { " (desktop $($Answer.width)x$($Answer.height) at $([int]([int]$Answer.dpi * 100 / 96))%, dpi $($Answer.dpi))" } else { '' }
    switch ($Answer.state) {
        'done' { return }
        'no-session' { Stop-Stage 2 'nobody is signed in at the stage console' }
        'session-locked' { Stop-Stage 2 "the stage session is locked$size; run up" }
        'session-disconnected' { Stop-Stage 2 "the stage session is disconnected$size; run up" }
        'viewer-attached' { $script:viewerSeen = $true; Stop-Stage 2 "a viewer is attached to the stage (Hyper-V enhanced session or RDP)$size; close it, then run up" }
        'no-pwsh' { Stop-Stage 2 'PowerShell 7 is not installed on the stage: run setup, or pass -Shell powershell' }
        'timeout' { Stop-Stage 2 "the command passed the time limit of $TimeoutSeconds s and was stopped" }
        'not-started' { Stop-Stage 2 'the task did not start: the console session belongs to another user' }
        default { Stop-Stage 2 "stage driver: $($Answer.message)" }
    }
}

# Refused here, so a bad label never reads as "holds no stage lease".
$Holder = Resolve-DeviceLeaseHolder $Holder
if (-not (Test-DeviceLeaseHolder $Holder)) { Stop-Stage 2 "-Holder '$Holder' must be a plain label (letters, digits and . _ : -, at most 64)" }
$pool = @(Get-StagePool)
$candidates = @(Resolve-StageCandidates $pool $Stage)
# A stage under the owner's hold is left out before any verb can contact it, read-only verbs included.
$free = [Collections.Generic.List[object]]::new()
foreach ($entry in $candidates) {
    $ownerHold = Get-DeviceOwnerHold $entry.Key
    if ($null -eq $ownerHold) { $free.Add($entry) }
    else { Write-Output "windows-stage: [$($entry.Name)] skipped, not contacted: owner hold ($($ownerHold.reason))" }
}
if ($free.Count -eq 0) { Stop-Stage 3 'every selected stage is under an owner hold' }
$candidates = @($free.ToArray())
# A byNameOnly stage carries a person's live session: the pool never picks it. -Stage names it, and a lease this session
# already holds keeps it for the follow-up calls; release looks at every stage.
if (-not $Stage -and $Verb -ne 'release') {
    $flagged = @($candidates | Where-Object ByNameOnly)
    if ($flagged.Count -gt 0) {
        $held = @(Find-OwnHeldStages $flagged | ForEach-Object Name)
        foreach ($entry in @($flagged | Where-Object { $_.Name -notin $held })) {
            Write-Output "windows-stage: [$($entry.Name)] skipped: taken by name only (-Stage $($entry.Name))"
        }
        $candidates = @($candidates | Where-Object { -not $_.ByNameOnly -or $_.Name -in $held })
        if ($candidates.Count -eq 0) { Stop-Stage 2 'no stage for the pool to pick: every one is taken by name only (-Stage)' }
    }
}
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

# Saves the machines of the stages whose lease is about to end. Somebody looking at the desktop keeps it awake.
$script:viewerSeen = $false
function Suspend-Stage([object[]]$Entry) {
    if ($KeepRunning -or $script:viewerSeen) { return }
    $withVm = @($Entry | Where-Object { $_ -and $_.Vm })
    if ($withVm.Count -eq 0) { return }
    if (-not (Test-Path -LiteralPath 'Function:\Invoke-StageVm')) { . (Join-Path $PSScriptRoot '_device-rest.ps1') }
    foreach ($item in $withVm) {
        $answer = Invoke-StageVm -Vm $item.Vm -Action save
        if ($answer -eq 'ok') { Write-Output "windows-stage: [$($item.Name)] asleep" }
        elseif ($answer -eq 'viewer') { Write-Output "windows-stage: [$($item.Name)] left running: a Hyper-V window shows it" }
        else { Write-Output "windows-stage: [$($item.Name)] left running: $answer" }
    }
}

if ($Verb -eq 'release') {
    # The configured pool size decides, not what the owner hold left: a pool never releases by key blindly.
    if ($Stage -or $pool.Count -eq 1) {
        Suspend-Stage @(Find-OwnHeldStages $candidates)
        $released = Invoke-DeviceLease -Verb Release -Id $candidates[0].Key -Holder $Holder
    }
    else {
        $owned = @(Find-OwnHeldStages $candidates)
        if ($owned.Count -eq 0) {
            Write-Output 'device-lease: this session holds no stage lease.'
            exit 0
        }
        Suspend-Stage $owned
        $released = Invoke-DeviceLease -Verb Release -Id @($owned | ForEach-Object Key) -Holder $Holder
    }
    Write-Output $released.Text
    exit $released.Exit
}

if ($Verb -eq 'check') {
    $results = [Collections.Generic.List[object]]::new()
    try {
        foreach ($entry in $candidates) {
            $results.Add([pscustomobject]@{ Entry = $entry; Answer = (Read-StageProbe $entry) })
        }
    }
    finally { Remove-SzaFileDoItem -Path $localDir -Permanent -NoUndo -IgnoreErrors }

    if ($candidates.Count -eq 1) {
        $entry = $results[0].Entry
        $answer = $results[0].Answer
        if (-not $answer) {
            $hint = if ($entry.Vm) { ': run up' } else { '' }
            Stop-Stage 2 "[$($entry.Name)] the stage is unreachable$hint"
        }
        $problems = @(Get-StageProblems $entry $answer)
        $leaseState = Invoke-DeviceLease -Verb Status -Id $entry.Key -Holder $Holder
        Write-Output (Format-StageLine $entry $answer)
        Write-Output $leaseState.Text
        if ($problems.Count -gt 0) { Stop-Stage 1 ('not ready: ' + ($problems -join '; ')) }
        Stop-Stage 0 'windows-stage: ready'
    }

    $readyNames = [Collections.Generic.List[string]]::new()
    $reachable = 0
    foreach ($item in $results) {
        $entry = $item.Entry
        $answer = $item.Answer
        $leaseState = Invoke-DeviceLease -Verb Status -Id $entry.Key -Holder $Holder
        if (-not $answer) {
            Write-Output "windows-stage: [$($entry.Name)] unreachable"
            Write-Output $leaseState.Text
            continue
        }
        $reachable++
        $problems = @(Get-StageProblems $entry $answer)
        $stateText = if ($problems.Count -eq 0) { 'ready' } else { 'not ready: ' + ($problems -join '; ') }
        Write-Output "$(Format-StageLine $entry $answer) ($stateText)"
        Write-Output $leaseState.Text
        if ($problems.Count -eq 0) { $readyNames.Add($entry.Name) }
    }
    if ($readyNames.Count -gt 0) {
        Stop-Stage 0 "windows-stage: ready ($($readyNames.Count)/$($candidates.Count): $($readyNames -join ', '))"
    }
    if ($reachable -gt 0) { Stop-Stage 1 'no stage is ready (run setup)' }
    Stop-Stage 2 'no stage is reachable: run up'
}

if ($Verb -eq 'run' -and -not $Command) { Stop-Stage 2 'run needs -Command' }

# A screenshot only reads the stage, so it takes no lease; prefer the stage this session already holds.
$fresh = $false
$selected = $null
if ($Verb -eq 'shot') {
    if ($candidates.Count -eq 1) { $selected = $candidates[0] }
    else {
        $owned = @(Find-OwnHeldStages $candidates)
        $selected = if ($owned.Count -gt 0) { $owned[0] } else { $candidates[0] }
    }
}
else {
    if ($candidates.Count -eq 1) {
        $selected = $candidates[0]
        $claim = Invoke-DeviceLease -Verb Claim -Id $selected.Key -Reason $Reason -Holder $Holder
    }
    else {
        $owned = @(Find-OwnHeldStages $candidates)
        if ($owned.Count -gt 0) {
            $selected = $owned[0]
            $claim = Invoke-DeviceLease -Verb Claim -Id $selected.Key -Reason $Reason -Holder $Holder
        }
        else {
            $claim = $null
            $firstLost = $null
            $unavailable = [Collections.Generic.List[string]]::new()
            foreach ($entry in $candidates) {
                $try = Invoke-DeviceLease -Verb Claim -Id $entry.Key -Reason $Reason -Holder $Holder
                if ($try.Exit -eq 3) {
                    if ($null -eq $firstLost) { $firstLost = $try }
                    continue
                }
                if ($try.Exit -ne 0) { $claim = $try; break }
                # A physical stage (no Hyper-V vm to wake) may be off, offline, or watched; check before committing and fall back.
                if (-not $entry.Vm) {
                    $probe = Read-StageProbe $entry
                    $skipWhy = ''
                    if (-not $probe) { $skipWhy = 'unreachable' }
                    elseif (Test-Viewer $probe) { $skipWhy = 'viewer attached' }
                    elseif ($Verb -eq 'run') {
                        if ($probe.session -le 0) { $skipWhy = 'nobody signed in' }
                        elseif ((Get-SessionState $probe) -in 'locked', 'disconnected') { $skipWhy = "session $(Get-SessionState $probe)" }
                    }
                    if ($skipWhy) {
                        Write-Output "windows-stage: [$($entry.Name)] $skipWhy, trying next stage"
                        $unavailable.Add("$($entry.Name): $skipWhy")
                        if ($try.Outcome -eq 'claimed') { [void](Invoke-DeviceLease -Verb Release -Id $entry.Key -Holder $Holder) }
                        continue
                    }
                }
                $claim = $try
                $selected = $entry
                break
            }
            if ($null -eq $selected) {
                if ($null -ne $claim -and $claim.Exit -ne 0) { Stop-Stage 2 $claim.Text }
                if ($unavailable.Count -gt 0) {
                    Remove-SzaFileDoItem -Path $localDir -Permanent -NoUndo -IgnoreErrors
                    Stop-Stage 2 ("no free stage is usable ($($unavailable -join '; '))")
                }
                if ($null -ne $firstLost) { Stop-Stage 3 $firstLost.Text }
                Stop-Stage 2 'no stage could be selected'
            }
        }
    }
    if ($claim.Exit -eq 3) { Stop-Stage 3 $claim.Text }
    if ($claim.Exit -ne 0) { Stop-Stage 2 $claim.Text }
    $fresh = ($claim.Outcome -eq 'claimed')
}
if ($selected.ByNameOnly) {
    $about = if ($selected.Note) { " $($selected.Note)" } else { '' }
    Write-Output "windows-stage: [$($selected.Name)] WARNING: a person's live session is on this machine; stop only processes your own command started.$about"
}

$job = $null
$code = 0
try {
    if ($Verb -eq 'shot') {
        $target = if ($Out) { [IO.Path]::GetFullPath($Out, (Get-Location).ProviderPath) } else { Join-Path $stageTemp "shot-$jobId.png" }
        if ($Process -and $Process -notmatch '^[A-Za-z0-9_.-]+$') { Stop-Stage 2 "-Process '$Process' must be a plain process name" }
        $line = '& (Join-Path $SzaStageJob ''shot.ps1'') -Out shot.png'
        if ($Process) { $line += " -Process '$($Process -replace '\.exe$', '')'" }
        $job = Invoke-StageJob -Stage $selected -JobId $jobId -Line $line -BaseDir $baseDir -PushItems @() -PullItems @('shot.png') `
            -WorkName '' -ShellName 'powershell' -RunElevated $false -Keep $false -Extra @{ 'shot.ps1' = $shotScript }
        Assert-StageAnswer $job.Answer
        $picture = Join-Path (Join-Path $job.Results 'pull') 'shot.png'
        if ($job.Answer.exit -ne 0 -or -not (Test-SzaFileDoPath -Path $picture)) {
            Show-StageLog $job (Join-Path $stageTemp $jobId)
            $code = 1
        }
        else {
            New-SzaFileDoDirectory -Path (Split-Path -Parent $target) -Permanent
            Copy-SzaFileDoItem -Source $picture -Destination $target -Replace -Permanent
            $log = Join-Path $job.Results 'log.txt'
            $shotLine = if (Test-SzaFileDoPath -Path $log) { Get-SzaFileDoTextLines -Path $log | Where-Object { $_ -like 'shot: *' } | Select-Object -Last 1 }
            $size = if ($shotLine) { " (desktop $($shotLine.Substring(6)))" } else { '' }
            Write-Output "windows-stage: [$($selected.Name)] shot $target$size"
        }
    }
    elseif ($Verb -eq 'up') {
        $probe = Start-Stage $selected
        Write-Output "windows-stage: [$($selected.Name)] up, $($probe.computer) session $($probe.session)"
    }
    elseif ($Verb -eq 'setup') {
        foreach ($id in $Package) { if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*$') { Stop-Stage 2 "-Package '$id' is not a winget id" } }
        $probe = Start-Stage $selected
        $dpi = [int](96 * $Scale / 100)
        $line = "& (Join-Path `$SzaStageJob 'setup.ps1') -Width $($selected.Width) -Height $($selected.Height) -Dpi $dpi -Packages '$($Package -join ',')'"
        $job = Invoke-StageJob -Stage $selected -JobId $jobId -Line $line -BaseDir $baseDir -PushItems @() -PullItems @() `
            -WorkName '' -ShellName 'powershell' -RunElevated $true -Keep $false -Extra @{ 'setup.ps1' = $setupScript }
        Show-StageLog $job (Join-Path $stageTemp $jobId)
        Assert-StageAnswer $job.Answer
        $code = if ($job.Answer.exit -eq 0) { 0 } else { 1 }
        Write-Output "windows-stage: [$($selected.Name)] setup exit $($job.Answer.exit)"
        if ([int]$probe.dpi -ne $dpi) {
            $probe = Restart-StageGuest $selected ([string]$probe.boot)
            if ([int]$probe.dpi -ne $dpi) { Stop-Stage 1 "[$($selected.Name)] the stage came back at DPI $($probe.dpi), not $dpi ($Scale%)" }
            Write-Output "windows-stage: [$($selected.Name)] rebooted, scale $Scale%"
        }
    }
    else {
        $logDir = Join-Path $stageTemp $jobId
        $outDir = if ($Out) { [IO.Path]::GetFullPath($Out, (Get-Location).ProviderPath) } else { $logDir }
        $job = Invoke-StageJob -Stage $selected -JobId $jobId -Line $Command -BaseDir $baseDir -PushItems $Push -PullItems $Pull `
            -WorkName $Work -ShellName $Shell -RunElevated $Elevated.IsPresent -Keep $Hold.IsPresent
        Show-StageLog $job $logDir
        Assert-StageAnswer $job.Answer
        $pulled = @(Get-SzaFileDoChildItems -Path (Join-Path $job.Results 'pull') -IncludeHidden)
        if ($pulled.Count -gt 0) {
            Copy-SzaFileDoItem -Source (Join-Path $job.Results 'pull') -Destination $outDir -Replace -Permanent
        }
        $missing = @($job.Answer.missing | Where-Object { $_ })
        if ($missing.Count -gt 0) { Write-Output "windows-stage: [$($selected.Name)] not produced on the stage: $($missing -join ', ')" }
        if ($job.Answer.exit -ne 0 -or $missing.Count -gt 0) { $code = 1 }
        $where = if ($pulled.Count -gt 0) { "; pulled into $outDir" } else { '' }
        Write-Output "windows-stage: [$($selected.Name)] command exit $($job.Answer.exit)$where"
    }
}
finally {
    Remove-SzaFileDoItem -Path $localDir -Permanent -NoUndo -IgnoreErrors
    if ($fresh -and -not $Hold -and $null -ne $selected) {
        # up wakes the stage for what comes next, so it alone leaves it awake.
        try { if ($Verb -ne 'up') { Suspend-Stage $selected } }
        finally { [void](Invoke-DeviceLease -Verb Release -Id $selected.Key -Holder $Holder) }
    }
}
exit $code
