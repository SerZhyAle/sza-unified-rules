#requires -Version 7.0
<#
.SYNOPSIS
    Standalone checks for PQShell.Modern Code Changes DTOs, bounded read-only git working-tree
    scanner, stamp/debounce-gated coordinator, and CodeDiffModel extensions (CANONR-1044).
.DESCRIPTION
    Compiles pure-.NET PQShell.Modern CodeChanges sources together with PortfolioModels,
    IPortfolioDataService, IRichSurfaceHost, and CodeDiffModel via Add-Type (no WPF,
    no dotnet build, zero network calls) and tests against a single reused throwaway git repo.
    Cases:
      1  sources inventory, pure-.NET Add-Type compile, and static guards (zero WPF/UiKit,
         zero hex/W3 colour, invariant 11 zero network ports, zero mutating git commands,
         zero product literals, house text style, read-only ICodeChangesFeed reflection check)
      2  Porcelain v1 parsing (M/A/D/R/??, staged/unstaged flags, quoted paths, generated-file
         detection, non-color badges)
      3  Throwaway git repo states: Clean, NotGit, Unreadable, Dirty (modified/deleted/renamed/
         untracked/binary/oversized)
      4  GetFileDiffAsync: tracked diff, whitespace-ignore (-w vs default), untracked text
         synthesis, binary NUL-byte guard, 512 KB / 4,000-line caps, ApplyDiffCaps, path traversal
         refusal
      5  CodeDiffModel extensions: DiffLayoutPreference (Auto/SideBySide/Unified),
         AutoSideBySideMinWidth (860), ResolveEffectiveViewMode/ApplyAvailableWidth,
         IgnoreWhitespace, WordWrap, and bounded 5,000-line BuildFromTexts guard
      6  CodeChangesCoordinator scan cadence (active/selected live only, debounce/stamp skip,
         ScanAllOnDemandAsync bounded concurrency with isolated unreadable repo),
         PassChangeContext binding, GetFilteredFiles, and ClearPassContext
      7  SafetyNetHealthService parity with safety-net.ps1 (config, extraRepos, noBackup,
         safety-net-seen.json, filename parser, Fresh/Amber/Red, unfinished partials,
         unreadable isolation, malformed JSON)
      8  TakeSnapshotNowAsync real snapshot-repos.ps1 delegation (working tree/index/HEAD/branch
         unchanged, immediate health refresh) and single-flight coalescing
      9  SnapshotRestoreService list, compare, safe copy restore (default & explicit destination,
         original file untouched, overwrite/ref/traversal refusals)
      10 GuardedCommitService safety checks (opt-in, empty message/paths, traversal, detached HEAD,
         scoped commit excluding unrelated modified and pre-staged files)
      11 CodeChangesThemeAdapter Sza.UiKit 0.19.1 token compliance (light/dark/contrast in
         uikit-tokens.json, zero hex) and non-color badges / accessible labels (CANONR-1047)
      12 Static UI/token guards (W2/W3/W8, zero hex, house style .. / plain hyphen) across UI
         files plus additive CodeDiffViewerHost.cs public API & responsive wiring (CANONR-1047)
      13 Live behavioral tests of CodeDiffWrapHelper, ProjectChangesTreeController (clean,
         unreadable isolation, live badge, pass banner/clear, filters, scan all), and
         CodeChangesDiffTabController (file header +N/-M, -w reload, binary/truncation guards,
         opt-in commit hook) (CANONR-1047)
      14 SafetyNetBoardController summary counts, non-color freshness badges, exact ages,
         extraRepos/unreadable/overdue warnings, severity filter, and TakeSnapshotNow live
         progress + immediate badge refresh (CANONR-1049)
      15 SnapshotTimelineController snapshot list, file filter, compare-with-current diff,
         compare-first Restore Copy.. workflow, cancellation, non-destructive copy, and
         overwrite refusal (CANONR-1049)
      16 GuardedCommitDialogController local-only notice, selectable file checklist,
         submit enablement validation, scoped opt-in commit, inline feedback, and
         reflection safety guard (CANONR-1049)
      17 CodeChangesInspectorController two-tab switching, FocusProject/FocusPass/
         FocusSafetyNet, pass-context pill, commit dialog wiring, post-commit refresh,
         and static WPF wiring checks for all four CANONR-1049 UI files (CANONR-1049)
      18 CodeChangesPanelModule, ICodeChangesNavigator, CodeChangesStateMapper, and
         shell/registry/Observatory/Projects/RecentPasses/glyph/help wiring (CANONR-1051)
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$modernRoot = Join-Path $root 'tools\harness\portfolio\gui\modern'
$codeChangesDir = Join-Path $modernRoot 'CodeChanges'
$script:failed = 0
$script:cases = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

function Assert-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    $script:cases++
    if ($Ok) {
        Write-Host "PASS $Name"
    }
    else {
        $suffix = if ($Detail) { " ($Detail)" } else { '' }
        Write-Host "FAIL $Name$suffix"
        $script:failed++
    }
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not [IO.Directory]::Exists($dir)) {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Invoke-Git([string]$RepoPath, [string[]]$GitArgs) {
    $out = & git -C $RepoPath -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false @GitArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git $($GitArgs -join ' ') failed (exit $LASTEXITCODE): $($out -join ' ')"
    }
    return $out
}

function Remove-CsComments([string]$Source) {
    $noBlock = [regex]::Replace($Source, '(?s)/\*.*?\*/', { param($m) $m.Value -replace '[^\r\n]', ' ' })
    return [regex]::Replace($noBlock, '(?m)//[^\r\n]*$', '')
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-code-changes-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)

try {
    # ---- 1: Sources inventory, pure-.NET compile, and static guards ----
    $ccFiles = @([IO.Directory]::GetFiles($codeChangesDir, '*.cs') | Sort-Object)
    $expectedNames = 'CodeChangesCoordinator.cs,CodeChangesDiffTabControl.cs,CodeChangesInspectorView.cs,CodeChangesModels.cs,CodeChangesPanelModule.cs,CodeChangesThemeAdapter.cs,GitWorkingTreeScanner.cs,GuardedCommitDialog.cs,GuardedCommitService.cs,ProjectChangesTreeControl.cs,SafetyNetBoardControl.cs,SafetyNetHealthService.cs,SafetyNetModels.cs,SnapshotRestoreService.cs,SnapshotTimelinePane.cs'
    $actualNames = ($ccFiles | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object) -join ','
    Assert-Check '1.1 CodeChanges sources inventory' ($actualNames -ceq $expectedNames) "expected=$expectedNames actual=$actualNames"

    $sourcePaths = @(
        (Join-Path $modernRoot 'Data\PortfolioModels.cs'),
        (Join-Path $modernRoot 'Data\IPortfolioDataService.cs'),
        (Join-Path $modernRoot 'Surfaces\IRichSurfaceHost.cs'),
        (Join-Path $modernRoot 'Surfaces\CodeDiffModel.cs')
    ) + $ccFiles

    $compileDir = Join-Path $scratch 'cs'
    $null = [IO.Directory]::CreateDirectory($compileDir)
    $staged = New-Object 'System.Collections.Generic.List[string]'
    foreach ($sp in $sourcePaths) {
        $dest = Join-Path $compileDir ([IO.Path]::GetFileName($sp))
        [IO.File]::WriteAllText($dest, "#define PQSHELL_CODECHANGES_CORE_ONLY`n#nullable enable`n" + [IO.File]::ReadAllText($sp), [Text.UTF8Encoding]::new($false))
        $staged.Add($dest)
    }

    $testHelperCs = Join-Path $compileDir 'TestHelpers.cs'
    Write-Utf8 $testHelperCs @'
#nullable enable
using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

public sealed class SingleFlightRunnerProbe
{
    private int _calls;
    public int Calls => Volatile.Read(ref _calls);
    public async Task<(int ExitCode, string StdOut, string StdErr)> RunAsync(string script, IReadOnlyList<string> args, CancellationToken ct)
    {
        Interlocked.Increment(ref _calls);
        await Task.Delay(30, ct).ConfigureAwait(false);
        return (0, "main unchanged 0.03s ", string.Empty);
    }
}

public sealed class FixedClockProbe
{
    private readonly DateTimeOffset _now;
    public FixedClockProbe(DateTimeOffset now) { _now = now; }
    public DateTimeOffset Now() => _now;
}

public sealed class SnapshotProgressProbe
{
    private int _sawInFlight;
    private readonly Func<string, bool> _isTaking;
    private readonly string _repoKey;
    public bool SawInFlight => Volatile.Read(ref _sawInFlight) != 0;
    public SnapshotProgressProbe(Func<string, bool> isTaking, string repoKey)
    {
        _isTaking = isTaking;
        _repoKey = repoKey;
    }
    public void OnStateChanged(object? sender, EventArgs e)
    {
        if (_isTaking(_repoKey))
        {
            Volatile.Write(ref _sawInFlight, 1);
        }
    }
}

public sealed class FixedRestorePromptProbe
{
    private readonly string? _path;
    public FixedRestorePromptProbe(string? path) { _path = path; }
    public Task<string?> PromptAsync(object comparison, string suggested)
    {
        return Task.FromResult(_path);
    }
}

public sealed class CommitDialogRequestProbe
{
    private int _matched;
    private readonly string _expectedKey;
    public bool Matched => Volatile.Read(ref _matched) != 0;
    public CommitDialogRequestProbe(string expectedKey) { _expectedKey = expectedKey; }
    public void OnRequested(object? sender, PQShell.Modern.CodeChanges.RepoChangeSummary summary)
    {
        if (summary != null && string.Equals(summary.RepoKey, _expectedKey, StringComparison.OrdinalIgnoreCase))
        {
            Volatile.Write(ref _matched, 1);
        }
    }
}
'@
    $staged.Add($testHelperCs)

    $savedFileDoDisable = $env:PQSHELL_FILEDO_DISABLE
    $env:PQSHELL_FILEDO_DISABLE = '1'
    . (Join-Path $PSScriptRoot '_pqshell-fileengine-ref.ps1')
    $feSupport = Get-PqFileEngineTestSupport -RepoRoot $root -ScratchDir $scratch
    $staged.Add($feSupport.BridgeSourcePath)

    $refDlls = @([IO.Directory]::GetFiles((Join-Path $PSHOME 'ref'), '*.dll')) + @($feSupport.AssemblyPath)
    $asmName = 'pqcodechanges-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.dll'
    $asmPath = Join-Path $compileDir $asmName
    Add-Type -Path $staged.ToArray() -ReferencedAssemblies $refDlls -IgnoreWarnings -OutputAssembly $asmPath -ErrorAction Stop
    $null = [System.Reflection.Assembly]::LoadFrom($asmPath)
    Assert-Check '1.2 pure-.NET Add-Type compile' ($null -ne ('PQShell.Modern.CodeChanges.GitWorkingTreeScanner' -as [type]))

    # Static guards with provable-failable negative self-checks
    $rxWpf = [regex]::new('using\s+(?:System\.Windows|Sza\.UiKit)\b')
    $rxColor = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|Color\.From(?:Argb|Rgb|ScRgb)|SolidColorBrush)\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxNetwork = [regex]::new('\b(?:HttpListener|TcpListener|UdpClient|Socket|WebSocket|HttpClient)\b')
    $rxMutatingGit = [regex]::new('"(?:commit|push|reset|checkout|restore|clean|rebase|merge|cherry-pick|stash|tag)"')
    $rxForbiddenCommitOps = [regex]::new('"(?:push|reset|checkout|restore|clean|rebase|merge|cherry-pick|stash|tag|--force|--no-verify|--amend)"')
    $rxProduct = [regex]::new('(?i)\b(?:FastMediaSorter|serzhyale|FMS_)\b')
    $rxTripleDot = [regex]::new('\.\.\.')

    Assert-Check '1.3 guard negative self-checks' (
        $rxWpf.IsMatch('using System.Windows;') -and
        $rxColor.IsMatch('var c = "#AABBCC";') -and
        $rxNetwork.IsMatch('new TcpListener(0)') -and
        $rxMutatingGit.IsMatch('args.Add("reset");') -and
        $rxForbiddenCommitOps.IsMatch('args.Add("--no-verify");') -and
        $rxForbiddenCommitOps.IsMatch('args.Add("push");') -and
        $rxProduct.IsMatch('FastMediaSorter') -and
        $rxTripleDot.IsMatch('Loading...')
    )

    $splitUiFiles = @('ProjectChangesTreeControl.cs', 'CodeChangesDiffTabControl.cs', 'SafetyNetBoardControl.cs', 'SnapshotTimelinePane.cs', 'GuardedCommitDialog.cs', 'CodeChangesInspectorView.cs', 'CodeChangesPanelModule.cs')
    $guardErrors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in $ccFiles) {
        $name = [IO.Path]::GetFileName($f)
        $code = Remove-CsComments ([IO.File]::ReadAllText($f))
        if (($splitUiFiles -notcontains $name) -and $rxWpf.IsMatch($code)) { $guardErrors.Add("$name`: WPF/UiKit import") }
        if ($rxColor.IsMatch($code)) { $guardErrors.Add("$name`: color/hex literal") }
        if ($rxNetwork.IsMatch($code)) { $guardErrors.Add("$name`: network API (invariant 11)") }
        if ($name -eq 'GuardedCommitService.cs') {
            if ($rxForbiddenCommitOps.IsMatch($code)) { $guardErrors.Add("$name`: forbidden git/flag literal") }
        }
        else {
            if ($rxMutatingGit.IsMatch($code)) { $guardErrors.Add("$name`: mutating git command") }
        }
        if ($rxProduct.IsMatch($code)) { $guardErrors.Add("$name`: product literal") }
        if ($rxTripleDot.IsMatch($code)) { $guardErrors.Add("$name`: triple-dot ellipsis") }
    }
    Assert-Check '1.4 static purity & safety guards' ($guardErrors.Count -eq 0) ($guardErrors -join '; ')

    $feedType = [PQShell.Modern.CodeChanges.ICodeChangesFeed]
    $feedMethods = @($feedType.GetMethods() | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $mutatingFeed = @($feedMethods | Where-Object { $_ -match '^(Set|Save|Write|Delete|Reset|Restore|Commit|Push|Scan|Refresh|Clear)' })
    Assert-Check '1.5 ICodeChangesFeed is strictly read-only' ($mutatingFeed.Count -eq 0 -and ($feedMethods -contains 'LoadFileDiffAsync') -and ($feedMethods -contains 'GetFilteredFiles')) ("mutating=$($mutatingFeed -join ',')")

    $commitType = [PQShell.Modern.CodeChanges.GuardedCommitService]
    $badCommitMembers = @($commitType.GetMembers() | Where-Object { $_.Name -match '(?i)(Push|Force|NoVerify|Amend)' } | ForEach-Object { $_.Name })
    Assert-Check '1.6 GuardedCommitService exposes no push/force/no-verify/amend' ($badCommitMembers.Count -eq 0) ("members=$($badCommitMembers -join ',')")

    # ---- 2: Porcelain v1 parsing ----
    $scannerType = [PQShell.Modern.CodeChanges.GitWorkingTreeScanner]
    $porcelain = @(
        ' M src/app.cs',
        'M  src/staged.ps1',
        'MM src/both.py',
        'A  src/new_file.ts',
        ' D src/removed.json',
        'R  src/old_name.cs -> src/new_name.cs',
        '?? "src/with space.md"',
        '?? web/bundle.min.js',
        '!! ignored.tmp'
    ) -join "`n"

    $parsed = $scannerType::ParsePorcelainStatus($porcelain, $null, $null)
    Assert-Check '2.1 porcelain entry count (ignores !!)' ($parsed.Count -eq 8) "count=$($parsed.Count)"
    $byPath = @{}
    foreach ($e in $parsed) { $byPath[$e.RelativePath] = $e }

    Assert-Check '2.2 unstaged modified M badge' ($byPath['src/app.cs'].Kind.ToString() -eq 'Modified' -and $byPath['src/app.cs'].Badge -eq 'M' -and -not $byPath['src/app.cs'].IsStaged -and $byPath['src/app.cs'].IsUnstaged)
    Assert-Check '2.3 staged modified M badge' ($byPath['src/staged.ps1'].Kind.ToString() -eq 'Modified' -and $byPath['src/staged.ps1'].IsStaged -and -not $byPath['src/staged.ps1'].IsUnstaged)
    Assert-Check '2.4 staged+unstaged MM flags' ($byPath['src/both.py'].IsStaged -and $byPath['src/both.py'].IsUnstaged)
    Assert-Check '2.5 added A badge' ($byPath['src/new_file.ts'].Kind.ToString() -eq 'Added' -and $byPath['src/new_file.ts'].Badge -eq 'A' -and $byPath['src/new_file.ts'].IsStaged)
    Assert-Check '2.6 deleted D badge' ($byPath['src/removed.json'].Kind.ToString() -eq 'Deleted' -and $byPath['src/removed.json'].Badge -eq 'D' -and $byPath['src/removed.json'].IsUnstaged)
    Assert-Check '2.7 renamed R badge & original path' ($byPath['src/new_name.cs'].Kind.ToString() -eq 'Renamed' -and $byPath['src/new_name.cs'].Badge -eq 'R' -and $byPath['src/new_name.cs'].OriginalPath -eq 'src/old_name.cs')
    Assert-Check '2.8 quoted untracked ? badge & generated flag' ($byPath['src/with space.md'].Kind.ToString() -eq 'Untracked' -and $byPath['src/with space.md'].Badge -eq '?' -and $byPath['web/bundle.min.js'].IsGenerated)

    # ---- 3: Single reused throwaway git repo states ----
    $repoDir = Join-Path $scratch 'repo-main'
    $notGitDir = Join-Path $scratch 'not-git'
    $missingDir = Join-Path $scratch 'does-not-exist'
    $null = [IO.Directory]::CreateDirectory($repoDir)
    $null = [IO.Directory]::CreateDirectory($notGitDir)

    $null = Invoke-Git $repoDir @('init', '-q')
    Write-Utf8 (Join-Path $repoDir 'tracked.cs') "public class Sample`n{`n    public int Value = 1;`n}`n"
    Write-Utf8 (Join-Path $repoDir 'ws.txt') "alpha   beta`ngamma`n"
    Write-Utf8 (Join-Path $repoDir 'to_delete.txt') "bye`n"
    Write-Utf8 (Join-Path $repoDir 'to_rename.txt') "move me`n"
    $null = Invoke-Git $repoDir @('add', '.')
    $null = Invoke-Git $repoDir @('commit', '-q', '-m', 'init')

    $scanner = [PQShell.Modern.CodeChanges.GitWorkingTreeScanner]::new()
    $cleanSummary = $scanner.ScanRepositoryAsync('main', $repoDir).GetAwaiter().GetResult()
    Assert-Check '3.1 Clean state & calm text' ($cleanSummary.State.ToString() -eq 'Clean' -and $cleanSummary.StatusText -eq 'Clean' -and $cleanSummary.TotalCount -eq 0) "state=$($cleanSummary.State) text=$($cleanSummary.StatusText)"

    $notGitSummary = $scanner.ScanRepositoryAsync('plain', $notGitDir).GetAwaiter().GetResult()
    Assert-Check '3.2 NotGit state' ($notGitSummary.State.ToString() -eq 'NotGit' -and $notGitSummary.StatusText -eq 'Not a git repository') "state=$($notGitSummary.State)"

    $missingSummary = $scanner.ScanRepositoryAsync('ghost', $missingDir).GetAwaiter().GetResult()
    Assert-Check '3.3 Unreadable missing folder state' ($missingSummary.State.ToString() -eq 'Unreadable' -and $missingSummary.StatusText -eq 'Folder not found') "state=$($missingSummary.State) text=$($missingSummary.StatusText)"

    # Mutate working tree for dirty + diff cases
    Write-Utf8 (Join-Path $repoDir 'tracked.cs') "public class Sample`n{`n    public int Value = 2;`n    // added`n}`n"
    Write-Utf8 (Join-Path $repoDir 'ws.txt') "alpha beta`ngamma`n"
    [IO.File]::Delete((Join-Path $repoDir 'to_delete.txt'))
    $null = Invoke-Git $repoDir @('mv', 'to_rename.txt', 'renamed.txt')
    Write-Utf8 (Join-Path $repoDir 'new_note.ps1') "# hello`nWrite-Output 'hi'`n"
    [IO.File]::WriteAllBytes((Join-Path $repoDir 'blob.bin'), [byte[]]@(0x41, 0x00, 0x42, 0x43))

    $bigBuilder = [Text.StringBuilder]::new()
    for ($i = 1; $i -le 4200; $i++) {
        $null = $bigBuilder.Append("line ").Append($i).Append(' ').Append('x' * 130).Append("`n")
    }
    Write-Utf8 (Join-Path $repoDir 'giant.txt') $bigBuilder.ToString()

    $dirtySummary = $scanner.ScanRepositoryAsync('main', $repoDir).GetAwaiter().GetResult()
    $dirtyByPath = @{}
    foreach ($f in $dirtySummary.Files) { $dirtyByPath[$f.RelativePath] = $f }
    Assert-Check '3.4 Dirty summary counts & badges' (
        $dirtySummary.State.ToString() -eq 'Dirty' -and
        $dirtySummary.TotalCount -eq 7 -and
        $dirtySummary.ModifiedCount -eq 2 -and
        $dirtySummary.DeletedCount -eq 1 -and
        $dirtySummary.RenamedCount -eq 1 -and
        $dirtySummary.UntrackedCount -eq 3 -and
        $dirtyByPath['blob.bin'].IsBinary -and
        $dirtyByPath['giant.txt'].ExceedsSizeCap
    ) "total=$($dirtySummary.TotalCount) mod=$($dirtySummary.ModifiedCount) del=$($dirtySummary.DeletedCount) ren=$($dirtySummary.RenamedCount) untr=$($dirtySummary.UntrackedCount)"

    # ---- 4: GetFileDiffAsync safety, -w, untracked synthesis, binary, caps, traversal ----
    $modDiff = $scanner.GetFileDiffAsync('main', $repoDir, 'tracked.cs', [PQShell.Modern.CodeChanges.FileChangeKind]::Modified, $false).GetAwaiter().GetResult()
    Assert-Check '4.1 tracked modified diff & language hint' (
        $modDiff.LanguageHint -eq 'cs' -and
        -not $modDiff.IsBinary -and
        $modDiff.UnifiedDiff -match 'Value = 2' -and
        $modDiff.UnifiedDiff -match '// added'
    )

    $wsDiffDefault = $scanner.GetFileDiffAsync('main', $repoDir, 'ws.txt', [PQShell.Modern.CodeChanges.FileChangeKind]::Modified, $false).GetAwaiter().GetResult()
    $wsDiffIgnore = $scanner.GetFileDiffAsync('main', $repoDir, 'ws.txt', [PQShell.Modern.CodeChanges.FileChangeKind]::Modified, $true).GetAwaiter().GetResult()
    Assert-Check '4.2 whitespace ignore diff (-w)' (
        $wsDiffDefault.UnifiedDiff -match 'alpha\s+beta' -and
        [string]::IsNullOrWhiteSpace($wsDiffIgnore.UnifiedDiff) -and
        $wsDiffIgnore.GuardNotice -match 'whitespace'
    )

    $untrackedDiff = $scanner.GetFileDiffAsync('main', $repoDir, 'new_note.ps1', [PQShell.Modern.CodeChanges.FileChangeKind]::Untracked, $false).GetAwaiter().GetResult()
    Assert-Check '4.3 untracked text diff synthesis' (
        $untrackedDiff.LanguageHint -eq 'ps1' -and
        $untrackedDiff.UnifiedDiff -match '--- /dev/null' -and
        $untrackedDiff.UnifiedDiff -match '\+# hello'
    )

    $binDiff = $scanner.GetFileDiffAsync('main', $repoDir, 'blob.bin', [PQShell.Modern.CodeChanges.FileChangeKind]::Untracked, $false).GetAwaiter().GetResult()
    Assert-Check '4.4 binary NUL-byte guard' ($binDiff.IsBinary -and $binDiff.UnifiedDiff.Length -eq 0 -and $binDiff.GuardNotice -match 'Binary')

    $giantDiff = $scanner.GetFileDiffAsync('main', $repoDir, 'giant.txt', [PQShell.Modern.CodeChanges.FileChangeKind]::Untracked, $false).GetAwaiter().GetResult()
    $giantByteLen = [Text.Encoding]::UTF8.GetByteCount($giantDiff.UnifiedDiff)
    Assert-Check '4.5 giant file 512 KB / 4,000-line cap' (
        $giantDiff.IsTruncated -and
        $giantByteLen -le [PQShell.Modern.CodeChanges.GitWorkingTreeScanner]::DefaultMaxDiffBytes -and
        $giantDiff.RenderedLineCount -le [PQShell.Modern.CodeChanges.GitWorkingTreeScanner]::DefaultMaxDiffLines -and
        $giantDiff.GuardNotice -match 'truncated'
    ) "bytes=$giantByteLen lines=$($giantDiff.RenderedLineCount)"

    $capTuple = $scannerType::ApplyDiffCaps((1..50 | ForEach-Object { "row $_" }) -join "`n", 1024, 10)
    Assert-Check '4.6 ApplyDiffCaps helper line bound' ($capTuple.Item2 -and $capTuple.Item4 -eq 10 -and $capTuple.Item3 -eq 50)

    $travDiff = $scanner.GetFileDiffAsync('main', $repoDir, '..\outside.txt', [PQShell.Modern.CodeChanges.FileChangeKind]::Modified, $false).GetAwaiter().GetResult()
    Assert-Check '4.7 path traversal refused' ($travDiff.ErrorDetail.Length -gt 0 -and $travDiff.UnifiedDiff.Length -eq 0)

    # ---- 5: CodeDiffModel extensions ----
    $ctrl = [PQShell.Modern.Surfaces.CodeDiffSurfaceController]::new()
    Assert-Check '5.1 CodeDiff defaults (Auto, 860, false)' (
        $ctrl.LayoutPreference -eq [PQShell.Modern.Surfaces.DiffLayoutPreference]::Auto -and
        $ctrl.AutoSideBySideMinWidth -eq 860.0 -and
        -not $ctrl.IgnoreWhitespace -and
        -not $ctrl.WordWrap
    )

    Assert-Check '5.2 Auto responsive width math (859 vs 860 vs NaN)' (
        $ctrl.ResolveEffectiveViewMode(859.0) -eq [PQShell.Modern.Surfaces.DiffViewMode]::Unified -and
        $ctrl.ResolveEffectiveViewMode(860.0) -eq [PQShell.Modern.Surfaces.DiffViewMode]::SideBySide -and
        $ctrl.ResolveEffectiveViewMode([double]::NaN) -eq [PQShell.Modern.Surfaces.DiffViewMode]::Unified -and
        $ctrl.ApplyAvailableWidth(1000.0) -eq [PQShell.Modern.Surfaces.DiffViewMode]::SideBySide -and
        $ctrl.ApplyAvailableWidth(700.0) -eq [PQShell.Modern.Surfaces.DiffViewMode]::Unified
    )

    $ctrl.SetLayoutPreference([PQShell.Modern.Surfaces.DiffLayoutPreference]::SideBySide, 500.0)
    $forcedSbs = $ctrl.ViewMode
    $ctrl.SetLayoutPreference([PQShell.Modern.Surfaces.DiffLayoutPreference]::Unified, 1400.0)
    $forcedUni = $ctrl.ViewMode
    Assert-Check '5.3 Manual SideBySide/Unified overrides width' (
        $forcedSbs -eq [PQShell.Modern.Surfaces.DiffViewMode]::SideBySide -and
        $forcedUni -eq [PQShell.Modern.Surfaces.DiffViewMode]::Unified
    )

    $ctrl.IgnoreWhitespace = $true
    $ctrl.WordWrap = $true
    $ctrl.LoadTexts("alpha   beta`nline2", "alpha beta`nline2", 'a.txt', 'b.txt', 'txt')
    Assert-Check '5.4 IgnoreWhitespace suppresses ws-only diff' ($ctrl.AddedCount -eq 0 -and $ctrl.RemovedCount -eq 0 -and $ctrl.WordWrap)

    $oldLarge = (1..5000 | ForEach-Object { "old line $_" }) -join "`n"
    $newLarge = (1..5000 | ForEach-Object { "new line $_" }) -join "`n"
    $guardWatch = [Diagnostics.Stopwatch]::StartNew()
    $ctrl.IgnoreWhitespace = $false
    $ctrl.LoadTexts($oldLarge, $newLarge, 'old.txt', 'new.txt', 'txt')
    $guardWatch.Stop()
    Assert-Check '5.5 5,000-line BuildFromTexts LCS guard' (
        $ctrl.IsTruncated -and
        $ctrl.GuardNotice -match '4,000 lines' -and
        $ctrl.UnifiedLines.Count -le 4005 -and
        $guardWatch.ElapsedMilliseconds -lt 1500
    ) "lines=$($ctrl.UnifiedLines.Count) ms=$($guardWatch.ElapsedMilliseconds)"

    # ---- 6: CodeChangesCoordinator cadence, debounce, bounded all-scan, pass context ----
    # Use a C# clock holder or null (system clock) because async continuations run on ThreadPool threads without a PS Runspace.
    $coordScanner = [PQShell.Modern.CodeChanges.GitWorkingTreeScanner]::new()
    $coord = [PQShell.Modern.CodeChanges.CodeChangesCoordinator]::new($coordScanner, $null, $null, [TimeSpan]::FromSeconds(60), 2)
    try {
        $r1 = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $r1.Key = 'main'; $r1.Path = $repoDir; $r1.Enabled = $true
        $r2 = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $r2.Key = 'plain'; $r2.Path = $notGitDir; $r2.Enabled = $true
        $r3 = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $r3.Key = 'ghost'; $r3.Path = $missingDir; $r3.Enabled = $true
        $coord.SetRegisteredRepositories([PQShell.Modern.Data.PortfolioRepoItem[]]@($r1, $r2, $r3))
        $coord.SetSelectedRepo('main')

        $snap1 = $coord.RefreshActiveAndSelectedAsync().GetAwaiter().GetResult()
        Assert-Check '6.1 Live refresh scans ONLY active/selected repo' (
            $coord.LiveScanCount -eq 1 -and
            $coord.RepoScanCallCount -eq 1 -and
            (($coord.LastScannedRepoKeys -join ',') -eq 'main') -and
            $snap1.LastScope -eq [PQShell.Modern.CodeChanges.RepoScanScope]::ActiveAndSelected
        ) "calls=$($coord.RepoScanCallCount) keys=$($coord.LastScannedRepoKeys -join ',')"

        # Repeat inside debounce window with unchanged stamps -> skipped
        $null = $coord.RefreshActiveAndSelectedAsync().GetAwaiter().GetResult()
        Assert-Check '6.2 Debounce/stamp skips unchanged burst' (
            $coord.SkippedByDebounceCount -eq 1 -and
            $coord.RepoScanCallCount -eq 1
        ) "skipped=$($coord.SkippedByDebounceCount) calls=$($coord.RepoScanCallCount)"

        # On-demand scan hits all 3 repos and isolates NotGit/Unreadable without hiding main
        $snapAll = $coord.ScanAllOnDemandAsync().GetAwaiter().GetResult()
        Assert-Check '6.3 ScanAllOnDemand scans all & isolates errors' (
            $coord.OnDemandAllScanCount -eq 1 -and
            $snapAll.LastScope -eq [PQShell.Modern.CodeChanges.RepoScanScope]::AllOnDemand -and
            $snapAll.Repositories.Count -eq 3 -and
            $snapAll.DirtyRepoCount -eq 1 -and
            $snapAll.UnreadableRepoCount -eq 2 -and
            $coord.GetRepoSummary('main').State.ToString() -eq 'Dirty' -and
            $coord.GetRepoSummary('ghost').State.ToString() -eq 'Unreadable'
        )

        # Filtering
        $onlyUntracked = $coord.GetFilteredFiles('main', $null, [PQShell.Modern.CodeChanges.FileChangeKind]::Untracked)
        $onlyTrackedCs = $coord.GetFilteredFiles('main', 'tracked', $null)
        Assert-Check '6.4 GetFilteredFiles kind & path filter' ($onlyUntracked.Count -eq 3 -and $onlyTrackedCs.Count -eq 1 -and $onlyTrackedCs[0].RelativePath -eq 'tracked.cs')

        # Pass context binding from PortfolioPassItem
        $passItem = [PQShell.Modern.Data.PortfolioPassItem]::new()
        $passItem.Pass = 'p-42'
        $passItem.Run = 'run-7'
        $passItem.Repo = 'main'
        $passItem.Id = 'CANONR-1044'
        $passItem.Agent = 'gemini'
        $passItem.Model = 'neon'
        $passItem.Outcome = 'ok'
        $passItem.StatusBefore = 'Draft'
        $passItem.StatusAfter = 'Implemented'
        $passItem.Moved = $true
        $passItem.FinishedAt = '2026-12-25T11:55:00Z'

        $coord.SetPassContext($passItem)
        $pCtx = $coord.ActivePassContext
        Assert-Check '6.5 PassChangeContext binding & banner' (
            $null -ne $pCtx -and
            $pCtx.PassId -eq 'p-42' -and
            $pCtx.TicketId -eq 'CANONR-1044' -and
            $pCtx.RepoKey -eq 'main' -and
            $pCtx.StatusMoveSummary -eq 'Draft -> Implemented' -and
            $pCtx.BannerSummary -match 'main:CANONR-1044' -and
            $coord.SelectedRepoKey -eq 'main'
        )

        $coord.ClearPassContext()
        Assert-Check '6.6 ClearPassContext clears context' ($null -eq $coord.ActivePassContext)

        # ---- 13: Live wrap helper, ProjectChangesTreeController, and CodeChangesDiffTabController (CANONR-1047) ----
        $longTokens = [PQShell.Modern.Surfaces.CodeSyntaxTokenizer]::Tokenize('public static string LongMethodName(string firstArgument, string secondArgument, string thirdArgument) { return firstArgument; }', 'cs')
        $wrapped = [PQShell.Modern.CodeChanges.CodeDiffWrapHelper]::WrapTokens($longTokens, 24)
        $sbsRow = [PQShell.Modern.Surfaces.SideBySideDiffRow]::new(
            [PQShell.Modern.Surfaces.UnifiedDiffLine]::new([PQShell.Modern.Surfaces.DiffLineKind]::Removed, 1, $null, 'short', [PQShell.Modern.Surfaces.CodeSyntaxTokenizer]::Tokenize('short', 'cs')),
            [PQShell.Modern.Surfaces.UnifiedDiffLine]::new([PQShell.Modern.Surfaces.DiffLineKind]::Added, $null, 1, 'a much longer line that should wrap across rows cleanly', [PQShell.Modern.Surfaces.CodeSyntaxTokenizer]::Tokenize('a much longer line that should wrap across rows cleanly', 'cs')))
        $sbsVisualRows = [PQShell.Modern.CodeChanges.CodeDiffWrapHelper]::ComputeSideBySideVisualRowCount($sbsRow, 20)
        Assert-Check '13.1 CodeDiffWrapHelper splits tokens and computes side-by-side rows' (
            $wrapped.Count -ge 4 -and
            $wrapped[0][0].Kind -eq [PQShell.Modern.Surfaces.CodeSyntaxTokenKind]::Keyword -and
            $sbsVisualRows -ge 3
        ) "wrapped=$($wrapped.Count) sbs=$sbsVisualRows"

        $cleanTreeCtrl = [PQShell.Modern.CodeChanges.ProjectChangesTreeController]::new($null, $null)
        try {
            # Reuse the real throwaway git scans from Cases 3.1-3.3 and verify transition from unscanned -> scanned auto-expands errors without hiding clean repos
            $unscannedGhost = [PQShell.Modern.CodeChanges.RepoChangeSummary]::new('ghost', $missingDir, [PQShell.Modern.CodeChanges.RepoWorkingTreeState]::Clean, [PQShell.Modern.CodeChanges.ChangedFileEntry[]]@(), 'Not scanned yet', '', [DateTimeOffset]::MinValue, [PQShell.Modern.CodeChanges.RepoScanScope]::AllOnDemand, $false)
            $preSnap = [PQShell.Modern.CodeChanges.CodeChangesSnapshot]::new(0, [DateTimeOffset]::UtcNow, [PQShell.Modern.CodeChanges.RepoScanScope]::AllOnDemand, $null, $null, [PQShell.Modern.CodeChanges.RepoChangeSummary[]]@($cleanSummary, $notGitSummary, $unscannedGhost), 'pre')
            $cleanTreeCtrl.ApplySnapshot($preSnap)
            $cleanSnap = [PQShell.Modern.CodeChanges.CodeChangesSnapshot]::new(
                1,
                [DateTimeOffset]::UtcNow,
                [PQShell.Modern.CodeChanges.RepoScanScope]::AllOnDemand,
                $null,
                $null,
                [PQShell.Modern.CodeChanges.RepoChangeSummary[]]@($cleanSummary, $notGitSummary, $missingSummary),
                'test')
            $cleanTreeCtrl.ApplySnapshot($cleanSnap)
            $cleanHeader = $cleanTreeCtrl.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::RepositoryHeader -and $_.RepoKey -eq 'main' } | Select-Object -First 1
            $ghostMsg = $cleanTreeCtrl.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::RepoMessage -and $_.RepoKey -eq 'ghost' } | Select-Object -First 1
            $plainMsg = $cleanTreeCtrl.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::RepoMessage -and $_.RepoKey -eq 'plain' } | Select-Object -First 1
            Assert-Check '13.2 ProjectChangesTree clean badge & unreadable isolation' (
                $null -ne $cleanHeader -and
                $cleanHeader.SecondaryText -eq 'Clean' -and
                $null -ne $ghostMsg -and
                $null -ne $plainMsg
            )
        }
        finally {
            $cleanTreeCtrl.Dispose()
        }

        $coord.SetPassContext($passItem)
        $diffTab = [PQShell.Modern.CodeChanges.CodeChangesDiffTabController]::new($coord)
        try {
            $tree = $diffTab.Tree
            $mainHeader = $tree.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::RepositoryHeader -and $_.RepoKey -eq 'main' } | Select-Object -First 1
            Assert-Check '13.3 Tree renders live badge, counts, and pass banner' (
                $null -ne $mainHeader -and
                $mainHeader.IsActiveLive -and
                $mainHeader.SecondaryText -match 'M:2' -and
                $mainHeader.SecondaryText -match 'D:1' -and
                $mainHeader.SecondaryText -match 'R:1' -and
                $mainHeader.SecondaryText -match '\?:3' -and
                $tree.PassBanner.IsVisible -and
                $tree.PassBanner.TicketId -eq 'CANONR-1044' -and
                $tree.PassBanner.Outcome -eq 'ok' -and
                $tree.PassBanner.FinishedAt -eq '2026-12-25T11:55:00Z'
            ) "counts=$($mainHeader.SecondaryText)"

            $tree.ClearPassContext()
            Assert-Check '13.4 ClearPassContext hides tree banner' (-not $tree.PassBanner.IsVisible)

            $tree.KindFilter = [PQShell.Modern.CodeChanges.FileChangeKind]::Untracked
            $filteredUntracked = @($tree.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::ChangedFile -and $_.RepoKey -eq 'main' })
            $tree.KindFilter = $null
            $tree.PathFilter = 'tracked'
            $filteredTracked = @($tree.Rows | Where-Object { $_.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::ChangedFile -and $_.RepoKey -eq 'main' })
            $tree.PathFilter = ''
            Assert-Check '13.5 Tree KindFilter & PathFilter narrow rows' ($filteredUntracked.Count -eq 3 -and $filteredTracked.Count -eq 1)

            $trackedIdx = -1; $wsIdx = -1; $binIdx = -1; $giantIdx = -1
            for ($i = 0; $i -lt $tree.Rows.Count; $i++) {
                $row = $tree.Rows[$i]
                if ($row.RowKind -eq [PQShell.Modern.CodeChanges.ProjectChangesTreeRowKind]::ChangedFile) {
                    if ($row.File.RelativePath -eq 'tracked.cs') { $trackedIdx = $i }
                    if ($row.File.RelativePath -eq 'ws.txt') { $wsIdx = $i }
                    if ($row.File.RelativePath -eq 'blob.bin') { $binIdx = $i }
                    if ($row.File.RelativePath -eq 'giant.txt') { $giantIdx = $i }
                }
            }
            $null = $tree.SelectRowIndex($trackedIdx)
            $trackedPayload = if ($null -ne $diffTab.PendingLoadTask) { $diffTab.PendingLoadTask.GetAwaiter().GetResult() } else { $null }
            Assert-Check '13.6 DiffTab loads tracked.cs header & line stats' (
                $trackedIdx -ge 0 -and
                $null -ne $trackedPayload -and
                $diffTab.FileHeader.HasFile -and
                $diffTab.FileHeader.RelativePath -eq 'tracked.cs' -and
                $diffTab.FileHeader.StatusBadge -eq 'M' -and
                $diffTab.FileHeader.FormattedSize.Length -gt 0 -and
                $diffTab.FileHeader.AddedLines -gt 0 -and
                $diffTab.FileHeader.RemovedLines -gt 0 -and
                $diffTab.FileHeader.LineStatsText -match '^\+\d+ / -\d+$'
            ) "stats=$($diffTab.FileHeader.LineStatsText) size=$($diffTab.FileHeader.FormattedSize)"

            $diffTab.AutoLoadOnSelect = $false
            $null = $tree.SelectRowIndex($wsIdx)
            $wsIgnoredPayload = $diffTab.SetIgnoreWhitespaceAsync($true).GetAwaiter().GetResult()
            Assert-Check '13.7 DiffTab IgnoreWhitespace reload suppresses ws diff' (
                $null -ne $wsIgnoredPayload -and
                $diffTab.FileHeader.AddedLines -eq 0 -and
                $diffTab.FileHeader.RemovedLines -eq 0 -and
                $diffTab.DiffController.GuardNotice -match 'whitespace'
            )
            $diffTab.DiffController.IgnoreWhitespace = $false

            $null = $tree.SelectRowIndex($binIdx)
            $null = $diffTab.LoadSelectedFileDiffAsync().GetAwaiter().GetResult()
            $binOk = $diffTab.FileHeader.IsBinary -and $diffTab.DiffController.IsBinary -and $diffTab.DiffController.GuardNotice -match 'Binary'

            $null = $tree.SelectRowIndex($giantIdx)
            $null = $diffTab.LoadSelectedFileDiffAsync().GetAwaiter().GetResult()
            $giantOk = $diffTab.FileHeader.IsTruncated -and $diffTab.DiffController.IsTruncated
            Assert-Check '13.8 DiffTab binary & truncation guard banners' ($binOk -and $giantOk) "bin=$binOk giant=$giantOk"

            $unwiredResult = $diffTab.TriggerCommitChangesAsync().GetAwaiter().GetResult()
            $commitEventSeen = [ref]$false
            $diffTab.add_CommitChangesRequested({ param($s, $e) if ($e.RepoKey -eq 'main' -and $null -ne $e.RepoSummary) { $commitEventSeen.Value = $true } })
            $diffTab.SetCommitHandler([Func[string, PQShell.Modern.CodeChanges.RepoChangeSummary, System.Threading.Tasks.Task]]{ param($k, $s) return [System.Threading.Tasks.Task]::CompletedTask })
            $canCommit = $diffTab.CanCommitChanges
            $wiredResult = $diffTab.TriggerCommitChangesAsync().GetAwaiter().GetResult()
            Assert-Check '13.9 DiffTab opt-in commit hook contract' ((-not $unwiredResult) -and $canCommit -and $wiredResult -and $commitEventSeen.Value) "unwired=$unwiredResult can=$canCommit wired=$wiredResult seen=$($commitEventSeen.Value)"
        }
        finally {
            $diffTab.Dispose()
        }
    }
    finally {
        $coord.Dispose()
    }

    # ---- 11: CodeChangesThemeAdapter Sza.UiKit 0.19.1 token & non-color badge compliance (CANONR-1047) ----
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $nupkgPath = Join-Path $modernRoot 'packages\uikit\Sza.UiKit.0.19.1.nupkg'
    $zip = [IO.Compression.ZipFile]::OpenRead($nupkgPath)
    try {
        $tokEntry = $zip.GetEntry('content/uikit-tokens.json')
        $sr = [IO.StreamReader]::new($tokEntry.Open())
        $tokensObj = $sr.ReadToEnd() | ConvertFrom-Json
        $sr.Dispose()
    }
    finally {
        $zip.Dispose()
    }

    $themeAdapter = [PQShell.Modern.CodeChanges.CodeChangesThemeAdapter]
    $usedRoles = @($themeAdapter::AllRolesUsed())
    $roleIssues = New-Object 'System.Collections.Generic.List[string]'
    foreach ($themeName in @('light', 'dark', 'contrast')) {
        $themeRoles = $tokensObj.themes.$themeName.roles.PSObject.Properties.Name
        foreach ($r in $usedRoles) {
            if ($r -match '#[0-9A-Fa-f]{3,8}') { $roleIssues.Add("$themeName`: hex literal $r") }
            if (-not [PQShell.Modern.Surfaces.RichSurfaceThemeTokenMap]::KnownUiKitRoles.Contains($r)) { $roleIssues.Add("unknown KnownUiKitRole $r") }
            if ($themeRoles -notcontains $r) { $roleIssues.Add("$themeName`: missing role $r") }
        }
    }
    Assert-Check '11.1 CodeChangesThemeAdapter roles valid across light/dark/contrast' ($usedRoles.Count -gt 0 -and $roleIssues.Count -eq 0) ($roleIssues -join '; ')

    $fileBadges = @([Enum]::GetValues([PQShell.Modern.CodeChanges.FileChangeKind]) | ForEach-Object { $themeAdapter::ForFileChange($_).Badge })
    $repoBadges = @([Enum]::GetValues([PQShell.Modern.CodeChanges.RepoWorkingTreeState]) | ForEach-Object { $themeAdapter::ForRepoState($_).Badge })
    $snBadges = @([Enum]::GetValues([PQShell.Modern.CodeChanges.SafetyNetFreshnessLevel]) | ForEach-Object { $themeAdapter::ForSafetyNetFreshness($_).Badge })
    $freshFromStr = $themeAdapter::ForSafetyNetFreshness('green').Badge -eq '[OK] Fresh' -and
                    $themeAdapter::ForSafetyNetFreshness('amber').Badge -eq '[WARN] Due soon' -and
                    $themeAdapter::ForSafetyNetFreshness('overdue').Badge -eq '[OVERDUE] Stale' -and
                    $themeAdapter::ForSafetyNetFreshness('error').Badge -eq '[ERR] Unreadable' -and
                    $themeAdapter::ForSafetyNetFreshness('unknown').Badge -eq '[--] Not configured'
    Assert-Check '11.2 Non-color badges, accessible labels, and Safety-Net string mapping' (
        (($fileBadges | Select-Object -Unique).Count -eq 5) -and
        (($repoBadges | Select-Object -Unique).Count -eq 4) -and
        (($snBadges | Select-Object -Unique).Count -eq 5) -and
        $freshFromStr -and
        $themeAdapter::ForActiveLiveBadge().Badge -eq '[LIVE]' -and
        $themeAdapter::ForPassBanner().Badge -eq '[PASS]' -and
        $themeAdapter::ForGuardBanner($true, $false).Badge -eq '[BIN]' -and
        $themeAdapter::ForGuardBanner($false, $true).Badge -eq '[ERR]' -and
        $themeAdapter::ForGuardBanner($false, $false).Badge -eq '[CAP]' -and
        $themeAdapter::FormatByteSize(420) -eq '420 B' -and
        $themeAdapter::FormatByteSize(2048) -eq '2.0 KB'
    )

    # ---- 12: Static UI/token guards (W2/W3/W8, house style) & CodeDiffViewerHost.cs wiring (CANONR-1047) ----
    $rxW2Control = [regex]::new('\bnew\s+(?:System\.Windows\.Controls\.(?:Primitives\.)?)?(?:Button|ToggleButton|RepeatButton|CheckBox|RadioButton|TextBox|PasswordBox|RichTextBox|ComboBox|ListBox|ListView|DataGrid|TreeView|TabControl|TabItem|Slider|ProgressBar|Expander|GroupBox|Menu|MenuItem|ContextMenu|ToolBar|StatusBar|ScrollViewer|ScrollBar|Label|Calendar|DatePicker|ToolTip|Image|TextBlock|Border|Separator)\b')
    $rxW2Template = [regex]::new('\b(?:ControlTemplate|DataTemplate|ItemsPanelTemplate|FrameworkElementFactory)\b|\bnew\s+(?:System\.Windows\.)?(?:Style|Trigger|DataTrigger|MultiTrigger|MultiDataTrigger)\b')
    $rxW2KitStyle = [regex]::new('"(?:Kit|Dialog)\.[A-Za-z0-9_.]+"')
    $rxW2WinSub = [regex]::new(':\s*(?:(?:Sza\.UiKit\.Shell\.)?KitWindow|(?:System\.Windows\.)?Window)\b')
    $rxW3Colour = [regex]::new('\b(?:Colors\.|Brushes\.|SystemColors\.|(?:System\.Windows\.Media\.)?Color\.From(?:Argb|Rgb|ScRgb)|(?:System\.Drawing\.)?Color\.FromArgb|ColorConverter|BrushConverter)\b|\bnew\s+(?:System\.Windows\.Media\.)?SolidColorBrush\b|"#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{4}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})"')
    $rxW8WinForms = [regex]::new('\b(?:System\.Windows\.Forms|ElementHost|WindowsFormsHost|MessageBox\.Show|TaskDialog\.ShowDialog)\b')
    $rxDash = [regex]::new('[\u2013\u2014]')

    Assert-Check '12.1 UI guard negative self-checks' (
        $rxW2Control.IsMatch('var b = new Button();') -and
        $rxW2Template.IsMatch('var t = new DataTemplate();') -and
        $rxW2KitStyle.IsMatch('var s = "Kit.Primary";') -and
        $rxW2WinSub.IsMatch('class Bad : KitWindow') -and
        $rxW3Colour.IsMatch('var h = "#AABBCC";') -and
        $rxW8WinForms.IsMatch('MessageBox.Show("x");') -and
        $rxDash.IsMatch("a $([char]0x2014) b")
    )

    $diffHostPath = Join-Path $modernRoot 'Ui\CodeDiffViewerHost.cs'
    $uiCheckFiles = @(
        (Join-Path $codeChangesDir 'CodeChangesThemeAdapter.cs'),
        (Join-Path $codeChangesDir 'ProjectChangesTreeControl.cs'),
        (Join-Path $codeChangesDir 'CodeChangesDiffTabControl.cs'),
        (Join-Path $codeChangesDir 'SafetyNetBoardControl.cs'),
        (Join-Path $codeChangesDir 'SnapshotTimelinePane.cs'),
        (Join-Path $codeChangesDir 'GuardedCommitDialog.cs'),
        (Join-Path $codeChangesDir 'CodeChangesInspectorView.cs'),
        (Join-Path $codeChangesDir 'CodeChangesPanelModule.cs'),
        $diffHostPath
    )
    $uiErrors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($uf in $uiCheckFiles) {
        $un = [IO.Path]::GetFileName($uf)
        $raw = [IO.File]::ReadAllText($uf)
        $code = Remove-CsComments $raw
        if ($rxW2Control.IsMatch($code)) { $uiErrors.Add("$un`: W2-control") }
        if ($rxW2Template.IsMatch($code)) { $uiErrors.Add("$un`: W2-template") }
        if ($rxW2KitStyle.IsMatch($code)) { $uiErrors.Add("$un`: W2-kit-style") }
        if ($rxW2WinSub.IsMatch($code)) { $uiErrors.Add("$un`: W2-window-subclass") }
        if ($rxW3Colour.IsMatch($code)) { $uiErrors.Add("$un`: W3-colour") }
        if ($rxW8WinForms.IsMatch($code)) { $uiErrors.Add("$un`: W8-winforms") }
        if ($rxNetwork.IsMatch($code)) { $uiErrors.Add("$un`: network API") }
        if ($rxMutatingGit.IsMatch($code)) { $uiErrors.Add("$un`: mutating git command") }
        if ($rxForbiddenCommitOps.IsMatch($code)) { $uiErrors.Add("$un`: forbidden commit op") }
        if ($rxProduct.IsMatch($code)) { $uiErrors.Add("$un`: product literal") }
        if ($raw.Contains('...')) { $uiErrors.Add("$un`: triple-dot ellipsis") }
        if ($rxDash.IsMatch($raw)) { $uiErrors.Add("$un`: em/en dash") }
    }
    Assert-Check '12.2 W2/W3/W8, zero-hex, and house-style guards pass' ($uiErrors.Count -eq 0) ($uiErrors -join '; ')

    $diffHostText = [IO.File]::ReadAllText($diffHostPath)
    $requiredTokens = @(
        'public void LoadUnifiedDiff(',
        'public void LoadTexts(',
        'public void LoadPayload(',
        'public FrameworkElement CreateElement(',
        'public CustomPage BuildPage(',
        'public void Dispose(',
        'public CodeDiffSurfaceController Controller',
        'SizeChanged +=',
        'ApplyAvailableWidth(',
        'DiffLayoutPreference',
        'CycleLayoutPreference(',
        'SetIgnoreWhitespace(',
        'SetWordWrap(',
        'NextChange(',
        'PreviousChange(',
        'NextHunk(',
        'PreviousHunk(',
        'CodeDiffGuardBannerElement',
        'CodeDiffWrapHelper.WrapTokens('
    )
    $missingTokens = @($requiredTokens | Where-Object { -not $diffHostText.Contains($_) })
    Assert-Check '12.3 CodeDiffViewerHost preserves API & wires responsive diff features' ($missingTokens.Count -eq 0) ("missing=$($missingTokens -join ', ')")

    # ---- 7: SafetyNetHealthService parity with safety-net.ps1 ----
    $pfRoot = Join-Path $scratch 'portfolio'
    $backupDir = Join-Path $scratch 'backups'
    $extraRepoDir = Join-Path $scratch 'Extra_notes'
    $noBackupRepoDir = Join-Path $scratch 'No_backup_repo'
    $null = [IO.Directory]::CreateDirectory($pfRoot)
    $null = [IO.Directory]::CreateDirectory($backupDir)
    $null = [IO.Directory]::CreateDirectory($extraRepoDir)
    $null = [IO.Directory]::CreateDirectory($noBackupRepoDir)

    $nowLocal = [DateTimeOffset]::Now
    # Filename parser parity: '_' normalized to '-', optional -<8hex>, _incomplete, .filedo-partial
    $sampleFiles = @(
        (Join-Path $backupDir ('Extra-notes-0123abcd-{0:yyMMddHHmm}.zip' -f $nowLocal.AddHours(-6))),
        (Join-Path $backupDir ('Extra_notes-{0:yyMMddHHmm}.zip.filedo-partial' -f $nowLocal.AddHours(-12))),
        (Join-Path $backupDir ('repo-main-{0:yyMMddHHmm}_incomplete.zip' -f $nowLocal.AddHours(-1)))
    )
    foreach ($sf in $sampleFiles) { Write-Utf8 $sf 'zip' }
    Write-Utf8 (Join-Path $repoDir '.gitignore') "kept/`n"
    Write-Utf8 (Join-Path $repoDir 'kept\k.txt') 'forced-value'

    $snConfigObj = [ordered]@{
        backupDir = $backupDir
        maxAgeDays = 2
        keepDays = 7
        noBackup = @('noback')
        forceInclude = @{ main = @('kept') }
        extraRepos = @{ extra = $extraRepoDir }
    }
    Write-Utf8 (Join-Path $pfRoot 'safety-net.json') ($snConfigObj | ConvertTo-Json -Depth 4)

    $regObj = [ordered]@{
        schemaVersion = 1
        repos = @(
            [ordered]@{ key = 'main'; path = $repoDir; enabled = $true },
            [ordered]@{ key = 'noback'; path = $noBackupRepoDir; enabled = $true },
            [ordered]@{ key = 'ghost'; path = $missingDir; enabled = $true }
        )
    }
    Write-Utf8 (Join-Path $pfRoot 'repos.json') ($regObj | ConvertTo-Json -Depth 4)

    $snService = [PQShell.Modern.CodeChanges.SafetyNetHealthService]::new($pfRoot)
    $cfg = $snService.LoadConfig()
    Assert-Check '7.1 SafetyNet config & defaults parsed' (
        $null -eq $cfg.ConfigError -and
        $cfg.BackupDirExists -and
        $cfg.MaxAgeDays -eq 2.0 -and
        $cfg.KeepDays -eq 7 -and
        $cfg.IsNoBackup('noback') -and
        -not $cfg.IsNoBackup('NOBACK') -and
        $cfg.ExtraRepos.ContainsKey('extra') -and
        ($cfg.GetForceIncludeFor('main') -contains 'kept')
    )

    Assert-Check '7.2 ClassifyFreshness thresholds (<=75% Fresh, 75-100% Amber, >100% Red)' (
        [PQShell.Modern.CodeChanges.SafetyNetHealthService]::ClassifyFreshness(1.5, 2.0) -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Fresh -and
        [PQShell.Modern.CodeChanges.SafetyNetHealthService]::ClassifyFreshness(1.6, 2.0) -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Amber -and
        [PQShell.Modern.CodeChanges.SafetyNetHealthService]::ClassifyFreshness(2.0, 2.0) -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Amber -and
        [PQShell.Modern.CodeChanges.SafetyNetHealthService]::ClassifyFreshness(2.1, 2.0) -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Red -and
        [PQShell.Modern.CodeChanges.SafetyNetHealthService]::ClassifyFreshness($null, 2.0) -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Red
    )

    $boardBefore = $snService.ScanAllAsync().GetAwaiter().GetResult()
    $healthByKey = @{}
    foreach ($h in $boardBefore.Repositories) { $healthByKey[$h.RepoKey] = $h }
    Assert-Check '7.3 ScanAllAsync isolates unreadable & classifies extra/noBackup/incomplete' (
        $boardBefore.Repositories.Count -eq 4 -and
        $healthByKey['main'].Severity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Red -and
        $healthByKey['main'].HasNewerUnfinishedBackup -and
        $healthByKey['extra'].IsExtraRepo -and
        $healthByKey['extra'].HasOlderUnfinishedBackup -and
        $healthByKey['extra'].Severity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Amber -and
        $healthByKey['noback'].NoBackup -and
        $healthByKey['noback'].Severity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::NotConfigured -and
        $healthByKey['ghost'].Severity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Unreadable
    ) "main=$($healthByKey['main'].Severity)/$($healthByKey['main'].HasNewerUnfinishedBackup) extra=$($healthByKey['extra'].Severity)/$($healthByKey['extra'].HasOlderUnfinishedBackup) noback=$($healthByKey['noback'].Severity) ghost=$($healthByKey['ghost'].Severity)"

    # Malformed config handled gracefully without throwing
    $badPf = Join-Path $scratch 'bad-portfolio'
    $null = [IO.Directory]::CreateDirectory($badPf)
    Write-Utf8 (Join-Path $badPf 'safety-net.json') '{not-json'
    $badSn = [PQShell.Modern.CodeChanges.SafetyNetHealthService]::new($badPf)
    $badSnap = $badSn.ScanAllAsync().GetAwaiter().GetResult()
    Assert-Check '7.4 malformed safety-net.json sets GlobalWarning cleanly' ($null -ne $badSn.LoadConfig().ConfigError -and $badSnap.GlobalWarning -match 'not JSON')

    # ---- 8: TakeSnapshotNowAsync real delegation & single-flight ----
    # Drop the 600 KB giant.txt (already verified in cases 3, 4, 6) so snapshot hashing stays fast
    $giantPath = Join-Path $repoDir 'giant.txt'
    if ([IO.File]::Exists($giantPath)) { [IO.File]::Delete($giantPath) }
    # Clear the older incomplete archive from case 7 and add a fresh whole backup so repo-main turns Fresh
    foreach ($inc in [IO.Directory]::GetFiles($backupDir, 'repo-main-*_incomplete.zip')) { [IO.File]::Delete($inc) }
    Write-Utf8 (Join-Path $backupDir ('repo-main-{0:yyMMddHHmm}.zip' -f $nowLocal.AddMinutes(5))) 'whole'
    $snapshotScript = Join-Path $root 'tools\harness\portfolio\snapshot-repos.ps1'
    $snapService = [PQShell.Modern.CodeChanges.SnapshotRestoreService]::new($snService, $snapshotScript)

    $indexFile = Join-Path $repoDir '.git\index'
    $gitStateBefore = @(
        (Invoke-Git $repoDir @('status', '--porcelain')) -join "`n",
        (Invoke-Git $repoDir @('rev-parse', 'HEAD')) -join '',
        (Invoke-Git $repoDir @('branch', '--list')) -join "`n",
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($indexFile)))
    ) -join '|'

    $takeRes = $snapService.TakeSnapshotNowAsync('main').GetAwaiter().GetResult()
    $gitStateAfter = @(
        (Invoke-Git $repoDir @('status', '--porcelain')) -join "`n",
        (Invoke-Git $repoDir @('rev-parse', 'HEAD')) -join '',
        (Invoke-Git $repoDir @('branch', '--list')) -join "`n",
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($indexFile)))
    ) -join '|'

    Assert-Check '8.1 TakeSnapshotNowAsync delegates to snapshot-repos.ps1 without touching repo state' (
        $takeRes.Succeeded -and
        $takeRes.State -eq 'created' -and
        $takeRes.SnapshotRef -like 'refs/backup/autosnap/*' -and
        $gitStateBefore -ceq $gitStateAfter -and
        $null -ne $takeRes.UpdatedHealth -and
        $takeRes.UpdatedHealth.Severity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Fresh
    ) "ok=$($takeRes.Succeeded) state=$($takeRes.State) ref=$($takeRes.SnapshotRef) err=$($takeRes.ErrorDetail) sev=$($takeRes.UpdatedHealth?.Severity)"

    # Verify safety-net-seen.json extends effective covered time on a future clock
    $seenMapLoaded = $snService.LoadSeenMap()
    $futureTarget = $nowLocal.AddDays(5)
    Write-Utf8 (Join-Path $pfRoot 'safety-net-seen.json') (@{ main = $futureTarget.ToString('s') } | ConvertTo-Json)
    $clockProbe = [FixedClockProbe]::new($futureTarget.AddHours(1))
    $clockDelegate = [Func[DateTimeOffset]]::CreateDelegate([Func[DateTimeOffset]], $clockProbe, $clockProbe.GetType().GetMethod('Now'))
    $snFuture = [PQShell.Modern.CodeChanges.SafetyNetHealthService]::new($pfRoot, $null, $clockDelegate)
    $futureHealth = $snFuture.InspectRepoAsync('main', $repoDir).GetAwaiter().GetResult()
    Assert-Check '8.2 safety-net-seen.json extends effective covered time' (
        $seenMapLoaded.ContainsKey('main') -and
        $futureHealth.SnapshotSeverity -eq [PQShell.Modern.CodeChanges.FreshnessSeverity]::Fresh
    ) "seenLoaded=$($seenMapLoaded.ContainsKey('main')) futureSnapSev=$($futureHealth.SnapshotSeverity)"

    # Single-flight coalescing via pre-compiled C# runner helper (safe on ThreadPool threads)
    $probe = [SingleFlightRunnerProbe]::new()
    $sfDelegate = [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[System.ValueTuple[int, string, string]]]]::CreateDelegate(
        [System.Func[string, System.Collections.Generic.IReadOnlyList[string], System.Threading.CancellationToken, System.Threading.Tasks.Task[System.ValueTuple[int, string, string]]]],
        $probe,
        $probe.GetType().GetMethod('RunAsync')
    )
    $sfService = [PQShell.Modern.CodeChanges.SnapshotRestoreService]::new($snService, $snapshotScript, $null, $null, $null, $sfDelegate)
    $t1 = $sfService.TakeSnapshotNowAsync('main')
    $t2 = $sfService.TakeSnapshotNowAsync('main')
    [void][System.Threading.Tasks.Task]::WaitAll(@($t1, $t2))
    Assert-Check '8.3 TakeSnapshotNowAsync single-flight coalesces concurrent calls' ($probe.Calls -eq 1 -and $t1.Result.Succeeded -and $t2.Result.Succeeded) "calls=$($probe.Calls)"

    # ---- 9: Snapshot list, compare, safe copy restore & refusals ----
    $snapList = $snapService.ListSnapshotsAsync($repoDir, 'main', 10).GetAwaiter().GetResult()
    Assert-Check '9.1 ListSnapshotsAsync returns created autosnap' ($snapList.Count -ge 1 -and $snapList[0].RefName -eq $takeRes.SnapshotRef)

    $snapFiles = $snapService.ListSnapshotFilesAsync($repoDir, $takeRes.SnapshotRef).GetAwaiter().GetResult()
    Assert-Check '9.2 ListSnapshotFilesAsync includes tracked and forceInclude files' (($snapFiles -contains 'tracked.cs') -and ($snapFiles -contains 'kept/k.txt'))

    $badRefThrew = $false
    try { $null = $snapService.ListSnapshotFilesAsync($repoDir, 'refs/heads/main').GetAwaiter().GetResult() }
    catch [ArgumentException] { $badRefThrew = $true }
    Assert-Check '9.3 ListSnapshotFilesAsync refuses non-autosnap ref' $badRefThrew

    $snapOriginalContent = [IO.File]::ReadAllText((Join-Path $repoDir 'tracked.cs'))
    $editedContent = $snapOriginalContent + "    // edited after snapshot`n"
    Write-Utf8 (Join-Path $repoDir 'tracked.cs') $editedContent

    $cmp = $snapService.CompareFileWithSnapshotAsync('main', $repoDir, $takeRes.SnapshotRef, 'tracked.cs', $false).GetAwaiter().GetResult()
    Assert-Check '9.4 CompareFileWithSnapshotAsync shows snapshot vs current diff' (
        $cmp.Succeeded -and
        $cmp.HasDifferences -and
        $cmp.ExistsInSnapshot -and
        $cmp.ExistsOnDisk -and
        $cmp.UnifiedDiff -match 'edited after snapshot'
    ) "ok=$($cmp.Succeeded) diff=$($cmp.HasDifferences) err=$($cmp.ErrorDetail)"

    $cmpBadRef = $snapService.CompareFileWithSnapshotAsync('main', $repoDir, 'HEAD', 'tracked.cs').GetAwaiter().GetResult()
    $cmpTrav = $snapService.CompareFileWithSnapshotAsync('main', $repoDir, $takeRes.SnapshotRef, '../outside.txt').GetAwaiter().GetResult()
    Assert-Check '9.5 CompareFileWithSnapshotAsync refuses invalid ref and traversal' (-not $cmpBadRef.Succeeded -and -not $cmpTrav.Succeeded)

    $defaultReq = [PQShell.Modern.CodeChanges.SafeRestoreRequest]::new()
    $defaultReq.RepoKey = 'main'; $defaultReq.RepoPath = $repoDir; $defaultReq.SnapshotRef = $takeRes.SnapshotRef; $defaultReq.RelativePath = 'tracked.cs'
    $restoreDefault = $snapService.RestoreFileCopyAsync($defaultReq).GetAwaiter().GetResult()
    $workingAfterDefault = [IO.File]::ReadAllText((Join-Path $repoDir 'tracked.cs'))
    Assert-Check '9.6 RestoreFileCopyAsync writes default safe copy without touching working file' (
        $restoreDefault.Succeeded -and
        [IO.File]::Exists($restoreDefault.DestinationPath) -and
        [IO.File]::ReadAllText($restoreDefault.DestinationPath) -ceq $snapOriginalContent -and
        $workingAfterDefault -ceq $editedContent
    ) "ok=$($restoreDefault.Succeeded) dest=$($restoreDefault.DestinationPath) err=$($restoreDefault.ErrorDetail)"

    $explicitDest = Join-Path $scratch 'recovered\tracked-copy.cs'
    $expReq = [PQShell.Modern.CodeChanges.SafeRestoreRequest]::new()
    $expReq.RepoKey = 'main'; $expReq.RepoPath = $repoDir; $expReq.SnapshotRef = $takeRes.SnapshotRef; $expReq.RelativePath = 'tracked.cs'; $expReq.DestinationPath = $explicitDest
    $restoreExp = $snapService.RestoreFileCopyAsync($expReq).GetAwaiter().GetResult()
    $restoreOverwrite = $snapService.RestoreFileCopyAsync($expReq).GetAwaiter().GetResult()
    $badRestoreRef = [PQShell.Modern.CodeChanges.SafeRestoreRequest]::new()
    $badRestoreRef.RepoKey = 'main'; $badRestoreRef.RepoPath = $repoDir; $badRestoreRef.SnapshotRef = 'refs/heads/main'; $badRestoreRef.RelativePath = 'tracked.cs'
    $badRestoreTrav = [PQShell.Modern.CodeChanges.SafeRestoreRequest]::new()
    $badRestoreTrav.RepoKey = 'main'; $badRestoreTrav.RepoPath = $repoDir; $badRestoreTrav.SnapshotRef = $takeRes.SnapshotRef; $badRestoreTrav.RelativePath = '..\outside.txt'
    Assert-Check '9.7 RestoreFileCopyAsync enforces explicit copy, no silent overwrite, ref & traversal refusals' (
        $restoreExp.Succeeded -and
        [IO.File]::ReadAllText($explicitDest) -ceq $snapOriginalContent -and
        -not $restoreOverwrite.Succeeded -and
        $restoreOverwrite.ErrorDetail -match 'will not be overwritten' -and
        -not $snapService.RestoreFileCopyAsync($badRestoreRef).GetAwaiter().GetResult().Succeeded -and
        -not $snapService.RestoreFileCopyAsync($badRestoreTrav).GetAwaiter().GetResult().Succeeded
    )

    # ---- 10: GuardedCommitService safety checks ----
    $commitSvc = [PQShell.Modern.CodeChanges.GuardedCommitService]::new()

    $rNoOpt = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
    $rNoOpt.RepoKey = 'main'; $rNoOpt.RepoPath = $repoDir; $rNoOpt.CommitMessage = 'msg'; $rNoOpt.RelativePaths = [string[]]@('new_note.ps1'); $rNoOpt.ExplicitUserOptIn = $false
    $rNoMsg = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
    $rNoMsg.RepoKey = 'main'; $rNoMsg.RepoPath = $repoDir; $rNoMsg.CommitMessage = '   '; $rNoMsg.RelativePaths = [string[]]@('new_note.ps1'); $rNoMsg.ExplicitUserOptIn = $true
    $rNoFiles = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
    $rNoFiles.RepoKey = 'main'; $rNoFiles.RepoPath = $repoDir; $rNoFiles.CommitMessage = 'msg'; $rNoFiles.RelativePaths = [string[]]@(); $rNoFiles.ExplicitUserOptIn = $true
    $rTrav = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
    $rTrav.RepoKey = 'main'; $rTrav.RepoPath = $repoDir; $rTrav.CommitMessage = 'msg'; $rTrav.RelativePaths = [string[]]@('../escape.txt'); $rTrav.ExplicitUserOptIn = $true

    Assert-Check '10.1 GuardedCommitService refuses missing opt-in, message, paths, and traversal' (
        -not $commitSvc.CommitInspectedFilesAsync($rNoOpt).GetAwaiter().GetResult().Succeeded -and
        -not $commitSvc.CommitInspectedFilesAsync($rNoMsg).GetAwaiter().GetResult().Succeeded -and
        -not $commitSvc.CommitInspectedFilesAsync($rNoFiles).GetAwaiter().GetResult().Succeeded -and
        -not $commitSvc.CommitInspectedFilesAsync($rTrav).GetAwaiter().GetResult().Succeeded
    )

    # Detached HEAD refusal by temporarily detaching HEAD on the reused repo (no working-tree change)
    $origSymRef = (Invoke-Git $repoDir @('symbolic-ref', 'HEAD')) -join ''
    $origHeadSha = (Invoke-Git $repoDir @('rev-parse', 'HEAD')) -join ''
    $null = Invoke-Git $repoDir @('update-ref', '--no-deref', 'HEAD', $origHeadSha)
    try {
        $rDet = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
        $rDet.RepoKey = 'main'; $rDet.RepoPath = $repoDir; $rDet.CommitMessage = 'try'; $rDet.RelativePaths = [string[]]@('new_note.ps1'); $rDet.ExplicitUserOptIn = $true
        $detRes = $commitSvc.CommitInspectedFilesAsync($rDet).GetAwaiter().GetResult()
        Assert-Check '10.2 GuardedCommitService refuses detached HEAD' (-not $detRes.Succeeded -and $detRes.ErrorDetail -match 'detached HEAD') "err=$($detRes.ErrorDetail)"
    }
    finally {
        $null = Invoke-Git $repoDir @('symbolic-ref', 'HEAD', $origSymRef)
    }

    # Explicit scoped commit excludes unrelated modified tracked.cs AND pre-staged staged_other.txt
    Write-Utf8 (Join-Path $repoDir 'staged_other.txt') 'not for this commit'
    $null = Invoke-Git $repoDir @('add', 'staged_other.txt')
    $prevAuthorName = $env:GIT_AUTHOR_NAME; $prevAuthorEmail = $env:GIT_AUTHOR_EMAIL
    $prevCommitName = $env:GIT_COMMITTER_NAME; $prevCommitEmail = $env:GIT_COMMITTER_EMAIL
    $env:GIT_AUTHOR_NAME = 'Test'; $env:GIT_AUTHOR_EMAIL = 'test@example.invalid'
    $env:GIT_COMMITTER_NAME = 'Test'; $env:GIT_COMMITTER_EMAIL = 'test@example.invalid'
    $null = Invoke-Git $repoDir @('config', 'commit.gpgsign', 'false')
    try {
        $rOk = [PQShell.Modern.CodeChanges.GuardedCommitRequest]::new()
        $rOk.RepoKey = 'main'; $rOk.RepoPath = $repoDir; $rOk.CommitMessage = 'CANONR-1046 scoped test'; $rOk.RelativePaths = [string[]]@('new_note.ps1'); $rOk.ExplicitUserOptIn = $true
        $okRes = $commitSvc.CommitInspectedFilesAsync($rOk).GetAwaiter().GetResult()
        $committedFiles = @((Invoke-Git $repoDir @('show', '--name-only', '--format=', 'HEAD')) | Where-Object { $_ })
        $statusAfterCommit = (Invoke-Git $repoDir @('status', '--porcelain')) -join "`n"
        Assert-Check '10.3 GuardedCommitService commits ONLY explicitly selected file on branch' (
            $okRes.Succeeded -and
            $okRes.BranchName.Length -gt 0 -and
            $okRes.CommitHash.Length -ge 4 -and
            ($committedFiles -join ',') -eq 'new_note.ps1' -and
            $statusAfterCommit -match 'staged_other\.txt' -and
            $statusAfterCommit -match 'tracked\.cs'
        ) "ok=$($okRes.Succeeded) err=$($okRes.ErrorDetail) files=$($committedFiles -join ',')"
    }
    finally {
        $env:GIT_AUTHOR_NAME = $prevAuthorName; $env:GIT_AUTHOR_EMAIL = $prevAuthorEmail
        $env:GIT_COMMITTER_NAME = $prevCommitName; $env:GIT_COMMITTER_EMAIL = $prevCommitEmail
    }

    # ---- 14: SafetyNetBoardController (CANONR-1049) ----
    $boardCtrl = [PQShell.Modern.CodeChanges.SafetyNetBoardController]::new($snService, $sfService)
    try {
        $boardCtrl.ApplyBoardSnapshot($boardBefore)
        $sum = $boardCtrl.Summary
        $mainRow = $boardCtrl.Rows | Where-Object { $_.RepoKey -eq 'main' } | Select-Object -First 1
        $extraRow = $boardCtrl.Rows | Where-Object { $_.RepoKey -eq 'extra' } | Select-Object -First 1
        $nobackRow = $boardCtrl.Rows | Where-Object { $_.RepoKey -eq 'noback' } | Select-Object -First 1
        $ghostRow = $boardCtrl.Rows | Where-Object { $_.RepoKey -eq 'ghost' } | Select-Object -First 1
        Assert-Check '14.1 SafetyNetBoard summary counts, non-color badges, ages, and warnings' (
            $sum.TotalCount -eq 4 -and
            $sum.RedCount -eq 1 -and
            $sum.AmberCount -eq 1 -and
            $sum.UnreadableCount -eq 1 -and
            $sum.NotConfiguredCount -eq 1 -and
            $sum.ExtraRepoCount -eq 1 -and
            $sum.SummaryText -match 'Overdue: 1' -and
            $sum.SummaryText -match 'Due soon: 1' -and
            $sum.SummaryText -match 'Unreadable: 1' -and
            $mainRow.FreshnessBadge -eq '[OVERDUE] Stale' -and
            $mainRow.WarningText -match 'Unfinished backup' -and
            $mainRow.CanTakeSnapshot -and
            $extraRow.IsExtraRepo -and
            $extraRow.FreshnessBadge -eq '[WARN] Due soon' -and
            $nobackRow.FreshnessBadge -eq '[--] Not configured' -and
            $nobackRow.WholeBackupAgeText -eq 'Opted out' -and
            $ghostRow.FreshnessBadge -eq '[ERR] Unreadable' -and
            -not $ghostRow.CanTakeSnapshot
        ) "sum=$($sum.SummaryText) main=$($mainRow.FreshnessBadge) extra=$($extraRow.FreshnessBadge) ghost=$($ghostRow.FreshnessBadge)"

        $isTakingDel = [Func[string, bool]]::CreateDelegate([Func[string, bool]], $boardCtrl, $boardCtrl.GetType().GetMethod('IsTakingSnapshot'))
        $progProbe = [SnapshotProgressProbe]::new($isTakingDel, 'main')
        $progressHandler = [EventHandler]::CreateDelegate([EventHandler], $progProbe, $progProbe.GetType().GetMethod('OnStateChanged'))
        $boardCtrl.add_StateChanged($progressHandler)
        $boardSnapRes = $boardCtrl.TakeSnapshotNowAsync('main').GetAwaiter().GetResult()
        $boardCtrl.remove_StateChanged($progressHandler)
        $mainRowAfter = $boardCtrl.Rows | Where-Object { $_.RepoKey -eq 'main' } | Select-Object -First 1
        Assert-Check '14.2 SafetyNetBoard TakeSnapshotNow reports live progress & refreshes badge' (
            $progProbe.SawInFlight -and
            $boardSnapRes.Succeeded -and
            -not $boardCtrl.IsTakingSnapshot('main') -and
            $mainRowAfter.FreshnessBadge -eq '[OK] Fresh' -and
            $boardCtrl.Summary.FreshCount -eq 1 -and
            $boardCtrl.Summary.RedCount -eq 0 -and
            $mainRowAfter.SnapshotAgeText -notmatch '^No snapshot$'
        ) "inFlight=$($progProbe.SawInFlight) ok=$($boardSnapRes.Succeeded) badge=$($mainRowAfter.FreshnessBadge) snapAge=$($mainRowAfter.SnapshotAgeText)"

        $boardCtrl.SeverityFilter = [PQShell.Modern.CodeChanges.FreshnessSeverity]::Unreadable
        $filteredCount = $boardCtrl.Rows.Count
        $filteredKey = if ($filteredCount -eq 1) { $boardCtrl.Rows[0].RepoKey } else { '' }
        $boardCtrl.SeverityFilter = $null
        Assert-Check '14.3 SafetyNetBoard severity filter narrows & restores all rows' (
            $filteredCount -eq 1 -and $filteredKey -eq 'ghost' -and $boardCtrl.Rows.Count -eq 4
        ) "filtered=$filteredCount/$filteredKey restored=$($boardCtrl.Rows.Count)"
    }
    finally {
        $boardCtrl.Dispose()
    }

    # ---- 15: SnapshotTimelineController (CANONR-1049) ----
    $tlCtrl = [PQShell.Modern.CodeChanges.SnapshotTimelineController]::new($snapService)
    try {
        $null = $tlCtrl.LoadRepositoryAsync('main', $repoDir, 10).GetAwaiter().GetResult()
        $tlCtrl.FilePathFilter = 'tracked'
        $tlFiltered = @($tlCtrl.FilteredFiles)
        $tlCtrl.FilePathFilter = ''
        $selectedTracked = $tlCtrl.SelectFilePath('tracked.cs')
        Assert-Check '15.1 SnapshotTimeline lists snapshots & filters file browser' (
            $tlCtrl.Snapshots.Count -ge 1 -and
            $null -ne $tlCtrl.SelectedSnapshot -and
            $tlFiltered.Count -eq 1 -and
            $tlFiltered[0] -eq 'tracked.cs' -and
            $selectedTracked
        ) "snaps=$($tlCtrl.Snapshots.Count) filtered=$($tlFiltered.Count)"

        $cmpRes = $tlCtrl.CompareSelectedWithCurrentAsync().GetAwaiter().GetResult()
        Assert-Check '15.2 SnapshotTimeline compare-with-current populates diff controller' (
            $null -ne $cmpRes -and
            $cmpRes.Succeeded -and
            $cmpRes.HasDifferences -and
            $tlCtrl.HasComparedSelectedFile -and
            $tlCtrl.DiffController.AddedCount -gt 0
        ) "ok=$(if ($null -ne $cmpRes) { $cmpRes.Succeeded } else { 'null' }) added=$($tlCtrl.DiffController.AddedCount)"

        # Force compare-first by re-selecting snapshot to clear prior comparison
        $null = $tlCtrl.SelectSnapshotIndexAsync(0).GetAwaiter().GetResult()
        $null = $tlCtrl.SelectFilePath('tracked.cs')
        $cancelProbe = [FixedRestorePromptProbe]::new($null)
        $promptDelType = [Func[PQShell.Modern.CodeChanges.SnapshotFileDiffResult, string, System.Threading.Tasks.Task[string]]]
        $cancelPrompt = [Delegate]::CreateDelegate($promptDelType, $cancelProbe, $cancelProbe.GetType().GetMethod('PromptAsync'))
        $cancelWf = $tlCtrl.RestoreSelectedCopyAsync($cancelPrompt).GetAwaiter().GetResult()

        $copyDest = Join-Path $scratch 'timeline-recovered\tracked-ui-copy.cs'
        $saveProbe = [FixedRestorePromptProbe]::new($copyDest)
        $savePrompt = [Delegate]::CreateDelegate($promptDelType, $saveProbe, $saveProbe.GetType().GetMethod('PromptAsync'))
        $workingBeforeCopy = [IO.File]::ReadAllText((Join-Path $repoDir 'tracked.cs'))
        $copyWf = $tlCtrl.RestoreSelectedCopyAsync($savePrompt).GetAwaiter().GetResult()
        $overwriteWf = $tlCtrl.RestoreSelectedCopyAsync($savePrompt).GetAwaiter().GetResult()
        $workingAfterCopy = [IO.File]::ReadAllText((Join-Path $repoDir 'tracked.cs'))
        Assert-Check '15.3 SnapshotTimeline Restore Copy enforces compare-first, cancel safety, non-destructive copy & no overwrite' (
            $cancelWf.Cancelled -and
            $cancelWf.ComparedFirst -and
            -not $cancelWf.Succeeded -and
            $copyWf.Succeeded -and
            [IO.File]::Exists($copyDest) -and
            $workingAfterCopy -ceq $workingBeforeCopy -and
            -not $overwriteWf.Succeeded -and
            $overwriteWf.ErrorDetail -match 'will not be overwritten'
        ) "cancel=$($cancelWf.Cancelled)/$($cancelWf.ComparedFirst) copy=$($copyWf.Succeeded) overwrite=$($overwriteWf.Succeeded)"
    }
    finally {
        $tlCtrl.Dispose()
    }

    # ---- 16: GuardedCommitDialogController (CANONR-1049) ----
    $commitDlgCtrlType = [PQShell.Modern.CodeChanges.GuardedCommitDialogController]
    $badDlgMembers = @($commitDlgCtrlType.GetMembers() | Where-Object { $_.Name -match '(?i)(Push|Force|NoVerify|Amend|Reset|Clean)' } | ForEach-Object { $_.Name })
    Assert-Check '16.1 GuardedCommitDialogController exposes no push/force/no-verify/amend/reset/clean' (
        $badDlgMembers.Count -eq 0 -and
        $commitDlgCtrlType::LocalOnlyNoticeText -match 'checked-out branch' -and
        $commitDlgCtrlType::LocalOnlyNoticeText -match 'Never pushes' -and
        $commitDlgCtrlType::LocalOnlyNoticeText -match 'never bypasses git hooks'
    ) "members=$($badDlgMembers -join ',')"

    Write-Utf8 (Join-Path $repoDir 'dlg_include.txt') "include me`n"
    Write-Utf8 (Join-Path $repoDir 'dlg_exclude.txt') "leave me out`n"
    $dlgScan = $scanner.ScanRepositoryAsync('main', $repoDir).GetAwaiter().GetResult()
    $dlgCtrl = [PQShell.Modern.CodeChanges.GuardedCommitDialogController]::new($commitSvc)
    $dlgCtrl.LoadRepository($dlgScan, 'main', $true)
    $canEmptyMsg = $dlgCtrl.CanSubmit
    $dlgCtrl.SelectNone()
    $dlgCtrl.CommitMessage = 'CANONR-1049 dialog test'
    $canNoFiles = $dlgCtrl.CanSubmit
    $null = $dlgCtrl.SetFileSelected('dlg_include.txt', $true)
    $canValid = $dlgCtrl.CanSubmit
    $summaryTxt = $dlgCtrl.SelectionSummaryText
    Assert-Check '16.2 GuardedCommitDialogController disables submit until message + files are non-empty' (
        (-not $canEmptyMsg) -and
        (-not $canNoFiles) -and
        $canValid -and
        $summaryTxt -match '^1 of \d+ file\(s\) selected$'
    ) "emptyMsg=$canEmptyMsg noFiles=$canNoFiles valid=$canValid summary=$summaryTxt"

    $env:GIT_AUTHOR_NAME = 'Test'; $env:GIT_AUTHOR_EMAIL = 'test@example.invalid'
    $env:GIT_COMMITTER_NAME = 'Test'; $env:GIT_COMMITTER_EMAIL = 'test@example.invalid'
    try {
        $dlgCommitRes = $dlgCtrl.SubmitCommitAsync().GetAwaiter().GetResult()
        $dlgCommittedFiles = @((Invoke-Git $repoDir @('show', '--name-only', '--format=', 'HEAD')) | Where-Object { $_ })
        $dlgStatusAfter = (Invoke-Git $repoDir @('status', '--porcelain')) -join "`n"
        Assert-Check '16.3 GuardedCommitDialogController commits only checked files with inline feedback' (
            $dlgCommitRes.Succeeded -and
            ($dlgCommittedFiles -join ',') -eq 'dlg_include.txt' -and
            $dlgStatusAfter -match 'dlg_exclude\.txt' -and
            $dlgCtrl.HasFeedback -and
            (-not $dlgCtrl.FeedbackIsError) -and
            $dlgCtrl.FeedbackMessage -match 'Local only'
        ) "ok=$($dlgCommitRes.Succeeded) files=$($dlgCommittedFiles -join ',') fb=$($dlgCtrl.FeedbackMessage)"
    }
    finally {
        $env:GIT_AUTHOR_NAME = $prevAuthorName; $env:GIT_AUTHOR_EMAIL = $prevAuthorEmail
        $env:GIT_COMMITTER_NAME = $prevCommitName; $env:GIT_COMMITTER_EMAIL = $prevCommitEmail
    }

    # ---- 17: CodeChangesInspectorController & WPF static wiring (CANONR-1049) ----
    $inspCoord = [PQShell.Modern.CodeChanges.CodeChangesCoordinator]::new($scanner, $null, $null, [TimeSpan]::FromSeconds(60), 2)
    $inspRepo = [PQShell.Modern.Data.PortfolioRepoItem]::new(); $inspRepo.Key = 'main'; $inspRepo.Path = $repoDir; $inspRepo.Enabled = $true
    $inspCoord.SetRegisteredRepositories([PQShell.Modern.Data.PortfolioRepoItem[]]@($inspRepo))
    $inspCtrl = [PQShell.Modern.CodeChanges.CodeChangesInspectorController]::new($inspCoord, $snService, $sfService, $commitSvc)
    try {
        $inspCtrl.SafetyNetBoard.ApplyBoardSnapshot($boardBefore)
        $inspCtrl.SetActiveTab([PQShell.Modern.CodeChanges.CodeChangesInspectorTab]::SafetyNet)
        $isSnTab = $inspCtrl.ActiveTabKey -eq 'safety-net'
        $inspCtrl.FocusProject('main')
        $isLiveTab = $inspCtrl.ActiveTabKey -eq 'changes' -and $inspCtrl.SelectedRepoKey -eq 'main'
        $inspCtrl.FocusPass($passItem)
        $passOk = $inspCtrl.HasPassContext -and $inspCtrl.PassPillText -match 'main:CANONR-1044'
        $inspCtrl.ClearPassContext()
        $passCleared = -not $inspCtrl.HasPassContext

        $commitProbe = [CommitDialogRequestProbe]::new('main')
        $commitDel = [EventHandler[PQShell.Modern.CodeChanges.RepoChangeSummary]]::CreateDelegate([EventHandler[PQShell.Modern.CodeChanges.RepoChangeSummary]], $commitProbe, $commitProbe.GetType().GetMethod('OnRequested'))
        $inspCtrl.add_CommitDialogRequested($commitDel)
        $null = $inspCtrl.ScanAllAsync().GetAwaiter().GetResult()
        $reqOk = $inspCtrl.DiffTab.TriggerCommitChangesAsync().GetAwaiter().GetResult()
        $inspCtrl.FocusSafetyNet('extra')
        $snFocused = $inspCtrl.ActiveTabKey -eq 'safety-net' -and $inspCtrl.SelectedRepoKey -eq 'extra'
        $hasProjects = ($inspCtrl.AvailableProjects -contains 'main') -and ($inspCtrl.AvailableProjects -contains 'extra')
        Assert-Check '17.1 CodeChangesInspectorController two-tab switching, focus hooks, pass pill & commit dialog wiring' (
            $isSnTab -and
            $isLiveTab -and
            $passOk -and
            $passCleared -and
            $reqOk -and
            $commitProbe.Matched -and
            $snFocused -and
            $hasProjects
        ) "sn=$isSnTab live=$isLiveTab pass=$passOk/$passCleared req=$reqOk/$($commitProbe.Matched) snF=$snFocused proj=$hasProjects"
    }
    finally {
        $inspCtrl.Dispose()
        $inspCoord.Dispose()
    }

    $boardText = [IO.File]::ReadAllText((Join-Path $codeChangesDir 'SafetyNetBoardControl.cs'))
    $timelineText = [IO.File]::ReadAllText((Join-Path $codeChangesDir 'SnapshotTimelinePane.cs'))
    $commitDlgText = [IO.File]::ReadAllText((Join-Path $codeChangesDir 'GuardedCommitDialog.cs'))
    $inspectorText = [IO.File]::ReadAllText((Join-Path $codeChangesDir 'CodeChangesInspectorView.cs'))
    $wpfWiringOk = (
        $boardText.Contains('KitCommandBar') -and $boardText.Contains('KitChipStrip') -and $boardText.Contains('Take Snapshot Now') -and
        $timelineText.Contains('CodeDiffViewerHost') -and $timelineText.Contains('SaveFileDialog') -and $timelineText.Contains('Restore Copy..') -and
        $commitDlgText.Contains('KitApp.OpenWindow(') -and $commitDlgText.Contains('new WindowSpec(') -and $commitDlgText.Contains('KitTextBox') -and
        $inspectorText.Contains('CodeChangesDiffTabControl') -and $inspectorText.Contains('SafetyNetBoardControl') -and
        $inspectorText.Contains('SnapshotTimelinePane') -and $inspectorText.Contains('GuardedCommitDialog') -and
        $inspectorText.Contains('KitSplit') -and $inspectorText.Contains('KitChipStrip')
    )
    Assert-Check '17.2 Static WPF wiring checks across all four CANONR-1049 UI files' $wpfWiringOk

    # ---- 18: CodeChangesPanelModule & shell/jump/glyph/help wiring (CANONR-1051) ----
    $mapperType = [PQShell.Modern.CodeChanges.CodeChangesStateMapper]
    $navMethods = @([PQShell.Modern.CodeChanges.ICodeChangesNavigator].GetMethods() | ForEach-Object { $_.Name } | Sort-Object)
    $mapperOk = (
        $mapperType::ToTabToken([PQShell.Modern.CodeChanges.CodeChangesInspectorTab]::LiveChanges) -ceq 'changes' -and
        $mapperType::ToTabToken([PQShell.Modern.CodeChanges.CodeChangesInspectorTab]::SafetyNet) -ceq 'safety-net' -and
        $mapperType::ParseTabToken('backups') -eq [PQShell.Modern.CodeChanges.CodeChangesInspectorTab]::SafetyNet -and
        $mapperType::ParseTabToken('unknown') -eq [PQShell.Modern.CodeChanges.CodeChangesInspectorTab]::LiveChanges -and
        $mapperType::ToLayoutModeToken([PQShell.Modern.Surfaces.DiffLayoutPreference]::Auto) -ceq 'auto' -and
        $mapperType::ToLayoutModeToken([PQShell.Modern.Surfaces.DiffLayoutPreference]::SideBySide) -ceq 'side-by-side' -and
        $mapperType::ToLayoutModeToken([PQShell.Modern.Surfaces.DiffLayoutPreference]::Unified) -ceq 'unified' -and
        $mapperType::ParseLayoutModeToken('split') -eq [PQShell.Modern.Surfaces.DiffLayoutPreference]::SideBySide -and
        $mapperType::ParseLayoutModeToken('inline') -eq [PQShell.Modern.Surfaces.DiffLayoutPreference]::Unified -and
        $mapperType::ParseLayoutModeToken('invalid') -eq [PQShell.Modern.Surfaces.DiffLayoutPreference]::Auto -and
        ($navMethods -join ',') -ceq 'FocusPass,FocusProject,FocusSafetyNet'
    )
    Assert-Check '18.1 CodeChangesStateMapper & ICodeChangesNavigator live contract' $mapperOk

    $panelModuleText = [IO.File]::ReadAllText((Join-Path $codeChangesDir 'CodeChangesPanelModule.cs'))
    $panelModuleOk = (
        $panelModuleText.Contains('class CodeChangesPanelModule : IPqPanelModule, ICodeChangesNavigator, IDisposable') -and
        $panelModuleText.Contains('public ICodeChangesFeed Feed => _coordinator;') -and
        $panelModuleText.Contains('WindowKind.SinglePage') -and
        $panelModuleText.Contains('Modal = false') -and
        $panelModuleText.Contains('HelpSurface = HelpTopicKey') -and
        $panelModuleText.Contains('HelpId = HelpTopicKey') -and
        $panelModuleText.Contains('public void FocusProject(') -and
        $panelModuleText.Contains('public void FocusPass(') -and
        $panelModuleText.Contains('public void FocusSafetyNet(') -and
        $panelModuleText.Contains('CodeChangesSettingsChanged') -and
        $panelModuleText.Contains('snapshot-repos.ps1')
    )
    Assert-Check '18.2 CodeChangesPanelModule tear-off, feed, focus & state contract' $panelModuleOk

    $regText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Modules\PqModuleRegistry.cs'))
    $shellText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\ModernShellWindow.cs'))
    $projectsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\ProjectsPanelModule.cs'))
    $passesText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Ui\Panels\RecentPassesPanelModule.cs'))
    $glyphsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Host\PqKitGlyphs.cs'))
    $helpTopicsText = [IO.File]::ReadAllText((Join-Path $modernRoot 'Help\PqContextHelpTopics.cs'))
    $shellWireOk = (
        $regText.Contains('PqSurfaceIds.CodeChanges => codeChangesModule ?? CreateCodeChangesModule') -and
        $regText.Contains('public CodeChangesPanelModule? CodeChangesModule') -and
        $regText.Contains('public ICodeChangesFeed? CodeChangesFeed') -and
        $shellText.Contains('Registry.CodeChangesModule.FocusPass(') -and
        $shellText.Contains('Registry.CodeChangesModule.FocusProject(') -and
        $shellText.Contains('OnCodeChangesFocusRequested') -and
        $projectsText.Contains('projects.code-changes') -and
        $projectsText.Contains('projects.safety-net') -and
        $passesText.Contains('passes.inspect-code-changes') -and
        $passesText.Contains('Inspect Code Changes') -and
        $glyphsText.Contains('["action.snapshot"]') -and
        $glyphsText.Contains('["action.restore-copy"]') -and
        $glyphsText.Contains('["action.commit"]') -and
        $glyphsText.Contains('["action.wrap"]') -and
        $helpTopicsText.Contains('Code Changes & Safety-Net Inspector') -and
        $helpTopicsText.Contains('"live-changes"') -and
        $helpTopicsText.Contains('"pass-filtering"') -and
        $helpTopicsText.Contains('"diff-viewer"') -and
        $helpTopicsText.Contains('"safety-net-board"') -and
        $helpTopicsText.Contains('"snapshot-restore"') -and
        $helpTopicsText.Contains('"guarded-commit"')
    )
    Assert-Check '18.3 Registry, shell, Observatory, Projects, RecentPasses, glyphs & F1 help wiring' $shellWireOk
}
finally {
    $env:PQSHELL_FILEDO_DISABLE = $savedFileDoDisable
    if (-not $KeepScratch -and [IO.Directory]::Exists($scratch)) {
        try {
            Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
        }
        catch {
            # Ignore locked DLL on cleanup; temp path is unique.
        }
    }
}

$clock.Stop()
$summary = 'pqshell-code-changes: {0} check(s), {1} passed, {2} failed, {3:N2} s' -f $script:cases, ($script:cases - $script:failed), $script:failed, $clock.Elapsed.TotalSeconds
Write-Host $summary
if ($script:failed -gt 0) { exit 1 }
exit 0
