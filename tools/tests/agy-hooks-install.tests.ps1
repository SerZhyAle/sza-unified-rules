#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for templates/agy-hooks.json, tools/lib/agy-hooks.ps1, tools/install-agy-hooks.ps1,
    check 10 of tools/check-rules.ps1, and Sync-AgyPluginManifest of deploy.ps1 (CANONR-1431).

.DESCRIPTION
    Exercises everything against scratch directories and stub files (never modifies the live
    ~/.gemini/config/plugins/sza/hooks.json):
      1. Get-SzaAgyHookToolNames extracts the exact pretool set from hooks/agy-hook.cjs and
         Test-SzaAgyHooksConfig passes on templates/agy-hooks.json.
      2. Negative cases: old matcher missing call_mcp_tool, synthetic dispatcher routes
         (name ===, array.includes(name), switch/case), ignored comments, invalid regex,
         missing hook script path, and missing PreToolUse entry.
      3. tools/install-agy-hooks.ps1 CLI lifecycle (missing -Check, stale -Check, -DryRun,
         apply UTF-8 no BOM, idempotent second apply, clean -Check, drifted timeout,
         stale template refused, missing template/dispatcher/empty HomeDir exit 2).
      4. Test-AgyHooksTemplate lifted from tools/check-rules.ps1 passes on valid template
         and fails naming missing tool on stale template.
      5. Sync-AgyPluginManifest lifted from deploy.ps1 syncs missing/stale hooks.json,
         keeps current untouched, and respects -Skip and absent plugin.json.

    Exit codes: 0 all passed; 1 assertion failed.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$libPath = Join-Path $repoRoot 'tools\lib\agy-hooks.ps1'
$installPath = Join-Path $repoRoot 'tools\install-agy-hooks.ps1'
$templatePath = Join-Path $repoRoot 'templates\agy-hooks.json'
$dispatcherPath = Join-Path $repoRoot 'hooks\agy-hook.cjs'
$checkRulesPath = Join-Path $repoRoot 'tools\check-rules.ps1'
$deployPath = Join-Path $repoRoot 'deploy.ps1'
$utf8 = [Text.UTF8Encoding]::new($false)

. $libPath

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-agy-hooks-install-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $scratch -Force
$script:run = 0
$script:failed = 0

function Write-Utf8([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try {
        & $Body
        Write-Host "PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "FAIL  $Name - $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Get-AstFunctionText([string]$FilePath, [string]$FunctionName) {
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$null, [ref]$errors)
    if (@($errors).Count -gt 0) { throw "parse errors in ${FilePath}: $(@($errors) -join '; ')" }
    $fn = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $FunctionName }, $true))
    if ($fn.Count -ne 1) { throw "expected exactly 1 definition of $FunctionName in $FilePath, found $($fn.Count)" }
    return $fn[0].Extent.Text
}

try {
    Test-Case '1. real agy-hook.cjs tool names and templates/agy-hooks.json pass' {
        $tools = @(Get-SzaAgyHookToolNames -DispatcherPath $dispatcherPath)
        $want = @('call_mcp_tool', 'edit_file', 'read_file', 'run_command', 'write_file')
        Assert-That (($tools -join ',') -ceq ($want -join ',')) "got '$($tools -join ',')', want '$($want -join ',')'"
        $problems = @(Test-SzaAgyHooksConfig -HooksJsonPath $templatePath -DispatcherPath $dispatcherPath -RepoRoot $repoRoot)
        Assert-That ($problems.Count -eq 0) "unexpected problems: $($problems -join '; ')"
        $tplObj = [IO.File]::ReadAllText($templatePath, $utf8) | ConvertFrom-Json
        $stopEntries = @($tplObj.'sza-canon'.Stop | Where-Object { $_.command -match 'agy-hook\.cjs["'']?\s+stop\b' })
        Assert-That ($stopEntries.Count -eq 1) "expected 1 Stop entry invoking agy-hook.cjs stop, got $($stopEntries.Count)"
    }

    Test-Case '2. negative matcher, synthetic routes, ignored comments, invalid regex, missing script' {
        $oldHooks = Join-Path $scratch 'old-hooks.json'
        $tplText = [IO.File]::ReadAllText($templatePath, $utf8)
        Write-Utf8 $oldHooks ($tplText.Replace('edit_file|write_file|read_file|run_command|call_mcp_tool', 'edit_file|write_file|read_file|run_command'))
        $pOld = @(Test-SzaAgyHooksConfig -HooksJsonPath $oldHooks -DispatcherPath $dispatcherPath)
        Assert-That ($pOld.Count -eq 1 -and $pOld[0] -match '\bcall_mcp_tool\b') "old matcher result: $($pOld -join '; ')"

        $synJs = Join-Path $scratch 'syn-agy-hook.cjs'
        Write-Utf8 $synJs @'
if (mode === 'pretool') {
  // if (name === 'fake_comment_tool') allow();
  /* if (name === 'fake_block_comment_tool') allow(); */
  const note = "if (name === 'edit_file')";
  if (name === 'run_workflow' || 'read_file' === name) { return; }
  if (['new_arr_tool', 'write_file'].includes(name)) { return; }
  switch (name) {
    case 'new_sw_tool':
      break;
  }
}
'@
        $synTools = @(Get-SzaAgyHookToolNames -DispatcherPath $synJs)
        Assert-That (($synTools -join ',') -ceq 'edit_file,new_arr_tool,new_sw_tool,read_file,run_workflow,write_file') "synthetic tools: $($synTools -join ',')"
        $pSyn = @(Test-SzaAgyHooksConfig -HooksJsonPath $templatePath -DispatcherPath $synJs)
        Assert-That ($pSyn.Count -eq 1 -and $pSyn[0] -match 'new_arr_tool' -and $pSyn[0] -match 'new_sw_tool' -and $pSyn[0] -match 'run_workflow') "synthetic check: $($pSyn -join '; ')"

        $badRx = Join-Path $scratch 'bad-rx.json'
        Write-Utf8 $badRx ($tplText.Replace('edit_file|write_file|read_file|run_command|call_mcp_tool', '[unclosed'))
        $pRx = @(Test-SzaAgyHooksConfig -HooksJsonPath $badRx -DispatcherPath $dispatcherPath)
        Assert-That ($pRx.Count -ge 1 -and ($pRx -join '; ') -match 'invalid PreToolUse matcher regex') "bad regex: $($pRx -join '; ')"

        $noPtu = Join-Path $scratch 'no-ptu.json'
        Write-Utf8 $noPtu '{"sza-canon":{"SessionStart":[{"type":"command","command":"pwsh -File ./hooks/session-start.ps1"}]}}'
        $pNoPtu = @(Test-SzaAgyHooksConfig -HooksJsonPath $noPtu -DispatcherPath $dispatcherPath)
        Assert-That ($pNoPtu.Count -eq 1 -and $pNoPtu[0] -match 'no PreToolUse entry invokes agy-hook\.cjs pretool') "no pretool: $($pNoPtu -join '; ')"

        $missRoot = Join-Path $scratch 'empty-repo'
        $null = New-Item -ItemType Directory -Path $missRoot -Force
        $pMiss = @(Test-SzaAgyHooksConfig -HooksJsonPath $templatePath -DispatcherPath $dispatcherPath -RepoRoot $missRoot)
        Assert-That (($pMiss -join '; ') -match 'missing hook script' -and ($pMiss -join '; ') -match 'hooks/agy-hook\.cjs') "missing script: $($pMiss -join '; ')"

        $missStop = Join-Path $scratch 'miss-stop.json'
        Write-Utf8 $missStop ($tplText.Replace('"Stop": [', '"Stop": [{"type":"command","command":"node \"./hooks/missing-stop.cjs\"","timeout":10},'))
        $pStop = @(Test-SzaAgyHooksConfig -HooksJsonPath $missStop -DispatcherPath $dispatcherPath -RepoRoot $repoRoot)
        Assert-That (($pStop -join '; ') -match 'missing hook script' -and ($pStop -join '; ') -match 'hooks/missing-stop\.cjs') "missing stop script: $($pStop -join '; ')"
    }

    Test-Case '3. install-agy-hooks.ps1 lifecycle, stale-template refusal, and exit codes' {
        $fakeHome = Join-Path $scratch 'fake-home'
        $target = Join-Path $fakeHome '.gemini/config/plugins/sza/hooks.json'
        $staleTpl = Join-Path $scratch 'stale-tpl.json'
        $badJsonTpl = Join-Path $scratch 'bad-json.json'
        $emptyJs = Join-Path $scratch 'empty-hook.cjs'
        $tplText = [IO.File]::ReadAllText($templatePath, $utf8)
        Write-Utf8 $staleTpl ($tplText.Replace('|call_mcp_tool', ''))
        Write-Utf8 $badJsonTpl '{broken'
        Write-Utf8 $emptyJs 'console.log("no pretool");'

        $driver = Join-Path $scratch 'run-cli.ps1'
        Write-Utf8 $driver @'
param($Install, $HomeDir, $Target, $GoodTpl, $StaleTpl, $BadJsonTpl, $EmptyJs, $Dispatcher, $MissingPath)
$ErrorActionPreference = 'Continue'
function Run-Step([string]$Tag, [hashtable]$ArgsMap) {
    $out = (& $Install @ArgsMap *>&1 | ForEach-Object { "$_" }) -join ' || '
    [pscustomobject]@{ tag = $Tag; code = $LASTEXITCODE; out = $out }
}
$rows = @()
$rows += Run-Step 'check_missing' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'dry_create' @{ DryRun = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += [pscustomobject]@{ tag = 'dry_no_file'; code = $(if (Test-Path -LiteralPath $Target) { 1 } else { 0 }); out = '' }
$rows += Run-Step 'apply_create' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'check_clean' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'apply_idem' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
[IO.File]::WriteAllText($Target, ([IO.File]::ReadAllText($StaleTpl)), [Text.UTF8Encoding]::new($false))
$rows += Run-Step 'check_stale' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'apply_stale' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
[IO.File]::WriteAllText($Target, ([IO.File]::ReadAllText($GoodTpl)).Replace('"timeout": 10', '"timeout": 99'), [Text.UTF8Encoding]::new($false))
$rows += Run-Step 'check_timeout' @{ Check = $true; HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'refuse_stale_tpl' @{ TargetPath = $Target; TemplatePath = $StaleTpl; DispatcherPath = $Dispatcher }
$rows += [pscustomobject]@{ tag = 'stale_tpl_untouched'; code = $(if (([IO.File]::ReadAllText($Target)).Contains('"timeout": 99')) { 0 } else { 1 }); out = '' }
$rows += Run-Step 'bad_empty_home' @{ HomeDir = ''; TemplatePath = $GoodTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'bad_missing_tpl' @{ HomeDir = $HomeDir; TemplatePath = $MissingPath; DispatcherPath = $Dispatcher }
$rows += Run-Step 'bad_missing_disp' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $MissingPath }
$rows += Run-Step 'bad_json_tpl' @{ HomeDir = $HomeDir; TemplatePath = $BadJsonTpl; DispatcherPath = $Dispatcher }
$rows += Run-Step 'bad_empty_disp' @{ HomeDir = $HomeDir; TemplatePath = $GoodTpl; DispatcherPath = $EmptyJs }
$rows | ConvertTo-Json -Compress -Depth 4
'@
        $rawOut = (& pwsh -NoProfile -File $driver `
            -Install $installPath -HomeDir $fakeHome -Target $target `
            -GoodTpl $templatePath -StaleTpl $staleTpl -BadJsonTpl $badJsonTpl `
            -EmptyJs $emptyJs -Dispatcher $dispatcherPath -MissingPath (Join-Path $scratch 'none.json') 2>&1) -join "`n"
        $results = $rawOut | ConvertFrom-Json
        $byTag = @{}
        foreach ($r in $results) { $byTag[$r.tag] = $r }

        Assert-That ($byTag['check_missing'].code -eq 1 -and $byTag['check_missing'].out -match 'missing file') "check_missing: $($byTag['check_missing'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['dry_create'].code -eq 0 -and $byTag['dry_no_file'].code -eq 0) "dry_create: $($byTag['dry_create'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_create'].code -eq 0 -and (Test-Path -LiteralPath $target)) "apply_create: $($byTag['apply_create'] | ConvertTo-Json -Compress)"
        $bytes = [IO.File]::ReadAllBytes($target)
        Assert-That (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'BOM written to installed hooks.json'
        Assert-That ($byTag['check_clean'].code -eq 0) "check_clean: $($byTag['check_clean'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_idem'].code -eq 0 -and $byTag['apply_idem'].out -match 'changed=0') "apply_idem: $($byTag['apply_idem'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['check_stale'].code -eq 1 -and $byTag['check_stale'].out -match 'call_mcp_tool') "check_stale: $($byTag['check_stale'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['apply_stale'].code -eq 0) "apply_stale: $($byTag['apply_stale'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['check_timeout'].code -eq 1 -and $byTag['check_timeout'].out -match 'differs from template') "check_timeout: $($byTag['check_timeout'] | ConvertTo-Json -Compress)"
        Assert-That ($byTag['refuse_stale_tpl'].code -eq 1 -and $byTag['stale_tpl_untouched'].code -eq 0) "refuse_stale_tpl: $($byTag['refuse_stale_tpl'] | ConvertTo-Json -Compress)"
        foreach ($tag in 'bad_empty_home', 'bad_missing_tpl', 'bad_missing_disp', 'bad_json_tpl', 'bad_empty_disp') {
            Assert-That ($byTag[$tag].code -eq 2) "${tag}: expected exit 2, got $($byTag[$tag].code) ($($byTag[$tag].out))"
        }
    }

    Test-Case '4. check-rules.ps1 Test-AgyHooksTemplate passes good and flags stale template' {
        $fnText = Get-AstFunctionText -FilePath $checkRulesPath -FunctionName 'Test-AgyHooksTemplate'
        . ([scriptblock]::Create($fnText))
        function Test-SzaFileDoPath { param([string]$Path, [string]$PathType = 'Any') Test-Path -LiteralPath $Path -PathType $PathType }

        $okProblems = @(Test-AgyHooksTemplate -RepoRoot $repoRoot)
        Assert-That ($okProblems.Count -eq 0) "real repo problems: $($okProblems -join '; ')"

        $staleRepo = Join-Path $scratch 'stale-repo'
        $tplText = [IO.File]::ReadAllText($templatePath, $utf8)
        Write-Utf8 (Join-Path $staleRepo 'templates/agy-hooks.json') ($tplText.Replace('|call_mcp_tool', ''))
        Write-Utf8 (Join-Path $staleRepo 'hooks/agy-hook.cjs') ([IO.File]::ReadAllText($dispatcherPath, $utf8))
        Write-Utf8 (Join-Path $staleRepo 'hooks/session-start.ps1') '# stub'
        Write-Utf8 (Join-Path $staleRepo 'tools/lib/agy-hooks.ps1') ([IO.File]::ReadAllText($libPath, $utf8))
        $badProblems = @(Test-AgyHooksTemplate -RepoRoot $staleRepo)
        Assert-That ($badProblems.Count -eq 1 -and $badProblems[0] -match 'call_mcp_tool') "stale repo problems: $($badProblems -join '; ')"
    }

    Test-Case '5. deploy.ps1 Sync-AgyPluginManifest syncs hooks.json when missing or stale, respects -Skip and absent plugin.json' {
        $fnText = Get-AstFunctionText -FilePath $deployPath -FunctionName 'Sync-AgyPluginManifest'
        . ([scriptblock]::Create($fnText))
        function Test-SzaFileDoPath { param([string]$Path, [string]$PathType = 'Any') Test-Path -LiteralPath $Path -PathType $PathType }

        $fakeRoot = Join-Path $scratch 'deploy-root'
        $agyDir = Join-Path $scratch 'agy-plugin'
        $tplText = [IO.File]::ReadAllText($templatePath, $utf8)
        Write-Utf8 (Join-Path $fakeRoot '.claude-plugin/plugin.json') '{"name":"sza","version":"2026.1229.9"}'
        Write-Utf8 (Join-Path $fakeRoot 'CANON_VERSION') '2026.12.29.9'
        Write-Utf8 (Join-Path $fakeRoot 'templates/agy-hooks.json') $tplText

        $absentRes = Sync-AgyPluginManifest -Root $fakeRoot -AgyPluginDir $agyDir 6>$null
        Assert-That ($absentRes -eq 'absent') "expected absent, got $absentRes"

        Write-Utf8 (Join-Path $agyDir 'plugin.json') '{"name":"sza","version":"2026.1229.1"}'
        $skipRes = Sync-AgyPluginManifest -Root $fakeRoot -AgyPluginDir $agyDir -Skip 6>$null
        Assert-That ($skipRes -eq 'skipped' -and -not (Test-Path -LiteralPath (Join-Path $agyDir 'hooks.json'))) "expected skipped without creating hooks.json, got $skipRes"

        $sync1 = Sync-AgyPluginManifest -Root $fakeRoot -AgyPluginDir $agyDir 6>$null
        $dstHooks = Join-Path $agyDir 'hooks.json'
        Assert-That ($sync1 -eq 'synced' -and (Test-Path -LiteralPath $dstHooks)) "sync1 failed: $sync1"
        Assert-That (([IO.File]::ReadAllText($dstHooks, $utf8)) -match 'call_mcp_tool') 'synced hooks.json missing call_mcp_tool'

        Write-Utf8 $dstHooks ($tplText.Replace('|call_mcp_tool', ''))
        $all2 = @(Sync-AgyPluginManifest -Root $fakeRoot -AgyPluginDir $agyDir 6>&1)
        $res2 = @($all2 | Where-Object { $_ -is [string] }) | Select-Object -Last 1
        Assert-That ($res2 -eq 'synced' -and (([IO.File]::ReadAllText($dstHooks, $utf8)) -match 'call_mcp_tool')) 'stale hooks.json was not overwritten'

        $all3 = @(Sync-AgyPluginManifest -Root $fakeRoot -AgyPluginDir $agyDir 6>&1)
        $txt3 = (@($all3 | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData }) -join "`n")
        Assert-That ($txt3 -notmatch 'synced Antigravity sza hooks\.json') "current hooks.json should not rewrite: $txt3"
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
if ($script:failed -gt 0) {
    Write-Host "agy-hooks-install: FAILED ($($script:failed) of $($script:run) failed)" -ForegroundColor Red
    exit 1
}
Write-Host "agy-hooks-install: OK ($($script:run) cases)" -ForegroundColor Green
exit 0
