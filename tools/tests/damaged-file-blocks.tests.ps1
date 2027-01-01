# Offline cases for damaged DO classification, literal paths, Git, syntax, compile,
# isolated portfolio preview and real catalog writes. Only the generated fixture is removed.
# CANONR-1403: the entry gate (refuse whole files, allow the rest with a reminder),
# the sweep unblocking of a downstream BlockByOtherTask chain, the read-only quiz-list
# advisory (text and -Json), and the doctor warning.
$ErrorActionPreference = 'Stop'
$catalog = Join-Path $PSScriptRoot '../harness/spec_catalog'
$cli = Join-Path $catalog 'check-damaged-file-blocks.ps1'
. (Join-Path $catalog '_damaged-file-blocks.ps1')
$scratch = Join-Path $PSScriptRoot ("../../temp/CANONR-1402/" + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $scratch 'fixture'
$vars = @('SZA_PROJECT_ROOT','SZA_PROFILE_PATH','SZA_PORTFOLIO_ROOT','SZA_DAMAGED_BLOCKS_STUB','FILEDO_CLI_DISABLE','SZA_SPEC_CATALOG_DIR','SZA_SKIP_RELEASE_QUEUE','SZA_PQ_NO_PROJECTION','SZA_TICKET_PROGRAM_TRACE')
$saved = @{}
foreach ($key in $vars) { $saved[$key] = [Environment]::GetEnvironmentVariable($key) }

function Assert-Case($Ok, $Name) {
    if (!$Ok) { throw "FAIL $Name" }
    Write-Host "PASS $Name"
}

function Add-CaseTicket($Id, $Note, $Body, $Status = 'BlockQuestions') {
    $file = "PLAN/${Id}_repair.md"
    $row = @{ id=$Id; file=$file; name='repair'; status=$Status; statusNote=$Note
        created='2026-12-01'; updated='2026-12-02 10:00'; priority=50 }
    [IO.File]::AppendAllText($ledger, ($row | ConvertTo-Json -Compress) + "`n")
    $spec = "# $Id`n`n**Status:** $Status`n**Status note:** $Note`n**Created:** 2026-12-01`n`n## 1. Problem`n`n$Body`n"
    [IO.File]::WriteAllText((Join-Path $repo $file), $spec.Replace("`n","`r`n"))
}

try {
    $env:SZA_PROJECT_ROOT = $repo
    $env:SZA_PROFILE_PATH = $null
    $env:SZA_PORTFOLIO_ROOT = $scratch
    $env:SZA_SPEC_CATALOG_DIR = $null
    $env:SZA_SKIP_RELEASE_QUEUE = '1'
    $env:SZA_PQ_NO_PROJECTION = '1'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:SZA_DAMAGED_BLOCKS_STUB = $null
    $null = [IO.Directory]::CreateDirectory((Join-Path $repo 'PLAN/archive'))
    $ledger = Join-Path $repo 'PLAN/spec-catalog.jsonl'
    $profile = @{
        schema = 1
        paths = @{ specsDir='PLAN'; specArchiveDir='PLAN/archive'; journal='PLAN/spec-catalog.jsonl'
            journalArchive='PLAN/spec-catalog-archive.jsonl'; releasesDir='docs/releases' }
        grammar = @{ ticketIdPattern='^CASEAA-\d{4}$'; ticketIdDisplay='CASEAA-XXXX'
            specFilePattern='^PLAN/(?:archive/)?CASEAA-\d{4}_[a-z0-9-]+\.md$' }
        probes = @{enabled=$false; scanRoots=@()}
        commands = @{compileCheck='exit 9'}
    }
    [IO.File]::WriteAllText((Join-Path $repo '.sza-profile.json'), ($profile | ConvertTo-Json -Depth 5))
    [IO.File]::WriteAllText((Join-Path $scratch 'repos.json'), (@{repos=@(@{key='one';path=$repo;enabled=$true})} | ConvertTo-Json -Depth 4))
    $action = 'Restore damaged source file app.ps1'
    Assert-Case ((Test-DamagedFileDoAction "DO: $action") -and (Test-DamagedFileDoAction 'Recover clobbered files')) 'repair actions'
    foreach ($target in 'phone data','store account','release console','money','switch','device files','sign-in') {
        Assert-Case (!(Test-DamagedFileDoAction "Restore corrupted $target")) "exclude $target"
    }
    $names = @(Get-DamagedFileDoPaths $repo @('Repair `src/a.ps1` and "my app.json"', 'src\a.ps1, ../outside.xml https://example.org/a.ps1'))
    Assert-Case (($names -join ',') -ceq 'src/a.ps1,my app.json') "contained paths: $names"

    Assert-Case ((Test-DamagedFileDiskState $repo @('../outside.ps1') 'exit 0').state -eq 'still-damaged') 'outside probe'
    $app = Join-Path $repo 'app.ps1'
    [IO.File]::WriteAllText($app, 'Write-Output 1')
    git -C $repo init -q
    git -C $repo add -- app.ps1
    git -C $repo -c user.email=fixture@example.invalid -c user.name=Fixture -c commit.gpgsign=false commit -qm initial
    if ($LASTEXITCODE) { throw 'Fixture Git setup failed' }
    $probe = @{ RepoRoot=$repo; Paths=@('app.ps1') }
    Assert-Case ((Test-DamagedFileDiskState @probe -NoCompile).evidence -eq 'clean-vs-head') 'tracked source'
    $env:SZA_DAMAGED_BLOCKS_STUB = '{"exitCode":0}'
    foreach ($pair in @(
        @('broken.ps1','if ('), @('broken.xml','<tag>'), @('broken.json','{'),
        @('empty.txt',''), @('binary.txt',"a`0b"), @('loss.txt',"a$([char]0xfffd)b")
    )) {
        [IO.File]::WriteAllText((Join-Path $repo $pair[0]), $pair[1])
        Assert-Case ((Test-DamagedFileDiskState $repo @($pair[0]) 'exit 0').state -eq 'still-damaged') "reject $($pair[0])"
    }
    Assert-Case ((Test-DamagedFileDiskState $repo @('missing.cs') 'exit 0').state -eq 'still-damaged') 'missing'
    [IO.File]::WriteAllText($app, 'Write-Output 42')
    Assert-Case ((Test-DamagedFileDiskState @probe -NoCompile).state -eq 'unverified') 'dirty offline'
    Assert-Case ((Test-DamagedFileDiskState $repo @() -NoCompile).state -eq 'unverified') 'pathless offline'
    Assert-Case ((Test-DamagedFileDiskState @probe -CompileCommand 'exit 9').evidence -eq 'compile-pass') 'stub pass'
    $env:SZA_DAMAGED_BLOCKS_STUB = '{"exitCode":1}'
    Assert-Case ((Test-DamagedFileDiskState $repo @() 'exit 0').evidence -eq 'compile-failed') 'stub fail'
    $env:SZA_DAMAGED_BLOCKS_STUB = '{"timedOut":true,"exitCode":0}'
    Assert-Case ((Test-DamagedFileDiskState $repo @() 'exit 0').state -eq 'unverified') 'timeout cannot prove recovery'
    $env:SZA_DAMAGED_BLOCKS_STUB = $null
    Assert-Case ((Test-DamagedFileDiskState $repo @() 'exit 0').state -eq 'whole') 'real child exit'
    [IO.File]::WriteAllText($app, 'Write-Output 1')
    Add-CaseTicket CASEAA-0001 "DO: $action" "### Owner inputs`n- **Related tickets:** none"
    Add-CaseTicket CASEAA-0002 "DO: $action; Q: Which option?" "### 3.3 Owner inputs`n- **DO:** $action`n- **DO:** Sign in`n- **APPROVE:** Upload"
    Add-CaseTicket CASEAA-0003 'DO: Sign in' "### Questions (v1, 2026-12-02)`n- DO: $action`n- Q: Which account?"
    $first = Join-Path $repo 'PLAN/CASEAA-0001_repair.md'
    $before = [IO.File]::ReadAllText($first)
    $snapshot = [IO.File]::ReadAllText($ledger)
    $dry = & $cli -AllRepos -Json -DryRun -NoCompile
    $rows = $dry | ConvertFrom-Json
    Assert-Case ($LASTEXITCODE -eq 0 -and $rows.Count -eq 3 -and $rows[0].repo -eq 'one' -and
        $rows[0].action -eq 'would-move' -and $rows[1].action -eq 'partial-cleared' -and $rows[2].action -eq 'partial-cleared' -and
        [IO.File]::ReadAllText($ledger) -ceq $snapshot -and [IO.File]::ReadAllText($first) -ceq $before) 'portfolio preview'
    # CANONR-1525: in write mode `program` the change made under the catalog lock is not handed to the program.
    $null = [IO.Directory]::CreateDirectory((Join-Path $scratch 'tickets'))
    [IO.File]::WriteAllText((Join-Path $scratch 'tickets/mode.json'), '{"projects":{"one":{"pick":"files","write":"program"}}}')
    $env:SZA_TICKET_PROGRAM_TRACE = Join-Path $scratch 'asked.txt'
    $out = & $cli -Json -NoCompile
    Assert-Case ($LASTEXITCODE -eq 0 -and ($out | ConvertFrom-Json)[0].action -eq 'moved') 'apply catalog changes'
    Assert-Case (![IO.File]::Exists($env:SZA_TICKET_PROGRAM_TRACE)) 'no request while the lock is held'
    $null = & (Join-Path $catalog 'update.ps1') -Id CASEAA-0003 -Priority 51 *>&1
    Assert-Case ([IO.File]::ReadAllText($env:SZA_TICKET_PROGRAM_TRACE).Trim() -ceq 'fallback no-answer') 'the program is asked once the lock is free'
    [IO.Directory]::Delete((Join-Path $scratch 'tickets'), $true)
    $env:SZA_TICKET_PROGRAM_TRACE = $null
    $records = [IO.File]::ReadAllLines($ledger) | ConvertFrom-Json
    $full = [IO.File]::ReadAllText($first)
    $mixed = [IO.File]::ReadAllText((Join-Path $repo 'PLAN/CASEAA-0002_repair.md'))
    Assert-Case ($records[0].status -eq 'Partial' -and $full -match '### Disk re-check' -and $full -match ' - done ' -and $full -notmatch '(?<!\r)\n') 'full move and CRLF'
    Assert-Case ($records[1].status -eq 'BlockQuestions' -and $mixed.Contains("$action - done ") -and
        $mixed.Contains("Sign in`r`n- **APPROVE:** Upload") -and $mixed.Contains('Q: Which option?')) 'mixed gate'
    $again = & $cli -Json -NoCompile
    Assert-Case ($again -eq '[]') 'completed DOs stay closed'
    Add-CaseTicket CASEAA-0004 "DO: $action; DO: Restore mangled source files" '### Owner inputs'
    $check = & $cli -Id CASEAA-0004 -NoCompile -Json | ConvertFrom-Json
    Assert-Case ($check.state -eq 'unverified') 'named DO cannot clear pathless DO'

    # CANONR-1403: the entry gate refuses a damaged-file DO whose files are whole on disk.
    $gate = Join-Path $catalog 'check-block-note.ps1'
    Add-CaseTicket CASEAA-0010 "DO: $action" '### Owner inputs' 'Draft'
    Add-CaseTicket CASEAA-0011 'DO: Restore damaged source file gone.ps1' '### Owner inputs' 'Draft'
    Add-CaseTicket CASEAA-0012 'DO: Sign in to the console' '### Owner inputs' 'Draft'
    Add-CaseTicket CASEAA-0030 "DO: $action" '### Owner inputs'
    $refusedNote = & $gate -Id CASEAA-0010 -NewStatus BlockQuestions -StatusNote "DO: $action" -NoteSupplied 2>&1
    Assert-Case ($LASTEXITCODE -eq 1 -and ($refusedNote -join "`n") -match 'already whole on disk') 'gate refuses whole files'
    $passNote = & $gate -Id CASEAA-0011 -NewStatus BlockQuestions -StatusNote 'DO: Restore damaged source file gone.ps1' -NoteSupplied 2>&1
    Assert-Case ($LASTEXITCODE -eq 0 -and ($passNote -join "`n") -match 'temp/CASEAA-0011/') 'gate passes damaged files with reminder'
    $quietNote = & $gate -Id CASEAA-0012 -NewStatus BlockQuestions -StatusNote 'DO: Sign in to the console' -NoteSupplied 2>&1
    Assert-Case ($LASTEXITCODE -eq 0 -and !(($quietNote -join "`n") -match 'backup')) 'gate ignores a non-damaged DO'

    # CANONR-1403: the quiz-list advisory is read-only and carries the diskCheck field.
    $quizScript = Join-Path $PSScriptRoot '../../tools/harness/portfolio/quiz-list.ps1'
    $pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
    $ledgerBeforeQuiz = [IO.File]::ReadAllText($ledger)
    $specBeforeQuiz = [IO.File]::ReadAllText((Join-Path $repo 'PLAN/CASEAA-0030_repair.md'))
    $quizText = @(& $pwshExe -NoProfile -File $quizScript -Project $repo)
    Assert-Case (($quizText -join "`n") -match 'disk-check:.*whole on disk') 'quiz-list advisory'
    $quizJson = ((@(& $pwshExe -NoProfile -File $quizScript -Project $repo -Json)) -join "`n") | ConvertFrom-Json
    $quizRow = @($quizJson | Where-Object { $_.id -ceq 'CASEAA-0030' })
    Assert-Case ($quizRow.Count -eq 1 -and [string]$quizRow[0].diskCheck -match 'whole on disk') 'quiz-list diskCheck field'
    Assert-Case ([IO.File]::ReadAllText($ledger) -ceq $ledgerBeforeQuiz -and
        [IO.File]::ReadAllText((Join-Path $repo 'PLAN/CASEAA-0030_repair.md')) -ceq $specBeforeQuiz) 'quiz-list writes nothing'

    # CANONR-1403: the doctor warns on whole-on-disk damaged-file waits without writing.
    $portfolioLib = Join-Path $PSScriptRoot '../../tools/harness/portfolio/lib'
    foreach ($libFile in @('paths.ps1','events.ps1','delivery.ps1','registry.ps1','queue-file.ps1','health.ps1','picker.ps1','agents.ps1','ledger-watch.ps1','doctor.ps1')) {
        . (Join-Path $portfolioLib $libFile)
    }
    Add-CaseTicket CASEAA-0031 'DO: Sign in' "### Questions (v1, 2026-12-02)`n- DO: $action"
    Add-CaseTicket CASEAA-0032 "DO: $action" "### 3.3 Owner inputs`n- **DO:** Restore damaged source file gone.ps1"
    $doctorOut = [Collections.Generic.List[string]]::new()
    Test-PqDoctorRepo @{key='one'; path=$repo} $doctorOut $null $null @{timedOut=$false; code=0; stdout=''; stderr=''}
    $doctorText = $doctorOut -join "`n"
    Assert-Case ($doctorText -match 'WARN one damaged-file-do' -and $doctorText -match 'CASEAA-0030' -and
        $doctorText -match 'CASEAA-0031' -and $doctorText -notmatch 'CASEAA-0032') 'doctor warns whole files including spec block'
    # CANONR-1403: sweep -DryRun reports would-move without writing, -AllRepos runs the
    # damaged-file re-check once across repos (no duplicate child output), and -Sweep moves
    # the stale BlockQuestions root to Partial before evaluating downstream BlockByOtherTask.
    Add-CaseTicket CASEAA-0021 "DO: $action" '### Owner inputs'
    Add-CaseTicket CASEAA-0022 'Blocker: CASEAA-0021' '**Depends on:** CASEAA-0021' 'BlockByOtherTask'
    $sweep = Join-Path $catalog 'block-links.ps1'
    $ledgerBeforeSweep = [IO.File]::ReadAllText($ledger)
    $allDryOut = @(& $pwshExe -NoProfile -File $sweep -Sweep -AllRepos -DryRun *>&1 | ForEach-Object { "$_" })
    $allDryHits = @($allDryOut | Where-Object { $_ -match '^block-links: damaged-file: one CASEAA-0021 would-move \(clean-vs-head\)$' })
    Assert-Case ($LASTEXITCODE -eq 0 -and $allDryHits.Count -eq 1 -and
        [IO.File]::ReadAllText($ledger) -ceq $ledgerBeforeSweep) 'sweep -AllRepos -DryRun re-checks once without writing'
    $dailyWatch = Join-Path $PSScriptRoot '../../tools/daily-watch.ps1'
    $dwState = Join-Path $scratch 'dw-state.json'
    $dwOut = (@(& $pwshExe -NoProfile -File $dailyWatch -StatePath $dwState -StoreStatePath (Join-Path $scratch 'st.json') `
        -SkipStoreWatch -SkipForumWatch -SkipReleaseProbe -SkipExternalBlocks -Offline -DryRun -Json 2>&1 |
        Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n")
    $dwObj = ($dwOut.Substring($dwOut.IndexOf('{'))) | ConvertFrom-Json
    Assert-Case ($dwObj.steps.damagedBlocks.unblockedTickets -ge 1 -and
        @($dwObj.alerts | Where-Object { $_.kind -ceq 'damaged-file-unblocked' }).Count -eq 1) 'daily-watch offline surfaces unblocked waits'
    $sweepOut = @(& $sweep -Sweep 6>&1 | ForEach-Object { "$_" })
    Assert-Case ($LASTEXITCODE -eq 0) 'sweep exits 0'
    $final = [IO.File]::ReadAllLines($ledger) | ConvertFrom-Json
    $blockerState = (@($final | Where-Object { $_.id -ceq 'CASEAA-0021' }) | Select-Object -First 1).status
    $waiterState = (@($final | Where-Object { $_.id -ceq 'CASEAA-0022' }) | Select-Object -First 1).status
    Assert-Case ($blockerState -ceq 'Partial' -and $waiterState -ceq 'BlockByOtherTask' -and
        ($sweepOut -join "`n") -match 'CASEAA-0022 stays blocked: CASEAA-0021 is Partial') "sweep unblocks stale root before chain check (blocker=$blockerState waiter=$waiterState)"

    # Keep the malformed-id fixture after the sweep: Write-Catalog refuses any write while INVALID sits in the ledger.
    Add-CaseTicket INVALID "DO: $action" '### Owner inputs'
    $refused = Join-Path $repo 'PLAN/INVALID_repair.md'
    $unmarked = [IO.File]::ReadAllText($refused)
    $savedError = [Console]::Error
    try {
        $messages = [IO.StringWriter]::new()
        [Console]::SetError($messages)
        $failure = & $cli -Id INVALID -NoCompile -Json
        Assert-Case ($LASTEXITCODE -eq 1 -and ($failure | ConvertFrom-Json).action -eq 'failed' -and
            [IO.File]::ReadAllText($refused) -ceq $unmarked) 'refused update restores original'
        & $cli -Id CASEAA-0999 -Json
        Assert-Case ($LASTEXITCODE -eq 2) 'unknown ticket'
    } finally {
        [Console]::SetError($savedError)
        $messages.Dispose()
    }
    Write-Host 'PASS damaged-file blocks'
} finally {
    foreach ($key in $vars) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    if ([IO.Directory]::Exists($scratch)) {
        foreach ($item in [IO.Directory]::EnumerateFiles($scratch, '*', 'AllDirectories')) {
            [IO.File]::SetAttributes($item, [IO.FileAttributes]::Normal)
        }
        [IO.Directory]::Delete($scratch,$true)
    }
}
