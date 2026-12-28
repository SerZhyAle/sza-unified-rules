#requires -Version 7.0
<#
.SYNOPSIS
    Fast pure-.NET and static tests for PQShell.Modern trace error logging, CommandFailed log pointer,
    and script-first outcome reporting in New Specification and Register Project (CANONR-1213).
.DESCRIPTION
    Compiles ModernUiState.cs, PortfolioModels.cs, PqTraceLogListener.cs, and NewSpecAndRegisterModel.cs
    in-process via Add-Type against a throwaway portfolio root, and verifies:
      1  PqTraceLogListener registers in Trace.Listeners, appends kit Trace.TraceError and panel
         LogException (command id, exception type, message, stack, inner) to dated log/pqshell-modern-yyyy-MM-dd.log,
         ignores Trace.WriteLine noise, and unregisters on Dispose()
      2  Size cap enforcement trims oldest lines at newline boundary, never exceeds maxFileBytes,
         and always preserves the newest error entry on disk
      3  PqKitStrings.CommandFailed names the dated portfolio log path, Program.cs installs the listener
         at startup, and prose uses two-dot ellipses
      4  NewSpecController and RegisterProjectController FormatSuccessNotice (preserving ticket id / output)
         and FormatUnexpectedError (status line with View error details.. + log path, full details with stack)
      5  NewSpecAndRegisterDialogs.cs reports exit-0 script success before CloseWindow, isolates post-save
         and close/refresh exceptions into PqTraceLogListener.LogException, and wires View error details..
         in both modal and modeless New Specification and Register Project dialogs
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-trace-err-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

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

try {
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $repoRoot -ScratchDir $scratch
    . (Join-Path $PSScriptRoot '_pqshell-atomicfile-ref.ps1')
    $atomicSupport = Get-PqAtomicFileTestSupport -RepoRoot $repoRoot

    $pureRels = @(
        'State\ModernUiState.cs',
        'Data\PortfolioModels.cs',
        'Host\PqTraceLogListener.cs',
        'Dialogs\NewSpecAndRegisterModel.cs'
    )
    $compileDir = Join-Path $scratch 'pure-cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $tempCs = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rel in $pureRels) {
        $srcPath = Join-Path $modernRoot $rel
        Assert-That (Test-Path -LiteralPath $srcPath -PathType Leaf) "Missing source file: $srcPath"
        $destPath = Join-Path $compileDir ([IO.Path]::GetFileName($rel))
        $rawSrc = [IO.File]::ReadAllText($srcPath)
        $content = if ($rawSrc.Contains('#nullable enable')) { $rawSrc } else { "#nullable enable`n" + $rawSrc }
        [IO.File]::WriteAllText($destPath, $content)
        $tempCs.Add($destPath)
    }
    $tempCs.Add($feSupport.BridgeSourcePath)
    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath, $atomicSupport.AssemblyPath)

    if (-not ('PQShell.Modern.Host.PqTraceLogListener' -as [type])) {
        Add-Type -Path $tempCs.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -WarningAction SilentlyContinue -ErrorAction Stop
    }

    Run-Case '1. PqTraceLogListener appends kit TraceError and panel LogException to dated portfolio log and disposes cleanly' {
        $fixedUtc = [DateTimeOffset]::new(2026, 12, 27, 5, 10, 0, [TimeSpan]::Zero)
        $clockFn = [Func[DateTimeOffset]]{ $fixedUtc }
        $listener = [PQShell.Modern.Host.PqTraceLogListener]::Install($scratch, 65536, $clockFn)
        try {
            Assert-That ([System.Diagnostics.Trace]::Listeners.Contains($listener)) 'Listener must be registered in Trace.Listeners'
            Assert-That ([Object]::ReferenceEquals([PQShell.Modern.Host.PqTraceLogListener]::Active, $listener)) 'Active must reference installed listener'

            # Routine Trace.WriteLine noise must be ignored
            [System.Diagnostics.Trace]::WriteLine('routine-noise-should-not-appear')

            # Kit-style CommandRunner Trace.TraceError
            [System.Diagnostics.Trace]::TraceError('Command {0}: {1}: {2}', 'newspec.confirm', 'InvalidOperationException', 'Window handle closed')

            # Panel-side LogException with real stack trace and inner exception
            try {
                try {
                    throw [System.IO.IOException]::new('Disk busy')
                }
                catch {
                    throw [System.InvalidOperationException]::new('Close failed', $_.Exception)
                }
            }
            catch {
                [PQShell.Modern.Host.PqTraceLogListener]::LogException('newspec.close', $_.Exception, 'CloseWindow failed after exit 0')
            }

            $expectedLog = Join-Path $scratch 'log\pqshell-modern-2026-12-27.log'
            Assert-That (Test-Path -LiteralPath $expectedLog -PathType Leaf) "Expected dated log file at $expectedLog"
            $text = [IO.File]::ReadAllText($expectedLog)
            Assert-That ($text -notmatch 'routine-noise-should-not-appear') 'Trace.WriteLine noise must not be logged'
            Assert-That ($text.Contains('Command newspec.confirm: InvalidOperationException: Window handle closed')) 'Kit Trace.TraceError line missing'
            Assert-That ($text.Contains('Command newspec.close (CloseWindow failed after exit 0): System.InvalidOperationException: Close failed')) 'Panel LogException header missing'
            Assert-That ($text.Contains('InnerException[1]: System.IO.IOException: Disk busy')) 'Inner exception missing'
            Assert-That ($text -match '\[2026-12-27 05:10:00\.000Z\] \[ERROR\]') 'Timestamped ERROR prefix missing'
            Assert-That ($listener.LastLogFilePath -eq $expectedLog) 'LastLogFilePath mismatch'
        }
        finally {
            $listener.Dispose()
        }
        Assert-That (-not [System.Diagnostics.Trace]::Listeners.Contains($listener)) 'Dispose must remove listener from Trace.Listeners'
        Assert-That ($null -eq [PQShell.Modern.Host.PqTraceLogListener]::Active) 'Dispose must clear Active listener'
    }

    Run-Case '2. Size cap keeps log file within maxFileBytes while retaining the newest error on disk' {
        $capRoot = Join-Path $scratch 'cap-test'
        $fixedUtc = [DateTimeOffset]::new(2026, 12, 27, 6, 0, 0, [TimeSpan]::Zero)
        $clockFn = [Func[DateTimeOffset]]{ $fixedUtc }
        $capBytes = 512L
        $listener = [PQShell.Modern.Host.PqTraceLogListener]::Install($capRoot, $capBytes, $clockFn)
        try {
            for ($i = 1; $i -le 30; $i++) {
                [System.Diagnostics.Trace]::TraceError('Command cmd.{0}: TestException: payload-{1}-abcdefghijklmnopqrstuvwxyz', $i, $i)
            }
            $logPath = Join-Path $capRoot 'log\pqshell-modern-2026-12-27.log'
            Assert-That (Test-Path -LiteralPath $logPath -PathType Leaf) 'Capped log file missing'
            $len = ([IO.FileInfo]::new($logPath)).Length
            Assert-That ($len -le $capBytes) "Log file size $len exceeded cap $capBytes"
            $content = [IO.File]::ReadAllText($logPath)
            Assert-That ($content.Contains('Command cmd.30: TestException: payload-30-')) 'Newest error entry must be retained after cap trim'
            Assert-That (-not $content.Contains('Command cmd.1: TestException: payload-1-')) 'Oldest error entry must have been trimmed'
        }
        finally {
            $listener.Dispose()
        }
    }

    Run-Case '3. PqKitStrings.CommandFailed names dated log path and Program.cs installs listener at startup' {
        $fixedUtc = [DateTimeOffset]::new(2026, 12, 27, 6, 0, 0, [TimeSpan]::Zero)
        $msg = [PQShell.Modern.Host.PqTraceLogListener]::FormatCommandFailedMessage($fixedUtc)
        Assert-That ($msg.Contains('Action failed.') -and $msg.Contains('log/pqshell-modern-2026-12-27.log')) "Unexpected CommandFailed message: $msg"
        Assert-That ($msg -notmatch '\.\.\.') 'CommandFailed must not use three-dot ellipsis'

        $stringsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitStrings.cs'))
        Assert-That ($stringsText -match 'CommandFailed\s*=>\s*PqTraceLogListener\.FormatCommandFailedMessage\(\)') 'PqKitStrings.CommandFailed must delegate to PqTraceLogListener.FormatCommandFailedMessage()'

        $programText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Program.cs'))
        Assert-That ($programText -match 'using\s+PqTraceLogListener\s+\w+\s*=\s*PqTraceLogListener\.Install\(') 'Program.cs must install and dispose PqTraceLogListener at startup'
    }

    Run-Case '4. NewSpecController and RegisterProjectController format exit-0 success with ticket id and actionable error details' {
        $nsOk = [PQShell.Modern.Dialogs.NewSpecController]::FormatSuccessNotice("drafted alpha:ALP-0042 file=PLAN/ALP-0042_fix.md`nsecond line")
        Assert-That ($nsOk.Contains('alpha:ALP-0042') -and $nsOk.StartsWith('Specification drafted:')) "NewSpec success notice mismatch: $nsOk"
        Assert-That ([PQShell.Modern.Dialogs.NewSpecController]::FormatSuccessNotice('') -eq 'Specification drafted.') 'NewSpec empty success fallback mismatch'

        $regOk = [PQShell.Modern.Dialogs.RegisterProjectController]::FormatSuccessNotice('registered beta -> C:\work\beta')
        Assert-That ($regOk.Contains('registered beta') -and $regOk.StartsWith('Project registered:')) "Register success notice mismatch: $regOk"
        Assert-That ([PQShell.Modern.Dialogs.RegisterProjectController]::FormatSuccessNotice('  ') -eq 'Project registered.') 'Register empty success fallback mismatch'

        $ex = $null
        try { throw [System.InvalidOperationException]::new('Simulated UI fault') } catch { $ex = $_.Exception }
        $nsErr = [PQShell.Modern.Dialogs.NewSpecController]::FormatUnexpectedError($ex, 'log/pqshell-modern-2026-12-27.log')
        Assert-That ($nsErr.Item1.Contains('Simulated UI fault') -and $nsErr.Item1.Contains('View error details..') -and $nsErr.Item1.Contains('log/pqshell-modern-2026-12-27.log')) "NewSpec error status mismatch: $($nsErr.Item1)"
        Assert-That ($nsErr.Item2.Contains('System.InvalidOperationException') -and $nsErr.Item2.Contains('Simulated UI fault')) 'NewSpec error details missing exception type/message'

        $regErr = [PQShell.Modern.Dialogs.RegisterProjectController]::FormatUnexpectedError($ex, 'log/pqshell-modern-2026-12-27.log')
        Assert-That ($regErr.Item1.Contains('Simulated UI fault') -and $regErr.Item1.Contains('View error details..') -and $regErr.Item1.Contains('log/pqshell-modern-2026-12-27.log')) "Register error status mismatch: $($regErr.Item1)"
        Assert-That ($regErr.Item2.Contains('System.InvalidOperationException')) 'Register error details missing exception type'
    }

    Run-Case '5. NewSpecAndRegisterDialogs reports exit-0 script success before window close and wires View error details..' {
        $dlgText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\NewSpecAndRegisterDialogs.cs'))
        Assert-That ($dlgText -notmatch '\.\.\.') 'NewSpecAndRegisterDialogs.cs UI prose must not use three-dot ellipsis'

        foreach ($tok in @(
            'NewSpecController.FormatSuccessNotice(',
            'RegisterProjectController.FormatSuccessNotice(',
            'NewSpecController.FormatUnexpectedError(',
            'RegisterProjectController.FormatUnexpectedError(',
            'PqTraceLogListener.LogException("newspec.post-save"',
            'PqTraceLogListener.LogException("newspec.close"',
            'PqTraceLogListener.LogException("newspec.submit"',
            'PqTraceLogListener.LogException("newspec.footer-refresh"',
            'PqTraceLogListener.LogException("register.post-save"',
            'PqTraceLogListener.LogException("register.close"',
            'PqTraceLogListener.LogException("register.submit"',
            'new KitCommand("newspec.error-details", "View error details.."',
            'new EditorCommand("register.error-details", "View error details.."',
            'new KitCommand("register.error-details", "View error details.."'
        )) {
            Assert-That ($dlgText.Contains($tok)) "NewSpecAndRegisterDialogs.cs missing required guard/command: $tok"
        }

        # Verify session.Notify(successMsg, Tone.Ok) appears before session.CloseWindow(true) in both dialogs
        $nsNotifyIdx = $dlgText.IndexOf('session.Notify(successMsg, Tone.Ok);')
        $nsCloseIdx = $dlgText.IndexOf('session.CloseWindow(true);', $nsNotifyIdx)
        Assert-That ($nsNotifyIdx -gt 0 -and $nsCloseIdx -gt $nsNotifyIdx) 'NewSpecDialog must notify success before CloseWindow(true)'

        $regNotifyIdx = $dlgText.IndexOf('ctx.Session.Notify(successMsg, Tone.Ok);')
        $regCloseIdx = $dlgText.IndexOf('ctx.Session.CloseWindow(true);', $regNotifyIdx)
        Assert-That ($regNotifyIdx -gt 0 -and $regCloseIdx -gt $regNotifyIdx) 'RegisterProjectDialog must notify success before CloseWindow(true)'
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("`nSUMMARY: $passed/$run passed, $failed failed ({0:N2}s)" -f $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
