#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for CANONR-1214: pq doctor PQShell freshness line and PQShell Modern build stamp / stale-build warning.

.DESCRIPTION
    Runs over throwaway directories and a throwaway portfolio root in temp; never touches the real
    delivery folder or portfolio registry.

      1. Format-PqShellFreshnessLine / Get-PqShellFreshness: NOTE when no panel exe is installed,
         PASS when installed exes are newer than source (ignoring bin/obj/tmp/packages), WARN naming
         the stale exe, newest source file, and publish command when modern or legacy source is newer.
      2. Invoke-PqDoctor integration: emits the pqshell line and increments WARN count when an
         installed panel exe is older than checkout source; 0 WARN when up to date.
      3. PQShell Modern AboutDialogModel.EvaluatePanelFreshness, AboutDialogModel.BuildSnapshot,
         and DoctorController.BuildSummary: build stamp formatting, fresh vs stale detection,
         warning text, status segment, and pqshell doctor hint.
      4. ModernShellWindow.cs and DoctorReportsAboutDialogs.cs wire build stamp, stale status cue,
         and once-at-start warning notification.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$HarnessRoot = Join-Path $SourceRoot 'tools\harness'
$PortfolioLib = Join-Path $HarnessRoot 'portfolio\lib'
$ModernRoot = Join-Path $HarnessRoot 'portfolio\gui\modern'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Equal($Actual, $Expected, [string]$Label) {
    if ($Actual -cne $Expected) { throw "$Label`: expected '$Expected', got '$Actual'" }
}
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Write-Utf8([string]$Path, [string]$Text, [datetime]$UtcTime = [datetime]::MinValue) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    if ($UtcTime -ne [datetime]::MinValue) {
        [IO.File]::SetLastWriteTimeUtc($Path, $UtcTime)
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pq-canonr1214-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($scratch)

$savedPortfolioRoot = $env:SZA_PORTFOLIO_ROOT
$savedClaudeConfig = $env:SZA_CLAUDE_CONFIG
$savedDeliveryRoot = $env:SZA_DELIVERY_ROOT
$savedHarnessRoot = $env:SZA_HARNESS_ROOT

. (Join-Path $PortfolioLib 'paths.ps1')
. (Join-Path $PortfolioLib 'events.ps1')
. (Join-Path $PortfolioLib 'delivery.ps1')
. (Join-Path $PortfolioLib 'registry.ps1')
. (Join-Path $PortfolioLib 'queue-file.ps1')
. (Join-Path $PortfolioLib 'health.ps1')
. (Join-Path $PortfolioLib 'picker.ps1')
. (Join-Path $PortfolioLib 'agents.ps1')
. (Join-Path $PortfolioLib 'ledger-watch.ps1')
. (Join-Path $PortfolioLib 'doctor.ps1')

try {
    Run-Case '1 Format-PqShellFreshnessLine reports NOTE, PASS, and WARN for modern and legacy panels' {
        $fakeHarness = Join-Path $scratch 'fake-harness'
        $modernSrc = Join-Path $fakeHarness 'portfolio\gui\modern'
        $legacySrc = Join-Path $fakeHarness 'portfolio\gui\src'
        $delivery = Join-Path $scratch 'delivery'
        [void][IO.Directory]::CreateDirectory($delivery)

        $tOld = [datetime]::new(2026, 12, 26, 1, 30, 0, [DateTimeKind]::Utc)
        $tMid = [datetime]::new(2026, 12, 26, 2, 0, 0, [DateTimeKind]::Utc)
        $tNew = [datetime]::new(2026, 12, 26, 3, 0, 0, [DateTimeKind]::Utc)
        $tIgnored = [datetime]::new(2026, 12, 26, 5, 0, 0, [DateTimeKind]::Utc)

        Write-Utf8 (Join-Path $modernSrc 'Ui\Sample.cs') '// sample' $tOld
        Write-Utf8 (Join-Path $modernSrc 'obj\Generated.cs') '// ignored' $tIgnored
        Write-Utf8 (Join-Path $modernSrc 'tmp\Temp.cs') '// ignored' $tIgnored
        Write-Utf8 (Join-Path $legacySrc 'MainForm.vb') "' sample" $tOld

        # Missing exes -> NOTE
        $lineNote = Format-PqShellFreshnessLine -HarnessRoot $fakeHarness -DeliveryRoot $delivery
        Assert-That ($lineNote -cmatch '^NOTE pqshell - no installed PQShellModern\.exe or PQShell\.exe') "expected NOTE, got: $lineNote"

        # Installed modern exe newer than real source (ignoring obj/tmp) -> PASS
        $modernExe = Join-Path $delivery 'PQShellModern.exe'
        Write-Utf8 $modernExe 'exe' $tMid
        $linePass = Format-PqShellFreshnessLine -HarnessRoot $fakeHarness -DeliveryRoot $delivery
        Assert-That ($linePass -cmatch '^PASS pqshell - PQShellModern\.exe \(.+\) up to date with source$') "expected PASS, got: $linePass"

        # Source edited after exe -> WARN naming file and publish command
        Write-Utf8 (Join-Path $modernSrc 'Ui\Sample.cs') '// updated' $tNew
        $lineWarnModern = Format-PqShellFreshnessLine -HarnessRoot $fakeHarness -DeliveryRoot $delivery
        Assert-That ($lineWarnModern -cmatch '^WARN pqshell - PQShellModern\.exe \(.+\) is older than source \(.+, Ui/Sample\.cs\) - run modern/build\.ps1 publish -Configuration Release$') "expected modern WARN, got: $lineWarnModern"

        # Legacy exe also stale -> WARN lists both
        $legacyExe = Join-Path $delivery 'PQShell.exe'
        Write-Utf8 $legacyExe 'exe' $tOld
        Write-Utf8 (Join-Path $legacySrc 'MainForm.vb') "' updated" $tNew
        $lineWarnBoth = Format-PqShellFreshnessLine -HarnessRoot $fakeHarness -DeliveryRoot $delivery
        Assert-That ($lineWarnBoth -cmatch 'PQShellModern\.exe' -and $lineWarnBoth -cmatch 'PQShell\.exe' -and $lineWarnBoth -cmatch 'build\.ps1 publish -Configuration Release') "expected both stale in WARN, got: $lineWarnBoth"
    }

    Run-Case '2 Invoke-PqDoctor emits pqshell WARN when installed exe is stale and PASS when fresh' {
        $port = Join-Path $scratch 'doctor-port'
        $repo = Join-Path $scratch 'doctor-repo'
        $delivery = Join-Path $scratch 'doctor-delivery'
        [void][IO.Directory]::CreateDirectory($port)
        [void][IO.Directory]::CreateDirectory($delivery)

        $canonDigestInfo = Get-PqCanonDigestInfo $SourceRoot
        Write-Utf8 (Join-Path $repo '.sza-canon.json') (ConvertTo-Json -InputObject ([ordered]@{
            schemaVersion = '1.0'
            canon = [ordered]@{ version = '2026.12.26.1'; coreDigest = $canonDigestInfo.digest; model = 'reference' }
            overlay = 'A'
            ledgerShape = 'jsonl'
        }) -Depth 4)
        Write-Utf8 (Join-Path $repo '.sza-profile.json') '{"version":"1"}'
        Write-Utf8 (Join-Path $repo 'r0.ps1') '# stub'
        Write-Utf8 (Join-Path $repo 'PLAN\spec-catalog.jsonl') ''
        Write-Utf8 (Join-Path $port 'repos.json') (ConvertTo-Json -InputObject ([ordered]@{
            schemaVersion = '1.0'
            repos = @([ordered]@{ key = 'alpha'; path = $repo; enabled = $true; maxWorkers = 1; concurrent = $false; role = 'product'; permissionMode = 'bypassPermissions'; rank = 10 })
        }) -Depth 5)
        Write-Utf8 (Join-Path $port 'PORTFOLIO_QUEUE.md') "## 1`n"

        $env:SZA_PORTFOLIO_ROOT = $port
        $env:SZA_CLAUDE_CONFIG = Join-Path $scratch 'missing-claude.json'
        $env:SZA_DELIVERY_ROOT = $delivery

        $startStub = {
            param($Repo)
            return [pscustomobject]@{
                poll = { @{ code = 0; stdout = ''; stderr = ''; timedOut = $false; ms = 1 } }
                kill = { }
            }
        }

        # Stale installed modern exe (old timestamp in 2020)
        $modernExe = Join-Path $delivery 'PQShellModern.exe'
        Write-Utf8 $modernExe 'old' ([datetime]::new(2020, 1, 1, 0, 0, 0, [DateTimeKind]::Utc))
        $ecStale = -1
        $staleLines = @(Invoke-PqDoctor -MaxParallel 1 -StartValidate $startStub -ExitCode ([ref]$ecStale))
        Assert-Equal $ecStale 0 'doctor exit code with stale warning'
        Assert-That (@($staleLines | Where-Object { $_ -cmatch '^WARN pqshell - PQShellModern\.exe' }).Count -eq 1) "expected WARN pqshell line, got: $($staleLines -join ' | ')"
        Assert-That ($staleLines[-1] -cmatch '1 WARN$') "expected 1 WARN in summary, got: $($staleLines[-1])"

        # Fresh installed modern exe (future timestamp)
        Write-Utf8 $modernExe 'new' ([datetime]::UtcNow.AddHours(2))
        $ecFresh = -1
        $freshLines = @(Invoke-PqDoctor -MaxParallel 1 -StartValidate $startStub -ExitCode ([ref]$ecFresh))
        Assert-Equal $ecFresh 0 'doctor exit code when fresh'
        Assert-That (@($freshLines | Where-Object { $_ -cmatch '^PASS pqshell - PQShellModern\.exe' }).Count -eq 1) "expected PASS pqshell line, got: $($freshLines -join ' | ')"
        Assert-That ($freshLines[-1] -cmatch '0 WARN$') "expected 0 WARN in summary, got: $($freshLines[-1])"
    }

    Run-Case '3 AboutDialogModel.EvaluatePanelFreshness, BuildSnapshot, and DoctorController pqshell hint' {
        $idsPath = Join-Path $ModernRoot 'Dialogs\OperationalDialogIds.cs'
        $modelPath = Join-Path $ModernRoot 'Dialogs\DoctorReportsAboutModel.cs'
        $checkoutPath = Join-Path $ModernRoot 'Data\PqCheckout.cs'
        $idsSrc = [IO.File]::ReadAllText($idsPath)
        $modelSrc = [IO.File]::ReadAllText($modelPath)
        $checkoutSrc = [IO.File]::ReadAllText($checkoutPath)
        $stub = @"
namespace PQShell.Modern.Data
{
    public static class FilePortfolioDataService
    {
        public static string StripAnsi(string s) => s ?? string.Empty;
    }
}
"@
        if (-not ([System.Management.Automation.PSTypeName]'PQShell.Modern.Dialogs.AboutDialogModel').Type) {
            Add-Type -TypeDefinition ($modelSrc + "`n" + ($idsSrc -replace '(?m)^(#nullable\b|using\s+[^;]+;)\s*$', '') + "`n" + ($checkoutSrc -replace '(?m)^(#nullable\b|using\s+[^;]+;)\s*$', '') + "`n" + $stub)
        }

        $srcDir = Join-Path $scratch 'cs-src'
        $tExe = [datetime]::new(2026, 12, 26, 1, 37, 0, [DateTimeKind]::Utc)
        $tSrcNew = [datetime]::new(2026, 12, 26, 2, 47, 0, [DateTimeKind]::Utc)
        $tSrcOld = [datetime]::new(2026, 12, 26, 1, 0, 0, [DateTimeKind]::Utc)
        $fakeExe = Join-Path $scratch 'PQShellModern.exe'
        Write-Utf8 $fakeExe 'exe' $tExe
        Write-Utf8 (Join-Path $srcDir 'Ui\NewSpecAndRegisterDialogs.cs') '// new' $tSrcNew
        Write-Utf8 (Join-Path $srcDir 'obj\Ignored.cs') '// obj' ([datetime]::new(2026, 12, 26, 9, 0, 0, [DateTimeKind]::Utc))

        $staleRes = [PQShell.Modern.Dialogs.AboutDialogModel]::EvaluatePanelFreshness($fakeExe, $srcDir)
        Assert-That $staleRes.IsStale 'expected stale when source is newer than exe'
        Assert-That ($staleRes.BuildStamp -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$') "unexpected BuildStamp: $($staleRes.BuildStamp)"
        Assert-Equal $staleRes.NewestSourceRelativePath 'Ui/NewSpecAndRegisterDialogs.cs' 'newest source rel path'
        Assert-That ($staleRes.WarningText -match 'modern/build\.ps1 publish -Configuration Release') "missing publish hint in WarningText: $($staleRes.WarningText)"
        Assert-That ($staleRes.StatusSegmentText -match '^Build: .+ \(stale\)$') "unexpected StatusSegmentText: $($staleRes.StatusSegmentText)"

        $snapStale = [PQShell.Modern.Dialogs.AboutDialogModel]::BuildSnapshot('2026.12.26.1', $SourceRoot, (Join-Path $scratch 'no-guide.md'), $fakeExe, $srcDir)
        Assert-That $snapStale.IsStale 'BuildSnapshot must expose IsStale'
        Assert-Equal $snapStale.BuildStamp $staleRes.BuildStamp 'BuildSnapshot BuildStamp'
        Assert-Equal $snapStale.FreshnessNote $staleRes.WarningText 'BuildSnapshot FreshnessNote'

        # Make source older than exe -> fresh
        Write-Utf8 (Join-Path $srcDir 'Ui\NewSpecAndRegisterDialogs.cs') '// old' $tSrcOld
        $freshRes = [PQShell.Modern.Dialogs.AboutDialogModel]::EvaluatePanelFreshness($fakeExe, $srcDir)
        Assert-That (-not $freshRes.IsStale) 'expected fresh when exe is newer than source (ignoring obj/)'
        Assert-Equal $freshRes.WarningText '' 'fresh WarningText must be empty'
        Assert-That ($freshRes.StatusSegmentText -match '^Build: \d{4}-\d{2}-\d{2} \d{2}:\d{2}$') "unexpected fresh StatusSegmentText: $($freshRes.StatusSegmentText)"

        # DoctorController recognizes WARN pqshell and includes publish hint
        $docSummary = [PQShell.Modern.Dialogs.DoctorController]::BuildSummary("WARN pqshell - PQShellModern.exe (2026-12-26 01:37) is older than source", 0)
        Assert-Equal $docSummary.WarnCount 1 'DoctorController WarnCount'
        Assert-That ($docSummary.NextStep -match 'modern/build\.ps1 publish -Configuration Release') "DoctorController missing pqshell hint: $($docSummary.NextStep)"
    }

    Run-Case '4 ModernShellWindow and DoctorReportsAboutDialogs wire build stamp and once-at-start stale warning' {
        $shellText = [IO.File]::ReadAllText((Join-Path $ModernRoot 'Ui\ModernShellWindow.cs'))
        Assert-That ($shellText.Contains('EvaluatePanelFreshness()')) 'ModernShellWindow must call EvaluatePanelFreshness()'
        Assert-That ($shellText.Contains('_staleBuildWarned')) 'ModernShellWindow must guard startup warning to fire once'
        Assert-That ($shellText.Contains('window.Session.Notify(_panelFreshness.WarningText, Tone.Warning)')) 'ModernShellWindow must notify once on startup when stale'
        Assert-That ($shellText.Contains('_panelFreshness.StatusSegmentText')) 'ModernShellWindow.BuildStatusLine must include StatusSegmentText'

        $aboutText = [IO.File]::ReadAllText((Join-Path $ModernRoot 'Ui\DoctorReportsAboutDialogs.cs'))
        Assert-That ($aboutText.Contains('new ReportLine("Build", snap.BuildStamp)')) 'AboutDialog ReportDialog must show Build line'
        Assert-That ($aboutText.Contains('BuildKitAboutModel') -and $aboutText.Contains('KitAboutView.CreateCustomPage') -and $aboutText.Contains('snap.BuildStamp')) 'AboutDialog WindowSpec must show Build stamp via KitAboutView'
        Assert-That ($aboutText.Contains('snap.FreshnessNote') -and $aboutText.Contains('Build (stale)')) 'AboutDialog WindowSpec must show stale freshness note when stale'
    }
}
finally {
    $env:SZA_PORTFOLIO_ROOT = $savedPortfolioRoot
    $env:SZA_CLAUDE_CONFIG = $savedClaudeConfig
    $env:SZA_DELIVERY_ROOT = $savedDeliveryRoot
    $env:SZA_HARNESS_ROOT = $savedHarnessRoot
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch kept: $scratch" }
}

Write-Host ("pqshell-freshness tests: {0} run, {1} passed, {2} failed" -f $run, $passed, $failed)
exit $(if ($failed -eq 0) { 0 } else { 1 })
