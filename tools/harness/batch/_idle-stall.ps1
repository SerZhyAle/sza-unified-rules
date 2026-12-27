# Live stdout/stderr capture and agy.exe idle background-task stall detector (CANONR-0456, TASK-FLOW 0.67).
#
# Dot-sourced by run-spec-queue.ps1 and tests, never invoked directly.
# Compatible with PowerShell 7+ and safe under Set-StrictMode -Version Latest.

. (Join-Path $PSScriptRoot '..\lib\function-check.ps1')
if (-not (Test-SzaFunction Set-SzaFileDoText)) {
    . (Join-Path $PSScriptRoot '..\lib\filedo-cli.ps1')
}

$script:AgyIdleStallPattern = '(?i)root agent idle;\s*waiting for \d+ background task[^\r\n]*'
$script:AgyIdleStallDefaultGraceMinutes = 8.0
$script:AgyIdleStallOverlapChars = 256
# Transcript writes this close after the idle stderr line belong to the same turn (TASK-FLOW 0.90 section 65 A).
$script:AgyIdleStallSettleSeconds = 5.0

function Initialize-LiveStreamCaptureType {
    if ('SzaLiveStreamCapture' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;

public sealed class SzaLiveStreamCapture
{
    private readonly object _gate = new object();
    private readonly StringBuilder _buf = new StringBuilder();
    private StreamWriter _liveWriter;
    private DateTime _lastWriteUtc = DateTime.MinValue;
    private long _chars;
    public Task Completion { get; private set; }

    public static SzaLiveStreamCapture Start(StreamReader reader)
    {
        return Start(reader, null);
    }

    public static SzaLiveStreamCapture Start(StreamReader reader, string livePath)
    {
        var cap = new SzaLiveStreamCapture();
        if (!string.IsNullOrWhiteSpace(livePath))
        {
            try
            {
                var dir = Path.GetDirectoryName(livePath);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
                var fs = new FileStream(livePath, FileMode.Create, FileAccess.Write, FileShare.ReadWrite);
                cap._liveWriter = new StreamWriter(fs, new UTF8Encoding(false)) { AutoFlush = true };
            }
            catch (IOException) { cap._liveWriter = null; }
            catch (UnauthorizedAccessException) { cap._liveWriter = null; }
        }
        cap.Completion = Task.Run(() => cap.Pump(reader));
        return cap;
    }

    private void Pump(StreamReader reader)
    {
        try
        {
            char[] chunk = new char[4096];
            int n;
            while ((n = reader.Read(chunk, 0, chunk.Length)) > 0)
            {
                lock (_gate)
                {
                    _buf.Append(chunk, 0, n);
                    _chars += n;
                    _lastWriteUtc = DateTime.UtcNow;
                }
                if (_liveWriter != null)
                {
                    try { _liveWriter.Write(chunk, 0, n); }
                    catch (IOException)
                    {
                        try { _liveWriter.Dispose(); } catch { }
                        _liveWriter = null;
                    }
                    catch (ObjectDisposedException) { _liveWriter = null; }
                }
            }
        }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
        finally
        {
            if (_liveWriter != null)
            {
                try { _liveWriter.Dispose(); } catch { }
                _liveWriter = null;
            }
        }
    }

    public long GetChars()
    {
        lock (_gate) { return _chars; }
    }

    public DateTime GetLastWriteUtc()
    {
        lock (_gate) { return _lastWriteUtc; }
    }

    public string GetText()
    {
        lock (_gate) { return _buf.ToString(); }
    }

    public string GetSlice(int startIndex)
    {
        lock (_gate)
        {
            if (startIndex < 0) startIndex = 0;
            if (startIndex >= _buf.Length) return string.Empty;
            return _buf.ToString(startIndex, _buf.Length - startIndex);
        }
    }
}
'@
}

function Start-LiveStreamCapture {
    <#
        Continuously drain a redirected Process StreamReader into memory on a background ThreadPool task
        so pipes never block the child while allowing live inspection of char count, timestamps, and slices.
        When -LivePath is supplied, every chunk is also flushed to that file as it arrives (fail-soft).
    #>
    param(
        [Parameter(Mandatory)][System.IO.StreamReader] $Reader,
        [string] $LivePath = ''
    )
    Initialize-LiveStreamCaptureType
    if (-not [string]::IsNullOrWhiteSpace($LivePath)) {
        return [SzaLiveStreamCapture]::Start($Reader, $LivePath)
    }
    return [SzaLiveStreamCapture]::Start($Reader)
}

function Find-AgySessionTranscript {
    <#
        Locate the active Antigravity CLI (agy.exe) transcript_full.jsonl for a running pass.
        Matches USER_INPUT created at or after Since (-15 s slack) by SessionId first, then TicketId + RepoRoot.
        Respects SZA_AGY_BRAIN_ROOT when -BrainRoot is omitted so tests stay isolated from the user's brain folder.
    #>
    param(
        [string] $TicketId = '',
        [string] $RepoRoot = '',
        [Parameter(Mandatory)][datetime] $Since,
        [string] $SessionId = '',
        [string] $BrainRoot = ''
    )
    if ([string]::IsNullOrWhiteSpace($BrainRoot)) {
        if (-not [string]::IsNullOrWhiteSpace($env:SZA_AGY_BRAIN_ROOT)) {
            $BrainRoot = $env:SZA_AGY_BRAIN_ROOT
        } else {
            $BrainRoot = Join-Path $HOME '.gemini/antigravity-cli/brain'
        }
    }
    if (-not (Test-SzaFileDoPath -Path $BrainRoot -PathType Container -DotNet)) { return $null }

    $hasSession = -not [string]::IsNullOrWhiteSpace($SessionId)
    $hasFallbackKey = (-not [string]::IsNullOrWhiteSpace($TicketId) -and -not [string]::IsNullOrWhiteSpace($RepoRoot))
    if (-not $hasSession -and -not $hasFallbackKey) { return $null }

    $from = $Since.ToUniversalTime().AddSeconds(-15)
    $sessionPattern = if ($hasSession) { '(?<![\w-])' + [regex]::Escape($SessionId) + '(?![\w-])' } else { '' }
    $idPattern = if (-not [string]::IsNullOrWhiteSpace($TicketId)) { '(?<![\w-])' + [regex]::Escape($TicketId) + '(?![\w-])' } else { '' }
    $rootPattern = if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) { [regex]::Escape(([System.IO.Path]::GetFullPath($RepoRoot)).Replace('\', '/').TrimEnd('/')) + '(?![\w-])' } else { '' }
    $otherIdentityPattern = '(?:reserved under id|session id for [^\s]+ is) ([0-9a-fA-F-]{36})(?![\w-])'

    $bySession = [System.Collections.Generic.List[object]]::new()
    $byFallback = [System.Collections.Generic.List[object]]::new()

    foreach ($dir in (Get-SzaFileDoChildDirectories -Path $BrainRoot -IncludeHidden)) {
        $file = Join-Path $dir '.system_generated/logs/transcript_full.jsonl'
        # native-guard: per-session brain directory scan loop (hundreds of dirs; ~20 ms/call vs <0.01 ms native)
        if (-not [System.IO.File]::Exists($file)) { continue }
        $fi = [System.IO.FileInfo]::new($file)
        if ($fi.LastWriteTimeUtc -lt $from) { continue }
        try {
            $firstLines = @(Get-SzaFileDoTextLines -Path $file -Head 1)
            $firstLine = if ($firstLines.Count -gt 0) { [string]$firstLines[0] } else { $null }
            if ([string]::IsNullOrWhiteSpace($firstLine)) { continue }
            $first = ConvertFrom-Json -InputObject $firstLine -DateKind String -ErrorAction Stop
            $typeProp = $first.PSObject.Properties['type']
            if ($null -eq $typeProp -or [string]$typeProp.Value -cne 'USER_INPUT') { continue }
            $createdProp = $first.PSObject.Properties['created_at']
            if ($null -eq $createdProp -or $null -eq $createdProp.Value) { continue }
            $createdVal = $createdProp.Value
            $createdUtc = if ($createdVal -is [datetime]) {
                $createdVal.ToUniversalTime()
            } else {
                ([DateTimeOffset]::Parse([string]$createdVal, [Globalization.CultureInfo]::InvariantCulture)).UtcDateTime
            }
            if ($createdUtc -lt $from) { continue }
            $contentProp = $first.PSObject.Properties['content']
            $asked = if ($null -ne $contentProp -and $null -ne $contentProp.Value) { ([string]$contentProp.Value).Replace('\', '/') } else { '' }

            $matchedSession = ($hasSession -and $asked -match $sessionPattern)
            $matchedFallback = $false
            if (-not $matchedSession -and $hasFallbackKey -and $asked -match $idPattern -and $asked -match $rootPattern) {
                if (-not $hasSession) {
                    $matchedFallback = $true
                } else {
                    $idHit = [regex]::Match($asked, $otherIdentityPattern)
                    if (-not $idHit.Success -or $idHit.Groups[1].Value -ieq $SessionId) {
                        $matchedFallback = $true
                    }
                }
            }
            if ($matchedSession) { $bySession.Add($fi) }
            elseif ($matchedFallback) { $byFallback.Add($fi) }
        } catch {
            continue
        }
    }

    $found = @(if ($hasSession -and $bySession.Count -gt 0) { $bySession } else { $byFallback })
    if ($found.Count -eq 0) { return $null }
    return (@($found | Sort-Object LastWriteTimeUtc -Descending)[0]).FullName
}

function Get-FileGrowthStamp {
    param([string] $Path = '')
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return [pscustomobject]@{ Exists = $false; Length = [long]-1; LastWriteUtc = $null }
    }
    try {
        # native-guard: live runner wait-loop transcript poll (run-spec-queue.ps1:2446; ~20 ms/call vs <0.01 ms native)
        if (-not [System.IO.File]::Exists($Path)) {
            return [pscustomobject]@{ Exists = $false; Length = [long]-1; LastWriteUtc = $null }
        }
        $fi = [System.IO.FileInfo]::new($Path)
        return [pscustomobject]@{ Exists = $true; Length = [long]$fi.Length; LastWriteUtc = $fi.LastWriteTimeUtc }
    } catch {
        return [pscustomobject]@{ Exists = $false; Length = [long]-1; LastWriteUtc = $null }
    }
}

function Get-AgyTaskLogStamp {
    <#
        Total length and latest write time of the background-task logs beside a session transcript
        (brain/<conversation>/.system_generated/tasks/task-*.log). Length is -1 when there is nothing to read.
    #>
    param([string] $TranscriptPath = '')
    $none = [pscustomobject]@{ Length = [long]-1; LastWriteUtc = $null }
    if ([string]::IsNullOrWhiteSpace($TranscriptPath)) { return $none }
    try {
        $dir = Join-Path (Split-Path -Parent (Split-Path -Parent $TranscriptPath)) 'tasks'
        # native-guard: live runner wait-loop poll (~20 ms/call via filedo vs <0.1 ms native)
        if (-not [System.IO.Directory]::Exists($dir)) { return $none }
        $length = [long]0
        $last = $null
        foreach ($path in [System.IO.Directory]::EnumerateFiles($dir, 'task-*.log')) {
            $fi = [System.IO.FileInfo]::new($path)
            $length += $fi.Length
            if ($null -eq $last -or $fi.LastWriteTimeUtc -gt $last) { $last = $fi.LastWriteTimeUtc }
        }
        if ($null -eq $last) { return $none }
        return [pscustomobject]@{ Length = $length; LastWriteUtc = $last }
    } catch {
        return $none
    }
}

function Save-IdleStallPassLog {
    <#
        Keep a copy of the pass log that the next pass of the same ticket does not overwrite (<run dir>/kept/).
        Only idle-stall and ceiling-hit are kept; returns the copy's path, else $null. Fail-soft.
    #>
    param([string] $LogFile, [string] $Outcome, [string] $Body)
    if ($Outcome -cne 'idle-stall' -and $Outcome -cne 'ceiling-hit') { return $null }
    if ([string]::IsNullOrWhiteSpace($LogFile)) { return $null }
    try {
        $dir = Join-Path (Split-Path -Parent $LogFile) 'kept'
        $null = [System.IO.Directory]::CreateDirectory($dir)
        $name = '{0}.{1}.{2}.log' -f [System.IO.Path]::GetFileNameWithoutExtension($LogFile), $Outcome, (Get-Date -Format 'yyyyMMdd-HHmmss')
        $path = Join-Path $dir $name
        Set-SzaFileDoText -Path $path -Content $Body -Replace -Bom
        return $path
    } catch {
        Write-Host ("  run-spec-queue: could not keep the pass log - {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        return $null
    }
}

function New-IdleStallMonitor {
    <#
        Initial mutable state for tracking an agy.exe idle background-task stall on one child process.
    #>
    return [ordered]@{
        markerActive           = $false
        matchedLine            = ''
        markerDetectedAtUtc    = $null
        quietSinceUtc          = $null
        lastStdoutChars        = [long]0
        lastStderrChars        = [long]0
        stderrOverlap          = ''
        transcriptSeen         = $false
        lastTranscriptLength   = [long]-1
        lastTranscriptWriteUtc = $null
        taskLogSeen            = $false
        lastTaskLogLength      = [long]-1
        lastTaskLogWriteUtc    = $null
    }
}

function Update-IdleStallMonitor {
    <#
        Advance the idle background-task stall monitor with the latest stream and transcript readings.
        Pure state transition (no filesystem or process I/O); clock is injected via -NowUtc for deterministic tests.
    #>
    param(
        [Parameter(Mandatory)] $State,
        [datetime] $NowUtc = [datetime]::UtcNow,
        [long] $StdoutChars = 0,
        $StdoutLastWriteUtc = $null,
        [long] $StderrChars = 0,
        [string] $StderrNewText = '',
        $StderrLastWriteUtc = $null,
        [long] $TranscriptLength = -1,
        $TranscriptLastWriteUtc = $null,
        [long] $TaskLogLength = -1,
        $TaskLogLastWriteUtc = $null,
        [double] $GraceMinutes = $script:AgyIdleStallDefaultGraceMinutes,
        [double] $SettleSeconds = $script:AgyIdleStallSettleSeconds
    )

    $stdoutGrew = ($StdoutChars -gt [long]$State.lastStdoutChars)
    if ($StdoutChars -gt [long]$State.lastStdoutChars) {
        $State.lastStdoutChars = $StdoutChars
    }

    $transcriptGrew = $false
    if ($TranscriptLength -ge 0) {
        if (-not $State.transcriptSeen) {
            $State.transcriptSeen = $true
            $State.lastTranscriptLength = $TranscriptLength
            $State.lastTranscriptWriteUtc = $TranscriptLastWriteUtc
            if ($State.markerActive -and $null -ne $State.markerDetectedAtUtc -and $null -ne $TranscriptLastWriteUtc) {
                if (([datetime]$TranscriptLastWriteUtc) -gt ([datetime]$State.markerDetectedAtUtc).AddSeconds($SettleSeconds)) {
                    $transcriptGrew = $true
                }
            }
        } else {
            $lenUp = ($TranscriptLength -gt [long]$State.lastTranscriptLength)
            $mtimeUp = ($null -ne $TranscriptLastWriteUtc -and $null -ne $State.lastTranscriptWriteUtc -and ([datetime]$TranscriptLastWriteUtc) -gt ([datetime]$State.lastTranscriptWriteUtc))
            if ($lenUp -or $mtimeUp) {
                $transcriptGrew = $true
                $State.lastTranscriptLength = $TranscriptLength
                $State.lastTranscriptWriteUtc = $TranscriptLastWriteUtc
            }
        }
    }

    # A growing background-task log is activity: it restarts the quiet clock but the pass is still waiting.
    $taskLogGrew = $false
    if ($TaskLogLength -ge 0) {
        if ($State.taskLogSeen) {
            $taskLogGrew = ($TaskLogLength -gt [long]$State.lastTaskLogLength) -or ($null -ne $TaskLogLastWriteUtc -and $null -ne $State.lastTaskLogWriteUtc -and ([datetime]$TaskLogLastWriteUtc) -gt ([datetime]$State.lastTaskLogWriteUtc))
        }
        $State.taskLogSeen = $true
        $State.lastTaskLogLength = $TaskLogLength
        $State.lastTaskLogWriteUtc = $TaskLogLastWriteUtc
    }

    $stderrGrew = ($StderrChars -gt [long]$State.lastStderrChars) -or (-not [string]::IsNullOrEmpty($StderrNewText))
    $newMarkerHit = $false
    $newMatchedLine = ''
    $nonMarkerStderr = $false

    if ($stderrGrew) {
        $priorOverlap = [string]$State.stderrOverlap
        $priorOverlapLen = $priorOverlap.Length
        $combined = $priorOverlap + [string]$StderrNewText
        if ($combined.Length -gt $script:AgyIdleStallOverlapChars) {
            $State.stderrOverlap = $combined.Substring($combined.Length - $script:AgyIdleStallOverlapChars)
        } else {
            $State.stderrOverlap = $combined
        }
        if ($StderrChars -gt [long]$State.lastStderrChars) {
            $State.lastStderrChars = $StderrChars
        } elseif (-not [string]::IsNullOrEmpty($StderrNewText)) {
            $State.lastStderrChars = [long]$State.lastStderrChars + [long]$StderrNewText.Length
        }

        $matches = [regex]::Matches($combined, $script:AgyIdleStallPattern)
        $maskedChars = $combined.ToCharArray()
        foreach ($m in $matches) {
            if (($m.Index + $m.Length) -gt $priorOverlapLen) {
                $newMarkerHit = $true
                $newMatchedLine = $m.Value.Trim()
            }
            for ($k = $m.Index; $k -lt ($m.Index + $m.Length); $k++) {
                $maskedChars[$k] = [char]' '
            }
        }
        $maskedTail = ([string]::new($maskedChars)).Substring($priorOverlapLen)
        if ($maskedTail.Trim().Length -gt 0) {
            $nonMarkerStderr = $true
        }
    }

    $hasValidStdoutTime = ($null -ne $StdoutLastWriteUtc -and ([datetime]$StdoutLastWriteUtc) -gt [datetime]::MinValue)
    $hasValidStderrTime = ($null -ne $StderrLastWriteUtc -and ([datetime]$StderrLastWriteUtc) -gt [datetime]::MinValue)
    $hasValidTranscriptTime = ($null -ne $TranscriptLastWriteUtc -and ([datetime]$TranscriptLastWriteUtc) -gt [datetime]::MinValue)

    $stdoutAfterStderr = $stdoutGrew -and $hasValidStdoutTime -and (-not $hasValidStderrTime -or ([datetime]$StdoutLastWriteUtc) -gt ([datetime]$StderrLastWriteUtc))
    $transcriptAfterStderr = $transcriptGrew -and $hasValidTranscriptTime -and (-not $hasValidStderrTime -or ([datetime]$TranscriptLastWriteUtc) -gt ([datetime]$StderrLastWriteUtc).AddSeconds($SettleSeconds))
    # A marker already armed is not dropped by the late transcript write of its own turn.
    if ($transcriptGrew -and -not $newMarkerHit -and $State.markerActive -and $hasValidTranscriptTime -and $null -ne $State.markerDetectedAtUtc) {
        if (([datetime]$TranscriptLastWriteUtc) -le ([datetime]$State.markerDetectedAtUtc).AddSeconds($SettleSeconds)) {
            $transcriptGrew = $false
        }
    }

    if ($stdoutGrew -or $transcriptGrew) {
        if (-not $newMarkerHit -or $stdoutAfterStderr -or $transcriptAfterStderr) {
            $State.markerActive = $false
            $State.matchedLine = ''
            $State.markerDetectedAtUtc = $null
            $State.quietSinceUtc = $null
        }
    }

    if ($newMarkerHit -and -not $stdoutAfterStderr -and -not $transcriptAfterStderr) {
        if (-not $State.markerActive -or $stdoutGrew -or $transcriptGrew) {
            $State.markerActive = $true
            $State.matchedLine = $newMatchedLine
            # The line's own write time anchors the settle window; a poll can see it up to a minute later.
            $State.markerDetectedAtUtc = if ($hasValidStderrTime -and ([datetime]$StderrLastWriteUtc) -lt $NowUtc) { [datetime]$StderrLastWriteUtc } else { $NowUtc }
            $State.quietSinceUtc = $NowUtc
        } else {
            $State.matchedLine = $newMatchedLine
            if ($nonMarkerStderr) {
                $State.quietSinceUtc = $NowUtc
            }
        }
    } elseif ($State.markerActive -and $nonMarkerStderr) {
        $State.quietSinceUtc = $NowUtc
    }

    if ($State.markerActive -and $taskLogGrew) {
        $State.quietSinceUtc = $NowUtc
    }

    $quietMinutes = 0.0
    $stalled = $false
    if ($State.markerActive -and $null -ne $State.quietSinceUtc -and $GraceMinutes -gt 0) {
        $quietMinutes = ($NowUtc - ([datetime]$State.quietSinceUtc)).TotalMinutes
        if ($quietMinutes -ge $GraceMinutes) {
            $stalled = $true
        }
    }

    return [pscustomobject]@{
        Stalled      = $stalled
        MarkerActive = [bool]$State.markerActive
        QuietMinutes = [Math]::Round([Math]::Max(0.0, $quietMinutes), 2)
        MatchedLine  = [string]$State.matchedLine
    }
}
