#requires -Version 7.0
<#
CANONR-0853: hooks/agy-hook.cjs, the Antigravity dispatcher, hands an ordinary run_command to the
own-programs guard. Needs node and filedo on PATH. Exit 0 = all cases pass, 1 = a case failed.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$hook = Join-Path $root 'hooks/agy-hook.cjs'
$work = Join-Path ([IO.Path]::GetTempPath()) "agy-hook-tests-$PID"
$null = New-Item -ItemType Directory -Path $work -Force
# Preloaded into node: every child process the dispatcher starts is named on stderr.
$spy = Join-Path $work 'spy.cjs'
Set-Content -LiteralPath $spy -Value @'
const cp = require('child_process');
const real = cp.spawnSync;
cp.spawnSync = (file, argv, opt) => { process.stderr.write('SPAWN ' + argv[argv.length - 1] + '\n'); return real(file, argv, opt); };
'@

$on = @{ SZA_OWN_PROGRAMS_GUARD = '1' }
$cases = @(
    @{ name = 'du is refused'; cmd = 'du -sh .'; env = $on; want = 'deny'; match = 'filedo sizes'; spawns = 1 }
    @{ name = 'recursive listing is refused'; cmd = 'Get-ChildItem -Recurse'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'git status starts nothing'; cmd = 'git status'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'plain ls is refused'; cmd = 'ls'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'plain gci is refused'; cmd = 'gci src'; env = $on; want = 'deny'; match = 'filedo list'; spawns = 1 }
    @{ name = 'python replace is refused'; cmd = 'python -c "p.write_text(p.read_text().replace(''a'',''b''))"'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'python re.sub is refused'; cmd = 'python3 -c "import re; p=''f''; open(p,''w'').write(re.sub(''a'',''b'',open(p).read()))"'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'pwsh Set-Content is refused'; cmd = '(Get-Content f.txt) -replace ''a'',''b'' | Set-Content f.txt'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'pwsh WriteAllText is refused'; cmd = '[IO.File]::WriteAllText(''f.txt'', [IO.File]::ReadAllText(''f.txt'').Replace(''a'',''b''))'; env = $on; want = 'deny'; match = 'filedo replace-text'; spawns = 1 }
    @{ name = 'python script starts nothing'; cmd = 'python tools/docs/check-documents.py'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'python stdout replace no spawn'; cmd = 'python -c "print(open(''f'').read().replace(''a'',''b''))"'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'plain Set-Content no spawn'; cmd = 'Set-Content f.txt "hello"'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'write-only WriteAllText no spawn'; cmd = '[IO.File]::WriteAllText(''f.txt'', ''hello'')'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'git ls-files starts nothing'; cmd = 'git ls-files'; env = $on; want = 'allow'; spawns = 0 }
    @{ name = 'SZA_HOOKS_OFF allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '1'; SZA_HOOKS_OFF = '1' }; want = 'allow'; spawns = 0 }
    @{ name = 'guard off allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '0' }; want = 'allow'; spawns = 0 }
    @{ name = 'daemon gate is refused first'; cmd = 'pwsh tools/assert-x.ps1'; daemon = $true; env = $on; want = 'deny'; match = 'fire-and-forget'; spawns = 1 }
    @{ name = 'daemon also reaches the guard'; cmd = 'du -sh .'; daemon = $true; env = $on; want = 'deny'; match = 'filedo sizes'; spawns = 2 }
    @{ name = 'host GUI self-test is refused'; cmd = 'app.exe --selftest'; env = $on; want = 'deny'; match = 'guard-host-gui'; spawns = 1 }
    @{ name = 'unreadable family table allows'; cmd = 'du -sh .'; env = @{ SZA_OWN_PROGRAMS_GUARD = '1'; SZA_OWN_PROGRAMS_FAMILIES = 'Z:/no-such-table.json' }; want = 'allow'; spawns = 0 }
)

try {
    $results = $cases | ForEach-Object -ThrottleLimit 9 -Parallel {
        $c = $_
        $psi = [Diagnostics.ProcessStartInfo]::new('node')
        foreach ($a in '-r', $using:spy, $using:hook, 'pretool') { $psi.ArgumentList.Add($a) }
        $psi.RedirectStandardInput = $psi.RedirectStandardOutput = $psi.RedirectStandardError = $true
        foreach ($k in 'SZA_HOOKS_OFF', 'SZA_OWN_PROGRAMS_GUARD', 'SZA_NO_OWN_PROGRAMS_GUARD', 'SZA_OWN_PROGRAMS_FALLBACK', 'SZA_OWN_PROGRAMS_FAMILIES', 'SZA_ALLOW_HOST_GUI') { $null = $psi.Environment.Remove($k) }
        foreach ($k in $c.env.Keys) { $psi.Environment[$k] = $c.env[$k] }
        $p = [Diagnostics.Process]::Start($psi)
        $toolArgs = @{ CommandLine = $c.cmd; Cwd = $using:root }
        if ($c.daemon) { $toolArgs.IsDaemon = $true }
        $p.StandardInput.Write((@{ toolCall = @{ name = 'run_command'; args = $toolArgs } } | ConvertTo-Json -Compress -Depth 5))
        $p.StandardInput.Close()
        $errTask = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        $spawns = [regex]::Matches($errTask.Result, '(?m)^SPAWN ').Count
        $verdict = try { $out | ConvertFrom-Json } catch { $null }
        $ok = $p.ExitCode -eq 0 -and $verdict.decision -eq $c.want -and $spawns -eq $c.spawns -and (-not $c.match -or $verdict.reason -match $c.match)
        [pscustomobject]@{ ok = $ok; name = $c.name; detail = "exit $($p.ExitCode), spawns $spawns, out $($out.Trim())" }
    }
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }

$failed = @($results | Where-Object { -not $_.ok })
foreach ($r in $results) { Write-Host ("{0} {1}" -f ($(if ($r.ok) { 'PASS' } else { 'FAIL' }), $r.name)) }
foreach ($r in $failed) { Write-Host "  $($r.name): $($r.detail)" }
Write-Host "agy-hook: $($cases.Count - $failed.Count)/$($cases.Count) passed"
exit ($failed.Count -gt 0 -or @($results).Count -ne $cases.Count ? 1 : 0)
