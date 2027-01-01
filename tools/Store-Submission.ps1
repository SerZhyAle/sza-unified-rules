#requires -Version 7.0
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$StoreId,
    [Parameter(Mandatory)][string]$ProductName,
    [Parameter(Mandatory)][string]$Package,
    [string]$PackageVersion,
    [string]$IdentityFile,
    [string]$ListingJson,
    [string]$ListingDir,
    [hashtable]$LocaleMap,
    [string[]]$Fields = @('ReleaseNotes'),
    [switch]$ReplaceExisting,
    [string[]]$ForbiddenTerms = @(),
    [ValidateSet('json-metadata', 'none', 'csv-import')][string]$ListingPath = 'json-metadata',
    [string]$EvidencePath,
    [string[]]$ChannelSubmissionIds = @(),
    [string]$CredentialExpiry,
    [switch]$Commit,
    [switch]$PreAuthorized,
    [string]$PreAuthorizationRef,
    [string]$SessionConfirmation,
    [string]$SessionConfirmationRef,
    [switch]$ResumeChannelDraft,
    [switch]$Poll,
    [string]$MsstoreCommand,
    [switch]$Json
)

# Shared Microsoft Store machine submission write path (WINDOWS-STORE 0.4 section D rules 19-26,
# 0.7 amendment item E; CANONR-0499).
#
# Default run prepares an uncommitted draft (package upload via `publish -nc` + whole-object
# `submission updateMetadata -s` over UTF-8 stdin + read-back verification) and prints the draft
# identity and Partner Center URL. A commit happens only behind `-Commit` and one owner act:
#   - the owner types `<StoreId> <PackageVersion>` at the interactive console;
#   - the owner typed those same words in an attended agent session, and the agent passes them on
#     unchanged (`-SessionConfirmation '<StoreId> <PackageVersion>' -SessionConfirmationRef <where, when>`);
#     it covers this one version only;
#   - a recorded, standing 0.7 pre-authorization (`-PreAuthorized -PreAuthorizationRef <ref>`).
# Unattended robot passes (`SZA_TICKET_SOURCE=robot`) are always refused `-Commit`.
# Exit codes: 0 success, 1 refused/failed, 2 channel unavailable (manual Store fallback, release continues).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

$script:StoreCliBin = $null
$script:LastSubmissionResult = $null
$script:StoreWideConsoleWidth = 32766
$script:StoreWideConsoleHeight = 4000
$script:StoreCliMockExact = $null
# A guess for a source language the Store listing does not hold under its own key (CANONR-1584).
$script:DefaultLocaleMap = [ordered]@{
    en = 'en-us'; ru = 'ru'; uk = 'uk'; de = 'de'; it = 'it'; es = 'es'; fr = 'fr'
    pt = 'pt-br'; ar = 'ar'; hi = 'hi'; bn = 'bn'; ur = 'ur'; zh = 'zh-hans'
}

function Set-SubmissionResult {
    param([hashtable]$Patch)
    if ($null -eq $script:LastSubmissionResult) { $script:LastSubmissionResult = @{} }
    foreach ($k in $Patch.Keys) { $script:LastSubmissionResult[$k] = $Patch[$k] }
}

function Get-StoreObjProp {
    param([object]$Object, [string]$Name)
    if ($null -eq $Object -or -not $Name) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) {
            if ([string]$k -ieq $Name) { return $Object[$k] }
        }
        return $null
    }
    $prop = $Object.PSObject.Properties | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Set-StoreObjProp {
    param([object]$Object, [string]$Name, $Value)
    if ($null -eq $Object -or -not $Name) { return }
    if ($Object -is [System.Collections.IDictionary]) {
        $existingKey = $null
        foreach ($k in $Object.Keys) {
            if ([string]$k -ieq $Name) { $existingKey = $k; break }
        }
        if ($null -ne $existingKey) { $Object[$existingKey] = $Value } else { $Object[$Name] = $Value }
        return
    }
    $prop = $Object.PSObject.Properties | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if ($null -ne $prop) {
        $prop.Value = $Value
    } else {
        Add-Member -InputObject $Object -Name $Name -Value $Value -MemberType NoteProperty -Force
    }
}

function Format-StoreDiagnostics {
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $clean = [regex]::Replace($Text, '\x1B\[[0-9;?]*[ -/]*[@-~]', '')
    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($rawLine in ($clean -split '\r?\n')) {
        $line = $rawLine.Trim()
        if (-not $line) { continue }
        if ($line -match '^\s*[\{\}\[\]]\s*,?$' -or $line -match '^\s*"[^"]+"\s*:') { continue }
        $line = [regex]::Replace($line, 'https?://[^\s"''<>]+', {
            param($m)
            $u = $m.Value
            if ($u -match '(?i)(blob\.core\.windows\.net|[?&](sig|se|sv|sp|sr|st)=)') { '<redacted-upload-url>' } else { $u }
        })
        $line = [regex]::Replace($line, '(?i)\b(fileUploadUrl|uploadUrl|sasUrl)\s*[:=]\s*\S+', '$1=<redacted-upload-url>')
        $line = [regex]::Replace($line, '(?i)\bBearer\s+\S+', 'Bearer <redacted>')
        $line = [regex]::Replace($line, '(?i)\b(clientSecret|client_secret|password|secret)\s*[:=]\s*\S+', '$1=<redacted>')
        $line = [regex]::Replace($line, '(?i)\b(sellerId|tenantId|clientId)\s*[:=]\s*\S+', '$1=<redacted>')
        $lines.Add("msstore: $line")
    }
    if ($lines.Count -eq 0) { return @() }
    return @($lines | Select-Object -Last 12)
}

function Test-StoreChannelUnavailable {
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    return ($Text -match '(?i)(sellerid is not set|not configured|unauthorized|forbidden|authentication|\btoken\b|\bcredential\b|\b401\b|\b403\b|input directory does not exist|unrecognized command or argument|required argument missing|we could not find a project publisher|option .+ is not recognized)')
}

function ConvertFrom-StoreCliJson {
    param([AllowEmptyString()][string]$Text, [string]$What = 'submission')
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return @{ Ok = $false; Error = "empty response for $What" }
    }
    $start = $Text.IndexOf('{')
    $end = $Text.LastIndexOf('}')
    if ($start -lt 0 -or $end -lt $start) {
        return @{ Ok = $false; Error = "no JSON resource in $What" }
    }
    $span = $Text.Substring($start, $end - $start + 1)
    try {
        # CANONR-1412: validate strictly with System.Text.Json (RFC 8259 rejects raw newlines
        # inside string literals, unlike PowerShell's Newtonsoft-backed ConvertFrom-Json), with no
        # line-rejoining heuristic.
        $strictDoc = [System.Text.Json.JsonDocument]::Parse($span)
        $strictDoc.Dispose()
        $parsed = $span | ConvertFrom-Json -ErrorAction Stop
        return @{ Ok = $true; Data = $parsed; Preamble = $Text.Substring(0, $start) }
    } catch {
        return @{ Ok = $false; Error = "cannot parse JSON for $What (output may be wrapped or truncated)" }
    }
}

function Compare-StoreSubmissionObject {
    param(
        [object]$Expected,
        [object]$Actual,
        [string]$Path = '',
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Diffs
    )
    $label = if ($Path) { $Path } else { '<root>' }
    if ($null -eq $Expected -and $null -eq $Actual) { return }
    if ($null -eq $Expected -or $null -eq $Actual) {
        $Diffs.Add("$label differs")
        return
    }
    $leaf = if ($Path) { ($Path -split '\.')[-1] } else { '' }
    if ($Expected -is [string] -and $Actual -is [string]) {
        $eNorm = Normalize-StoreLineBreaks $Expected
        $aNorm = Normalize-StoreLineBreaks $Actual
        if ($eNorm -ceq $aNorm) { return }
        if ($leaf -imatch '^(fileUploadUrl|uploadUrl|sasUrl)$' -and $eNorm -match '^(https?://[^?]+)' -and $aNorm -match '^(https?://[^?]+)') {
            $eBase = ($eNorm -split '\?', 2)[0]
            $aBase = ($aNorm -split '\?', 2)[0]
            if ($eBase -ceq $aBase) { return }
        }
        $Diffs.Add("$label differs")
        return
    }
    if ($Expected -is [bool] -and $Actual -is [bool]) {
        if ($Expected -ne $Actual) { $Diffs.Add("$label differs") }
        return
    }
    $numTypes = @([byte], [sbyte], [int16], [uint16], [int32], [uint32], [int64], [uint64], [single], [double], [decimal])
    if (($numTypes -contains $Expected.GetType()) -and ($numTypes -contains $Actual.GetType())) {
        if ([decimal]$Expected -ne [decimal]$Actual) { $Diffs.Add("$label differs") }
        return
    }
    $expIsList = ($Expected -is [System.Collections.IList])
    $actIsList = ($Actual -is [System.Collections.IList])
    if ($expIsList -or $actIsList) {
        if (-not ($expIsList -and $actIsList)) {
            $Diffs.Add("$label differs")
            return
        }
        if ($Expected.Count -ne $Actual.Count) {
            $Diffs.Add("$label length differs ($($Expected.Count) vs $($Actual.Count))")
            return
        }
        for ($i = 0; $i -lt $Expected.Count; $i++) {
            Compare-StoreSubmissionObject -Expected $Expected[$i] -Actual $Actual[$i] -Path "$label[$i]" -Diffs $Diffs
        }
        return
    }
    $expIsObj = ($Expected -is [System.Collections.IDictionary]) -or ($Expected -is [System.Management.Automation.PSCustomObject])
    $actIsObj = ($Actual -is [System.Collections.IDictionary]) -or ($Actual -is [System.Management.Automation.PSCustomObject])
    if ($expIsObj -and $actIsObj) {
        $expMap = [ordered]@{}
        if ($Expected -is [System.Collections.IDictionary]) {
            foreach ($k in $Expected.Keys) { $expMap[[string]$k] = $Expected[$k] }
        } else {
            foreach ($p in $Expected.PSObject.Properties) { $expMap[$p.Name] = $p.Value }
        }
        $actMap = @{}
        $actKeyByLower = @{}
        if ($Actual -is [System.Collections.IDictionary]) {
            foreach ($k in $Actual.Keys) {
                $ks = [string]$k
                $actMap[$ks] = $Actual[$k]
                $actKeyByLower[$ks.ToLowerInvariant()] = $ks
            }
        } else {
            foreach ($p in $Actual.PSObject.Properties) {
                $actMap[$p.Name] = $p.Value
                $actKeyByLower[$p.Name.ToLowerInvariant()] = $p.Name
            }
        }
        $seenAct = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($ek in $expMap.Keys) {
            $childPath = if ($Path) { "$Path.$ek" } else { $ek }
            $lk = $ek.ToLowerInvariant()
            if (-not $actKeyByLower.ContainsKey($lk)) {
                $Diffs.Add("$childPath missing")
                continue
            }
            $ak = $actKeyByLower[$lk]
            $null = $seenAct.Add($ak)
            Compare-StoreSubmissionObject -Expected $expMap[$ek] -Actual $actMap[$ak] -Path $childPath -Diffs $Diffs
        }
        foreach ($ak in $actMap.Keys) {
            if (-not $seenAct.Contains($ak)) {
                $childPath = if ($Path) { "$Path.$ak" } else { $ak }
                $Diffs.Add("$childPath unexpected")
            }
        }
        return
    }
    if ((Normalize-StoreLineBreaks ([string]$Expected)) -cne (Normalize-StoreLineBreaks ([string]$Actual))) {
        $Diffs.Add("$label differs")
    }
}

function Invoke-StoreCliWideConsole {
    param(
        [Parameter(Mandatory)][string]$ExecutablePath,
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$Width = $script:StoreWideConsoleWidth,
        [int]$Height = $script:StoreWideConsoleHeight,
        [int]$TimeoutMs = 120000
    )
    if (-not ('SzaStoreWideConsoleLauncher' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SzaStoreWideConsoleLauncher {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb; public string lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcessW(string app, string cmd, IntPtr pa, IntPtr ta, bool inh, uint flags, IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetExitCodeProcess(IntPtr h, out uint code);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool TerminateProcess(IntPtr h, uint code);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool CloseHandle(IntPtr h);
    public static int RunNoWindow(string app, string cmd, int timeoutMs) {
        var si = new STARTUPINFO { cb = Marshal.SizeOf<STARTUPINFO>() };
        if (!CreateProcessW(app, cmd, IntPtr.Zero, IntPtr.Zero, false, 0x08000000u, IntPtr.Zero, null, ref si, out var pi))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "CreateProcessW failed");
        try {
            if (WaitForSingleObject(pi.hProcess, (uint)timeoutMs) != 0) { TerminateProcess(pi.hProcess, 124); return 124; }
            return GetExitCodeProcess(pi.hProcess, out uint code) ? unchecked((int)code) : 1;
        } finally { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
    }
}
'@
    }

    $readerCs = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
public static class SzaStoreWideConsoleReader {
    [StructLayout(LayoutKind.Sequential)] public struct COORD { public short X; public short Y; }
    [StructLayout(LayoutKind.Sequential)] public struct SMALL_RECT { public short Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct CONSOLE_SCREEN_BUFFER_INFO {
        public COORD dwSize, dwCursorPosition; public ushort wAttributes; public SMALL_RECT srWindow; public COORD dwMaximumWindowSize;
    }
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetConsoleOutputCP(uint cp);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetConsoleCP(uint cp);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetConsoleScreenBufferSize(IntPtr h, COORD sz);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetConsoleScreenBufferInfo(IntPtr h, out CONSOLE_SCREEN_BUFFER_INFO info);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool ReadConsoleOutputCharacterW(IntPtr h, [Out] char[] buf, uint len, COORD coord, out uint read);
    public sealed class CaptureResult {
        public int ExitCode, Width, Height, RowsUsed, MaxLineLen;
        public bool Exact; public string Reason = "", Text = "";
    }
    public static CaptureResult Run(string exePath, string[] args, short targetWidth, short targetHeight, int timeoutMs) {
        var res = new CaptureResult();
        SetConsoleOutputCP(65001); SetConsoleCP(65001);
        IntPtr hOut = GetStdHandle(-11);
        if (hOut == IntPtr.Zero || hOut == new IntPtr(-1)) { res.ExitCode = 1; res.Reason = "invalid console stdout handle"; return res; }
        if (!SetConsoleScreenBufferSize(hOut, new COORD { X = targetWidth, Y = targetHeight })) {
            res.ExitCode = 1; res.Reason = "SetConsoleScreenBufferSize failed: " + Marshal.GetLastWin32Error(); return res;
        }
        if (!GetConsoleScreenBufferInfo(hOut, out var before) || before.dwSize.X < targetWidth || before.dwSize.Y < targetHeight) {
            res.ExitCode = 1; res.Reason = "wide console buffer size was not applied"; return res;
        }
        res.Width = before.dwSize.X; res.Height = before.dwSize.Y;
        string ext = Path.GetExtension(exePath) ?? "";
        var psi = new ProcessStartInfo { UseShellExecute = false, RedirectStandardOutput = false, RedirectStandardError = false, RedirectStandardInput = false, CreateNoWindow = false };
        if (ext.Equals(".cmd", StringComparison.OrdinalIgnoreCase) || ext.Equals(".bat", StringComparison.OrdinalIgnoreCase)) {
            psi.FileName = Environment.GetEnvironmentVariable("COMSPEC") ?? "cmd.exe";
            var quoted = new List<string>(args.Length + 1) { "\"" + exePath + "\"" };
            foreach (var a in args) quoted.Add(a.IndexOfAny(new[] { ' ', '\t', '&', '|', '<', '>', '^' }) >= 0 ? "\"" + a + "\"" : a);
            psi.Arguments = "/d /c \"" + string.Join(" ", quoted) + "\"";
        } else if (ext.Equals(".ps1", StringComparison.OrdinalIgnoreCase)) {
            string hostExe = null;
            try { using (var cur = Process.GetCurrentProcess()) { hostExe = cur.MainModule != null ? cur.MainModule.FileName : null; } } catch {}
            psi.FileName = !string.IsNullOrEmpty(hostExe) ? hostExe : "pwsh.exe";
            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-File");
            psi.ArgumentList.Add(exePath);
            foreach (var a in args) psi.ArgumentList.Add(a);
        } else {
            psi.FileName = exePath;
            foreach (var a in args) psi.ArgumentList.Add(a);
        }
        try {
            using (var proc = Process.Start(psi)) {
                if (proc == null) { res.ExitCode = 1; res.Reason = "failed to start store CLI process"; return res; }
                if (!proc.WaitForExit(timeoutMs)) { try { proc.Kill(true); } catch {} res.ExitCode = 124; res.Reason = "store CLI timed out in wide console"; return res; }
                res.ExitCode = proc.ExitCode;
            }
        } catch (Exception ex) {
            res.ExitCode = 1;
            res.Reason = "failed to start store CLI process: " + ex.Message;
            return res;
        }
        if (!GetConsoleScreenBufferInfo(hOut, out var after)) { res.Reason = "GetConsoleScreenBufferInfo failed after run"; return res; }
        int lastRow = after.dwCursorPosition.Y, width = after.dwSize.X;
        res.RowsUsed = lastRow + 1;
        bool scrolled = (lastRow >= after.dwSize.Y - 1), wrapped = false;
        var buf = new char[width];
        var lines = new List<string>(lastRow + 1);
        for (short y = 0; y <= lastRow; y++) {
            if (!ReadConsoleOutputCharacterW(hOut, buf, (uint)width, new COORD { X = 0, Y = y }, out uint read)) {
                res.Reason = "ReadConsoleOutputCharacterW failed at row " + y; return res;
            }
            int end = (int)read;
            while (end > 0 && buf[end - 1] == ' ') end--;
            if (end > res.MaxLineLen) res.MaxLineLen = end;
            if (end >= width - 1) wrapped = true;
            lines.Add(new string(buf, 0, end));
        }
        while (lines.Count > 0 && lines[lines.Count - 1].Length == 0) lines.RemoveAt(lines.Count - 1);
        res.Text = string.Join("\n", lines);
        if (scrolled) { res.Reason = "wide console buffer scrolled (" + res.RowsUsed + "/" + res.Height + " rows)"; }
        else if (wrapped) { res.Reason = "line reached wide console margin (" + res.MaxLineLen + "/" + width + " cols)"; }
        else { res.Exact = true; }
        return res;
    }
}
'@

    $pwshExe = (Get-Process -Id $PID).Path
    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    $tmpDir = [IO.Path]::GetTempPath()
    $csHash = [BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($utf8NoBom.GetBytes($readerCs))).Replace('-', '').Substring(0, 12)
    $dllPath = Join-Path $tmpDir "sza-store-wc-$csHash.dll"
    if (-not (Test-Path -LiteralPath $dllPath)) {
        $tmpDll = Join-Path $tmpDir ("sza-store-wc-" + [guid]::NewGuid().ToString('N') + '.dll')
        try {
            Add-Type -TypeDefinition $readerCs -OutputAssembly $tmpDll -ErrorAction Stop
            try { [IO.File]::Move($tmpDll, $dllPath) } catch { if (-not (Test-Path -LiteralPath $dllPath)) { throw } }
        } finally {
            if (Test-Path -LiteralPath $tmpDll) { Remove-Item -LiteralPath $tmpDll -Force -ErrorAction SilentlyContinue }
        }
    }
    $tag = [guid]::NewGuid().ToString('N')
    $helperPath = Join-Path $tmpDir "sza-store-wc-$tag.ps1"
    $outFile = Join-Path $tmpDir "sza-store-wc-$tag.json"
    $helperBody = @'
param([string]$DllPath, [string]$ExePath, [int]$Width, [int]$Height, [int]$TimeoutMs, [string]$OutFile, [Parameter(ValueFromRemainingArguments = $true)][string[]]$CliArgs)
$ErrorActionPreference = 'Stop'
Add-Type -Path $DllPath
$r = [SzaStoreWideConsoleReader]::Run($ExePath, $CliArgs, [int16]$Width, [int16]$Height, $TimeoutMs)
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject $r -Depth 4 -Compress), [Text.UTF8Encoding]::new($false))
exit 0
'@
    [IO.File]::WriteAllText($helperPath, $helperBody, $utf8NoBom)
    try {
        $argStr = ($Arguments | ForEach-Object { "`"$_`"" }) -join ' '
        $cmdLine = "`"$pwshExe`" -NoProfile -NonInteractive -File `"$helperPath`" `"$dllPath`" `"$ExecutablePath`" $Width $Height $([Math]::Max(1000, $TimeoutMs - 10000)) `"$outFile`" $argStr"
        $rc = [SzaStoreWideConsoleLauncher]::RunNoWindow($pwshExe, $cmdLine, $TimeoutMs)
        if ($rc -ne 0 -or -not (Test-Path -LiteralPath $outFile)) {
            return @{ Text = ''; ExitCode = $(if ($rc -ne 0) { $rc } else { 1 }); Exact = $false; ExactReason = "wide-console capture helper failed (exit $rc)" }
        }
        $parsed = [IO.File]::ReadAllText($outFile, $utf8NoBom) | ConvertFrom-Json -ErrorAction Stop
        return @{ Text = [string]$parsed.Text; ExitCode = [int]$parsed.ExitCode; Exact = [bool]$parsed.Exact; ExactReason = [string]$parsed.Reason }
    } catch {
        return @{ Text = ''; ExitCode = 1; Exact = $false; ExactReason = "wide-console capture error: $($_.Exception.Message)" }
    } finally {
        if (Test-Path -LiteralPath $helperPath) { Remove-Item -LiteralPath $helperPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue }
    }
}

# Executable boundary: only the six vetted Store operations are permitted.
function Invoke-StoreCli {
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [string]$StdinText
    )
    $ok = $false
    if ($Arguments.Count -eq 3 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'get' -and $Arguments[2] -cmatch '^[A-Za-z0-9]{12}$') {
        $ok = $true
    } elseif ($Arguments.Count -eq 3 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'status' -and $Arguments[2] -cmatch '^[A-Za-z0-9]{12}$') {
        $ok = $true
    } elseif ($Arguments.Count -eq 5 -and $Arguments[0] -ceq 'publish' -and -not [string]::IsNullOrWhiteSpace($Arguments[1]) -and $Arguments[2] -ceq '-id' -and $Arguments[3] -cmatch '^[A-Za-z0-9]{12}$' -and $Arguments[4] -ceq '-nc') {
        $ok = $true
    } elseif ($Arguments.Count -eq 4 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'updateMetadata' -and $Arguments[2] -cmatch '^[A-Za-z0-9]{12}$' -and $Arguments[3] -ceq '-s') {
        $ok = $true
    } elseif ($Arguments.Count -eq 3 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'publish' -and $Arguments[2] -cmatch '^[A-Za-z0-9]{12}$') {
        $ok = $true
    } elseif ($Arguments.Count -eq 3 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'poll' -and $Arguments[2] -cmatch '^[A-Za-z0-9]{12}$') {
        $ok = $true
    }
    if (-not $ok) {
        throw 'Store operation is not allowed.'
    }
    $bin = if ($script:StoreCliBin) { $script:StoreCliBin } else { 'msstore' }
    $hasStdin = $PSBoundParameters.ContainsKey('StdinText')
    $isSubmissionGet = ($Arguments.Count -eq 3 -and $Arguments[0] -ceq 'submission' -and $Arguments[1] -ceq 'get' -and -not $hasStdin)
    if ($isSubmissionGet) {
        $cmdInfo = Get-Command -Name $bin -ErrorAction SilentlyContinue | Select-Object -First 1
        $cmdType = if ($cmdInfo) { [string](Get-StoreObjProp $cmdInfo 'CommandType') } else { '' }
        $cmdSrc = if ($cmdInfo) { [string](Get-StoreObjProp $cmdInfo 'Source') } else { '' }
        if ($cmdType -in @('Application', 'ExternalScript') -and $cmdSrc) {
            return (Invoke-StoreCliWideConsole -ExecutablePath $cmdSrc -Arguments $Arguments)
        }
    }
    $prevEap = $ErrorActionPreference
    $prevOutEnc = $OutputEncoding
    $ErrorActionPreference = 'Continue'
    $output = @()
    $code = 0
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $prevConsoleOut = [Console]::OutputEncoding
    $prevConsoleIn = [Console]::InputEncoding
    try {
        # CANONR-0899: the listing is non-Latin text. With an OEM console code page the CLI's UTF-8
        # bytes are decoded wrongly, so the read-back differs and existing copy would be re-sent broken.
        [Console]::OutputEncoding = $utf8
        [Console]::InputEncoding = $utf8
        $global:LASTEXITCODE = 0
        if ($hasStdin) {
            $OutputEncoding = $utf8
            $output = @($StdinText | & $bin @Arguments 2>&1 | ForEach-Object { "$_" })
        } else {
            $output = @(& $bin @Arguments 2>&1 | ForEach-Object { "$_" })
        }
        $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } elseif ($?) { 0 } else { 1 }
    } finally {
        $ErrorActionPreference = $prevEap
        if ($hasStdin) { $OutputEncoding = $prevOutEnc }
        [Console]::OutputEncoding = $prevConsoleOut
        [Console]::InputEncoding = $prevConsoleIn
    }
    $isExact = if ($isSubmissionGet) {
        if ($null -ne $script:StoreCliMockExact) { [bool]$script:StoreCliMockExact } else { $true }
    } else { $false }
    $exactReason = if ($isSubmissionGet -and -not $isExact) { 'mock read marked non-exact' } else { '' }
    return @{ Text = ($output -join "`n"); ExitCode = $code; Exact = $isExact; ExactReason = $exactReason }
}

function Read-StoreCommitConfirmation {
    param([string]$StoreId, [string]$PackageVersion)
    try {
        if ([Console]::IsInputRedirected) { return '' }
    } catch {
        return ''
    }
    $reply = Read-Host -Prompt "Type '$StoreId $PackageVersion' to commit submission to certification"
    if ($null -eq $reply) { return '' }
    return [string]$reply
}

function Test-StoreVersionString {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    if ($Value -notmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') { return $null }
    $parts = $Value.Split('.')
    foreach ($p in $parts) {
        if ([long]$p -gt 65535) { return $null }
    }
    $parsed = $null
    if (-not [version]::TryParse($Value, [ref]$parsed)) { return $null }
    return $parsed
}

function Read-StorePackageInfo {
    param([Parameter(Mandatory)][string]$PackagePath)
    # Both reads throw on a file that is no archive; the caller reports it.
    $entries = @(Get-SzaFileDoZipEntry -Path $PackagePath)
    if (@($entries | Where-Object { $_.Name -ieq 'AppxSignature.p7x' }).Count -gt 0) {
        return @{ Ok = $true; Signed = $true }
    }
    $xmlText = Get-SzaFileDoZipEntryText -Path $PackagePath -Entry 'AppxManifest.xml' -IgnoreCase -Listed $entries
    if ($null -eq $xmlText) {
        return @{ Ok = $false; Error = 'AppxManifest.xml is missing from package archive' }
    }
    [xml]$xml = $xmlText
    $idNode = $xml.SelectSingleNode('//*[local-name()="Identity"]')
    if ($null -eq $idNode) {
        return @{ Ok = $false; Error = 'AppxManifest.xml contains no <Identity> element' }
    }
    return @{
        Ok        = $true
        Signed    = $false
        Name      = [string]$idNode.GetAttribute('Name')
        Publisher = [string]$idNode.GetAttribute('Publisher')
        Version   = [string]$idNode.GetAttribute('Version')
    }
}

function Read-StoreDeckFile {
    param([Parameter(Mandatory)][string]$Path)
    $fields = [ordered]@{}
    $name = $null
    $buf = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Get-SzaFileDoTextLines -Path $Path)) {
        if ($line -match '^@@([A-Za-z0-9_]+)\s*$') {
            if ($name) { $fields[$name] = ($buf -join "`n").Trim() }
            $name = $Matches[1]
            $buf.Clear()
        } elseif ($name -and $line -notmatch '^#') {
            $buf.Add($line)
        }
    }
    if ($name) { $fields[$name] = ($buf -join "`n").Trim() }
    return $fields
}

function Get-StoreCrlfLength {
    param([AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return 0 }
    return ([regex]::Replace($Value, '\r\n|\r|\n', "`r`n")).Length
}

function Normalize-StoreLineBreaks {
    param([AllowEmptyString()][string]$Value)
    if ($null -eq $Value) { return '' }
    return [regex]::Replace([string]$Value, '\r\n|\r|\n', "`n")
}

function Resolve-StoreListingPayload {
    param(
        [string]$ListingJsonPath,
        [string]$ListingDirPath,
        [string[]]$TargetFields,
        [bool]$FieldsExplicit,
        [string[]]$BannedTerms
    )
    if ($ListingJsonPath -and $ListingDirPath) {
        return @{ Ok = $false; Error = 'specify either -ListingJson or -ListingDir, not both' }
    }
    # Keyed by the source language as given; Resolve-StoreListingLocales finds the Store's key for it.
    $perLocale = [ordered]@{}
    $sourceTag = ''
    if ($ListingJsonPath) {
        if (-not (Test-SzaFileDoPath -Path $ListingJsonPath -PathType Leaf)) {
            return @{ Ok = $false; Error = "listing JSON not found: $ListingJsonPath" }
        }
        $sourceTag = $ListingJsonPath
        try {
            $rawJson = Get-SzaFileDoText -Path $ListingJsonPath -PreserveEol | ConvertFrom-Json -ErrorAction Stop
        } catch {
            return @{ Ok = $false; Error = "listing JSON does not parse: $ListingJsonPath" }
        }
        $langProps = if ($rawJson -is [System.Collections.IDictionary]) { $rawJson.Keys } else { @($rawJson.PSObject.Properties | ForEach-Object { $_.Name }) }
        foreach ($langKey in $langProps) {
            $langObj = Get-StoreObjProp $rawJson ([string]$langKey)
            if ($null -eq $langObj) { continue }
            $baseObj = Get-StoreObjProp $langObj 'BaseListing'
            $srcObj = if ($null -ne $baseObj) { $baseObj } else { $langObj }
            $keys = if ($srcObj -is [System.Collections.IDictionary]) { @($srcObj.Keys) } else { @($srcObj.PSObject.Properties | ForEach-Object { $_.Name }) }
            $entry = [ordered]@{}
            foreach ($fk in $keys) {
                $fName = [string]$fk
                if ($FieldsExplicit -and ($TargetFields -inotcontains $fName)) { continue }
                $entry[$fName] = Get-StoreObjProp $srcObj $fName
            }
            if ($entry.Count -gt 0) { $perLocale[[string]$langKey] = $entry }
        }
    } elseif ($ListingDirPath) {
        if (-not (Test-SzaFileDoPath -Path $ListingDirPath -PathType Container)) {
            return @{ Ok = $false; Error = "listing directory not found: $ListingDirPath" }
        }
        $sourceTag = $ListingDirPath
        $deckFiles = @(Get-SzaFileDoChildFiles -Path $ListingDirPath -Filter '*.txt' | Where-Object { $_.BaseName -cne 'shared' } | Sort-Object Name)
        if ($deckFiles.Count -eq 0) {
            return @{ Ok = $false; Error = "no language deck files (*.txt) found in $ListingDirPath" }
        }
        foreach ($df in $deckFiles) {
            $code = $df.BaseName
            $parsedDeck = Read-StoreDeckFile -Path $df.FullName
            $entry = [ordered]@{}
            foreach ($fName in $TargetFields) {
                if ($fName -ieq 'Features') {
                    if ($parsedDeck.Contains('Features')) {
                        $entry['Features'] = @($parsedDeck['Features'] -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                    } else {
                        $feats = @()
                        for ($idx = 1; $idx -le 20; $idx++) {
                            if ($parsedDeck.Contains("Feature$idx") -and $parsedDeck["Feature$idx"]) {
                                $feats += [string]$parsedDeck["Feature$idx"]
                            }
                        }
                        if ($feats.Count -gt 0) { $entry['Features'] = $feats }
                    }
                } elseif ($fName -ieq 'SearchTerms' -or $fName -ieq 'Keywords') {
                    if ($parsedDeck.Contains($fName)) {
                        $entry[$fName] = @($parsedDeck[$fName] -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                    } else {
                        $terms = @()
                        for ($idx = 1; $idx -le 20; $idx++) {
                            if ($parsedDeck.Contains("SearchTerm$idx") -and $parsedDeck["SearchTerm$idx"]) {
                                $terms += [string]$parsedDeck["SearchTerm$idx"]
                            }
                        }
                        if ($terms.Count -gt 0) { $entry[$fName] = $terms }
                    }
                } elseif ($parsedDeck.Contains($fName)) {
                    $entry[$fName] = [string]$parsedDeck[$fName]
                } else {
                    return @{ Ok = $false; Error = "$($df.FullName) has no @@$fName field (rule 12)" }
                }
            }
            if ($entry.Count -gt 0) { $perLocale[$code] = $entry }
        }
    } else {
        return @{ Ok = $true; Locales = [ordered]@{}; Source = '' }
    }

    # Validate rule 9 caps, 0.2 21-word search-term cap, and rule 15 forbidden terms.
    $caps = @{ ReleaseNotes = 1500; ShortDescription = 1000; Description = 10000 }
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($loc in $perLocale.Keys) {
        $fieldsMap = $perLocale[$loc]
        foreach ($fName in $fieldsMap.Keys) {
            $val = $fieldsMap[$fName]
            if ($caps.ContainsKey($fName)) {
                $strVal = [string]$val
                if ([string]::IsNullOrWhiteSpace($strVal)) {
                    $errors.Add("$loc.$fName is empty (source: $sourceTag)")
                } else {
                    $len = Get-StoreCrlfLength $strVal
                    if ($len -gt $caps[$fName]) {
                        $errors.Add("$loc.$fName length $len exceeds $($caps[$fName]) after CRLF normalization (source: $sourceTag)")
                    }
                }
            } elseif ($fName -ieq 'Features') {
                $items = @($val | Where-Object { $null -ne $_ })
                for ($i = 0; $i -lt $items.Count; $i++) {
                    $flen = Get-StoreCrlfLength ([string]$items[$i])
                    if ($flen -gt 200) {
                        $errors.Add("$loc.Feature$($i + 1) length $flen exceeds 200 after CRLF normalization (source: $sourceTag)")
                    }
                }
            } elseif ($fName -ieq 'SearchTerms' -or $fName -ieq 'Keywords') {
                $items = @($val | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                if ($items.Count -gt 7) {
                    $errors.Add("$loc.$fName has $($items.Count) items, exceeding max 7 (source: $sourceTag)")
                }
                $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($item in $items) {
                    if (-not $seen.Add($item.Trim())) {
                        $errors.Add("$loc.$fName contains duplicate search term '$($item.Trim())' (rule 15, source: $sourceTag)")
                    }
                }
                $joinedTerms = ($items -join ' ').Trim()
                $wordCount = if ($joinedTerms) { @($joinedTerms -split '\s+').Count } else { 0 }
                if ($wordCount -gt 21) {
                    $errors.Add("$loc.$fName has $wordCount words across search terms, exceeding 21-word cap (source: $sourceTag)")
                }
            }
            if ($BannedTerms -and $BannedTerms.Count -gt 0) {
                $haystack = if ($val -is [System.Collections.IEnumerable] -and $val -isnot [string]) { (@($val) -join ' ') } else { [string]$val }
                foreach ($term in $BannedTerms) {
                    if ([string]::IsNullOrWhiteSpace($term)) { continue }
                    if ($haystack -match [regex]::Escape($term)) {
                        $errors.Add("$loc.$fName contains forbidden Store term '$term' (rule 15, source: $sourceTag)")
                    }
                }
            }
        }
    }
    if ($errors.Count -gt 0) {
        return @{ Ok = $false; Error = ($errors -join '; ') }
    }
    return @{ Ok = $true; Locales = $perLocale; Source = $sourceTag }
}

# CANONR-1584: the languages the Store listing holds decide where the copy goes. Order for one source
# language: the caller's own map entry, the same key in the Store, then the built-in guess.
function Resolve-StoreListingLocales {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Payload,
        [object]$StoreListings,
        [hashtable]$CustomLocaleMap
    )
    $storeKeys = @(
        if ($StoreListings -is [System.Collections.IDictionary]) { $StoreListings.Keys | ForEach-Object { [string]$_ } }
        elseif ($null -ne $StoreListings) { $StoreListings.PSObject.Properties | ForEach-Object { $_.Name } }
    )
    $hasCustomMap = [bool]($CustomLocaleMap -and $CustomLocaleMap.Count -gt 0)
    $locales = [ordered]@{}
    $sourceOf = @{}
    $missing = [System.Collections.Generic.List[string]]::new()
    $missingBase = [System.Collections.Generic.List[string]]::new()
    $collisions = [System.Collections.Generic.List[string]]::new()
    foreach ($source in $Payload.Keys) {
        $wanted = if ($hasCustomMap) {
            @([string](Get-StoreObjProp $CustomLocaleMap $source), [string]$source)
        } else {
            @([string]$source, [string](Get-StoreObjProp $script:DefaultLocaleMap $source))
        }
        $wanted = @($wanted | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
        $target = $null
        foreach ($candidate in $wanted) {
            $target = $storeKeys | Where-Object { $_ -ieq $candidate } | Select-Object -First 1
            if ($target) { break }
        }
        if (-not $target) {
            $missing.Add($(if ($wanted.Count -gt 1) { "$source (looked for $($wanted -join ', '))" } else { $source }))
        } elseif ($locales.Contains($target)) {
            $collisions.Add("$($sourceOf[$target]) and $source -> $target")
        } else {
            $locales[$target] = $Payload[$source]
            $sourceOf[$target] = $source
            if ($null -eq (Get-StoreObjProp (Get-StoreObjProp $StoreListings $target) 'BaseListing')) { $missingBase.Add($target) }
        }
    }
    $refusal = $null
    $reason = ''
    if ($missing.Count -gt 0) {
        $refusal = 'missing-listing-language'
        $reason = "has no listing column for: $($missing -join ', '); the Store has: $($storeKeys -join ', '); add languages in Partner Center first (rules 7, 24)"
    } elseif ($missingBase.Count -gt 0) {
        $refusal = 'missing-listing-language'
        $reason = "listing has no BaseListing object for: $($missingBase -join ', ')"
    } elseif ($collisions.Count -gt 0) {
        $refusal = 'listing-validation'
        $reason = "listing gets two source languages in one column: $($collisions -join '; ')"
    }
    return @{ Locales = $locales; StoreLanguages = $storeKeys; Refusal = $refusal; Reason = $reason }
}

function Read-StoreEvidenceIds {
    param([string]$Path)
    if (-not $Path -or -not (Test-SzaFileDoPath -Path $Path -PathType Leaf)) { return @() }
    $ids = [System.Collections.Generic.List[string]]::new()
    foreach ($line in (Get-SzaFileDoTextLines -Path $Path)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $rec = $line | ConvertFrom-Json -ErrorAction Stop
            $sid = Get-StoreObjProp $rec 'submissionId'
            if ($sid) { $ids.Add([string]$sid) }
        } catch { continue }
    }
    return @($ids)
}

function Write-StoreEvidenceRecord {
    param(
        [string]$Path,
        [string]$StoreId,
        [string]$PackageVersion,
        [string]$SubmissionId,
        [string]$Mode,
        [string]$ListingPathValue,
        [object[]]$StatusValues,
        [string]$StatusDetails,
        [string]$Refusal,
        [bool]$PreAuthorizedFlag,
        [string]$PreAuthRef,
        [ValidateSet('', 'console', 'session')][string]$OwnerConfirmation = '',
        [string]$OwnerConfirmationRef
    )
    if (-not $Path) { return }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-SzaFileDoPath -Path $parent)) {
        New-SzaFileDoDirectory -Path $parent -Permanent
    }
    $record = [ordered]@{
        time           = (Get-Date).ToUniversalTime().ToString('o')
        storeId        = $StoreId
        packageVersion = $PackageVersion
        submissionId   = $SubmissionId
        mode           = $Mode
        listingPath    = $ListingPathValue
        statusValues   = @($StatusValues)
    }
    if ($StatusDetails) { $record['statusDetails'] = $StatusDetails }
    if ($Refusal) { $record['refusal'] = $Refusal }
    if ($PreAuthorizedFlag) {
        $record['preAuthorized'] = $true
        $record['preAuthorizationRef'] = $PreAuthRef
    }
    if ($OwnerConfirmation) { $record['ownerConfirmation'] = $OwnerConfirmation }
    if ($OwnerConfirmationRef) { $record['ownerConfirmationRef'] = $OwnerConfirmationRef }
    $line = ConvertTo-Json -InputObject $record -Depth 8 -Compress
    Add-SzaFileDoText -Path $Path -Content "$line`n" -NoBom
}

function Test-StoreLiveEligibility {
    param(
        [object]$Submission,
        [string]$Product,
        [version]$CandidateVersion,
        [string]$CandidateText,
        [switch]$RequireVersionGreater
    )
    $pricingObj = Get-StoreObjProp $Submission 'Pricing'
    $priceId = [string](Get-StoreObjProp $pricingObj 'PriceId')
    Set-SubmissionResult @{ pricing = $priceId }
    if ($priceId -cne 'Free') {
        return @{ Ok = $false; Refusal = 'pricing'; Message = "$($Product): price is not confirmed Free (observed '$priceId'); the machine path never writes pricing (rule 23(d))." }
    }
    $consumablesFlag = Get-StoreObjProp $Submission 'HasStoreManagedConsumables'
    $consumablesList = @(Get-StoreObjProp $Submission 'StoreManagedConsumables' | Where-Object { $null -ne $_ })
    if ($consumablesFlag -eq $true -or $consumablesList.Count -gt 0) {
        return @{ Ok = $false; Refusal = 'store-managed-consumables'; Message = "$($Product): Store-managed consumables are not supported by the machine path (rule 23(e))." }
    }
    $packages = @(Get-StoreObjProp $Submission 'ApplicationPackages' | Where-Object { $null -ne $_ })
    foreach ($pkgEntry in $packages) {
        if ((Get-StoreObjProp $pkgEntry 'MandatoryUpdate') -eq $true) {
            return @{ Ok = $false; Refusal = 'mandatory-update'; Message = "$($Product): a package carries a mandatory update; the machine path does not support it (rule 23(e))." }
        }
    }
    if ($RequireVersionGreater) {
        if ($packages.Count -eq 0) {
            return @{ Ok = $false; Refusal = 'state-unreadable'; Message = "$($Product): live package version is missing." }
        }
        foreach ($pkg in $packages) {
            $liveText = [string](Get-StoreObjProp $pkg 'Version')
            $liveVer = Test-StoreVersionString $liveText
            if ($null -eq $liveVer) {
                return @{ Ok = $false; Refusal = 'state-unreadable'; Message = "$($Product): live package version is invalid or missing ($liveText)." }
            }
            if ($CandidateVersion -le $liveVer) {
                return @{ Ok = $false; Refusal = 'version-not-greater'; Message = "$($Product): package version $CandidateText is not strictly greater than live package $liveText (rule 23(b))." }
            }
            Set-SubmissionResult @{ liveVersion = $liveText }
        }
    }
    return @{ Ok = $true }
}

function Test-StoreDraftPackage {
    param(
        [object]$Submission,
        [string]$PackageVersion,
        [string]$PackageFileName
    )
    $draftStatus = [string](Get-StoreObjProp $Submission 'Status')
    $expectedLeaf = if ($PackageFileName) { [System.IO.Path]::GetFileName($PackageFileName.Replace('\', '/')) } else { '' }
    foreach ($p in @(Get-StoreObjProp $Submission 'ApplicationPackages')) {
        if ($null -eq $p) { continue }
        $fileStatus = [string](Get-StoreObjProp $p 'FileStatus')
        if ($fileStatus -ieq 'PendingDelete' -or $fileStatus -ieq 'Deleted') { continue }
        $ver = [string](Get-StoreObjProp $p 'Version')
        if ($ver -ceq $PackageVersion) { return $true }
        if ($draftStatus -ceq 'PendingCommit' -and $fileStatus -ieq 'PendingUpload' -and [string]::IsNullOrWhiteSpace($ver)) {
            $pFile = [string](Get-StoreObjProp $p 'FileName')
            if (-not [string]::IsNullOrWhiteSpace($pFile) -and $expectedLeaf) {
                $pLeaf = [System.IO.Path]::GetFileName($pFile.Replace('\', '/'))
                if ($pLeaf -ieq $expectedLeaf) { return $true }
            }
        }
    }
    return $false
}

function Invoke-StoreSubmission {
    param(
        [string]$StoreId,
        [string]$ProductName,
        [string]$Package,
        [string]$PackageVersion,
        [string]$IdentityFile,
        [string]$ListingJson,
        [string]$ListingDir,
        [hashtable]$LocaleMap,
        [string[]]$Fields = @('ReleaseNotes'),
        [bool]$FieldsExplicit = $false,
        [switch]$ReplaceExisting,
        [string[]]$ForbiddenTerms = @(),
        [string]$ListingPath = 'json-metadata',
        [string]$EvidencePath,
        [string[]]$ChannelSubmissionIds = @(),
        [string]$CredentialExpiry,
        [switch]$Commit,
        [switch]$PreAuthorized,
        [string]$PreAuthorizationRef,
        [string]$SessionConfirmation,
        [string]$SessionConfirmationRef,
        [switch]$ResumeChannelDraft,
        [switch]$Poll,
        [string]$MsstoreCommand
    )
    $checkedAt = (Get-Date).ToString('o')
    $script:LastSubmissionResult = @{
        checkedAt      = $checkedAt
        productName    = $ProductName
        listingPath    = $ListingPath
        changedFields  = @()
        replacedFields = @()
        statusValues   = @()
    }
    $script:StoreCliBin = if ($MsstoreCommand) { $MsstoreCommand } else { $null }

    if ($ProductName -cnotmatch '^[A-Za-z][A-Za-z0-9 ._-]{0,79}$') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output 'Store submission: invalid product name.'
        return 1
    }

    if ($PreAuthorized -and -not $Commit) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output "$($ProductName): -PreAuthorized requires -Commit."
        return 1
    }
    if ($PreAuthorized -and [string]::IsNullOrWhiteSpace($PreAuthorizationRef)) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'missing-preauthorization-ref' }
        Write-Output "$($ProductName): -PreAuthorized requires a non-empty -PreAuthorizationRef naming the recorded owner decision (WINDOWS-STORE 0.7 item E)."
        return 1
    }
    $hasSessionConfirmation = -not [string]::IsNullOrWhiteSpace($SessionConfirmation)
    if ($hasSessionConfirmation -and ($PreAuthorized -or -not $Commit)) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output "$($ProductName): -SessionConfirmation requires -Commit and excludes -PreAuthorized (one release confirmed now, or a standing permission - not both)."
        return 1
    }
    if ($hasSessionConfirmation -eq [string]::IsNullOrWhiteSpace($SessionConfirmationRef)) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'missing-session-confirmation' }
        Write-Output "$($ProductName): -SessionConfirmation and -SessionConfirmationRef go together: the owner's typed words, and where and when the owner typed them (WINDOWS-STORE rule 22)."
        return 1
    }
    if ($Commit -and $env:SZA_TICKET_SOURCE -ceq 'robot') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'robot-commit-forbidden' }
        Write-Output "$($ProductName): commit is forbidden inside an unattended robot pass (WINDOWS-STORE 0.7 item E / canon invariant 4)."
        return 1
    }
    if ($ListingPath -ceq 'csv-import') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'mixed-edit' }
        Write-Output "$($ProductName): -ListingPath csv-import cannot be combined with a machine submission; use one listing path per release (rules 23(f), 24)."
        return 1
    }

    # Resolve identity file (rule 19).
    $identityName = $null
    $identityPublisher = $null
    if ($IdentityFile) {
        if (-not (Test-SzaFileDoPath -Path $IdentityFile -PathType Leaf)) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-file' }
            Write-Output "$($ProductName): the product's identity file is missing; the channel reads the Store ID from it (rule 19)."
            return 1
        }
        try {
            $identity = Get-SzaFileDoText -Path $IdentityFile -PreserveEol | ConvertFrom-Json -ErrorAction Stop
        } catch {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-file' }
            Write-Output "$($ProductName): the identity file does not parse (rule 19)."
            return 1
        }
        $fileId = [string](Get-StoreObjProp $identity 'StoreId')
        if (-not $fileId) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-file' }
            Write-Output "$($ProductName): the identity file carries no StoreId (rule 19)."
            return 1
        }
        if ($StoreId -and $StoreId -cne $fileId) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-file' }
            Write-Output "$($ProductName): the given Store ID disagrees with the identity file (rule 19)."
            return 1
        }
        $StoreId = $fileId
        $identityName = [string](Get-StoreObjProp $identity 'IdentityName')
        $identityPublisher = [string](Get-StoreObjProp $identity 'Publisher')
    }
    if ($StoreId -cnotmatch '^[A-Za-z0-9]{12}$') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output "$($ProductName): invalid or missing 12-character Store ID."
        return 1
    }
    Set-SubmissionResult @{ storeId = $StoreId }

    # Validate package archive (rules 1-3, 23(c)).
    if (-not (Test-SzaFileDoPath -Path $Package -PathType Leaf)) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'signed-package' }
        Write-Output "$($ProductName): the package to upload is missing: $Package."
        return 1
    }
    $resolvedPkg = (Resolve-SzaFileDoRealPath -Path $Package)
    $pkgLeafName = Split-Path -Leaf $resolvedPkg
    try {
        $pkgInfo = Read-StorePackageInfo -PackagePath $resolvedPkg
    } catch {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-package' }
        Write-Output "$($ProductName): cannot read the package archive."
        return 1
    }
    if (-not $pkgInfo.Ok) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-package' }
        Write-Output "$($ProductName): $($pkgInfo.Error)."
        return 1
    }
    if ($pkgInfo.Signed) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'signed-package' }
        Write-Output "$($ProductName): the package is signed (AppxSignature.p7x); the Store re-signs at certification - never upload a signed package (rule 23(c))."
        return 1
    }
    if ($identityName -and $pkgInfo.Name -cne $identityName) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-mismatch' }
        Write-Output "$($ProductName): package Identity Name '$($pkgInfo.Name)' disagrees with identity file '$identityName' (rule 1)."
        return 1
    }
    if ($identityPublisher -and $pkgInfo.Publisher -cne $identityPublisher) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'identity-mismatch' }
        Write-Output "$($ProductName): package Publisher disagrees with identity file (rule 1)."
        return 1
    }
    if (-not $PackageVersion) { $PackageVersion = [string]$pkgInfo.Version }
    if ($PackageVersion -cne [string]$pkgInfo.Version) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'package-version-mismatch' }
        Write-Output "$($ProductName): -PackageVersion '$PackageVersion' disagrees with manifest Version '$($pkgInfo.Version)'."
        return 1
    }
    $candidateVer = Test-StoreVersionString $PackageVersion
    if ($null -eq $candidateVer) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output "$($ProductName): invalid four-part Store package version '$PackageVersion' (rule 3)."
        return 1
    }
    Set-SubmissionResult @{ packageVersion = $PackageVersion }
    if ($hasSessionConfirmation -and $SessionConfirmation.Trim() -cne "$StoreId $PackageVersion") {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'commit-not-confirmed' }
        Write-Output "$($ProductName): commit not confirmed: -SessionConfirmation is not '$StoreId $PackageVersion'; nothing was uploaded."
        return 1
    }

    # Validate listing copy locally before touching the Store (rules 9, 12, 15, 24).
    $listingPayload = [ordered]@{}
    $hasListingInput = [bool]($ListingJson -or $ListingDir)
    if ($ListingPath -ceq 'none' -and $hasListingInput) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'invalid-input' }
        Write-Output "$($ProductName): -ListingPath none cannot be combined with -ListingJson or -ListingDir."
        return 1
    }
    if ($ListingPath -ceq 'json-metadata' -and $hasListingInput) {
        $resolvedListings = Resolve-StoreListingPayload -ListingJsonPath $ListingJson -ListingDirPath $ListingDir `
            -TargetFields $Fields -FieldsExplicit $FieldsExplicit -BannedTerms $ForbiddenTerms
        if (-not $resolvedListings.Ok) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'listing-validation' }
            Write-Output "$($ProductName): listing validation failed: $($resolvedListings.Error)."
            return 1
        }
        $listingPayload = $resolvedListings.Locales
    }

    # Credential expiry check (rule 21) before talking to CLI.
    if ($CredentialExpiry) {
        $expiryDate = [datetime]::MinValue
        if (-not [datetime]::TryParse($CredentialExpiry, [ref]$expiryDate)) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'credential-expiry' }
            Write-Output "$($ProductName): the recorded credential expiry does not parse as a date."
            return 1
        }
        if ((Get-Date).Date -gt $expiryDate.Date) {
            $expStr = $expiryDate.ToString('yyyy-MM-dd')
            Set-SubmissionResult @{ mode = 'manual'; manualReason = "channel credential expired $expStr" }
            Write-Output "$($ProductName): Store step is manual (channel credential expired $expStr; rotation is the owner's act)."
            return 2
        }
    }

    # CLI presence check (rule 21).
    $cliName = if ($script:StoreCliBin) { $script:StoreCliBin } else { 'msstore' }
    if (-not (Get-Command -Name $cliName -ErrorAction SilentlyContinue)) {
        Set-SubmissionResult @{ mode = 'manual'; manualReason = 'the Store Developer CLI (msstore) is not on PATH' }
        Write-Output "$($ProductName): Store step is manual (channel unavailable)."
        return 2
    }

    # Inspect live / pending submission state (rules 23(a)-(f), 25).
    try {
        $getRes = Invoke-StoreCli -Arguments @('submission', 'get', $StoreId)
    } catch {
        Set-SubmissionResult @{ mode = 'manual'; manualReason = 'the channel call failed' }
        Write-Output "$($ProductName): Store step is manual (channel unavailable)."
        return 2
    }
    $rawGet = $getRes.Text
    if ($rawGet -match '(?i)(no|could not find|not found|does not have).{0,100}(published submission|live submission)' -and
        $rawGet -notmatch '(?i)found the last published submission') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'no-live-submission' }
        Write-Output "$($ProductName): no live submission; use Partner Center for the first publication (rule 25)."
        return 1
    }
    if ($getRes.ExitCode -ne 0 -or ($rawGet -notmatch '\{' -and (Test-StoreChannelUnavailable $rawGet))) {
        Set-SubmissionResult @{ mode = 'manual'; manualReason = 'the CLI is unconfigured or the token was refused' }
        Write-Output "$($ProductName): Store step is manual (channel unavailable)."
        return 2
    }

    $parsedGet = ConvertFrom-StoreCliJson -Text $rawGet -What 'current submission'
    if (-not $parsedGet.Ok) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'state-unreadable' }
        Write-Output "$($ProductName): cannot determine submission state ($($parsedGet.Error))."
        return 1
    }
    $submission = $parsedGet.Data
    $status = [string](Get-StoreObjProp $submission 'Status')
    $submissionId = [string](Get-StoreObjProp $submission 'Id')
    $friendlyName = [string](Get-StoreObjProp $submission 'FriendlyName')
    if (-not $status) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'state-unreadable' }
        Write-Output "$($ProductName): submission status is missing."
        return 1
    }

    $statusValues = [System.Collections.Generic.List[object]]::new()
    $statusValues.Add(@{ status = $status; at = (Get-Date).ToUniversalTime().ToString('o') })
    Set-SubmissionResult @{ status = $status; submissionId = $submissionId; submissionName = $friendlyName; statusValues = @($statusValues) }

    $knownIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($cid in @($ChannelSubmissionIds)) { if ($cid) { $null = $knownIds.Add([string]$cid) } }
    foreach ($eid in @(Read-StoreEvidenceIds -Path $EvidencePath)) { if ($eid) { $null = $knownIds.Add([string]$eid) } }

    $resumingDraft = $false
    $draft = $null
    $draftExact = $false
    $draftExactReason = ''
    if ($status -cne 'Published') {
        $isKnownChannelId = ($submissionId -and $knownIds.Contains($submissionId))
        if ($isKnownChannelId -and $ResumeChannelDraft -and $status -ceq 'PendingCommit') {
            $resumingDraft = $true
            $draft = $submission
            $draftExact = [bool]$getRes.Exact
            $draftExactReason = [string]$getRes.ExactReason
        } elseif ($isKnownChannelId -and $status -ceq 'PendingCommit') {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'mixed-edit' }
            Write-Output "$($ProductName): pending channel-created submission; stop (pass -ResumeChannelDraft to continue it without creating a second submission)."
            return 1
        } else {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'pending-submission' }
            Write-Output "$($ProductName): pending or non-published submission ($status); clear it in Partner Center before running the channel (rule 23(a))."
            return 1
        }
    } else {
        if ($parsedGet.Preamble -notmatch '(?i)(could not find|no)\s+(a\s+)?pending submission.{0,100}found the last published submission') {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'state-unreadable' }
            Write-Output "$($ProductName): conflicting submission state; stop."
            return 1
        }
        $elig = Test-StoreLiveEligibility -Submission $submission -Product $ProductName -CandidateVersion $candidateVer -CandidateText $PackageVersion -RequireVersionGreater
        if (-not $elig.Ok) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = $elig.Refusal }
            Write-Output $elig.Message
            return 1
        }
        # CANONR-1584: compare languages before the upload, so a refusal leaves no draft in the Store.
        # A live listing that names no language gives nothing to compare; the draft check below decides.
        if ($listingPayload.Count -gt 0) {
            $liveLocales = Resolve-StoreListingLocales -Payload $listingPayload -StoreListings (Get-StoreObjProp $submission 'Listings') -CustomLocaleMap $LocaleMap
            if ($liveLocales.Refusal -and $liveLocales.StoreLanguages.Count -gt 0) {
                Set-SubmissionResult @{ mode = 'refused'; refusal = $liveLocales.Refusal }
                Write-Output "$($ProductName): live submission $($liveLocales.Reason); nothing was uploaded."
                return 1
            }
        }
    }

    if ($resumingDraft) {
        $eligResume = Test-StoreLiveEligibility -Submission $draft -Product $ProductName -CandidateVersion $candidateVer -CandidateText $PackageVersion
        if (-not $eligResume.Ok) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = $eligResume.Refusal }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal $eligResume.Refusal
            Write-Output $eligResume.Message
            return 1
        }
        $hasPkg = Test-StoreDraftPackage -Submission $draft -PackageVersion $PackageVersion -PackageFileName $pkgLeafName
        if (-not $hasPkg) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'package-version-mismatch' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'package-version-mismatch'
            Write-Output "$($ProductName): channel draft $submissionId does not hold candidate version $PackageVersion (rule 23(f))."
            return 1
        }
    } else {
        # Prepare step: upload unsigned package into an uncommitted draft (rule 22).
        $pubRes = Invoke-StoreCli -Arguments @('publish', $resolvedPkg, '-id', $StoreId, '-nc')
        if ($pubRes.ExitCode -ne 0) {
            $diag = @(Format-StoreDiagnostics $pubRes.Text)
            if (Test-StoreChannelUnavailable $pubRes.Text) {
                Set-SubmissionResult @{ mode = 'manual'; manualReason = "msstore publish failed before draft creation (exit $($pubRes.ExitCode))" }
                foreach ($d in $diag) { Write-Output $d }
                Write-Output "$($ProductName): Store step is manual (channel unavailable)."
                return 2
            }
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'store-refused' }
            Write-Output "$($ProductName): msstore publish refused the package upload (exit $($pubRes.ExitCode)); nothing was committed."
            foreach ($d in $diag) { Write-Output $d }
            return 1
        }

        $draftGetRes = Invoke-StoreCli -Arguments @('submission', 'get', $StoreId)
        if ($draftGetRes.ExitCode -ne 0) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'store-refused' }
            Write-Output "$($ProductName): msstore submission get failed to read the created draft (exit $($draftGetRes.ExitCode))."
            foreach ($d in @(Format-StoreDiagnostics $draftGetRes.Text)) { Write-Output $d }
            return 1
        }
        $parsedDraft = ConvertFrom-StoreCliJson -Text $draftGetRes.Text -What 'created draft'
        if (-not $parsedDraft.Ok) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'state-unreadable' }
            Write-Output "$($ProductName): created draft could not be parsed."
            return 1
        }
        $draft = $parsedDraft.Data
        $draftExact = [bool]$draftGetRes.Exact
        $draftExactReason = [string]$draftGetRes.ExactReason
        $submissionId = [string](Get-StoreObjProp $draft 'Id')
        $draftStatus = [string](Get-StoreObjProp $draft 'Status')
        $friendlyName = [string](Get-StoreObjProp $draft 'FriendlyName')
        if (-not $submissionId) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'state-unreadable' }
            Write-Output "$($ProductName): created draft returned no submission Id."
            return 1
        }
        if ($draftStatus) {
            $status = $draftStatus
            $statusValues.Add(@{ status = $draftStatus; at = (Get-Date).ToUniversalTime().ToString('o') })
        }
        Set-SubmissionResult @{ submissionId = $submissionId; submissionName = $friendlyName; status = $status; statusValues = @($statusValues) }

        $pkgFound = Test-StoreDraftPackage -Submission $draft -PackageVersion $PackageVersion -PackageFileName $pkgLeafName
        if (-not $pkgFound) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'readback-package' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'readback-package'
            Write-Output "$($ProductName): created draft $submissionId does not contain uploaded package version $PackageVersion; nothing was committed."
            return 1
        }
        $eligDraft = Test-StoreLiveEligibility -Submission $draft -Product $ProductName -CandidateVersion $candidateVer -CandidateText $PackageVersion
        if (-not $eligDraft.Ok) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = $eligDraft.Refusal }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal $eligDraft.Refusal
            Write-Output $eligDraft.Message
            return 1
        }
    }

    # Metadata update (rule 24) when json-metadata copy is supplied.
    $changedFields = [System.Collections.Generic.List[string]]::new()
    $replacedFields = [System.Collections.Generic.List[string]]::new()
    if ($ListingPath -ceq 'json-metadata' -and $listingPayload.Count -gt 0) {
        if (-not $draftExact) {
            $why = if ($draftExactReason) { $draftExactReason } else { 'draft read was not proven unwrapped' }
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'read-not-exact' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'read-not-exact'
            Write-Output "$($ProductName): draft read is not proven exact ($why); refusing to write metadata so untouched listing copy cannot be damaged."
            return 1
        }
        $draftListings = Get-StoreObjProp $draft 'Listings'
        if ($null -eq $draftListings) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'missing-listing-language' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'missing-listing-language'
            Write-Output "$($ProductName): draft contains no Listings object; nothing was written."
            return 1
        }
        $draftLocales = Resolve-StoreListingLocales -Payload $listingPayload -StoreListings $draftListings -CustomLocaleMap $LocaleMap
        if ($draftLocales.Refusal) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = $draftLocales.Refusal }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal $draftLocales.Refusal
            Write-Output "$($ProductName): draft $($draftLocales.Reason)."
            return 1
        }
        $listingPayload = $draftLocales.Locales

        # Rule 12: replace non-empty standing copy only behind -ReplaceExisting, listing every change.
        $replaceRefusals = [System.Collections.Generic.List[string]]::new()
        $plannedWrites = [System.Collections.Generic.List[object]]::new()
        foreach ($loc in $listingPayload.Keys) {
            $locObj = Get-StoreObjProp $draftListings $loc
            $baseObj = Get-StoreObjProp $locObj 'BaseListing'
            $fieldsMap = $listingPayload[$loc]
            foreach ($fName in $fieldsMap.Keys) {
                $targetProp = $fName
                if (($fName -ieq 'SearchTerms' -or $fName -ieq 'Keywords') -and $null -eq (Get-StoreObjProp $baseObj $fName)) {
                    if ($null -ne (Get-StoreObjProp $baseObj 'Keywords')) { $targetProp = 'Keywords' }
                    elseif ($null -ne (Get-StoreObjProp $baseObj 'SearchTerms')) { $targetProp = 'SearchTerms' }
                    else { $targetProp = 'Keywords' }
                }
                if (($fName -ieq 'CopyrightTrademarkInformation' -or $fName -ieq 'CopyrightAndTrademarkInfo') -and $null -eq (Get-StoreObjProp $baseObj $fName)) {
                    if ($null -ne (Get-StoreObjProp $baseObj 'CopyrightAndTrademarkInfo')) { $targetProp = 'CopyrightAndTrademarkInfo' }
                }
                $newVal = $fieldsMap[$fName]
                $oldVal = Get-StoreObjProp $baseObj $targetProp
                $isArrayField = ($targetProp -ieq 'Features' -or $targetProp -ieq 'Keywords' -or $targetProp -ieq 'SearchTerms')
                $oldEmpty = if ($isArrayField) { @($oldVal | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count -eq 0 } else { [string]::IsNullOrWhiteSpace([string]$oldVal) }
                $sameValue = if ($isArrayField) {
                    $a = @($oldVal | ForEach-Object { Normalize-StoreLineBreaks ([string]$_) }) -join "`n"
                    $b = @($newVal | ForEach-Object { Normalize-StoreLineBreaks ([string]$_) }) -join "`n"
                    $a -ceq $b
                } else {
                    (Normalize-StoreLineBreaks ([string]$oldVal)) -ceq (Normalize-StoreLineBreaks ([string]$newVal))
                }
                if (-not $oldEmpty -and -not $sameValue) {
                    $oldLen = if ($isArrayField) { (@($oldVal) -join "`n").Length } else { ([string]$oldVal).Length }
                    $newLen = if ($isArrayField) { (@($newVal) -join "`n").Length } else { ([string]$newVal).Length }
                    if (-not $ReplaceExisting) {
                        $replaceRefusals.Add("$loc.$targetProp (existing length $oldLen)")
                        continue
                    }
                    $replacedFields.Add("$loc.$targetProp ($oldLen -> $newLen)")
                }
                if (-not $sameValue) {
                    $plannedWrites.Add(@{ Base = $baseObj; Prop = $targetProp; Value = $newVal; Label = "$loc.$targetProp" })
                }
            }
        }
        if ($replaceRefusals.Count -gt 0) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'replace-not-authorized' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'replace-not-authorized'
            Write-Output "$($ProductName): existing non-empty listing copy would be replaced without -ReplaceExisting: $($replaceRefusals -join ', ') (rule 12)."
            return 1
        }
        if ($plannedWrites.Count -eq 0) {
            Write-Output "$($ProductName): listing copy already matches draft; skipping metadata update."
        } else {
            foreach ($pw in $plannedWrites) {
                Set-StoreObjProp -Object $pw.Base -Name $pw.Prop -Value $pw.Value
                $changedFields.Add($pw.Label)
            }
            Set-SubmissionResult @{ changedFields = @($changedFields); replacedFields = @($replacedFields) }
            if ($replacedFields.Count -gt 0) {
                Write-Output "$($ProductName): replaced listing fields: $($replacedFields -join ', ')"
            }
            Write-Output "$($ProductName): listing path json-metadata; updating: $($changedFields -join ', ')"

            $sentJson = ConvertTo-Json -InputObject $draft -Depth 100 -Compress
            $updRes = Invoke-StoreCli -Arguments @('submission', 'updateMetadata', $StoreId, '-s') -StdinText $sentJson
            if ($updRes.ExitCode -ne 0) {
                Set-SubmissionResult @{ mode = 'refused'; refusal = 'store-refused' }
                Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                    -Mode 'store-refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'submission updateMetadata failed'
                Write-Output "$($ProductName): msstore submission updateMetadata refused the metadata update (exit $($updRes.ExitCode)); nothing was committed."
                foreach ($d in @(Format-StoreDiagnostics $updRes.Text)) { Write-Output $d }
                return 1
            }

            # Exact read-back and whole-object verification (rules 24, 26; CANONR-1412).
            $proofRes = Invoke-StoreCli -Arguments @('submission', 'get', $StoreId)
            if ($proofRes.ExitCode -ne 0) {
                Set-SubmissionResult @{ mode = 'refused'; refusal = 'store-refused' }
                Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                    -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'store-refused'
                Write-Output "$($ProductName): msstore submission get failed on post-update read-back (exit $($proofRes.ExitCode))."
                foreach ($d in @(Format-StoreDiagnostics $proofRes.Text)) { Write-Output $d }
                return 1
            }
            if (-not $proofRes.Exact) {
                $why = if ($proofRes.ExactReason) { $proofRes.ExactReason } else { 'post-update read-back was not proven unwrapped' }
                Set-SubmissionResult @{ mode = 'refused'; refusal = 'read-not-exact' }
                Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                    -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'read-not-exact'
                Write-Output "$($ProductName): post-update draft read-back is not proven exact ($why); nothing was committed."
                return 1
            }
            $parsedProof = ConvertFrom-StoreCliJson -Text $proofRes.Text -What 'post-update draft'
            if (-not $parsedProof.Ok) {
                Set-SubmissionResult @{ mode = 'refused'; refusal = 'readback-mismatch' }
                Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                    -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'readback-mismatch'
                Write-Output "$($ProductName): post-update draft did not parse; nothing was committed."
                return 1
            }
            $proof = $parsedProof.Data
            $proofPkgOk = Test-StoreDraftPackage -Submission $proof -PackageVersion $PackageVersion -PackageFileName $pkgLeafName
            $mismatches = [System.Collections.Generic.List[string]]::new()
            if (-not $proofPkgOk) { $mismatches.Add("package version $PackageVersion missing") }
            Compare-StoreSubmissionObject -Expected $draft -Actual $proof -Diffs $mismatches
            if ($mismatches.Count -gt 0) {
                $shown = if ($mismatches.Count -gt 20) {
                    @($mismatches | Select-Object -First 20) + @("... and $($mismatches.Count - 20) more")
                } else { @($mismatches) }
                Set-SubmissionResult @{ mode = 'refused'; refusal = 'readback-mismatch' }
                Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                    -Mode 'refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'readback-mismatch'
                Write-Output "$($ProductName): draft read-back mismatch ($($shown -join '; ')); nothing was committed."
                return 1
            }
        }
    }

    $consoleUrl = "https://partner.microsoft.com/dashboard/products/$StoreId"
    Set-SubmissionResult @{ consoleUrl = $consoleUrl }

    if (-not $Commit) {
        Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
            -Mode 'prepared' -ListingPathValue $ListingPath -StatusValues @($statusValues)
        Set-SubmissionResult @{ mode = 'prepared' }
        Write-Output "$($ProductName): Store draft prepared (submission $submissionId, version $PackageVersion, listing path $ListingPath)."
        Write-Output "$($ProductName): console address: $consoleUrl"
        return 0
    }

    # Commit path (rule 22 + WINDOWS-STORE 0.7 item E). The evidence names which owner act it was.
    $ownerAct = if ($PreAuthorized) { @{ PreAuthorizedFlag = $true; PreAuthRef = $PreAuthorizationRef } }
        elseif ($hasSessionConfirmation) { @{ OwnerConfirmation = 'session'; OwnerConfirmationRef = $SessionConfirmationRef } }
        else { @{ OwnerConfirmation = 'console' } }
    if (-not $PreAuthorized -and -not $hasSessionConfirmation) {
        $typed = Read-StoreCommitConfirmation -StoreId $StoreId -PackageVersion $PackageVersion
        $expectedConfirm = "$StoreId $PackageVersion"
        if ($typed.Trim() -cne $expectedConfirm) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'commit-not-confirmed' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'prepared' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'commit-not-confirmed'
            Write-Output "$($ProductName): commit not confirmed (expected '$expectedConfirm'); draft $submissionId left uncommitted at $consoleUrl."
            return 1
        }
    }

    $commitRes = Invoke-StoreCli -Arguments @('submission', 'publish', $StoreId)
    if ($commitRes.ExitCode -ne 0) {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'store-refused' }
        Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
            -Mode 'store-refused' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'submission publish failed' @ownerAct
        Write-Output "$($ProductName): msstore submission publish refused commit (exit $($commitRes.ExitCode)); draft $submissionId stands."
        foreach ($d in @(Format-StoreDiagnostics $commitRes.Text)) { Write-Output $d }
        return 1
    }

    if ($Poll) {
        $pollRes = Invoke-StoreCli -Arguments @('submission', 'poll', $StoreId)
        if ($pollRes.ExitCode -ne 0) {
            Set-SubmissionResult @{ mode = 'refused'; refusal = 'poll-failed' }
            Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
                -Mode 'poll-failed' -ListingPathValue $ListingPath -StatusValues @($statusValues) -Refusal 'submission poll failed' @ownerAct
            Write-Output "$($ProductName): msstore submission poll failed (exit $($pollRes.ExitCode)); commit stands at $consoleUrl."
            foreach ($d in @(Format-StoreDiagnostics $pollRes.Text)) { Write-Output $d }
            return 1
        }
    }

    $finalStatus = ''
    $statusDetailsText = ''
    $stGetRes = Invoke-StoreCli -Arguments @('submission', 'get', $StoreId)
    if ($stGetRes.ExitCode -eq 0) {
        $parsedSt = ConvertFrom-StoreCliJson -Text $stGetRes.Text -What 'post-commit status'
        if ($parsedSt.Ok) {
            $finalStatus = [string](Get-StoreObjProp $parsedSt.Data 'Status')
            $rawDetails = Get-StoreObjProp $parsedSt.Data 'StatusDetails'
            if ($null -ne $rawDetails) {
                $detailsStr = if ($rawDetails -is [string]) { $rawDetails } else { ConvertTo-Json -InputObject $rawDetails -Depth 6 -Compress }
                $statusDetailsText = (@(Format-StoreDiagnostics $detailsStr) -join ' ') -replace '^msstore:\s*', ''
            }
        }
    }
    if (-not $finalStatus) {
        $stRes = Invoke-StoreCli -Arguments @('submission', 'status', $StoreId)
        if ($stRes.ExitCode -eq 0 -and $stRes.Text) {
            $lastLine = (@($stRes.Text -split '\r?\n') | Where-Object { $_.Trim() } | Select-Object -Last 1)
            if ($lastLine -match '\b([A-Za-z]*Failed|PendingCommit|CommitStarted|PreProcessing|Certification|Release|Published)\b') {
                $finalStatus = $Matches[1]
            } else {
                $finalStatus = $lastLine.Trim()
            }
        }
    }
    if (-not $finalStatus) { $finalStatus = 'CommitStarted' }
    $statusValues.Add(@{ status = $finalStatus; at = (Get-Date).ToUniversalTime().ToString('o') })
    Set-SubmissionResult @{ status = $finalStatus; statusValues = @($statusValues) }

    if ($finalStatus -cmatch 'Failed$') {
        Set-SubmissionResult @{ mode = 'refused'; refusal = 'submission-failed' }
        Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
            -Mode 'failed' -ListingPathValue $ListingPath -StatusValues @($statusValues) -StatusDetails $statusDetailsText `
            -Refusal $finalStatus @ownerAct
        Write-Output "$($ProductName): submission $submissionId ended in $finalStatus ($statusDetailsText); the channel does not retry (rule 26)."
        return 1
    }

    Write-StoreEvidenceRecord -Path $EvidencePath -StoreId $StoreId -PackageVersion $PackageVersion -SubmissionId $submissionId `
        -Mode 'committed' -ListingPathValue $ListingPath -StatusValues @($statusValues) @ownerAct
    Set-SubmissionResult @{ mode = 'committed' }
    Write-Output "$($ProductName): Store submission $submissionId committed (version $PackageVersion, status $finalStatus, listing path $ListingPath)."
    Write-Output "$($ProductName): console address: $consoleUrl"
    return 0
}

if ($MyInvocation.InvocationName -ne '.') {
    $messages = @(Invoke-StoreSubmission -StoreId $StoreId -ProductName $ProductName -Package $Package `
        -PackageVersion $PackageVersion -IdentityFile $IdentityFile -ListingJson $ListingJson -ListingDir $ListingDir `
        -LocaleMap $LocaleMap -Fields $Fields -FieldsExplicit ($PSBoundParameters.ContainsKey('Fields')) `
        -ReplaceExisting:$ReplaceExisting -ForbiddenTerms $ForbiddenTerms -ListingPath $ListingPath `
        -EvidencePath $EvidencePath -ChannelSubmissionIds $ChannelSubmissionIds -CredentialExpiry $CredentialExpiry `
        -Commit:$Commit -PreAuthorized:$PreAuthorized -PreAuthorizationRef $PreAuthorizationRef `
        -SessionConfirmation $SessionConfirmation -SessionConfirmationRef $SessionConfirmationRef `
        -ResumeChannelDraft:$ResumeChannelDraft -Poll:$Poll -MsstoreCommand $MsstoreCommand)
    $exitCode = [int]$messages[-1]
    if ($Json) {
        $ev = $script:LastSubmissionResult
        $out = [ordered]@{
            mode      = $ev['mode']
            checkedAt = $ev['checkedAt']
        }
        foreach ($k in @('storeId', 'packageVersion', 'submissionId', 'listingPath', 'consoleUrl', 'status', 'refusal', 'manualReason')) {
            if ($ev.ContainsKey($k) -and $ev[$k]) { $out[$k] = $ev[$k] }
        }
        if ($ev.ContainsKey('changedFields') -and $ev['changedFields'] -and @($ev['changedFields']).Count -gt 0) {
            $out['changedFields'] = @($ev['changedFields'])
        }
        if ($ev.ContainsKey('replacedFields') -and $ev['replacedFields'] -and @($ev['replacedFields']).Count -gt 0) {
            $out['replacedFields'] = @($ev['replacedFields'])
        }
        ConvertTo-Json -InputObject $out -Depth 6 -Compress | Write-Output
    } else {
        $messages | Select-Object -SkipLast 1 | Write-Output
    }
    exit $exitCode
}
