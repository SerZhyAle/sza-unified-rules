#requires -Version 7.0
<#
.SYNOPSIS
    Fast targeted tests for CANONR-0762 (robot passes get filedo MCP under strict trial mode):
    the trial MCP config builder in batch/_trial-mcp.ps1 and static AST/wiring checks on
    run-spec-queue.ps1 and vibe-acp-pass.ps1.

      1. Test-TrialFileDoOnPath detects filedo.exe/filedo.cmd on a scratch PATH, ignores a directory
         named filedo, and returns false on empty or absent PATH.
      2. filedo on PATH without a repo .mcp.json writes <runDir>/<id>.filedo-mcp.json with the exact
         stdio `filedo mcp` server entry and returns that single path.
      3. filedo on PATH with a repo .mcp.json keeps the repo config first and appends the generated
         filedo config second without modifying .mcp.json.
      4. When repo .mcp.json already declares a `filedo` server (case-insensitive), no duplicate
         filedo config is written or appended.
      5. When filedo is absent from PATH, the resolver returns only repo .mcp.json (or empty when
         absent) and writes no file.
      6. Malformed repo .mcp.json fails soft (still includes repo .mcp.json and filedo config); an
         unwritable RunDir fails soft (keeps repo .mcp.json and reports write-failed without throwing).
      7. AST parse and static wiring checks on run-spec-queue.ps1 and vibe-acp-pass.ps1.

    Every case runs in-process against throwaway folders; nothing starts a model or touches user config.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
$harness = Join-Path $SourceRoot 'tools/harness'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('canonr0762-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $scratch | Out-Null

. (Join-Path $harness 'batch/_trial-mcp.ps1')

$binWithFileDo = Join-Path $scratch 'bin-filedo'
$binEmpty = Join-Path $scratch 'bin-empty'
$binDirOnly = Join-Path $scratch 'bin-dir-only'
New-Item -ItemType Directory -Path $binWithFileDo, $binEmpty, (Join-Path $binDirOnly 'filedo.exe') | Out-Null
Set-Content -LiteralPath (Join-Path $binWithFileDo 'filedo.cmd') -Value "@echo off`r`nexit /b 0`r`n" -Encoding ascii

try {
    Test-Case 'Test-TrialFileDoOnPath detects executable, ignores directories, and handles empty PATH' {
        Assert-That (Test-TrialFileDoOnPath -PathEnv $binWithFileDo) 'filedo.cmd on PATH was not detected'
        Assert-That (Test-TrialFileDoOnPath -PathEnv ("$binEmpty;" + '"' + $binWithFileDo + '"')) 'quoted PATH entry was not detected'
        Assert-That (-not (Test-TrialFileDoOnPath -PathEnv $binEmpty)) 'empty bin dir falsely reported filedo'
        Assert-That (-not (Test-TrialFileDoOnPath -PathEnv $binDirOnly)) 'a directory named filedo.exe falsely matched'
        Assert-That (-not (Test-TrialFileDoOnPath -PathEnv '')) 'empty PATH falsely matched'
    }

    Test-Case 'filedo on PATH with no repo .mcp.json writes per-ticket filedo-mcp.json' {
        $repo = Join-Path $scratch 'repo-no-mcp'
        $runDir = Join-Path $repo 'temp/spec-queue'
        New-Item -ItemType Directory -Path $repo | Out-Null
        $r = Resolve-TrialMcpConfigs -RepoRoot $repo -RunDir $runDir -TicketId 'T0001' -PathEnv $binWithFileDo
        Assert-That ($r.filedoAdded -and $r.reason -ceq 'added') "unexpected result: added=$($r.filedoAdded) reason=$($r.reason)"
        Assert-That (@($r.configs).Count -eq 1) "expected 1 config, got $(@($r.configs).Count)"
        $expectedFile = Join-Path $runDir 'T0001.filedo-mcp.json'
        Assert-That ($r.configs[0] -ceq $expectedFile -and $r.filedoFile -ceq $expectedFile) "unexpected file path: $($r.configs[0])"
        Assert-That (Test-Path -LiteralPath $expectedFile -PathType Leaf) 'filedo-mcp.json was not written'
        $raw = [IO.File]::ReadAllText($expectedFile)
        Assert-That ($raw -notmatch "[\r\n]") 'generated MCP config spans multiple lines'
        $doc = $raw | ConvertFrom-Json
        Assert-That ($doc.mcpServers.filedo.type -ceq 'stdio') "type=$($doc.mcpServers.filedo.type)"
        Assert-That ($doc.mcpServers.filedo.command -ceq 'filedo') "command=$($doc.mcpServers.filedo.command)"
        Assert-That ((@($doc.mcpServers.filedo.args) -join ',') -ceq 'mcp') "args=$(@($doc.mcpServers.filedo.args) -join ',')"
        Assert-That ($doc.mcpServers.filedo.alwaysLoad -is [bool] -and $doc.mcpServers.filedo.alwaysLoad) "alwaysLoad=$($doc.mcpServers.filedo.alwaysLoad)"
    }

    Test-Case 'filedo on PATH with repo .mcp.json returns repo config first and filedo second without editing .mcp.json' {
        $repo = Join-Path $scratch 'repo-with-mcp'
        $runDir = Join-Path $repo 'temp/spec-queue'
        New-Item -ItemType Directory -Path $repo | Out-Null
        $repoMcp = Join-Path $repo '.mcp.json'
        $orig = '{"mcpServers":{"maestro":{"type":"stdio","command":"maestro","args":["mcp"]}}}'
        [IO.File]::WriteAllText($repoMcp, $orig, [Text.UTF8Encoding]::new($false))

        $r = Resolve-TrialMcpConfigs -RepoRoot $repo -RunDir $runDir -TicketId 'T0002' -PathEnv $binWithFileDo
        Assert-That ($r.filedoAdded -and $r.reason -ceq 'added') "reason=$($r.reason)"
        Assert-That (@($r.configs).Count -eq 2) "expected 2 configs, got $(@($r.configs).Count)"
        Assert-That ($r.configs[0] -ceq $repoMcp) "first config was not repo .mcp.json: $($r.configs[0])"
        Assert-That ($r.configs[1] -ceq (Join-Path $runDir 'T0002.filedo-mcp.json')) "second config mismatch: $($r.configs[1])"
        Assert-That ([IO.File]::ReadAllText($repoMcp) -ceq $orig) 'repo .mcp.json was modified'
    }

    Test-Case 'repo .mcp.json already defining filedo (case-insensitive) wins and writes no duplicate file' {
        $repo = Join-Path $scratch 'repo-defines-filedo'
        $runDir = Join-Path $repo 'temp/spec-queue'
        New-Item -ItemType Directory -Path $repo | Out-Null
        $repoMcp = Join-Path $repo '.mcp.json'
        [IO.File]::WriteAllText($repoMcp, '{"mcpServers":{"FileDO":{"type":"stdio","command":"custom-filedo","args":["mcp"]}}}', [Text.UTF8Encoding]::new($false))

        $r = Resolve-TrialMcpConfigs -RepoRoot $repo -RunDir $runDir -TicketId 'T0003' -PathEnv $binWithFileDo
        Assert-That (-not $r.filedoAdded -and $r.reason -ceq 'repo-defines-filedo') "unexpected result: added=$($r.filedoAdded) reason=$($r.reason)"
        Assert-That (@($r.configs).Count -eq 1 -and $r.configs[0] -ceq $repoMcp) "configs=$($r.configs -join ', ')"
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $runDir 'T0003.filedo-mcp.json'))) 'duplicate filedo-mcp.json was written'
    }

    Test-Case 'filedo absent from PATH keeps repo .mcp.json or empty list and writes no file' {
        $repoWith = Join-Path $scratch 'repo-no-filedo-with-mcp'
        $runWith = Join-Path $repoWith 'temp/spec-queue'
        New-Item -ItemType Directory -Path $repoWith | Out-Null
        $repoMcp = Join-Path $repoWith '.mcp.json'
        [IO.File]::WriteAllText($repoMcp, '{"mcpServers":{"other":{"command":"x"}}}', [Text.UTF8Encoding]::new($false))

        $r1 = Resolve-TrialMcpConfigs -RepoRoot $repoWith -RunDir $runWith -TicketId 'T0004' -PathEnv $binEmpty
        Assert-That (-not $r1.filedoAdded -and $r1.reason -ceq 'filedo-not-on-path') "r1 reason=$($r1.reason)"
        Assert-That (@($r1.configs).Count -eq 1 -and $r1.configs[0] -ceq $repoMcp) "r1 configs=$($r1.configs -join ', ')"
        Assert-That (-not (Test-Path -LiteralPath $runWith)) 'runDir was created when filedo was absent'

        $repoWithout = Join-Path $scratch 'repo-no-filedo-no-mcp'
        New-Item -ItemType Directory -Path $repoWithout | Out-Null
        $r2 = Resolve-TrialMcpConfigs -RepoRoot $repoWithout -RunDir (Join-Path $repoWithout 'temp/spec-queue') -TicketId 'T0005' -PathEnv ''
        Assert-That (-not $r2.filedoAdded -and $r2.reason -ceq 'filedo-not-on-path') "r2 reason=$($r2.reason)"
        Assert-That (@($r2.configs).Count -eq 0) "r2 configs count=$(@($r2.configs).Count)"
    }

    Test-Case 'malformed .mcp.json and unwritable RunDir both fail soft without throwing' {
        $repoBadJson = Join-Path $scratch 'repo-bad-json'
        New-Item -ItemType Directory -Path $repoBadJson | Out-Null
        $badMcp = Join-Path $repoBadJson '.mcp.json'
        [IO.File]::WriteAllText($badMcp, '{ not valid json', [Text.UTF8Encoding]::new($false))
        $r1 = Resolve-TrialMcpConfigs -RepoRoot $repoBadJson -RunDir (Join-Path $repoBadJson 'temp/spec-queue') -TicketId 'T0006' -PathEnv $binWithFileDo
        Assert-That ($r1.filedoAdded -and @($r1.configs).Count -eq 2 -and $r1.configs[0] -ceq $badMcp) 'malformed .mcp.json did not fail soft'

        $repoBlocked = Join-Path $scratch 'repo-blocked-rundir'
        New-Item -ItemType Directory -Path $repoBlocked | Out-Null
        $repoMcp = Join-Path $repoBlocked '.mcp.json'
        [IO.File]::WriteAllText($repoMcp, '{"mcpServers":{}}', [Text.UTF8Encoding]::new($false))
        $blockingFile = Join-Path $repoBlocked 'not-a-dir'
        [IO.File]::WriteAllText($blockingFile, 'x', [Text.UTF8Encoding]::new($false))
        $r2 = Resolve-TrialMcpConfigs -RepoRoot $repoBlocked -RunDir $blockingFile -TicketId 'T0007' -PathEnv $binWithFileDo
        Assert-That (-not $r2.filedoAdded -and $r2.reason -like 'write-failed:*') "expected write-failed, got $($r2.reason)"
        Assert-That (@($r2.configs).Count -eq 1 -and $r2.configs[0] -ceq $repoMcp) 'repo .mcp.json was dropped on write failure'
    }

    Test-Case 'run-spec-queue.ps1 and vibe-acp-pass.ps1 parse cleanly and wire _trial-mcp.ps1' {
        foreach ($rel in @('batch/_trial-mcp.ps1', 'batch/run-spec-queue.ps1', 'portfolio/vibe-acp-pass.ps1')) {
            $full = Join-Path $harness $rel
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$null, [ref]$errors)
            Assert-That ($errors.Count -eq 0) "$rel has $($errors.Count) syntax error(s)"
        }
        $runnerText = [IO.File]::ReadAllText((Join-Path $harness 'batch/run-spec-queue.ps1'))
        Assert-That ($runnerText.Contains("_trial-mcp.ps1")) 'run-spec-queue.ps1 does not dot-source _trial-mcp.ps1'
        Assert-That ($runnerText.Contains('Resolve-TrialMcpConfigs')) 'run-spec-queue.ps1 does not call Resolve-TrialMcpConfigs'
        Assert-That ($runnerText.Contains('--mcp-config=')) 'run-spec-queue.ps1 does not guard template --mcp-config='
    }
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host ("trial-mcp: {0} case(s), {1} passed, {2} failed" -f $run, $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
