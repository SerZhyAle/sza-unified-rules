<#
.SYNOPSIS
    Compiles filedo-fast.cs into the per-user cache; run by filedo-cli.ps1 when the cache has no such build.

.DESCRIPTION
    Uses the .NET Framework compiler that every Windows has: its output loads in PowerShell 7 and 5.1. The file
    is compiled under a unique name and renamed, so a parallel process never loads half of it. A failure leaves
    <Output>.failed, which stops the next processes from trying again until the source changes. Prints nothing.
#>
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Output
)

$dir = [IO.Path]::GetDirectoryName($Output)
$stem = [IO.Path]::GetFileNameWithoutExtension($Output)
# The assembly name comes from the file name, and one process may load only one build of a name.
$work = Join-Path $dir "build-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$log = ''
try {
    [void][IO.Directory]::CreateDirectory($work)
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not [IO.File]::Exists($csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not [IO.File]::Exists($csc)) { throw 'no .NET Framework compiler' }

    $built = Join-Path $work "$stem.dll"
    $psi = [Diagnostics.ProcessStartInfo]::new($csc,
        "/nologo /noconfig /target:library /optimize+ /r:System.dll /r:System.Core.dll `"/out:$built`" `"$Source`"")
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $proc = [Diagnostics.Process]::Start($psi)
    try {
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        if (-not $proc.WaitForExit(20000)) { $proc.Kill(); throw 'the compiler did not finish in 20 s' }
        $log = [string]$outTask.Result
        if ($proc.ExitCode -ne 0) { throw "the compiler exited $($proc.ExitCode)" }
    } finally {
        $proc.Dispose()
    }
    # A parallel process that was first leaves an equal file.
    if (-not [IO.File]::Exists($Output)) {
        try { [IO.File]::Move($built, $Output) } catch { if (-not [IO.File]::Exists($Output)) { throw } }
    }
    # Builds of older sources; one that a process still holds stays until the next build.
    foreach ($old in [IO.Directory]::GetFiles($dir, 'filedo-fast-*')) {
        if ([IO.File]::GetLastWriteTimeUtc($old) -lt [datetime]::UtcNow.AddDays(-30)) {
            try { [IO.File]::Delete($old) } catch { }
        }
    }
} catch {
    try { [IO.File]::WriteAllText("$Output.failed", "$($_.Exception.Message)`r`n$log") } catch { }
} finally {
    try { [IO.Directory]::Delete($work, $true) } catch { }
}
