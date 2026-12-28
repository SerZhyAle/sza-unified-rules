#requires -Version 7.0
<#
.SYNOPSIS
    CANONR-1419: PQShell's Microsoft Defender exclusions (APP-COMMANDS section 22).
.DESCRIPTION
    Compiles Host/AntivirusExclusion.cs alone and drives it with a fake Defender call, so nothing on this
    computer changes. Covers target choice, the read-back rule, refusals, and the wiring in the sources.
    Exit 0: every case passes.
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modern = Join-Path $root 'tools\harness\portfolio\gui\modern'
$script:failed = 0; $script:run = 0
function Assert-Case([string]$Name, [bool]$Ok) {
    $script:run++
    if ($Ok) { "PASS  $Name" } else { $script:failed++; "FAIL  $Name" }
}

$fake = @'
namespace PQShell.Modern.Host.Tests
{
    public sealed class FakeDefender
    {
        public PQShell.Modern.Host.DefenderReading Reading = new PQShell.Modern.Host.DefenderReading { Active = true };
        public System.Collections.Generic.List<string> Calls = new System.Collections.Generic.List<string>();
        public bool Applies = true;
        public PQShell.Modern.Host.DefenderReading Call(string action, PQShell.Modern.Host.AntivirusTargets t)
        {
            Calls.Add(action);
            var paths = new System.Collections.Generic.List<string>(Reading.Paths);
            var processes = new System.Collections.Generic.List<string>(Reading.Processes);
            if (Applies && action == "add") { paths.AddRange(t.Paths); processes.AddRange(t.Processes); }
            if (Applies && action == "remove") { paths.RemoveAll(p => System.Linq.Enumerable.Contains(t.Paths, p)); processes.RemoveAll(p => System.Linq.Enumerable.Contains(t.Processes, p)); }
            Reading.Paths = paths.ToArray(); Reading.Processes = processes.ToArray();
            return Reading;
        }
        public PQShell.Modern.Host.AntivirusExclusion Make(PQShell.Modern.Host.AntivirusTargets t, bool elevated)
        { return new PQShell.Modern.Host.AntivirusExclusion(t, () => elevated, Call); }
    }
}
'@
$source = [IO.File]::ReadAllText((Join-Path $modern 'Host\AntivirusExclusion.cs'))
Add-Type -TypeDefinition ($source + "`n" + $fake) -IgnoreWarnings -WarningAction SilentlyContinue

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-av-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($scratch)
try {
    foreach ($f in 'PQShellModern.exe', 'PQShell.exe', 'Other.exe', 'PQShellModern.exe.old') { [IO.File]::WriteAllText((Join-Path $scratch $f), 'x') }
    $T = [PQShell.Modern.Host.AntivirusTargets]
    $t = $T::InFolder($scratch)
    $names = @($t.Paths | ForEach-Object { [IO.Path]::GetFileName($_) })
    Assert-Case 'targets: own present binaries by full path, never the folder or another program' (($names -join ',') -ceq 'PQShellModern.exe,PQShell.exe' -and @($t.Processes).Count -eq 2 -and -not ($t.Paths -contains $scratch))

    function New-Fake { [PQShell.Modern.Host.Tests.FakeDefender]::new() }
    $d = New-Fake
    $s0 = $d.Make($t, $true).Run('status'); $add = $d.Make($t, $true).Run('add'); $s1 = $d.Make($t, $true).Run('status')
    $data = $add.DataJson | ConvertFrom-Json
    Assert-Case 'add: done only after the read-back shows every target' ($s0.State -ceq 'not-excluded' -and $add.Status -ceq 'done' -and $add.ExitCode -eq 0 -and $s1.State -ceq 'excluded')
    Assert-Case 'data: state, paths and processes' ($data.state -ceq 'excluded' -and @($data.paths).Count -eq 2 -and @($data.processes).Count -eq 2)

    $d.Reading.Paths = @($d.Reading.Paths) + 'C:\Else\x.exe'
    $rem = $d.Make($t, $true).Run('remove')
    Assert-Case 'remove: takes out exactly the own targets' ($rem.Status -ceq 'done' -and $rem.State -ceq 'not-excluded' -and ($d.Reading.Paths -join ',') -ceq 'C:\Else\x.exe')

    $p = New-Fake; $p.Reading.Paths = @($t.Paths[0].ToUpperInvariant())
    Assert-Case 'status: partial, compared without case' ($p.Make($t, $true).Run('status').State -ceq 'partial')

    $i = New-Fake; $i.Applies = $false
    $ig = $i.Make($t, $true).Run('add')
    Assert-Case 'add: an ignored change is failed, exit 1' ($ig.Status -ceq 'failed' -and $ig.ExitCode -eq 1 -and $ig.State -ceq 'not-excluded')

    $h = New-Fake; $h.Reading.Hidden = $true
    $hr = $h.Make($t, $true).Run('remove')
    Assert-Case 'remove: hidden lists prove nothing, so it is failed' ($hr.Status -ceq 'failed' -and $hr.ExitCode -eq 1 -and $hr.State -ceq 'unknown')

    $u = New-Fake
    $ua = $u.Make($t, $false).Run('add'); $ur = $u.Make($t, $false).Run('remove'); $us = $u.Make($t, $false).Run('status')
    Assert-Case 'not elevated: add and remove are refused needs-person 12 and change nothing; status is done, unknown' ($ua.Status -ceq 'refused' -and $ua.Reason -ceq 'needs-person' -and $ua.ExitCode -eq 12 -and $ur.ExitCode -eq 12 -and $us.ExitCode -eq 0 -and $us.State -ceq 'unknown' -and ($u.Calls -join ',') -ceq 'status,status,status')

    $n = New-Fake; $n.Reading.Active = $false
    $codes = @(foreach ($a in 'status', 'add', 'remove') { $r = $n.Make($t, $true).Run($a); "$($r.Status)/$($r.Reason)/$($r.ExitCode)" })
    Assert-Case 'another antivirus: all three are failed, target-missing, 11' (@($codes | Where-Object { $_ -cne 'failed/target-missing/11' }).Count -eq 0)

    # The real call, read-only: Windows PowerShell starts from this pwsh and its answer is parsed.
    $live = [PQShell.Modern.Host.AntivirusExclusion]::new($t, $null, $null).Run('status')
    Assert-Case 'live status: answers done or target-missing without changing anything' (($live.ExitCode -eq 0 -or $live.ExitCode -eq 11) -and $live.Message -cnotmatch 'could not be read')

    $boot = [IO.File]::ReadAllText((Join-Path $modern 'Ui\BootstrapShellSpec.cs'))
    $prog = [IO.File]::ReadAllText((Join-Path $modern 'Program.cs'))
    Assert-Case 'wiring: settings add and remove after a question, verbs through the hook' ($boot.Contains('"antivirus.add"') -and $boot.Contains('"antivirus.remove"') -and $boot.IndexOf('session.ShowAsync(dialog)') -lt $boot.IndexOf('RunElevatedFromSettings(action)') -and $prog.Contains('antivirusHook: RunAntivirusCommand'))
    $m = @(([IO.File]::ReadAllText((Join-Path $root 'docs\cli-commands.pqshell.json')) | ConvertFrom-Json).commands | Where-Object { $_.name -clike 'antivirus *' })
    Assert-Case 'manifest: three verbs, forward never, no remote member' ($m.Count -eq 3 -and @($m | Where-Object { $_.forward -cne 'never' -or $_.PSObject.Properties['remote'] }).Count -eq 0)
}
finally { [IO.Directory]::Delete($scratch, $true) }
"$script:run case(s), $script:failed failed"
exit ([int]($script:failed -gt 0))
