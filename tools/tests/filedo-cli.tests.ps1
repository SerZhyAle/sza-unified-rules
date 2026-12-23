#requires -Version 7.0
<#
.SYNOPSIS
    Fast tests for tools/harness/lib/filedo-cli.ps1 (CANONR-0463).

.DESCRIPTION
    Verifies capability probing, single-file & directory SHA-256 hashing, copy, move,
    permanent delete, zip creation (plain and -IncludeRoot), text-info, replace-text,
    process detection, wait helpers, archive entry listing and reading, non-ASCII names
    under an OEM console, friction/FixHint/JSONL logging, and native fallback under
    FILEDO_CLI_DISABLE=1 inside an isolated temporary directory.

    Exit codes: 0 all passed; 1 assertion failed; 2 helper missing.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$global:LASTEXITCODE = 0

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$helperPath = Join-Path $repoRoot 'tools\harness\lib\filedo-cli.ps1'
if (-not (Test-Path -LiteralPath $helperPath -PathType Leaf)) {
    Write-Host 'filedo-cli.tests: MISSING helper tools/harness/lib/filedo-cli.ps1' -ForegroundColor Yellow
    exit 2
}

. $helperPath

$script:pass = 0
$script:fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        $script:pass++
        Write-Host "  PASS  $Name"
    } else {
        $script:fail++
        Write-Host "  FAIL  $Name  $Detail" -ForegroundColor Red
    }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-filedo-cli-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$savedDisable = $env:FILEDO_CLI_DISABLE
$savedLog = $env:FILEDO_CLI_FRICTION_LOG
$savedStatsLog = $env:FILEDO_CLI_STATS_LOG
$statsLog = Join-Path $scratch 'stats.jsonl'
Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
Remove-Item Env:FILEDO_CLI_FRICTION_LOG -ErrorAction SilentlyContinue
$env:FILEDO_CLI_STATS_LOG = $statsLog
Reset-FileDoCliCache

try {
    [void][IO.Directory]::CreateDirectory($scratch)
    $srcDir = Join-Path $scratch 'src'
    $subDir = Join-Path $srcDir 'nested'
    [void][IO.Directory]::CreateDirectory($subDir)

    $f1 = Join-Path $srcDir 'alpha.txt'
    $f2 = Join-Path $subDir 'beta.txt'
    [IO.File]::WriteAllText($f1, "alpha-content`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($f2, "beta-content`n", [Text.UTF8Encoding]::new($false))

    # 1. Capability probing
    $cli = Resolve-FileDoCli
    Check 'Resolve-FileDoCli finds filedo.exe' ($null -ne $cli -and (Test-Path -LiteralPath $cli.Exe -PathType Leaf))
    foreach ($op in @('hash', 'copy', 'move', 'delete', 'backup', 'query processes', 'wait', 'text-info', 'replace-text')) {
        Check "Capability '$op' discovered" (Test-FileDoCliOperation $op)
    }

    # 2. Single-file hash
    $native1 = (Get-FileHash -LiteralPath $f1 -Algorithm SHA256).Hash
    $gotLower = Get-FileDoSha256 -Path $f1
    $gotUpper = Get-FileDoSha256 -Path $f1 -Upper
    Check 'Get-FileDoSha256 lowercase matches native' ($gotLower -ceq $native1.ToLowerInvariant())
    Check 'Get-FileDoSha256 -Upper matches native' ($gotUpper -ceq $native1.ToUpperInvariant())

    # 3. Batch directory hash map
    $native2 = (Get-FileHash -LiteralPath $f2 -Algorithm SHA256).Hash.ToLowerInvariant()
    $map = Get-FileDoDirSha256Map -Path $srcDir
    Check 'Get-FileDoDirSha256Map maps top-level file' ($map['alpha.txt'] -ceq $gotLower)
    Check 'Get-FileDoDirSha256Map maps nested file' ($map['nested/beta.txt'] -ceq $native2)
    Check 'Get-FileDoDirSha256Map maps full path' ($map[$f2] -ceq $native2)

    # 4. Copy
    $dstDir = Join-Path $scratch 'dst'
    [void][IO.Directory]::CreateDirectory($dstDir)
    Copy-FileDoItem -Source $f1 -Destination $dstDir -Replace -Permanent
    Check 'Copy-FileDoItem file -> existing dir' (Test-Path -LiteralPath (Join-Path $dstDir 'alpha.txt') -PathType Leaf)

    $renamed = Join-Path $dstDir 'alpha-renamed.txt'
    Copy-FileDoItem -Source $f1 -Destination $renamed -Replace -Permanent
    Check 'Copy-FileDoItem file -> renamed file' ((Test-Path -LiteralPath $renamed -PathType Leaf) -and (Get-FileDoSha256 $renamed) -ceq $gotLower)

    [IO.File]::WriteAllText($f1, "alpha-v2`n", [Text.UTF8Encoding]::new($false))
    $v2Hash = Get-FileDoSha256 -Path $f1
    Copy-FileDoItem -Source $f1 -Destination $renamed -Replace -Permanent
    Check 'Copy-FileDoItem overwrite -Replace -Permanent' ((Get-FileDoSha256 $renamed) -ceq $v2Hash)

    $treeDst = Join-Path $scratch 'tree-copy'
    Copy-FileDoItem -Source $srcDir -Destination $treeDst -Replace -Permanent
    Check 'Copy-FileDoItem dir -> dir' (Test-Path -LiteralPath (Join-Path $treeDst 'nested\beta.txt') -PathType Leaf)

    # 5. Move (file -> renamed, overwrite -Replace, dir -> new dir)
    $movedFile = Join-Path $dstDir 'alpha-moved.txt'
    Move-FileDoItem -Source $renamed -Destination $movedFile -Replace -Permanent
    Check 'Move-FileDoItem file -> destination' ((Test-Path -LiteralPath $movedFile -PathType Leaf) -and -not (Test-Path -LiteralPath $renamed))

    $movedTree = Join-Path $scratch 'tree-moved'
    Move-FileDoItem -Source $treeDst -Destination $movedTree -Replace -Permanent
    Check 'Move-FileDoItem dir -> new dir' ((Test-Path -LiteralPath (Join-Path $movedTree 'nested\beta.txt') -PathType Leaf) -and -not (Test-Path -LiteralPath $treeDst))

    # 6. Zip (plain & -IncludeRoot)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $plainZip = Join-Path $scratch 'plain.zip'
    New-FileDoZip -Source $srcDir -Destination $plainZip
    $zp = [IO.Compression.ZipFile]::OpenRead($plainZip)
    $plainEntries = @($zp.Entries | ForEach-Object { $_.FullName })
    $zp.Dispose()
    Check 'New-FileDoZip plain contains alpha.txt' ($plainEntries -contains 'alpha.txt') ($plainEntries -join ', ')

    $rootZip = Join-Path $scratch 'with-root.zip'
    New-FileDoZip -Source $srcDir -Destination $rootZip -IncludeRoot
    $zr = [IO.Compression.ZipFile]::OpenRead($rootZip)
    $rootEntries = @($zr.Entries | ForEach-Object { $_.FullName })
    $zr.Dispose()
    Check 'New-FileDoZip -IncludeRoot prefixes src/' (($rootEntries | Where-Object { $_ -like 'src/*' }).Count -ge 2) ($rootEntries -join ', ')
    Check 'backup declares --include-root' (Test-FileDoCliOption -Operation 'backup' -Option '--include-root')

    # 6b. Archive entries (list, read one, absent, unreadable)
    $listed = @(Get-FileDoZipEntry -Path $plainZip)
    $alpha = $listed | Where-Object { $_.Name -ceq 'alpha.txt' }
    Check 'Get-FileDoZipEntry names and sizes' ($null -ne $alpha -and $alpha.Length -eq (Get-Item -LiteralPath $f1).Length) (($listed | ForEach-Object Name) -join ', ')
    Check 'Get-FileDoZipEntryText reads an entry' ((Get-FileDoZipEntryText -Path $plainZip -Entry 'alpha.txt') -ceq "alpha-v2`n")
    Check 'Get-FileDoZipEntryText -IgnoreCase matches' ((Get-FileDoZipEntryText -Path $plainZip -Entry 'ALPHA.TXT' -IgnoreCase) -ceq "alpha-v2`n")
    Check 'Get-FileDoZipEntryText wrong case is absent' ($null -eq (Get-FileDoZipEntryText -Path $plainZip -Entry 'ALPHA.TXT'))
    $notZip = Join-Path $scratch 'not-a-zip.bin'
    [IO.File]::WriteAllText($notZip, 'plain text')
    $threw = $false
    try { $null = Get-FileDoZipEntry -Path $notZip } catch { $threw = $true }
    Check 'Get-FileDoZipEntry throws on a non-archive' $threw

    # 6c. A non-ASCII name survives an OEM console
    $uniDir = Join-Path $scratch 'uni'
    [void][IO.Directory]::CreateDirectory($uniDir)
    $uniName = -join [char[]](0x0444, 0x0430, 0x0439, 0x043B, 0x0451, 0x002E, 0x0074, 0x0078, 0x0074)
    [IO.File]::WriteAllText((Join-Path $uniDir $uniName), 'u')
    $savedEncoding = [Console]::OutputEncoding
    try {
        [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance)
        [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(866)
        $uniMap = Get-FileDoDirSha256Map -Path $uniDir
        Check 'Non-ASCII name intact under cp866' ($uniMap.ContainsKey($uniName)) (($uniMap.Keys) -join ', ')
        Check 'Console encoding restored after a call' ([Console]::OutputEncoding.CodePage -eq 866)
    } finally {
        [Console]::OutputEncoding = $savedEncoding
    }

    # 7. text-info & replace-text
    $ti = Get-FileDoTextInfo -Path $f2
    Check 'Get-FileDoTextInfo returns data' ($null -ne $ti)
    $oldTxt = Join-Path $scratch 'old.txt'
    $newTxt = Join-Path $scratch 'new.txt'
    [IO.File]::WriteAllText($oldTxt, 'beta-content', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($newTxt, 'beta-updated', [Text.UTF8Encoding]::new($false))
    $null = Invoke-FileDoReplaceText -Path @($f2) -OldFile $oldTxt -NewFile $newTxt -Expect '1' -DryRun
    Check 'Invoke-FileDoReplaceText -DryRun leaves file unchanged' ([IO.File]::ReadAllText($f2) -eq "beta-content`n")
    $null = Invoke-FileDoReplaceText -Path @($f2) -OldFile $oldTxt -NewFile $newTxt -Expect '1'
    Check 'Invoke-FileDoReplaceText updates file' ([IO.File]::ReadAllText($f2) -eq "beta-updated`n")

    # 8. Process detection & wait
    $procProbe = Invoke-FileDoJson -Operation 'query processes' -Arguments @('query', 'processes', '--name', 'pwsh.exe')
    Check 'Invoke-FileDoJson query processes clean' ($procProbe.Ok -and -not $procProbe.Friction -and @($procProbe.Json.data.processes).Count -gt 0)
    Check 'Test-FileDoProcessRunning detects pwsh' (Test-FileDoProcessRunning -Name 'pwsh')
    Check 'Test-FileDoProcessRunning absent exe is false' (-not (Test-FileDoProcessRunning -Name 'definitely-not-running-0463.exe'))
    Check 'Wait-FileDoPath --exists on file' (Wait-FileDoPath -Path $f1 -Condition exists -Timeout '2s')
    # 999999 is no multiple of 4, so Windows never gave it to a process.
    Check 'Wait-FileDoPid on a gone process is satisfied' (Wait-FileDoPid -ProcessId 999999 -Timeout '2s')

    # 8b. Name search: the answer of Get-ChildItem -Recurse -Filter, hidden entries left out (CANONR-0738)
    $findDir = Join-Path $scratch 'find'
    foreach ($d in 'a', 'hid') { [void][IO.Directory]::CreateDirectory((Join-Path $findDir $d)) }
    foreach ($n in 'top.toml', 'a\deep.toml', 'a\other.txt', 'hid\inside.toml', 'secret.toml') { [IO.File]::WriteAllText((Join-Path $findDir $n), 'x') }
    [IO.File]::SetAttributes((Join-Path $findDir 'hid'), [IO.FileAttributes]'Directory, Hidden')
    [IO.File]::SetAttributes((Join-Path $findDir 'secret.toml'), [IO.FileAttributes]::Hidden)
    $findWant = @((Join-Path $findDir 'a\deep.toml'), (Join-Path $findDir 'top.toml')) -join '|'
    Check 'Find-FileDoFile matches Get-ChildItem' ((@(Find-FileDoFile -Root $findDir -Name '*.toml' | Sort-Object) -join '|') -eq $findWant)

    # 9. Delete
    Remove-FileDoItem -Path $movedFile -Permanent
    Check 'Remove-FileDoItem deletes file' (-not (Test-Path -LiteralPath $movedFile))
    Remove-FileDoItem -Path $movedTree -Permanent
    Check 'Remove-FileDoItem deletes folder tree' (-not (Test-Path -LiteralPath $movedTree))
    Remove-FileDoItem -Path (Join-Path $scratch 'missing-0463.txt') -Permanent
    Check 'Remove-FileDoItem missing path is no-op' $true

    # 10. Friction detection + FixHint + JSONL log
    $frictionLog = Join-Path $scratch 'friction.jsonl'
    $env:FILEDO_CLI_FRICTION_LOG = $frictionLog
    $badRes = Invoke-FileDoJson -Operation 'hash' -Arguments @('hash', '--definitely-invalid-flag-0463') 3>$null
    Check 'Invoke-FileDoJson flags friction & FixHint' (-not $badRes.Ok -and [bool]$badRes.Friction -and [bool]$badRes.FixHint)
    Check 'FILEDO_CLI_FRICTION_LOG receives JSONL row' ((Test-Path -LiteralPath $frictionLog -PathType Leaf) -and (@(Get-Content -LiteralPath $frictionLog).Count -ge 1))

    # 11. Native fallback (FILEDO_CLI_DISABLE=1)
    $env:FILEDO_CLI_DISABLE = '1'
    Reset-FileDoCliCache
    Check 'Fallback disables Resolve-FileDoCli' ($null -eq (Resolve-FileDoCli))
    Check 'Fallback Get-FileDoSha256 matches' ((Get-FileDoSha256 -Path $f1) -ceq $v2Hash)
    $fbMap = Get-FileDoDirSha256Map -Path $srcDir
    Check 'Fallback Get-FileDoDirSha256Map maps alpha.txt' ($fbMap['alpha.txt'] -ceq $v2Hash)
    $fbCopy = Join-Path $scratch 'fb-copy.txt'
    Copy-FileDoItem -Source $f1 -Destination $fbCopy -Replace -Permanent
    Check 'Fallback Copy-FileDoItem copies file' (Test-Path -LiteralPath $fbCopy -PathType Leaf)
    $fbTreeDst = Join-Path $scratch 'fb-tree-copy'
    Copy-FileDoItem -Source $srcDir -Destination $fbTreeDst -Replace -Permanent
    Check 'Fallback Copy-FileDoItem copies dir tree' ((Test-Path -LiteralPath (Join-Path $fbTreeDst 'alpha.txt') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $fbTreeDst 'nested\beta.txt') -PathType Leaf))
    $fbMove = Join-Path $scratch 'fb-moved.txt'
    Move-FileDoItem -Source $fbCopy -Destination $fbMove -Replace -Permanent
    Check 'Fallback Move-FileDoItem moves file' ((Test-Path -LiteralPath $fbMove -PathType Leaf) -and -not (Test-Path -LiteralPath $fbCopy))
    $fbZip = Join-Path $scratch 'fb.zip'
    New-FileDoZip -Source $srcDir -Destination $fbZip -IncludeRoot
    Check 'Fallback New-FileDoZip creates zip' (Test-Path -LiteralPath $fbZip -PathType Leaf)
    Check 'Fallback Get-FileDoZipEntry lists' (@(Get-FileDoZipEntry -Path $plainZip | Where-Object { $_.Name -ceq 'alpha.txt' }).Count -eq 1)
    Check 'Fallback Get-FileDoZipEntryText reads an entry' ((Get-FileDoZipEntryText -Path $plainZip -Entry 'alpha.txt') -ceq "alpha-v2`n")
    Check 'Fallback Get-FileDoZipEntryText absent is null' ($null -eq (Get-FileDoZipEntryText -Path $plainZip -Entry 'nope.txt'))
    Check 'Fallback Wait-FileDoPid on a gone process' (Wait-FileDoPid -ProcessId 999999 -Timeout '2s')
    $fbTi = Get-FileDoTextInfo -Path $f2
    Check 'Fallback Get-FileDoTextInfo returns files' (@($fbTi.files).Count -eq 1)
    $null = Invoke-FileDoReplaceText -Path @($f2) -OldFile $newTxt -NewFile $oldTxt -Expect '1'
    Check 'Fallback Invoke-FileDoReplaceText restores file' ([IO.File]::ReadAllText($f2) -eq "beta-content`n")
    Check 'Fallback Test-FileDoProcessRunning detects pwsh' (Test-FileDoProcessRunning -Name 'pwsh')
    Check 'Fallback Find-FileDoFile matches' ((@(Find-FileDoFile -Root $findDir -Name '*.toml' | Sort-Object) -join '|') -eq $findWant)
    Remove-FileDoItem -Path $fbMove -Permanent
    Check 'Fallback Remove-FileDoItem deletes file' (-not (Test-Path -LiteralPath $fbMove))

    # 12. Stats telemetry (CANONR-0751)
    $statRows = @(Get-Content -LiteralPath $statsLog | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'FILEDO_CLI_STATS_LOG receives probe row' (@($statRows | Where-Object { $_.step -eq 'probe' -and $_.way -eq 'filedo' }).Count -eq 1)
    Check 'Test-FileDoProcessRunning logs filedo and fallback' (
        (@($statRows | Where-Object { $_.step -eq 'process-running' -and $_.way -eq 'filedo' }).Count -ge 1) -and
        (@($statRows | Where-Object { $_.step -eq 'process-running' -and $_.way -eq 'fallback' -and $_.reason -eq 'disabled' }).Count -ge 1)
    )
    Check 'FILEDO_CLI_STATS_LOG records fallback reason disabled' (@($statRows | Where-Object { $_.step -eq 'hash' -and $_.way -eq 'fallback' -and $_.reason -eq 'disabled' }).Count -ge 1)
} finally {
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedLog) { $env:FILEDO_CLI_FRICTION_LOG = $savedLog } else { Remove-Item Env:FILEDO_CLI_FRICTION_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedStatsLog) { $env:FILEDO_CLI_STATS_LOG = $savedStatsLog } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    Reset-FileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

$ran = $script:pass + $script:fail
if ($script:fail -eq 0) {
    Write-Host "filedo-cli.tests: OK ($ran cases)" -ForegroundColor Green
    exit 0
}
Write-Host "filedo-cli.tests: FAILED ($($script:fail) failed, $($script:pass) passed)" -ForegroundColor Red
exit 1
