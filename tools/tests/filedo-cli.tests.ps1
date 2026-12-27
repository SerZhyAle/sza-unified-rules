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
$savedProbeCache = $env:FILEDO_CLI_PROBE_CACHE
$statsLog = Join-Path $scratch 'stats.jsonl'
Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
Remove-Item Env:FILEDO_CLI_FRICTION_LOG -ErrorAction SilentlyContinue
$env:FILEDO_CLI_STATS_LOG = $statsLog
$env:FILEDO_CLI_PROBE_CACHE = '0'
Reset-SzaFileDoCliCache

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
    $cli = Resolve-SzaFileDoCli
    Check 'Resolve-SzaFileDoCli finds filedo.exe' ($null -ne $cli -and (Test-Path -LiteralPath $cli.Exe -PathType Leaf))
    foreach ($op in @('hash', 'copy', 'move', 'delete', 'backup', 'query processes', 'wait', 'text-info', 'replace-text')) {
        Check "Capability '$op' discovered" (Test-SzaFileDoCliOperation $op)
    }

    # 2. Single-file hash
    $native1 = (Get-FileHash -LiteralPath $f1 -Algorithm SHA256).Hash
    $gotLower = Get-SzaFileDoSha256 -Path $f1
    $gotUpper = Get-SzaFileDoSha256 -Path $f1 -Upper
    Check 'Get-SzaFileDoSha256 lowercase matches native' ($gotLower -ceq $native1.ToLowerInvariant())
    Check 'Get-SzaFileDoSha256 -Upper matches native' ($gotUpper -ceq $native1.ToUpperInvariant())

    # 3. Batch directory hash map
    $native2 = (Get-FileHash -LiteralPath $f2 -Algorithm SHA256).Hash.ToLowerInvariant()
    $map = Get-SzaFileDoDirSha256Map -Path $srcDir
    Check 'Get-SzaFileDoDirSha256Map maps top-level file' ($map['alpha.txt'] -ceq $gotLower)
    Check 'Get-SzaFileDoDirSha256Map maps nested file' ($map['nested/beta.txt'] -ceq $native2)
    Check 'Get-SzaFileDoDirSha256Map maps full path' ($map[$f2] -ceq $native2)

    # 4. Copy
    $dstDir = Join-Path $scratch 'dst'
    [void][IO.Directory]::CreateDirectory($dstDir)
    Copy-SzaFileDoItem -Source $f1 -Destination $dstDir -Replace -Permanent
    Check 'Copy-SzaFileDoItem file -> existing dir' (Test-Path -LiteralPath (Join-Path $dstDir 'alpha.txt') -PathType Leaf)

    $renamed = Join-Path $dstDir 'alpha-renamed.txt'
    Copy-SzaFileDoItem -Source $f1 -Destination $renamed -Replace -Permanent
    Check 'Copy-SzaFileDoItem file -> renamed file' ((Test-Path -LiteralPath $renamed -PathType Leaf) -and (Get-SzaFileDoSha256 $renamed) -ceq $gotLower)

    [IO.File]::WriteAllText($f1, "alpha-v2`n", [Text.UTF8Encoding]::new($false))
    $v2Hash = Get-SzaFileDoSha256 -Path $f1
    Copy-SzaFileDoItem -Source $f1 -Destination $renamed -Replace -Permanent
    Check 'Copy-SzaFileDoItem overwrite -Replace -Permanent' ((Get-SzaFileDoSha256 $renamed) -ceq $v2Hash)

    $treeDst = Join-Path $scratch 'tree-copy'
    Copy-SzaFileDoItem -Source $srcDir -Destination $treeDst -Replace -Permanent
    Check 'Copy-SzaFileDoItem dir -> dir' (Test-Path -LiteralPath (Join-Path $treeDst 'nested\beta.txt') -PathType Leaf)

    # 5. Move (file -> renamed, overwrite -Replace, dir -> new dir)
    $movedFile = Join-Path $dstDir 'alpha-moved.txt'
    Move-SzaFileDoItem -Source $renamed -Destination $movedFile -Replace -Permanent
    Check 'Move-SzaFileDoItem file -> destination' ((Test-Path -LiteralPath $movedFile -PathType Leaf) -and -not (Test-Path -LiteralPath $renamed))

    $movedTree = Join-Path $scratch 'tree-moved'
    Move-SzaFileDoItem -Source $treeDst -Destination $movedTree -Replace -Permanent
    Check 'Move-SzaFileDoItem dir -> new dir' ((Test-Path -LiteralPath (Join-Path $movedTree 'nested\beta.txt') -PathType Leaf) -and -not (Test-Path -LiteralPath $treeDst))

    # 6. Zip (plain & -IncludeRoot)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $plainZip = Join-Path $scratch 'plain.zip'
    New-SzaFileDoZip -Source $srcDir -Destination $plainZip
    $zp = [IO.Compression.ZipFile]::OpenRead($plainZip)
    $plainEntries = @($zp.Entries | ForEach-Object { $_.FullName })
    $zp.Dispose()
    Check 'New-SzaFileDoZip plain contains alpha.txt' ($plainEntries -contains 'alpha.txt') ($plainEntries -join ', ')

    $rootZip = Join-Path $scratch 'with-root.zip'
    New-SzaFileDoZip -Source $srcDir -Destination $rootZip -IncludeRoot
    $zr = [IO.Compression.ZipFile]::OpenRead($rootZip)
    $rootEntries = @($zr.Entries | ForEach-Object { $_.FullName })
    $zr.Dispose()
    Check 'New-SzaFileDoZip -IncludeRoot prefixes src/' (($rootEntries | Where-Object { $_ -like 'src/*' }).Count -ge 2) ($rootEntries -join ', ')
    Check 'backup declares --include-root' (Test-SzaFileDoCliOption -Operation 'backup' -Option '--include-root')

    # 6b. Archive entries (list, read one, absent, unreadable)
    $listed = @(Get-SzaFileDoZipEntry -Path $plainZip)
    $alpha = $listed | Where-Object { $_.Name -ceq 'alpha.txt' }
    Check 'Get-SzaFileDoZipEntry names and sizes' ($null -ne $alpha -and $alpha.Length -eq (Get-Item -LiteralPath $f1).Length) (($listed | ForEach-Object Name) -join ', ')
    Check 'Get-SzaFileDoZipEntryText reads an entry' ((Get-SzaFileDoZipEntryText -Path $plainZip -Entry 'alpha.txt') -ceq "alpha-v2`n")
    Check 'Get-SzaFileDoZipEntryText -IgnoreCase matches' ((Get-SzaFileDoZipEntryText -Path $plainZip -Entry 'ALPHA.TXT' -IgnoreCase) -ceq "alpha-v2`n")
    Check 'Get-SzaFileDoZipEntryText wrong case is absent' ($null -eq (Get-SzaFileDoZipEntryText -Path $plainZip -Entry 'ALPHA.TXT'))
    # 6b1. --base64 in-memory zip reads (CANONR-0903 / FILEDO-1474): BOM+CRLF+Cyrillic, empty, >1 MiB, no temp files
    $b64Zip = Join-Path $scratch 'b64.zip'
    $b64Src = Join-Path $scratch 'b64src'
    [void][IO.Directory]::CreateDirectory($b64Src)
    $b64Text = "hello`r`n" + (-join [char[]](0x043C, 0x0438, 0x0440)) + "`r`n"
    [IO.File]::WriteAllBytes((Join-Path $b64Src 'bom.txt'), [byte[]](0xEF, 0xBB, 0xBF) + [Text.UTF8Encoding]::new($false).GetBytes($b64Text))
    [IO.File]::WriteAllBytes((Join-Path $b64Src 'empty.txt'), [byte[]]@())
    [IO.File]::WriteAllBytes((Join-Path $b64Src 'big.txt'), [Text.Encoding]::ASCII.GetBytes('B' * 1200000))
    [IO.Compression.ZipFile]::CreateFromDirectory($b64Src, $b64Zip)
    if (Test-SzaFileDoCliOption -Operation 'archive extract' -Option '--base64') {
        $beforeTmp = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'sza-zip-entry-*' -ErrorAction SilentlyContinue).Count
        Check 'Get-SzaFileDoZipEntryText --base64 reads BOM+CRLF+Cyrillic' ((Get-SzaFileDoZipEntryText -Path $b64Zip -Entry 'bom.txt') -ceq $b64Text)
        Check 'Get-SzaFileDoZipEntryText --base64 reads empty entry' ((Get-SzaFileDoZipEntryText -Path $b64Zip -Entry 'empty.txt') -ceq '')
        Check 'Get-SzaFileDoZipEntryText --base64 reads >1 MiB entry' ((Get-SzaFileDoZipEntryText -Path $b64Zip -Entry 'big.txt').Length -eq 1200000)
        $afterTmp = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'sza-zip-entry-*' -ErrorAction SilentlyContinue).Count
        Check 'Get-SzaFileDoZipEntryText --base64 leaves no sza-zip-entry temp file' ($afterTmp -eq $beforeTmp)
        $cliRef = Resolve-SzaFileDoCli
        $savedExtOpts = $cliRef.Options['archive extract']
        try {
            $cliRef.Options['archive extract'] = @($savedExtOpts | Where-Object { $_ -ne '--base64' })
            Check 'Get-SzaFileDoZipEntryText older build without --base64 uses --out' ((Get-SzaFileDoZipEntryText -Path $b64Zip -Entry 'bom.txt') -ceq $b64Text)
        } finally {
            $cliRef.Options['archive extract'] = $savedExtOpts
        }
    }
    $notZip = Join-Path $scratch 'not-a-zip.bin'
    [IO.File]::WriteAllText($notZip, 'plain text')
    $threw = $false
    try { $null = Get-SzaFileDoZipEntry -Path $notZip } catch { $threw = $true }
    Check 'Get-SzaFileDoZipEntry throws on a non-archive' $threw

    # 6b2. Expand-SzaFileDoZip (overwrite existing, nested subdir, empty zip)
    $expandDst = Join-Path $scratch 'expand-live'
    [void][IO.Directory]::CreateDirectory($expandDst)
    [IO.File]::WriteAllText((Join-Path $expandDst 'alpha.txt'), 'old-alpha')
    Expand-SzaFileDoZip -Path $plainZip -Destination $expandDst -Replace
    Check 'Expand-SzaFileDoZip overwrites existing file' ([IO.File]::ReadAllText((Join-Path $expandDst 'alpha.txt')) -ceq "alpha-v2`n")
    Check 'Expand-SzaFileDoZip extracts nested file' ([IO.File]::ReadAllText((Join-Path $expandDst 'nested\beta.txt')) -ceq "beta-content`n")
    $emptyZip = Join-Path $scratch 'empty.zip'
    $ez = [IO.Compression.ZipFile]::Open($emptyZip, [IO.Compression.ZipArchiveMode]::Create)
    $ez.Dispose()
    $expandEmpty = Join-Path $scratch 'expand-empty'
    Expand-SzaFileDoZip -Path $emptyZip -Destination $expandEmpty -Replace
    Check 'Expand-SzaFileDoZip handles empty zip' (Test-Path -LiteralPath $expandEmpty -PathType Container)

    # 6c. A non-ASCII name survives an OEM console
    $uniDir = Join-Path $scratch 'uni'
    [void][IO.Directory]::CreateDirectory($uniDir)
    $uniName = -join [char[]](0x0444, 0x0430, 0x0439, 0x043B, 0x0451, 0x002E, 0x0074, 0x0078, 0x0074)
    [IO.File]::WriteAllText((Join-Path $uniDir $uniName), 'u')
    $savedEncoding = [Console]::OutputEncoding
    try {
        [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance)
        [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(866)
        $uniMap = Get-SzaFileDoDirSha256Map -Path $uniDir
        Check 'Non-ASCII name intact under cp866' ($uniMap.ContainsKey($uniName)) (($uniMap.Keys) -join ', ')
        Check 'Console encoding restored after a call' ([Console]::OutputEncoding.CodePage -eq 866)
    } finally {
        [Console]::OutputEncoding = $savedEncoding
    }

    # 7. text-info & replace-text
    $ti = Get-SzaFileDoTextInfo -Path $f2
    Check 'Get-SzaFileDoTextInfo returns data' ($null -ne $ti)
    $oldTxt = Join-Path $scratch 'old.txt'
    $newTxt = Join-Path $scratch 'new.txt'
    [IO.File]::WriteAllText($oldTxt, 'beta-content', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($newTxt, 'beta-updated', [Text.UTF8Encoding]::new($false))
    $null = Invoke-SzaFileDoReplaceText -Path @($f2) -OldFile $oldTxt -NewFile $newTxt -Expect '1' -DryRun
    Check 'Invoke-SzaFileDoReplaceText -DryRun leaves file unchanged' ([IO.File]::ReadAllText($f2) -eq "beta-content`n")
    $null = Invoke-SzaFileDoReplaceText -Path @($f2) -OldFile $oldTxt -NewFile $newTxt -Expect '1'
    Check 'Invoke-SzaFileDoReplaceText updates file' ([IO.File]::ReadAllText($f2) -eq "beta-updated`n")

    # 8. Process detection & wait
    $procProbe = Invoke-SzaFileDoJson -Operation 'query processes' -Arguments @('query', 'processes', '--name', 'pwsh.exe')
    Check 'Invoke-SzaFileDoJson query processes clean' ($procProbe.Ok -and -not $procProbe.Friction -and @($procProbe.Json.data.processes).Count -gt 0)
    Check 'Test-SzaFileDoProcessRunning detects pwsh' (Test-SzaFileDoProcessRunning -Name 'pwsh')
    Check 'Test-SzaFileDoProcessRunning absent exe is false' (-not (Test-SzaFileDoProcessRunning -Name 'definitely-not-running-0463.exe'))
    Check 'Wait-SzaFileDoPath --exists on file' (Wait-SzaFileDoPath -Path $f1 -Condition exists -Timeout '2s')
    # 999999 is no multiple of 4, so Windows never gave it to a process.
    Check 'Wait-SzaFileDoPid on a gone process is satisfied' (Wait-SzaFileDoPid -ProcessId 999999 -Timeout '2s')

    # 8b. Name search: the answer of Get-ChildItem -Recurse -Filter, hidden entries left out (CANONR-0738)
    $findDir = Join-Path $scratch 'find'
    foreach ($d in 'a', 'hid') { [void][IO.Directory]::CreateDirectory((Join-Path $findDir $d)) }
    foreach ($n in 'top.toml', 'a\deep.toml', 'a\other.txt', 'hid\inside.toml', 'secret.toml') { [IO.File]::WriteAllText((Join-Path $findDir $n), 'x') }
    [IO.File]::SetAttributes((Join-Path $findDir 'hid'), [IO.FileAttributes]'Directory, Hidden')
    [IO.File]::SetAttributes((Join-Path $findDir 'secret.toml'), [IO.FileAttributes]::Hidden)
    $findWant = @((Join-Path $findDir 'a\deep.toml'), (Join-Path $findDir 'top.toml')) -join '|'
    Check 'Find-SzaFileDoFile matches Get-ChildItem' ((@(Find-SzaFileDoFile -Root $findDir -Name '*.toml' | Sort-Object) -join '|') -eq $findWant)

    # 8c. Flat/recursive FileInfo listing, dir listing, process snapshot, env names (CANONR-0752)
    $flatWant = @((Join-Path $findDir 'top.toml')) -join '|'
    $flatAllWant = @((Join-Path $findDir 'secret.toml'), (Join-Path $findDir 'top.toml')) -join '|'
    Check 'Get-SzaFileDoChildFiles flat skips hidden and nested' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' | ForEach-Object FullName | Sort-Object) -join '|') -eq $flatWant)
    Check 'Get-SzaFileDoChildFiles -IncludeHidden includes hidden' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -IncludeHidden | ForEach-Object FullName | Sort-Object) -join '|') -eq $flatAllWant)
    Check 'Get-SzaFileDoChildFiles -Recurse matches Find-SzaFileDoFile' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -Recurse | ForEach-Object FullName | Sort-Object) -join '|') -eq $findWant)
    $dirFlat = @(Get-SzaFileDoChildDirectories -Path $findDir | Sort-Object)
    $dirAll = @(Get-SzaFileDoChildDirectories -Path $findDir -IncludeHidden | Sort-Object)
    Check 'Get-SzaFileDoChildDirectories skips hidden by default' ($dirFlat.Count -eq 1 -and $dirFlat[0] -eq (Join-Path $findDir 'a'))
    Check 'Get-SzaFileDoChildDirectories -IncludeHidden includes hidden' ($dirAll.Count -eq 2)
    $selfProc = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check 'Get-SzaFileDoProcesses -ProcessId -Details finds self' ($selfProc.Count -eq 1 -and $selfProc[0].ProcessId -eq $PID -and [bool]$selfProc[0].Path -and $null -ne $selfProc[0].StartedAtUtc -and $null -ne $selfProc[0].CPU)
    Check 'Get-SzaFileDoProcesses missing pid is empty' (@(Get-SzaFileDoProcesses -ProcessId 999999).Count -eq 0)
    $envNames = @(Get-SzaFileDoEnvNames -Scope 'process')
    Check 'Get-SzaFileDoEnvNames returns PATH' ($envNames -contains 'PATH' -or $envNames -contains 'Path')
    # Program lookup and wildcard process names (CANONR-0817)
    $progDir = Join-Path $scratch 'prog-0817'
    [void][IO.Directory]::CreateDirectory($progDir)
    $progCmd = Join-Path $progDir 'szaprog0817.cmd'
    [IO.File]::WriteAllText($progCmd, "@echo off`r`n")
    $savedPath = $env:PATH
    $env:PATH = "$progDir$([IO.Path]::PathSeparator)$savedPath"
    Check 'Find-SzaFileDoProgram answers the program that runs' ((Find-SzaFileDoProgram -Name 'szaprog0817') -ieq $progCmd)
    Check 'Find-SzaFileDoProgram absent program is null' ($null -eq (Find-SzaFileDoProgram -Name 'szaprog0817-absent'))
    $env:PATH = $savedPath
    Check 'Get-SzaFileDoProcesses wildcard name finds self' (@(Get-SzaFileDoProcesses -Name 'pws*' | Where-Object ProcessId -EQ $PID).Count -eq 1)

    # 8d. mkdir, info, and read-text helpers (CANONR-0753)
    $mkDir = Join-Path $scratch 'mk\nested'
    New-SzaFileDoDirectory -Path $mkDir -Permanent
    Check 'New-SzaFileDoDirectory creates nested dir' (Test-Path -LiteralPath $mkDir -PathType Container)
    New-SzaFileDoDirectory -Path $mkDir -Permanent
    Check 'New-SzaFileDoDirectory existing dir is no-op' (Test-Path -LiteralPath $mkDir -PathType Container)
    $infoFile = Join-Path $scratch 'info-sample.txt'
    [IO.File]::WriteAllText($infoFile, "Line 1`r`nСтрока 2`r`nLine 3", [Text.UTF8Encoding]::new($true))
    $emptyFile = Join-Path $scratch 'empty-sample.txt'
    [IO.File]::WriteAllBytes($emptyFile, @())
    $fiRes = Get-SzaFileDoFileInfo -Path $infoFile
    $expectedLen = [IO.FileInfo]::new($infoFile).Length
    Check 'Get-SzaFileDoFileInfo returns exact size and time' ($null -ne $fiRes -and $fiRes.SizeBytes -eq $expectedLen -and $null -ne $fiRes.ModTimeUtc)
    Check 'Get-SzaFileDoFileInfo missing path returns null' ($null -eq (Get-SzaFileDoFileInfo -Path (Join-Path $scratch 'absent-0753.txt')))
    $linesAll = @(Get-SzaFileDoTextLines -Path $infoFile)
    $linesHead = @(Get-SzaFileDoTextLines -Path $infoFile -Head 2)
    $linesTail = @(Get-SzaFileDoTextLines -Path $infoFile -Tail 1)
    $linesEmpty = @(Get-SzaFileDoTextLines -Path $emptyFile -Head 40)
    Check 'Get-SzaFileDoTextLines reads BOM UTF-8 lines' ($linesAll.Count -eq 3 -and $linesAll[0] -ceq 'Line 1' -and $linesAll[1] -ceq 'Строка 2' -and $linesAll[2] -ceq 'Line 3')
    Check 'Get-SzaFileDoTextLines -Head 2' ($linesHead.Count -eq 2 -and $linesHead[1] -ceq 'Строка 2')
    Check 'Get-SzaFileDoTextLines -Tail 1' ($linesTail.Count -eq 1 -and $linesTail[0] -ceq 'Line 3')
    Check 'Get-SzaFileDoTextLines empty file' ($linesEmpty.Count -eq 0)

    # 8e. Mixed child listing, raw text read, and exact UTF-8 write (CANONR-0763)
    $mixedItems = @(Get-SzaFileDoChildItems -Path $findDir | Sort-Object Name)
    $mixedAll = @(Get-SzaFileDoChildItems -Path $findDir -IncludeHidden | Sort-Object Name)
    $mixedFiltered = @(Get-SzaFileDoChildItems -Path $findDir -Filter '*.toml' | Sort-Object Name)
    Check 'Get-SzaFileDoChildItems skips hidden by default' ($mixedItems.Count -eq 2 -and (@($mixedItems | Where-Object { $_.PSIsContainer }).Count -eq 1)) (($mixedItems | ForEach-Object Name) -join ', ')
    Check 'Get-SzaFileDoChildItems -IncludeHidden includes hidden' ($mixedAll.Count -eq 4) (($mixedAll | ForEach-Object Name) -join ', ')
    Check 'Get-SzaFileDoChildItems -Filter matches' ($mixedFiltered.Count -eq 1 -and $mixedFiltered[0].Name -eq 'top.toml')
    # CANONR-0916: the listed-entry pass answers the same compiled and interpreted - a gone entry is skipped,
    # a folder is answered only for a mixed listing.
    $listed = @(
        @{ path = 'top.toml' }, @{ path = 'absent-0916.toml' },
        @{ path = (Split-Path -Leaf @($mixedItems | Where-Object PSIsContainer)[0].FullName) }
    ) | ForEach-Object { [pscustomobject]$_ }
    $keptFast = $env:FILEDO_CLI_FAST
    try {
        foreach ($mode in '1', '0') {
            $env:FILEDO_CLI_FAST = $mode
            Remove-Variable -Scope Script -Name SzaFileDoFastType -ErrorAction SilentlyContinue
            $onlyFiles = @(ConvertTo-SzaFileDoInfos -Root $findDir -Entries $listed)
            $withDirs = @(ConvertTo-SzaFileDoInfos -Root $findDir -Entries $listed -MarkContainer)
            Check "ConvertTo-SzaFileDoInfos files only (FILEDO_CLI_FAST=$mode)" ($onlyFiles.Count -eq 1 -and $onlyFiles[0] -is [IO.FileInfo] -and $onlyFiles[0].Name -ceq 'top.toml')
            Check "ConvertTo-SzaFileDoInfos mixed (FILEDO_CLI_FAST=$mode)" ($withDirs.Count -eq 2 -and -not $withDirs[0].PSIsContainer -and $withDirs[1].PSIsContainer -and $withDirs[1] -is [IO.DirectoryInfo])
        }
    } finally {
        $env:FILEDO_CLI_FAST = $keptFast
        Remove-Variable -Scope Script -Name SzaFileDoFastType -ErrorAction SilentlyContinue
    }
    $rawRead = Get-SzaFileDoText -Path $infoFile
    $twoNlFile = Join-Path $scratch 'two-nl-0763.txt'
    [IO.File]::WriteAllText($twoNlFile, "a`r`n`r`n", [Text.UTF8Encoding]::new($false))
    $normTwoNl = Get-SzaFileDoText -Path $twoNlFile -NormalizeEol
    $noNlFile = Join-Path $scratch 'no-nl-0763.txt'
    [IO.File]::WriteAllText($noNlFile, "a`rb", [Text.UTF8Encoding]::new($false))
    $normNoNl = Get-SzaFileDoText -Path $noNlFile -NormalizeEol
    Check 'Get-SzaFileDoText reads BOM UTF-8 text' ($rawRead -ceq "Line 1`nСтрока 2`nLine 3")
    Check 'Get-SzaFileDoText -NormalizeEol preserves trailing newline' ($normTwoNl -ceq "a`n`n" -and $normNoNl -ceq "a`nb")
    $missingReadThrew = $false
    try { $null = Get-SzaFileDoText -Path (Join-Path $scratch 'absent-0763.txt') } catch { $missingReadThrew = $true }
    Check 'Get-SzaFileDoText throws on missing file' $missingReadThrew
    $bigReadFile = Join-Path $scratch 'big-0763.txt'
    [IO.File]::WriteAllText($bigReadFile, ('x' * 1050000), [Text.UTF8Encoding]::new($false))
    Check 'Get-SzaFileDoText handles >1 MiB file' ((Get-SzaFileDoText -Path $bigReadFile).Length -eq 1050000)
    $wtFile = Join-Path $scratch 'wt-0763.txt'
    Set-SzaFileDoText -Path $wtFile -Content "Привет`nworld`n" -Replace
    $wtBytes = [IO.File]::ReadAllBytes($wtFile)
    $wtWant = [Text.UTF8Encoding]::new($false).GetBytes("Привет`nworld`n")
    Check 'Set-SzaFileDoText writes exact UTF-8 no-BOM bytes' ([Convert]::ToHexString($wtBytes) -ceq [Convert]::ToHexString($wtWant))
    Set-SzaFileDoText -Path $wtFile -Content '' -Replace
    Check 'Set-SzaFileDoText writes empty file with -Replace' ([IO.File]::ReadAllBytes($wtFile).Length -eq 0)

    # 8f. PreserveEol, Get-SzaFileDoTextExact, Move -NoUndo, and Set-SzaFileDoFileTime (CANONR-0764)
    $crlfFile = Join-Path $scratch 'crlf-0764.txt'
    $crlfWant = "one`r`ntwo`r`n"
    [IO.File]::WriteAllBytes($crlfFile, ([byte[]](0xEF, 0xBB, 0xBF) + [Text.UTF8Encoding]::new($false).GetBytes($crlfWant)))
    $lfFile = Join-Path $scratch 'lf-0764.txt'
    $lfWant = "alpha`nbeta`n"
    [IO.File]::WriteAllBytes($lfFile, [Text.UTF8Encoding]::new($false).GetBytes($lfWant))
    $mixFile = Join-Path $scratch 'mix-0764.txt'
    $mixWant = "x`r`ny`nz`r`n"
    [IO.File]::WriteAllBytes($mixFile, [Text.UTF8Encoding]::new($false).GetBytes($mixWant))
    $crlfNoTrail = Join-Path $scratch 'crlf-nt-0764.txt'
    $crlfNoTrailWant = "p`r`nq"
    [IO.File]::WriteAllBytes($crlfNoTrail, [Text.UTF8Encoding]::new($false).GetBytes($crlfNoTrailWant))
    Check 'Get-SzaFileDoText -PreserveEol preserves CRLF with trailing newline' ((Get-SzaFileDoText -Path $crlfFile -PreserveEol) -ceq $crlfWant)
    Check 'Get-SzaFileDoText -PreserveEol preserves LF with trailing newline' ((Get-SzaFileDoText -Path $lfFile -PreserveEol) -ceq $lfWant)
    Check 'Get-SzaFileDoText -PreserveEol preserves CRLF without trailing newline' ((Get-SzaFileDoText -Path $crlfNoTrail -PreserveEol) -ceq $crlfNoTrailWant)
    Check 'Get-SzaFileDoText -PreserveEol preserves empty file' ((Get-SzaFileDoText -Path $emptyFile -PreserveEol) -ceq '')
    Check 'Get-SzaFileDoText -PreserveEol falls back on mixed EOL' ((Get-SzaFileDoText -Path $mixFile -PreserveEol) -ceq $mixWant)
    $exBom = Get-SzaFileDoTextExact -Path $crlfFile
    $exLf = Get-SzaFileDoTextExact -Path $lfFile
    $exMix = Get-SzaFileDoTextExact -Path $mixFile
    Check 'Get-SzaFileDoTextExact reads BOM and exact CRLF' ($exBom.HasBom -and $exBom.Text -ceq $crlfWant -and $exBom.LineEndings -eq 'crlf')
    Check 'Get-SzaFileDoTextExact reads no-BOM and exact LF' (-not $exLf.HasBom -and $exLf.Text -ceq $lfWant -and $exLf.LineEndings -eq 'lf')
    Check 'Get-SzaFileDoTextExact falls back on mixed EOL' (-not $exMix.HasBom -and $exMix.Text -ceq $mixWant -and $exMix.Mixed)
    $exactMissThrew = $false
    try { $null = Get-SzaFileDoTextExact -Path (Join-Path $scratch 'absent-0764.txt') } catch { $exactMissThrew = $true }
    Check 'Get-SzaFileDoTextExact throws on missing file' $exactMissThrew
    $timeTarget = [DateTime]::SpecifyKind([DateTime]'2025-07-08T09:10:11.1234567', [DateTimeKind]::Utc)
    Set-SzaFileDoFileTime -Path $lfFile -LastWriteTimeUtc $timeTarget -Permanent -NoUndo
    Check 'Set-SzaFileDoFileTime sets exact UTC ticks' ([IO.File]::GetLastWriteTimeUtc($lfFile).Ticks -eq $timeTarget.Ticks)
    $mvNoUndoSrc = Join-Path $scratch 'mv-noundo-src'
    $mvNoUndoDst = Join-Path $scratch 'mv-noundo-dst'
    [void][IO.Directory]::CreateDirectory($mvNoUndoSrc)
    [IO.File]::WriteAllText((Join-Path $mvNoUndoSrc 'm.md'), 'ok', [Text.UTF8Encoding]::new($false))
    Move-SzaFileDoItem -Source $mvNoUndoSrc -Destination $mvNoUndoDst -Permanent -NoUndo
    Check 'Move-SzaFileDoItem -Permanent -NoUndo moves folder' ((Test-Path -LiteralPath (Join-Path $mvNoUndoDst 'm.md') -PathType Leaf) -and -not (Test-Path -LiteralPath $mvNoUndoSrc))

    # 8g. Get-SzaFileDoPatternFiles (CANONR-0770)
    $patDir = Join-Path $scratch 'pat-0770'
    $patSub = Join-Path $patDir 'sub'
    [void][IO.Directory]::CreateDirectory($patSub)
    $patA = Join-Path $patDir 'a.md'
    $patB = Join-Path $patDir 'b.txt'
    $patC = Join-Path $patSub 'c.md'
    [IO.File]::WriteAllText($patA, 'a', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($patB, 'b', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($patC, 'c', [Text.UTF8Encoding]::new($false))
    $patFlat = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir '*.md') | ForEach-Object FullName | Sort-Object)
    $patLit = @(Get-SzaFileDoPatternFiles -Pattern $patA | ForEach-Object FullName)
    $patNested = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir '*\*.md') | ForEach-Object FullName | Sort-Object)
    $patMiss = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir 'none\*.md'))
    $patDirMatch = @(Get-SzaFileDoPatternFiles -Pattern $patDir -Recurse | ForEach-Object FullName | Sort-Object)
    Check 'Get-SzaFileDoPatternFiles flat glob' (($patFlat -join '|') -eq $patA)
    Check 'Get-SzaFileDoPatternFiles literal file' (($patLit -join '|') -eq $patA)
    Check 'Get-SzaFileDoPatternFiles wildcard parent dir' (($patNested -join '|') -eq $patC)
    Check 'Get-SzaFileDoPatternFiles missing dir returns empty' ($patMiss.Count -eq 0)
    Check 'Get-SzaFileDoPatternFiles dir -Recurse' (($patDirMatch -join '|') -eq ((@($patA, $patB, $patC) | Sort-Object) -join '|'))

    # 8h. read-text binary-file (NUL byte) refusal falls back to native read (CANONR-0769)
    $nulSpec = Join-Path $scratch 'nul-spec-0769.md'
    $nulBytes = [Text.UTF8Encoding]::new($false).GetBytes("# Title`n**Status:** Approved`n") + [byte[]]@(0x00) + [Text.UTF8Encoding]::new($false).GetBytes("after`n")
    [IO.File]::WriteAllBytes($nulSpec, $nulBytes)
    $nulLines = @(Get-SzaFileDoTextLines -Path $nulSpec -Head 40)
    Check 'Get-SzaFileDoTextLines falls back on NUL byte' ($nulLines.Count -eq 3 -and $nulLines[1] -ceq '**Status:** Approved')
    $nulText = Get-SzaFileDoText -Path $nulSpec
    Check 'Get-SzaFileDoText falls back on NUL byte' ($nulText.Contains('**Status:** Approved') -and $nulText.Contains([char]0))
    $nulExact = Get-SzaFileDoTextExact -Path $nulSpec
    Check 'Get-SzaFileDoTextExact falls back on NUL byte' ($nulExact.Text.Contains('**Status:** Approved') -and $nulExact.Text.Contains([char]0) -and -not $nulExact.HasBom)

    # 9. Delete
    Remove-SzaFileDoItem -Path $movedFile -Permanent -NoUndo
    Check 'Remove-SzaFileDoItem deletes file' (-not (Test-Path -LiteralPath $movedFile))
    Remove-SzaFileDoItem -Path $movedTree -Permanent
    Check 'Remove-SzaFileDoItem deletes folder tree' (-not (Test-Path -LiteralPath $movedTree))
    Remove-SzaFileDoItem -Path (Join-Path $scratch 'missing-0463.txt') -Permanent
    Check 'Remove-SzaFileDoItem missing path is no-op' $true

    # 10. Friction detection + FixHint + JSONL log
    $frictionLog = Join-Path $scratch 'friction.jsonl'
    $env:FILEDO_CLI_FRICTION_LOG = $frictionLog
    $badRes = Invoke-SzaFileDoJson -Operation 'hash' -Arguments @('hash', '--definitely-invalid-flag-0463') 3>$null
    Check 'Invoke-SzaFileDoJson flags friction & FixHint' (-not $badRes.Ok -and [bool]$badRes.Friction -and [bool]$badRes.FixHint)
    Check 'FILEDO_CLI_FRICTION_LOG receives JSONL row' ((Test-Path -LiteralPath $frictionLog -PathType Leaf) -and (@(Get-Content -LiteralPath $frictionLog).Count -ge 1))

    # 11. Native fallback (FILEDO_CLI_DISABLE=1)
    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    Check 'Fallback disables Resolve-SzaFileDoCli' ($null -eq (Resolve-SzaFileDoCli))
    Check 'Fallback Get-SzaFileDoSha256 matches' ((Get-SzaFileDoSha256 -Path $f1) -ceq $v2Hash)
    $fbMap = Get-SzaFileDoDirSha256Map -Path $srcDir
    Check 'Fallback Get-SzaFileDoDirSha256Map maps alpha.txt' ($fbMap['alpha.txt'] -ceq $v2Hash)
    $fbCopy = Join-Path $scratch 'fb-copy.txt'
    Copy-SzaFileDoItem -Source $f1 -Destination $fbCopy -Replace -Permanent
    Check 'Fallback Copy-SzaFileDoItem copies file' (Test-Path -LiteralPath $fbCopy -PathType Leaf)
    $fbTreeDst = Join-Path $scratch 'fb-tree-copy'
    Copy-SzaFileDoItem -Source $srcDir -Destination $fbTreeDst -Replace -Permanent
    Check 'Fallback Copy-SzaFileDoItem copies dir tree' ((Test-Path -LiteralPath (Join-Path $fbTreeDst 'alpha.txt') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $fbTreeDst 'nested\beta.txt') -PathType Leaf))
    $fbMove = Join-Path $scratch 'fb-moved.txt'
    Move-SzaFileDoItem -Source $fbCopy -Destination $fbMove -Replace -Permanent
    Check 'Fallback Move-SzaFileDoItem moves file' ((Test-Path -LiteralPath $fbMove -PathType Leaf) -and -not (Test-Path -LiteralPath $fbCopy))
    $fbZip = Join-Path $scratch 'fb.zip'
    New-SzaFileDoZip -Source $srcDir -Destination $fbZip -IncludeRoot
    Check 'Fallback New-SzaFileDoZip creates zip' (Test-Path -LiteralPath $fbZip -PathType Leaf)
    Check 'Fallback Get-SzaFileDoZipEntry lists' (@(Get-SzaFileDoZipEntry -Path $plainZip | Where-Object { $_.Name -ceq 'alpha.txt' }).Count -eq 1)
    Check 'Fallback Get-SzaFileDoZipEntryText reads an entry' ((Get-SzaFileDoZipEntryText -Path $plainZip -Entry 'alpha.txt') -ceq "alpha-v2`n")
    Check 'Fallback Get-SzaFileDoZipEntryText absent is null' ($null -eq (Get-SzaFileDoZipEntryText -Path $plainZip -Entry 'nope.txt'))
    $fbExpandDst = Join-Path $scratch 'expand-fb'
    [void][IO.Directory]::CreateDirectory($fbExpandDst)
    [IO.File]::WriteAllText((Join-Path $fbExpandDst 'alpha.txt'), 'old-fb')
    Expand-SzaFileDoZip -Path $plainZip -Destination $fbExpandDst -Replace
    Check 'Fallback Expand-SzaFileDoZip overwrites and extracts nested' (([IO.File]::ReadAllText((Join-Path $fbExpandDst 'alpha.txt')) -ceq "alpha-v2`n") -and ([IO.File]::ReadAllText((Join-Path $fbExpandDst 'nested\beta.txt')) -ceq "beta-content`n"))
    Check 'Fallback Wait-SzaFileDoPid on a gone process' (Wait-SzaFileDoPid -ProcessId 999999 -Timeout '2s')
    $fbTi = Get-SzaFileDoTextInfo -Path $f2
    Check 'Fallback Get-SzaFileDoTextInfo returns files' (@($fbTi.files).Count -eq 1)
    $null = Invoke-SzaFileDoReplaceText -Path @($f2) -OldFile $newTxt -NewFile $oldTxt -Expect '1'
    Check 'Fallback Invoke-SzaFileDoReplaceText restores file' ([IO.File]::ReadAllText($f2) -eq "beta-content`n")
    Check 'Fallback Test-SzaFileDoProcessRunning detects pwsh' (Test-SzaFileDoProcessRunning -Name 'pwsh')
    Check 'Fallback Find-SzaFileDoFile matches' ((@(Find-SzaFileDoFile -Root $findDir -Name '*.toml' | Sort-Object) -join '|') -eq $findWant)
    Check 'Fallback Get-SzaFileDoChildFiles flat matches' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' | ForEach-Object FullName | Sort-Object) -join '|') -eq $flatWant)
    Check 'Fallback Get-SzaFileDoChildFiles -IncludeHidden matches' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -IncludeHidden | ForEach-Object FullName | Sort-Object) -join '|') -eq $flatAllWant)
    Check 'Fallback Get-SzaFileDoChildFiles -Recurse matches' ((@(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -Recurse | ForEach-Object FullName | Sort-Object) -join '|') -eq $findWant)
    Check 'Fallback Get-SzaFileDoChildDirectories -IncludeHidden matches' (@(Get-SzaFileDoChildDirectories -Path $findDir -IncludeHidden).Count -eq 2)
    $fbSelf = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check 'Fallback Get-SzaFileDoProcesses -ProcessId -Details finds self' ($fbSelf.Count -eq 1 -and $fbSelf[0].ProcessId -eq $PID -and [bool]$fbSelf[0].Path -and $null -ne $fbSelf[0].StartedAtUtc -and $null -ne $fbSelf[0].CPU)
    $fbEnv = @(Get-SzaFileDoEnvNames -Scope 'process')
    Check 'Fallback Get-SzaFileDoEnvNames returns PATH' ($fbEnv -contains 'PATH' -or $fbEnv -contains 'Path')
    $env:PATH = "$progDir$([IO.Path]::PathSeparator)$savedPath"
    Check 'Fallback Find-SzaFileDoProgram answers the program that runs' ((Find-SzaFileDoProgram -Name 'szaprog0817') -ieq $progCmd)
    Check 'Fallback Find-SzaFileDoProgram absent program is null' ($null -eq (Find-SzaFileDoProgram -Name 'szaprog0817-absent'))
    $env:PATH = $savedPath
    Check 'Fallback Get-SzaFileDoProcesses wildcard name finds self' (@(Get-SzaFileDoProcesses -Name 'pws*' | Where-Object ProcessId -EQ $PID).Count -eq 1)
    Check 'Fallback Get-SzaFileDoProcesses wildcard -Details finds self' (@(Get-SzaFileDoProcesses -Name 'pws*' -Details | Where-Object ProcessId -EQ $PID).Count -eq 1)
    $fbMkDir = Join-Path $scratch 'fb-mk\nested'
    New-SzaFileDoDirectory -Path $fbMkDir -Permanent
    Check 'Fallback New-SzaFileDoDirectory creates nested dir' (Test-Path -LiteralPath $fbMkDir -PathType Container)
    $fbInfo = Get-SzaFileDoFileInfo -Path $infoFile
    Check 'Fallback Get-SzaFileDoFileInfo matches size and time' ($null -ne $fbInfo -and $fbInfo.SizeBytes -eq $expectedLen -and $null -ne $fbInfo.ModTimeUtc)
    Check 'Fallback Get-SzaFileDoFileInfo missing path returns null' ($null -eq (Get-SzaFileDoFileInfo -Path (Join-Path $scratch 'absent-0753.txt')))
    $fbLinesAll = @(Get-SzaFileDoTextLines -Path $infoFile)
    $fbLinesHead = @(Get-SzaFileDoTextLines -Path $infoFile -Head 2)
    $fbLinesTail = @(Get-SzaFileDoTextLines -Path $infoFile -Tail 1)
    $fbLinesEmpty = @(Get-SzaFileDoTextLines -Path $emptyFile -Head 40)
    Check 'Fallback Get-SzaFileDoTextLines reads BOM UTF-8 lines' ($fbLinesAll.Count -eq 3 -and $fbLinesAll[0] -ceq 'Line 1' -and $fbLinesAll[1] -ceq 'Строка 2' -and $fbLinesAll[2] -ceq 'Line 3')
    Check 'Fallback Get-SzaFileDoTextLines -Head 2' ($fbLinesHead.Count -eq 2 -and $fbLinesHead[1] -ceq 'Строка 2')
    Check 'Fallback Get-SzaFileDoTextLines -Tail 1' ($fbLinesTail.Count -eq 1 -and $fbLinesTail[0] -ceq 'Line 3')
    Check 'Fallback Get-SzaFileDoTextLines empty file' ($fbLinesEmpty.Count -eq 0)
    $fbMixedItems = @(Get-SzaFileDoChildItems -Path $findDir | Sort-Object Name)
    $fbMixedAll = @(Get-SzaFileDoChildItems -Path $findDir -IncludeHidden | Sort-Object Name)
    Check 'Fallback Get-SzaFileDoChildItems skips hidden by default' ($fbMixedItems.Count -eq 2 -and (@($fbMixedItems | Where-Object { $_.PSIsContainer }).Count -eq 1))
    Check 'Fallback Get-SzaFileDoChildItems -IncludeHidden includes hidden' ($fbMixedAll.Count -eq 4)
    Check 'Fallback Get-SzaFileDoText -NormalizeEol matches' ((Get-SzaFileDoText -Path $twoNlFile -NormalizeEol) -ceq "a`n`n" -and (Get-SzaFileDoText -Path $noNlFile -NormalizeEol) -ceq "a`nb")
    Check 'Fallback Get-SzaFileDoText -PreserveEol matches CRLF/LF/mixed' ((Get-SzaFileDoText -Path $crlfFile -PreserveEol) -ceq $crlfWant -and (Get-SzaFileDoText -Path $lfFile -PreserveEol) -ceq $lfWant -and (Get-SzaFileDoText -Path $mixFile -PreserveEol) -ceq $mixWant)
    $fbExBom = Get-SzaFileDoTextExact -Path $crlfFile
    $fbExMix = Get-SzaFileDoTextExact -Path $mixFile
    Check 'Fallback Get-SzaFileDoTextExact reads BOM and mixed EOL' ($fbExBom.HasBom -and $fbExBom.Text -ceq $crlfWant -and -not $fbExMix.HasBom -and $fbExMix.Text -ceq $mixWant -and $fbExMix.Mixed)
    $fbTimeTarget = [DateTime]::SpecifyKind([DateTime]'2025-04-05T06:07:08.7654321', [DateTimeKind]::Utc)
    Set-SzaFileDoFileTime -Path $lfFile -LastWriteTimeUtc $fbTimeTarget -Permanent -NoUndo
    Check 'Fallback Set-SzaFileDoFileTime sets exact UTC ticks' ([IO.File]::GetLastWriteTimeUtc($lfFile).Ticks -eq $fbTimeTarget.Ticks)
    $fbWtFile = Join-Path $scratch 'fb-wt-0763.txt'
    Set-SzaFileDoText -Path $fbWtFile -Content "Привет`nworld`n" -Replace
    Check 'Fallback Set-SzaFileDoText matches bytes' ([Convert]::ToHexString([IO.File]::ReadAllBytes($fbWtFile)) -ceq [Convert]::ToHexString($wtWant))
    Set-SzaFileDoText -Path $fbWtFile -Content '' -Replace
    Check 'Fallback Set-SzaFileDoText writes empty file' ([IO.File]::ReadAllBytes($fbWtFile).Length -eq 0)
    $fbPatFlat = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir '*.md') | ForEach-Object FullName | Sort-Object)
    $fbPatLit = @(Get-SzaFileDoPatternFiles -Pattern $patA | ForEach-Object FullName)
    $fbPatNested = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir '*\*.md') | ForEach-Object FullName | Sort-Object)
    $fbPatMiss = @(Get-SzaFileDoPatternFiles -Pattern (Join-Path $patDir 'none\*.md'))
    $fbPatDirMatch = @(Get-SzaFileDoPatternFiles -Pattern $patDir -Recurse | ForEach-Object FullName | Sort-Object)
    Check 'Fallback Get-SzaFileDoPatternFiles flat glob' (($fbPatFlat -join '|') -eq ($patFlat -join '|'))
    Check 'Fallback Get-SzaFileDoPatternFiles literal file' (($fbPatLit -join '|') -eq ($patLit -join '|'))
    Check 'Fallback Get-SzaFileDoPatternFiles wildcard parent dir' (($fbPatNested -join '|') -eq ($patNested -join '|'))
    Check 'Fallback Get-SzaFileDoPatternFiles missing dir returns empty' ($fbPatMiss.Count -eq 0)
    Check 'Fallback Get-SzaFileDoPatternFiles dir -Recurse' (($fbPatDirMatch -join '|') -eq ($patDirMatch -join '|'))
    Remove-SzaFileDoItem -Path $fbMove -Permanent -NoUndo
    Check 'Fallback Remove-SzaFileDoItem deletes file' (-not (Test-Path -LiteralPath $fbMove))

    # 11b. Wave 2 fallback paths (CANONR-0870)
    $w2BadBytes = [byte[]](0xFF, 0xFE, 0x80, 0x00, 0x41)
    $w2BadFile = Join-Path $scratch 'w2-bad.bin'
    [IO.File]::WriteAllBytes($w2BadFile, $w2BadBytes)
    $fbRawBytes = Read-SzaFileDoBytes -Path $w2BadFile
    $fbEmptyBytes = Read-SzaFileDoBytes -Path $emptyFile
    Check 'Fallback Read-SzaFileDoBytes returns exact raw and empty bytes' (
        [Convert]::ToHexString($fbRawBytes) -ceq [Convert]::ToHexString($w2BadBytes) -and $fbEmptyBytes.Length -eq 0
    )
    $fbStrictThrew = $false
    try { $null = Get-SzaFileDoText -Path $w2BadFile -StrictUtf8 } catch { $fbStrictThrew = $true }
    Check 'Fallback Get-SzaFileDoText -StrictUtf8 throws on invalid UTF-8' $fbStrictThrew
    $fbBomUtf8 = Join-Path $scratch 'w2-fb-u8bom.txt'
    Set-SzaFileDoText -Path $fbBomUtf8 -Content 'hi' -Replace -Encoding 'utf-8' -Bom
    $fbBomU16 = Join-Path $scratch 'w2-fb-u16bom.txt'
    Set-SzaFileDoText -Path $fbBomU16 -Content 'hi' -Replace -Encoding 'utf-16le' -Bom
    Check 'Fallback Set-SzaFileDoText -Encoding/-Bom writes exact BOMs' (
        ([Convert]::ToHexString([IO.File]::ReadAllBytes($fbBomUtf8)) -ceq 'EFBBBF6869') -and
        ([Convert]::ToHexString([IO.File]::ReadAllBytes($fbBomU16)) -ceq 'FFFE68006900')
    )
    $fbSelfW2 = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check 'Fallback Get-SzaFileDoProcesses exposes StartTicks/Handle/Thread/Private' (
        $fbSelfW2.Count -eq 1 -and $null -ne $fbSelfW2[0].StartTicks -and $fbSelfW2[0].StartTicks -gt 0 -and
        $null -ne $fbSelfW2[0].HandleCount -and $null -ne $fbSelfW2[0].ThreadCount -and $null -ne $fbSelfW2[0].PrivateBytes
    )
    $fbStopGone = Stop-SzaFileDoProcess -ProcessId 999999 -Name 'pwsh.exe' -DryRun
    Check 'Fallback Stop-SzaFileDoProcess missing pid returns AlreadyGone' ($fbStopGone.Ok -and $fbStopGone.AlreadyGone -and $fbStopGone.ExitCode -eq 11)
    Wait-SzaFileDoDuration -Duration '1ms'
    Check 'Fallback Wait-SzaFileDoDuration succeeds' $true
    Check 'Fallback Test-SzaFileDoPath Any/Leaf/Container/missing' (
        (Test-SzaFileDoPath -Path $f1) -and
        (Test-SzaFileDoPath -Path $f1 -PathType Leaf) -and
        (-not (Test-SzaFileDoPath -Path $f1 -PathType Container)) -and
        (Test-SzaFileDoPath -Path $srcDir -PathType Container) -and
        (-not (Test-SzaFileDoPath -Path (Join-Path $scratch 'nope-0870')))
    )
    $fbAddZip = Join-Path $scratch 'w2-fb-add.zip'
    Add-SzaFileDoZipEntries -ArchivePath $fbAddZip -Path @($f1) -NameInArchive 'sub/one.txt' -Create -Replace
    $fbMapZip = Join-Path $scratch 'w2-fb-map.zip'
    New-SzaFileDoZipFromMap -Destination $fbMapZip -Entries ([ordered]@{ 'a/one.txt' = $f1; 'b/two.txt' = $f2 }) -Replace
    Check 'Fallback Add-SzaFileDoZipEntries and New-SzaFileDoZipFromMap rename entries' (
        ((@(Get-SzaFileDoZipEntry -Path $fbAddZip | ForEach-Object Name)) -contains 'sub/one.txt') -and
        ((@(Get-SzaFileDoZipEntry -Path $fbMapZip | ForEach-Object Name | Sort-Object) -join '|') -ceq 'a/one.txt|b/two.txt')
    )
    $fbExeInfo = Get-SzaFileDoFileInfo -Path (Get-Process -Id $PID).Path
    Check 'Fallback Get-SzaFileDoFileInfo exposes binary version text' (
        $null -ne $fbExeInfo -and [bool]$fbExeInfo.ProductVersionText -and [bool]$fbExeInfo.FileVersionText
    )

    # 12. Stats telemetry (CANONR-0751)
    $statRows = @(Get-Content -LiteralPath $statsLog | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'FILEDO_CLI_STATS_LOG receives probe row' (@($statRows | Where-Object { $_.step -eq 'probe' -and $_.way -eq 'filedo' }).Count -eq 1)
    Check 'Test-SzaFileDoProcessRunning logs filedo and fallback' (
        (@($statRows | Where-Object { $_.step -eq 'process-running' -and $_.way -eq 'filedo' }).Count -ge 1) -and
        (@($statRows | Where-Object { $_.step -eq 'process-running' -and $_.way -eq 'fallback' -and $_.reason -eq 'disabled' }).Count -ge 1)
    )
    Check 'FILEDO_CLI_STATS_LOG records fallback reason disabled' (@($statRows | Where-Object { $_.step -eq 'hash' -and $_.way -eq 'fallback' -and $_.reason -eq 'disabled' }).Count -ge 1)
    Check 'FILEDO_CLI_STATS_LOG records binary-file fallback for NUL read-text' (
        (@($statRows | Where-Object { $_.step -eq 'read-text-head' -and $_.way -eq 'fallback' -and $_.reason -eq 'binary-file' }).Count -ge 1) -and
        (@($statRows | Where-Object { $_.step -eq 'read-text-raw' -and $_.way -eq 'fallback' -and $_.reason -eq 'binary-file' }).Count -ge 1) -and
        (@($statRows | Where-Object { $_.step -eq 'read-text-exact-meta' -and $_.way -eq 'fallback' -and $_.reason -eq 'binary-file' }).Count -ge 1)
    )

    # 13. StrictMode probe state across nested script scopes (CANONR-0767)
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    $env:FILEDO_CLI_STATS_LOG = '0'
    $nestedScopeScript = Join-Path $scratch 'nested-scope-0767.ps1'
    $nestedBody = @(
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference = ''Stop'''
        '$before = $null -ne (Get-Variable -Name ''SzaFileDoCliProbed'' -Scope Script -ErrorAction SilentlyContinue)'
        '$cliInner = Resolve-SzaFileDoCli'
        '$reasonInner = Get-SzaFileDoFallbackReason ''none'''
        '$after = $null -ne (Get-Variable -Name ''SzaFileDoCliProbed'' -Scope Script -ErrorAction SilentlyContinue)'
        '[pscustomobject]@{ Before = $before; After = $after; Found = ($null -ne $cliInner); Reason = $reasonInner }'
    ) -join "`n"
    [IO.File]::WriteAllText($nestedScopeScript, $nestedBody, [Text.UTF8Encoding]::new($false))
    $nestedRes = & $nestedScopeScript
    Check 'Resolve-SzaFileDoCli succeeds in nested StrictMode script scope' (-not $nestedRes.Before -and $nestedRes.After -and $nestedRes.Found -and $nestedRes.Reason -eq 'none')

    Remove-Variable -Name 'SzaFileDoCliProbed', 'SzaFileDoCliCache', 'SzaFileDoCliFallbackReason' -Scope Script -ErrorAction SilentlyContinue
    $unsetReason = Get-SzaFileDoFallbackReason 'unset-default'
    $unsetCli = Resolve-SzaFileDoCli
    Check 'Resolve-SzaFileDoCli and Get-SzaFileDoFallbackReason succeed with unset script vars' ($unsetReason -eq 'unset-default' -and $null -ne $unsetCli)

    # 14. Dot-source scope isolation and AST prefix guard (CANONR-0801)
    $agentLockPath = Join-Path $repoRoot 'tools\harness\locks\agent-lock.ps1'
    $env:FILEDO_CLI_DISABLE = '1'
    $env:FILEDO_CLI_STATS_LOG = '0'

    # 14a. Caller pre-defines *-FileDo* functions and $script:FileDoCli* vars, then dot-sources harness files
    $isoBeforeScript = Join-Path $scratch 'scope-iso-before-0801.ps1'
    $isoBeforeBody = @(
        'param([string]$FileDoHelper, [string]$AgentLock, [string]$SampleFile)'
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference = ''Stop'''
        'function Invoke-FileDoJson { param([string]$Operation, [switch]$SilentExitCodes) [pscustomobject]@{ Origin = ''caller-invoke''; Silent = [bool]$SilentExitCodes; Op = $Operation } }'
        'function Copy-FileDoItem { param([string]$Source, [string]$Destination) ''caller-copy'' }'
        'function Move-FileDoItem { param([string]$Source, [string]$Destination) ''caller-move'' }'
        'function New-FileDoZip { param([string]$Source, [string]$Destination) ''caller-zip'' }'
        '$script:FileDoCliProbed = ''caller-probed'''
        '$script:FileDoCliCache = @{ owner = ''caller'' }'
        '. $FileDoHelper'
        '. $AgentLock'
        '$invRes = Invoke-FileDoJson -Operation ''op'' -SilentExitCodes'
        '$copyRes = Copy-FileDoItem -Source ''a'' -Destination ''b'''
        '$moveRes = Move-FileDoItem -Source ''a'' -Destination ''b'''
        '$zipRes = New-FileDoZip -Source ''a'' -Destination ''b'''
        '$leakedOld = @(''Get-FileDoSha256'', ''Reset-FileDoCliCache'', ''Resolve-FileDoCli'', ''ConvertTo-FileDoFullPath'', ''Set-FileDoText'') | Where-Object { Test-Path -LiteralPath "Function:\$_" }'
        '[pscustomobject]@{'
        '    InvokeOk = ($invRes.Origin -ceq ''caller-invoke'' -and $invRes.Silent -and $invRes.Op -ceq ''op'')'
        '    CopyOk = ($copyRes -ceq ''caller-copy'')'
        '    MoveOk = ($moveRes -ceq ''caller-move'')'
        '    ZipOk = ($zipRes -ceq ''caller-zip'')'
        '    ProbedOk = ($script:FileDoCliProbed -ceq ''caller-probed'')'
        '    CacheOk = ($script:FileDoCliCache -is [hashtable] -and $script:FileDoCliCache.owner -ceq ''caller'')'
        '    LeakedOld = @($leakedOld)'
        '    SzaWorks = ((Get-SzaFileDoFallbackReason) -ceq ''disabled'' -and (ConvertTo-SzaFileDoFullPath $SampleFile) -ceq [IO.Path]::GetFullPath($SampleFile) -and $null -eq (Resolve-SzaFileDoCli))'
        '}'
    ) -join "`n"
    [IO.File]::WriteAllText($isoBeforeScript, $isoBeforeBody, [Text.UTF8Encoding]::new($false))
    $isoBefore = & $isoBeforeScript -FileDoHelper $helperPath -AgentLock $agentLockPath -SampleFile $f1
    Check 'Scope isolation (before): caller *-FileDo* functions and custom -SilentExitCodes untouched' ($isoBefore.InvokeOk -and $isoBefore.CopyOk -and $isoBefore.MoveOk -and $isoBefore.ZipOk)
    Check 'Scope isolation (before): caller $script:FileDoCliProbed and $script:FileDoCliCache untouched' ($isoBefore.ProbedOk -and $isoBefore.CacheOk)
    Check 'Scope isolation (before): zero unnamespaced *-FileDo* functions leaked' ($isoBefore.LeakedOld.Count -eq 0) ($isoBefore.LeakedOld -join ', ')
    Check 'Scope isolation (before): *-SzaFileDo* functions work alongside caller definitions' $isoBefore.SzaWorks

    # 14b. Harness dot-sourced first, then project defines *-FileDo* functions and $script:FileDoCli* vars
    $isoAfterScript = Join-Path $scratch 'scope-iso-after-0801.ps1'
    $isoAfterBody = @(
        'param([string]$FileDoHelper, [string]$SampleFile, [string]$ExpectedHash, [string]$CopyDst)'
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference = ''Stop'''
        '. $FileDoHelper'
        'function Invoke-FileDoJson { param([string]$Operation, [switch]$SilentExitCodes) throw ''project Invoke-FileDoJson called'' }'
        'function Copy-FileDoItem { param([string]$Source, [string]$Destination) throw ''project Copy-FileDoItem called'' }'
        'function Move-FileDoItem { param([string]$Source, [string]$Destination) throw ''project Move-FileDoItem called'' }'
        'function New-FileDoZip { param([string]$Source, [string]$Destination) throw ''project New-FileDoZip called'' }'
        'function Get-FileDoSha256 { param([string]$Path) throw ''project Get-FileDoSha256 called'' }'
        'function ConvertTo-FileDoFullPath { param([string]$Path) throw ''project ConvertTo-FileDoFullPath called'' }'
        'function Get-FileDoFallbackReason { param([string]$Default) throw ''project Get-FileDoFallbackReason called'' }'
        '$script:FileDoCliProbed = ''project-probed'''
        '$script:FileDoCliCache = @{ owner = ''project'' }'
        'Reset-SzaFileDoCliCache'
        'Copy-SzaFileDoItem -Source $SampleFile -Destination $CopyDst -Replace -Permanent'
        '[pscustomobject]@{'
        '    HashOk = ((Get-SzaFileDoSha256 -Path $SampleFile) -ceq $ExpectedHash)'
        '    FullOk = ((ConvertTo-SzaFileDoFullPath $SampleFile) -ceq [IO.Path]::GetFullPath($SampleFile))'
        '    CopyOk = ([IO.File]::Exists($CopyDst))'
        '    ReasonOk = ((Get-SzaFileDoFallbackReason) -ceq ''disabled'')'
        '    ProjVarsOk = ($script:FileDoCliProbed -ceq ''project-probed'' -and $script:FileDoCliCache.owner -ceq ''project'')'
        '}'
    ) -join "`n"
    [IO.File]::WriteAllText($isoAfterScript, $isoAfterBody, [Text.UTF8Encoding]::new($false))
    $isoCopyDst = Join-Path $scratch 'iso-after-copy.txt'
    $isoAfter = & $isoAfterScript -FileDoHelper $helperPath -SampleFile $f1 -ExpectedHash $v2Hash -CopyDst $isoCopyDst
    Check 'Scope isolation (after): *-SzaFileDo* unaffected by later project *-FileDo* definitions' ($isoAfter.HashOk -and $isoAfter.FullOk -and $isoAfter.CopyOk -and $isoAfter.ReasonOk)
    Check 'Scope isolation (after): project $script:FileDoCli* vars untouched by Reset-SzaFileDoCliCache' $isoAfter.ProjVarsOk

    # 14c. AST guard: filedo-cli.ps1 defines only <Verb>-SzaFileDo* functions and $script:SzaFileDoCli* vars
    $astTokens = $null
    $astErrors = $null
    $helperAst = [System.Management.Automation.Language.Parser]::ParseFile($helperPath, [ref]$astTokens, [ref]$astErrors)
    $allFns = @($helperAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
    $badFns = @($allFns | Where-Object { $_.Name -notmatch '^[A-Za-z]+-SzaFileDo' } | ForEach-Object { $_.Name })
    $allScriptVars = @($helperAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.IsScript }, $true))
    $badScriptVars = @($allScriptVars | Where-Object { $_.VariablePath.UserPath -notmatch '^script:SzaFileDo(Cli|FastType$)' } | ForEach-Object { $_.Extent.Text })
    Check 'AST guard: filedo-cli.ps1 parses cleanly and defines only *-SzaFileDo* functions' ($astErrors.Count -eq 0 -and $allFns.Count -gt 0 -and $badFns.Count -eq 0) ($badFns -join ', ')
    Check 'AST guard: filedo-cli.ps1 references only $script:SzaFileDoCli* and SzaFileDoFastType script variables' ($allScriptVars.Count -gt 0 -and $badScriptVars.Count -eq 0) ($badScriptVars -join ', ')
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

    # 15. Persistent probe cache (CANONR-0777)
    $cacheFile = Join-Path $scratch 'probe-cache-0777.tsv'
    $cacheStats = Join-Path $scratch 'probe-stats-0777.jsonl'
    $env:FILEDO_CLI_PROBE_CACHE = $cacheFile
    $env:FILEDO_CLI_STATS_LOG = $cacheStats
    Reset-SzaFileDoCliCache
    $liveCli = Resolve-SzaFileDoCli
    $liveOpsCount = $liveCli.Ops.Count
    $liveNoHistCount = $liveCli.NoHistOps.Count
    $liveHasOpt = Test-SzaFileDoCliOption -Operation 'backup' -Option '--include-root'
    $cacheHeader = if (Test-Path -LiteralPath $cacheFile -PathType Leaf) { (Get-Content -LiteralPath $cacheFile -TotalCount 1) } else { '' }
    Check 'Probe cache writes v2 file on miss' ($cacheHeader -ceq 'sza-filedo-probe-v2' -and $liveOpsCount -gt 0)

    Reset-SzaFileDoCliCache
    $hitCli = Resolve-SzaFileDoCli
    $hitHasOp = Test-SzaFileDoCliOperation 'query processes'
    $hitHasOpt = Test-SzaFileDoCliOption -Operation 'backup' -Option '--include-root'
    $hitRows = @(Get-Content -LiteralPath $cacheStats | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'Probe cache hit preserves ops, noHist, and lazy options' (
        $null -ne $hitCli -and
        $hitCli.Ops.Count -eq $liveOpsCount -and
        $hitCli.NoHistOps.Count -eq $liveNoHistCount -and
        $hitHasOp -and
        ($hitHasOpt -eq $liveHasOpt) -and
        (@($hitRows | Where-Object { $_.step -eq 'probe' -and $_.way -eq 'filedo' -and $_.reason -eq 'cache' }).Count -eq 1)
    ) "ops=$($hitCli.Ops.Count)/$liveOpsCount noHist=$($hitCli.NoHistOps.Count)/$liveNoHistCount opt=$hitHasOpt/$liveHasOpt"

    # Mismatched header version, mismatched length, and corrupt content must all re-probe live and rewrite v2
    $goodLines = [IO.File]::ReadAllLines($cacheFile, [Text.Encoding]::UTF8)
    $badHeader = @('sza-filedo-probe-v1') + $goodLines[1..($goodLines.Length - 1)]
    [IO.File]::WriteAllLines($cacheFile, $badHeader, [Text.UTF8Encoding]::new($false))
    Reset-SzaFileDoCliCache
    $reprobeHdr = Resolve-SzaFileDoCli
    Check 'Probe cache invalidates on header version mismatch' ($null -ne $reprobeHdr -and $reprobeHdr.Ops.Count -eq $liveOpsCount -and (Get-Content -LiteralPath $cacheFile -TotalCount 1) -ceq 'sza-filedo-probe-v2')

    $badLen = @($goodLines)
    $badLen[2] = '1'
    [IO.File]::WriteAllLines($cacheFile, $badLen, [Text.UTF8Encoding]::new($false))
    Reset-SzaFileDoCliCache
    $reprobeLen = Resolve-SzaFileDoCli
    Check 'Probe cache invalidates on exe length mismatch' ($null -ne $reprobeLen -and $reprobeLen.Ops.Count -eq $liveOpsCount)

    $badTicks = @($goodLines)
    $badTicks[3] = '1'
    [IO.File]::WriteAllLines($cacheFile, $badTicks, [Text.UTF8Encoding]::new($false))
    Reset-SzaFileDoCliCache
    $reprobeTicks = Resolve-SzaFileDoCli
    Check 'Probe cache invalidates on exe timestamp mismatch' ($null -ne $reprobeTicks -and $reprobeTicks.Ops.Count -eq $liveOpsCount)

    [IO.File]::WriteAllText($cacheFile, "corrupt`ngarbage`n", [Text.UTF8Encoding]::new($false))
    Reset-SzaFileDoCliCache
    $reprobeCorrupt = Resolve-SzaFileDoCli
    Check 'Probe cache recovers from corrupt file' ($null -ne $reprobeCorrupt -and $reprobeCorrupt.Ops.Count -eq $liveOpsCount -and (Get-Content -LiteralPath $cacheFile -TotalCount 1) -ceq 'sza-filedo-probe-v2')

    $reprobeRows = @(Get-Content -LiteralPath $cacheStats | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'Probe cache invalidations trigger live probes' ((@($reprobeRows | Where-Object { $_.step -eq 'probe' -and $_.way -eq 'filedo' -and $_.reason -eq '' }).Count) -eq 5)

    $offCache = Join-Path $scratch 'probe-cache-off-0777.tsv'
    $env:FILEDO_CLI_PROBE_CACHE = '0'
    Reset-SzaFileDoCliCache
    $null = Resolve-SzaFileDoCli
    $env:FILEDO_CLI_PROBE_CACHE = $offCache
    $env:FILEDO_CLI_DISABLE = '1'
    Reset-SzaFileDoCliCache
    $disRes = Resolve-SzaFileDoCli
    Check 'Probe cache honours disabled cache and FILEDO_CLI_DISABLE=1' ($null -eq $disRes -and -not (Test-Path -LiteralPath $offCache))
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

    # CANONR-0815: the short command list first, the full one only when exit 10 refuses it. Stub FileDO.
    if ($env:OS -eq 'Windows_NT') {
        $savedExe = $env:FILEDO_CLI_EXE
        $env:FILEDO_CLI_STATS_LOG = Join-Path $scratch 'probe-stats-0815.jsonl'
        try {
            $manifest = '{"families":[{"operations":[{"name":"query x","options":["nohist"]}]}],"commands":[{"name":"version"}]}'
            foreach ($mode in @('short', 'refused')) {
                $stub = Join-Path $scratch "stub-$mode.cmd"
                $calls = Join-Path $scratch "stub-$mode.calls"
                $compact = if ($mode -eq 'refused') { 'echo {"exitCode":10}& exit /b 10' } else { "echo $manifest& exit /b 0" }
                [IO.File]::WriteAllText($stub, "@echo off`r`n>>`"$calls`" echo %*`r`nif `"%2`"==`"--compact`" ($compact)`r`necho $manifest`r`n")
                $env:FILEDO_CLI_EXE = $stub
                $env:FILEDO_CLI_PROBE_CACHE = Join-Path $scratch "stub-$mode.tsv"
                $warn = $null
                Reset-SzaFileDoCliCache
                $first = Resolve-SzaFileDoCli -WarningVariable warn 3>$null
                Reset-SzaFileDoCliCache
                $second = Resolve-SzaFileDoCli
                $seen = @(Get-Content -LiteralPath $calls | ForEach-Object { $_.Trim() })
                $want = if ($mode -eq 'refused') { 'commands --compact --json|commands --json' } else { 'commands --compact --json' }
                Check "Probe asks the short list first, cache repeats no call ($mode)" (
                    $null -ne $first -and $first.Ops.Count -eq 2 -and $first.NoHistOps.Count -eq 1 -and
                    $null -ne $second -and $second.Ops.Count -eq 2 -and -not $warn -and (($seen -join '|') -ceq $want)
                ) "calls=$($seen -join '|') warn=$warn"
            }
            # CANONR-0817: a wildcard name goes to FileDO only when its list has `wait --name`.
            $answer = '{"exitCode":0,"data":{"processes":[{"pid":1,"name":"qemu-system-x86_64.exe"},{"pid":2,"name":"other.exe"}]}}'
            foreach ($mode in @('older', 'newer')) {
                $waitOpt = if ($mode -eq 'newer') { '--name' } else { '--pid' }
                $list = '{"families":[{"operations":[{"name":"query processes","options":["--name"]},{"name":"wait","options":["' + $waitOpt + '"]}]}]}'
                $stub = Join-Path $scratch "stub-wild-$mode.cmd"
                $calls = Join-Path $scratch "stub-wild-$mode.calls"
                [IO.File]::WriteAllText($stub, "@echo off`r`n>>`"$calls`" echo %*`r`nif `"%1`"==`"commands`" (echo $list& exit /b 0)`r`necho $answer`r`n")
                $env:FILEDO_CLI_EXE = $stub
                $env:FILEDO_CLI_PROBE_CACHE = '0'
                Reset-SzaFileDoCliCache
                $found = @(Get-SzaFileDoProcesses -Name 'qemu-system-*')
                $query = @(Get-Content -LiteralPath $calls | Where-Object { $_ -like 'query processes*' })
                $passed = "$query" -like '*--name qemu-system-`*.exe*'
                $ok = if ($mode -eq 'newer') { $passed } else { -not ("$query" -like '*--name*') -and $found.Count -eq 1 -and $found[0].ProcessId -eq 1 }
                Check "Wildcard process name ($mode FileDO list)" ($query.Count -eq 1 -and $ok) "query=$query found=$($found.Count)"
            }
        } finally {
            if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
            $env:FILEDO_CLI_STATS_LOG = $statsLog
            $env:FILEDO_CLI_PROBE_CACHE = '0'
            Reset-SzaFileDoCliCache
        }
    }

    # CANONR-0808: many listings in one call. The chain answer is stubbed: no installed build declares --with-data yet.
    $setA = Join-Path $scratch 'set-a'
    $setB = Join-Path $scratch 'set-b'
    [void][IO.Directory]::CreateDirectory((Join-Path $setA 'child'))
    [void][IO.Directory]::CreateDirectory($setB)
    [IO.File]::WriteAllText((Join-Path $setA 'one.json'), '{}')
    [IO.File]::WriteAllText((Join-Path $setB 'two.json'), '{}')
    $setQueries = @(
        @{ Path = $setA; Filter = '*.json' },
        @{ Path = $setA; Type = 'dir' },
        @{ Path = $setB; Filter = '*.json' },
        @{ Path = (Join-Path $scratch 'set-absent') }
    )
    $plain = Get-SzaFileDoListingSet -Query $setQueries
    Check 'Get-SzaFileDoListingSet answers in query order' ($plain.Count -eq 4 -and $plain[0][0].Name -ceq 'one.json' -and (Split-Path -Leaf $plain[1][0]) -ceq 'child' -and $plain[2][0].Name -ceq 'two.json' -and @($plain[3]).Count -eq 0)
    & {
        $script:setChainCalls = 0
        function Test-SzaFileDoService { $true }
        function Test-SzaFileDoCliOption { $true }
        function Invoke-SzaFileDoJson {
            param($Operation, $Arguments, $AllowExitCodes, [switch]$NoStat)
            if ($Operation -ne 'chain') { return [pscustomobject]@{ Available = $false; Ok = $false; ExitCode = -1; Json = $null } }
            $script:setChainCalls++
            $json = '{"data":{"steps":[{"step":1,"exitCode":0,"data":{"files":[{"path":"one.json"}]}},{"step":2,"exitCode":0,"data":{"type":"dir","entries":[{"path":"child"}]}},{"step":3,"exitCode":0,"data":{"files":[],"dataCut":true}}]}}'
            [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ($json | ConvertFrom-Json) }
        }
        $chained = Get-SzaFileDoListingSet -Query $setQueries
        Check 'Get-SzaFileDoListingSet takes one chain call' ($script:setChainCalls -eq 1 -and $chained[0][0].Name -ceq 'one.json' -and (Split-Path -Leaf $chained[1][0]) -ceq 'child' -and @($chained[3]).Count -eq 0)
        Check 'Get-SzaFileDoListingSet asks a cut step again by itself' (@($chained[2]).Count -eq 1 -and $chained[2][0].Name -ceq 'two.json')
    }

    # 16. Wave 2 live FileDO 2612242211 helpers and older/newer capability gating (CANONR-0870)
    $w2Stats = Join-Path $scratch 'w2-stats.jsonl'
    $env:FILEDO_CLI_STATS_LOG = $w2Stats
    $env:FILEDO_CLI_PROBE_CACHE = '0'
    Reset-SzaFileDoCliCache
    $w2CrFile = Join-Path $scratch 'w2-cr.txt'
    [IO.File]::WriteAllBytes($w2CrFile, [Text.UTF8Encoding]::new($false).GetBytes("p`rq`r"))
    $w2MixText = Get-SzaFileDoText -Path $mixFile -PreserveEol
    $w2CrText = Get-SzaFileDoText -Path $w2CrFile -PreserveEol
    $w2MixExact = Get-SzaFileDoTextExact -Path $mixFile
    $w2StrictThrew = $false
    try { $null = Get-SzaFileDoText -Path $w2BadFile -StrictUtf8 } catch { $w2StrictThrew = $true }
    $w2RawBytes = Read-SzaFileDoBytes -Path $w2BadFile
    $w2EmptyBytes = Read-SzaFileDoBytes -Path $emptyFile
    $w2BomU8 = Join-Path $scratch 'w2-u8bom.txt'
    Set-SzaFileDoText -Path $w2BomU8 -Content 'hi' -Replace -Encoding 'utf-8' -Bom
    $w2BomU16 = Join-Path $scratch 'w2-u16bom.txt'
    Set-SzaFileDoText -Path $w2BomU16 -Content 'hi' -Replace -Encoding 'utf-16le' -Bom
    $w2Rows = @(Get-Content -LiteralPath $w2Stats | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    Check 'Wave 2 read-text --keep-eol keeps mixed and CR files on FileDO' (
        $w2MixText -ceq $mixWant -and $w2CrText -ceq "p`rq`r" -and $w2MixExact.Mixed -and $w2MixExact.Text -ceq $mixWant -and
        (@($w2Rows | Where-Object { $_.step -eq 'read-text-exact' -and $_.way -eq 'filedo' }).Count -ge 2) -and
        (@($w2Rows | Where-Object { $_.step -eq 'read-text-exact-meta' -and $_.way -eq 'filedo' }).Count -ge 1)
    )
    Check 'Wave 2 read-text -StrictUtf8 throws on invalid UTF-8' $w2StrictThrew
    Check 'Wave 2 Read-SzaFileDoBytes reads raw and empty files via FileDO' (
        [Convert]::ToHexString($w2RawBytes) -ceq [Convert]::ToHexString($w2BadBytes) -and
        $w2EmptyBytes.Length -eq 0 -and
        (@($w2Rows | Where-Object { $_.step -eq 'read-bytes' -and $_.way -eq 'filedo' }).Count -ge 2)
    )
    Check 'Wave 2 Set-SzaFileDoText writes UTF-8 and UTF-16LE BOMs via FileDO' (
        ([Convert]::ToHexString([IO.File]::ReadAllBytes($w2BomU8)) -ceq 'EFBBBF6869') -and
        ([Convert]::ToHexString([IO.File]::ReadAllBytes($w2BomU16)) -ceq 'FFFE68006900')
    )
    $juncRoot = Join-Path $scratch 'w2-junc'
    $juncTgt = Join-Path $juncRoot 'tgt'
    $juncLink = Join-Path $juncRoot 'linkdir'
    [void][IO.Directory]::CreateDirectory($juncTgt)
    [IO.File]::WriteAllText((Join-Path $juncTgt 'inside.txt'), 'ok', [Text.UTF8Encoding]::new($false))
    if ($env:OS -eq 'Windows_NT') {
        $null = cmd /c mklink /J "`"$juncLink`"" "`"$juncTgt`"" 2>$null
        $w2Dirs = @(Get-SzaFileDoChildDirectories -Path $juncRoot | ForEach-Object { Split-Path -Leaf $_ } | Sort-Object)
        $w2Items = @(Get-SzaFileDoChildItems -Path $juncRoot | ForEach-Object Name | Sort-Object)
        Check 'Wave 2 list --links includes junctions in dirs and items' (
            (($w2Dirs -join '|') -ceq 'linkdir|tgt') -and (($w2Items -join '|') -ceq 'linkdir|tgt')
        ) "dirs=$($w2Dirs -join '|') items=$($w2Items -join '|')"
    }
    $savedNoSvc = $env:FILEDO_CLI_NO_SERVICE
    try {
        $env:FILEDO_CLI_NO_SERVICE = '1'
        $w2NoSvcFiles = @(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -Recurse | ForEach-Object FullName | Sort-Object)
        $w2NoSvcFind = @(Find-SzaFileDoFile -Root $findDir -Name '*.toml' | Sort-Object)
        $w2NoSvcRows = @(Get-Content -LiteralPath $w2Stats | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
        Check 'Wave 2 list runs on FileDO with FILEDO_CLI_NO_SERVICE=1' (
            (($w2NoSvcFiles -join '|') -ceq $findWant) -and
            (($w2NoSvcFind -join '|') -ceq $findWant) -and
            (@($w2NoSvcRows | Where-Object { $_.step -eq 'list-files-recurse' -and $_.way -eq 'filedo' }).Count -ge 1) -and
            (@($w2NoSvcRows | Where-Object { $_.step -eq 'find-file' -and $_.way -eq 'filedo' }).Count -ge 1)
        )
    } finally {
        if ($null -ne $savedNoSvc) { $env:FILEDO_CLI_NO_SERVICE = $savedNoSvc } else { Remove-Item Env:FILEDO_CLI_NO_SERVICE -ErrorAction SilentlyContinue }
    }
    $w2Self = @(Get-SzaFileDoProcesses -ProcessId $PID -Details)
    Check 'Wave 2 Get-SzaFileDoProcesses exposes exact StartTicks and counts' (
        $w2Self.Count -eq 1 -and $w2Self[0].ExactStartTime -and $w2Self[0].StartTicks -gt 0 -and
        $w2Self[0].HandleCount -gt 0 -and $w2Self[0].ThreadCount -gt 0 -and $w2Self[0].PrivateBytes -gt 0
    )
    $w2StopGone = Stop-SzaFileDoProcess -ProcessId 999999 -Name 'pwsh.exe' -DryRun
    Check 'Wave 2 Stop-SzaFileDoProcess dry-run missing pid returns AlreadyGone' ($w2StopGone.Ok -and $w2StopGone.AlreadyGone -and $w2StopGone.ExitCode -eq 11)
    Wait-SzaFileDoDuration -Duration '1ms'
    Check 'Wave 2 Wait-SzaFileDoDuration runs via FileDO' (@(Get-Content -LiteralPath $w2Stats | Where-Object { $_ -match '"step":"wait-for".*"way":"filedo"' }).Count -ge 1)
    Check 'Wave 2 Test-SzaFileDoPath Any/Leaf/Container/missing' (
        (Test-SzaFileDoPath -Path $f1) -and
        (Test-SzaFileDoPath -Path $f1 -PathType Leaf) -and
        (-not (Test-SzaFileDoPath -Path $f1 -PathType Container)) -and
        (Test-SzaFileDoPath -Path $srcDir -PathType Container) -and
        (-not (Test-SzaFileDoPath -Path (Join-Path $scratch 'nope-0870')))
    )
    $w2AddZip = Join-Path $scratch 'w2-add.zip'
    Add-SzaFileDoZipEntries -ArchivePath $w2AddZip -Path @($f1) -NameInArchive 'sub/one.txt' -Create -Replace
    $w2MapZip = Join-Path $scratch 'w2-map.zip'
    New-SzaFileDoZipFromMap -Destination $w2MapZip -Entries ([ordered]@{ 'a/one.txt' = $f1; 'b/two.txt' = $f2 }) -Replace
    Check 'Wave 2 Add-SzaFileDoZipEntries and New-SzaFileDoZipFromMap create zips via FileDO' (
        ((@(Get-SzaFileDoZipEntry -Path $w2AddZip | ForEach-Object Name)) -contains 'sub/one.txt') -and
        ((@(Get-SzaFileDoZipEntry -Path $w2MapZip | ForEach-Object Name | Sort-Object) -join '|') -ceq 'a/one.txt|b/two.txt')
    )
    $w2ExeInfo = Get-SzaFileDoFileInfo -Path (Get-Process -Id $PID).Path
    Check 'Wave 2 Get-SzaFileDoFileInfo exposes binary version text via FileDO' (
        $null -ne $w2ExeInfo -and [bool]$w2ExeInfo.ProductVersionText -and [bool]$w2ExeInfo.FileVersionText
    )

    # Capability gating mocks: bare process name, older no-service bypass, older read-text, process stop exit 12, query vm
    & {
        $script:seenArgs = @{}
        $script:mode = 'newer'
        function Test-SzaFileDoService { $false }
        function Test-SzaFileDoMcpReady { $false }
        function Get-SzaFileDoFast { $null }
        function Test-SzaFileDoCliOperation { param([string]$Name) if ($Name -eq 'query vm') { return ($script:mode -eq 'newer') }; return $true }
        function Test-SzaFileDoCliOption {
            param([string]$Operation, [string]$Option)
            if ($script:mode -eq 'older') { return $false }
            return $true
        }
        function Invoke-SzaFileDoJson {
            param($Operation, $Arguments, $AllowExitCodes, $Step, [switch]$NoStat)
            $script:seenArgs[$Operation] = @($Arguments)
            if ($Operation -eq 'query processes') {
                return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ('{"exitCode":0,"data":{"processes":[{"pid":42,"name":"pwsh.exe","startTicks":639000000000000000,"handleCount":10,"threadCount":2,"privateBytes":1024}]}}' | ConvertFrom-Json) }
            }
            if ($Operation -eq 'process stop') {
                return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 12; Json = ('{"exitCode":12,"reason":"refused"}' | ConvertFrom-Json) }
            }
            if ($Operation -eq 'query vm') {
                return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ('{"exitCode":0,"data":{"guests":[{"name":"STAGE","id":"id1","state":"Saved","uptimeSeconds":0,"memoryBytes":0,"processorCount":4,"generation":2,"addresses":[],"disks":["a.vhdx"]}]}}' | ConvertFrom-Json) }
            }
            if ($Operation -eq 'read-text') {
                return [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ('{"exitCode":0,"data":{"text":"a\nb","mixed":true,"lineEndings":"mixed","trailingNewline":"none","hasBroken":false,"encoding":{"name":"utf-8","bom":false}}}' | ConvertFrom-Json) }
            }
            return [pscustomobject]@{ Available = $false; Ok = $false; ExitCode = -1; Json = $null }
        }
        $null = Get-SzaFileDoProcesses -Name 'pwsh'
        $barePassed = ($script:seenArgs['query processes'] -join ' ') -ceq 'query processes --name pwsh'
        $stopRefused = Stop-SzaFileDoProcess -ProcessId 42 -Name 'pwsh.exe' -Tree -Force -Wait '2s'
        $vms = @(Get-SzaFileDoVms -Name 'STAGE')
        $script:mode = 'older'
        $script:seenArgs = @{}
        $null = Get-SzaFileDoProcesses -Name 'pwsh'
        $exeAppended = ($script:seenArgs['query processes'] -join ' ') -ceq 'query processes --name pwsh.exe'
        $oldList = @(Get-SzaFileDoChildFiles -Path $findDir -Filter '*.toml' -Recurse)
        $oldMix = Get-SzaFileDoText -Path $mixFile -PreserveEol
        $oldHasNoKeep = ($script:seenArgs['read-text'] -notcontains '--keep-eol')
        Check 'Wave 2 gating: newer passes bare name, stop exit 12 refuses, query vm normalizes' (
            $barePassed -and $stopRefused.Refused -and -not $stopRefused.Ok -and $stopRefused.ExitCode -eq 12 -and
            $vms.Count -eq 1 -and $vms[0].Name -ceq 'STAGE' -and $vms[0].ProcessorCount -eq 4
        ) "args=$($script:seenArgs['query processes'] -join ' ')"
        Check 'Wave 2 gating: older appends .exe, skips no-service list, keeps legacy read-text' (
            $exeAppended -and $oldList.Count -eq 2 -and (-not $script:seenArgs.ContainsKey('list')) -and $oldMix -ceq $mixWant -and $oldHasNoKeep
        )
    }
    $env:FILEDO_CLI_STATS_LOG = $statsLog

    # 17. Existence parity with Test-Path -LiteralPath, the batch form and the guard census (CANONR-0878)
    $exBox = Join-Path $scratch 'ex-0878'
    [void][IO.Directory]::CreateDirectory((Join-Path $exBox 'dir'))
    [IO.File]::WriteAllText((Join-Path $exBox 'file.txt'), 'x')
    [IO.File]::WriteAllText((Join-Path $exBox 'br[1].txt'), 'x')
    $exDead = Join-Path $exBox 'jdead'
    if ($env:OS -eq 'Windows_NT') {
        $exGone = Join-Path $exBox 'gone'
        [void][IO.Directory]::CreateDirectory($exGone)
        $null = New-Item -ItemType Junction -Path $exDead -Target $exGone
        [IO.Directory]::Delete($exGone)
    }
    $null = New-PSDrive -Name 'Sza0878' -PSProvider FileSystem -Root $exBox
    $exLetter = [string](@('Q', 'W', 'Y', 'V') | Where-Object { -not [IO.Directory]::Exists("${_}:\") -and -not (Get-PSDrive -Name $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1)
    if ($exLetter) { $null = New-PSDrive -Name $exLetter -PSProvider FileSystem -Root $exBox }

    function Get-ExNative($p, [string]$type) {
        if ($type -eq 'Any') { return [bool](Test-Path -LiteralPath $p) }
        return [bool](Test-Path -LiteralPath $p -PathType $type)
    }
    function Get-ExDiff([object[]]$paths, [string[]]$types) {
        foreach ($p in $paths) {
            foreach ($type in $types) {
                $want = try { Get-ExNative $p $type } catch { 'throw' }
                $got = try { [bool](Test-SzaFileDoPath -Path $p -PathType $type) } catch { "throw: $($_.Exception.Message)" }
                if ([string]$want -cne [string]$got) { "[$p] $type native=$want wrapper=$got" }
            }
        }
    }

    Push-Location -LiteralPath $exBox
    try {
        $exTyped = @('file.txt', 'dir', (Join-Path $exBox 'nope'), $exDead)
        $exShape = @((Join-Path $exBox 'br[1].txt'), 'file.txt\', 'dir\', 'file.txt ', 'dir.', '.', '..', ([IO.Path]::GetPathRoot($exBox)))
        $exBlank = @('', ' ', '   ', "`t")
        $exDrive = @('~', '~\nope-0878', 'Temp:\', 'Sza0878:\file.txt', 'Sza0878:\nope', 'NoSuchDrive0878:\x', "FileSystem::$exBox\file.txt", 'Env:\PATH', 'Env:\NOPE_0878', 'HKLM:\SOFTWARE')
        if ($exLetter) { $exDrive += "${exLetter}:\file.txt" }
        $exUnknown = @((Join-Path $exBox '*.txt'), (Join-Path $exBox 'a<b'), (Join-Path $exBox 'a"b'), '\\localhost\nosuchshare-0878\x', 'NUL', (Join-Path $exBox 'file.txt:stream'))

        $diff = @(Get-ExDiff -paths $exTyped -types @('Any', 'Leaf', 'Container'))
        Check 'Exists parity: file, folder, missing, dead junction (all -PathType)' ($diff.Count -eq 0) ($diff -join '; ')
        $diff = @(Get-ExDiff -paths $exShape -types @('Any'))
        Check 'Exists parity: brackets, trailing backslash/space/dot, relative, drive root' ($diff.Count -eq 0) ($diff -join '; ')
        $diff = @(Get-ExDiff -paths $exBlank -types @('Any', 'Container'))
        Check 'Exists parity: empty and blank strings' ($diff.Count -eq 0) ($diff -join '; ')
        $diff = @(Get-ExDiff -paths $exDrive -types @('Any'))
        Check 'Exists parity: ~, PSDrives, provider-qualified and non-filesystem paths' ($diff.Count -eq 0) ($diff -join '; ')
        $diff = @(Get-ExDiff -paths $exUnknown -types @('Any', 'Leaf'))
        Check 'Exists parity: paths FileDO answers unknown' ($diff.Count -eq 0) ($diff -join '; ')

        $nativeNull = try { $null = Test-Path -LiteralPath $null; 'no error' } catch { $_.FullyQualifiedErrorId }
        $wrapNull = try { $null = Test-SzaFileDoPath -Path $null; 'no error' } catch { $_.FullyQualifiedErrorId }
        Check 'Exists parity: $null raises the native binding error' ($nativeNull -ne 'no error' -and ($wrapNull -split ',')[0] -ceq ($nativeNull -split ',')[0]) "native=$nativeNull wrapper=$wrapNull"
        $exPair = @((Join-Path $exBox 'file.txt'), (Join-Path $exBox 'nope'))
        Check 'Exists parity: an array answers as the native check' ((@(Test-SzaFileDoPath -Path $exPair) -join ',') -ceq 'True,False')

        $env:FILEDO_CLI_STATS_LOG = Join-Path $scratch 'ex-stats.jsonl'
        $null = Test-SzaFileDoPath -Path 'dir' -PathType Container
        $null = Test-SzaFileDoPath -Path 'Sza0878:\file.txt' -PathType Leaf
        $exRows = @(Get-Content -LiteralPath $env:FILEDO_CLI_STATS_LOG | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object step -EQ 'exists')
        Check 'Typed folder and PSDrive file are answered by FileDO alone' ($exRows.Count -eq 2 -and @($exRows | Where-Object way -EQ 'filedo').Count -eq 2) (($exRows | ForEach-Object { "$($_.way):$($_.reason)" }) -join ', ')
        $env:FILEDO_CLI_STATS_LOG = $statsLog

        # Batch: the same lists, unknown and native-only entries mixed in, duplicates kept
        $exAll = @($exTyped) + $exShape + $exBlank + $exDrive + $exUnknown + @((Join-Path $exBox 'file.txt'), 'file.txt')
        foreach ($type in 'Any', 'Leaf', 'Container') {
            $want = @($exAll | ForEach-Object { Get-ExNative $_ $type }) -join ','
            $got = @(Test-SzaFileDoPaths -Path $exAll -PathType $type) -join ','
            Check "Test-SzaFileDoPaths answers in input order ($type)" ($got -ceq $want) "want=$want got=$got"
        }
        $exMany = @(0..399 | ForEach-Object { Join-Path $exBox $(if ($_ % 2) { 'file.txt' } else { "nope-$_" }) })
        $exManyGot = @(Test-SzaFileDoPaths -Path $exMany)
        Check 'Test-SzaFileDoPaths answers a long list' ($exManyGot.Count -eq 400 -and @(0..399 | Where-Object { $exManyGot[$_] -ne [bool]($_ % 2) }).Count -eq 0)
        Check 'Test-SzaFileDoPaths answers nothing for an empty or $null list' (@(Test-SzaFileDoPaths -Path @()).Count -eq 0 -and @(Test-SzaFileDoPaths -Path $null).Count -eq 0)
        $exNullElement = @(Test-SzaFileDoPaths -Path @($null, 'file.txt') -ErrorAction SilentlyContinue)
        Check 'Test-SzaFileDoPaths keeps the place of a $null element' (($exNullElement -join ',') -ceq 'False,True') ($exNullElement -join ',')

        & {
            $script:exCalls = [Collections.Generic.List[string]]::new()
            function Test-SzaFileDoCliOperation { $true }
            function Test-SzaFileDoCliOption { $true }
            # The resident route is covered by filedo-mcp.tests.ps1; this block counts one-shot calls.
            function Invoke-SzaFileDoMcpExists { $null }
            function Invoke-SzaFileDoFastExists { $null }
            function Invoke-SzaFileDoJson {
                param($Operation, $Arguments, $AllowExitCodes, $Step, [switch]$NoStat, $Prior)
                $script:exCalls.Add(($Arguments[0..1] -join ' '))
                # One entry whatever was asked: a short answer must not be matched by position.
                [pscustomobject]@{ Available = $true; Ok = $true; ExitCode = 0; Json = ('{"data":{"paths":[{"path":"a","exists":true,"kind":"file"}]}}' | ConvertFrom-Json) }
            }
            $two = @(Test-SzaFileDoPaths -Path @('file.txt', 'nope'))
            Check 'Test-SzaFileDoPaths makes one call and drops an answer of another length' ($script:exCalls.Count -eq 1 -and ($two -join ',') -ceq 'True,False') "calls=$($script:exCalls.Count) got=$($two -join ',')"
            $script:exCalls.Clear()
            $null = Test-SzaFileDoPaths -Path $exMany
            Check 'Test-SzaFileDoPaths sends a long list through --items-from' ($script:exCalls.Count -eq 1 -and $script:exCalls[0] -ceq 'exists --items-from') ($script:exCalls -join '|')
        }

        # -DotNet answers as [IO.File]::Exists / [IO.Directory]::Exists (CANONR-0905). The location differs from
        # the process folder here, so the relative names must answer False.
        $exNet = @($exAll) + @($null, "$exBox\file.txt\", "$exBox\dir\", "$exBox\file.txt`0")
        foreach ($mode in 'filedo', 'fallback') {
            if ($mode -eq 'fallback') { $env:FILEDO_CLI_DISABLE = '1'; Reset-SzaFileDoCliCache }
            $diff = @(foreach ($p in $exNet) {
                    foreach ($type in 'Leaf', 'Container') {
                        $want = if ($type -eq 'Leaf') { [IO.File]::Exists($p) } else { [IO.Directory]::Exists($p) }
                        $got = try { [bool](Test-SzaFileDoPath -Path $p -PathType $type -DotNet) } catch { "throw: $($_.Exception.Message)" }
                        if ([string]$want -cne [string]$got) { "[$p] $type net=$want wrapper=$got" }
                    }
                })
            Check "$mode -DotNet parity with the .NET existence calls" ($diff.Count -eq 0) ($diff -join '; ')
        }
        Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

        $env:FILEDO_CLI_DISABLE = '1'
        Reset-SzaFileDoCliCache
        $want = @($exAll | ForEach-Object { Get-ExNative $_ 'Any' }) -join ','
        Check 'Fallback Test-SzaFileDoPaths answers as the native check' ((@(Test-SzaFileDoPaths -Path $exAll) -join ',') -ceq $want)
        Check 'Fallback Test-SzaFileDoPath empty and $null' (-not (Test-SzaFileDoPath -Path '') -and $(try { $null = Test-SzaFileDoPath -Path $null; $false } catch { $true }))
        Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
        Reset-SzaFileDoCliCache
    } finally {
        Pop-Location
        Remove-PSDrive -Name 'Sza0878' -ErrorAction SilentlyContinue
        if ($exLetter) { Remove-PSDrive -Name $exLetter -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $exDead) { [IO.Directory]::Delete($exDead) }
    }

    # Census and rewrite on a small tree
    $census = Join-Path $repoRoot 'tools\census-path-guards.ps1'
    $tree = Join-Path $scratch 'census-0878'
    foreach ($d in 'tools\harness\spec_catalog', 'hooks', 'tests', 'temp') { [void][IO.Directory]::CreateDirectory((Join-Path $tree $d)) }
    $guards = Join-Path $tree 'tools\harness\spec_catalog\a.ps1'
    $guardText = @(
        'if (Test-Path -LiteralPath $a) { 1 }'
        'if ((Test-Path -LiteralPath (Join-Path $a ''x'') -PathType Leaf) -and $b) { 2 }'
        '$c = Test-Path -PathType Container -LiteralPath "$env:TEMP\x"'
        'Test-Path -LiteralPath $a # native-guard: runs before the library'
        '# native-guard: wildcard'
        'Test-Path -Path ''*.x'''
        'Test-Path "Function:\$n"'
        'Test-Path $positional'
        '$s = ''Test-Path guest'''
        ''
    ) -join "`r`n"
    [IO.File]::WriteAllBytes($guards, ([byte[]](0xEF, 0xBB, 0xBF) + [Text.UTF8Encoding]::new($false).GetBytes($guardText)))
    foreach ($skipped in 'tests\t.ps1', 'temp\t.ps1') { [IO.File]::WriteAllText((Join-Path $tree $skipped), 'Test-Path $x') }
    [IO.File]::WriteAllText((Join-Path $tree 'hooks\h.ps1'), 'if (Test-Path -LiteralPath $h) { 1 }')

    $seen = & $census -Root $tree -Json | ConvertFrom-Json
    $total = $seen.layers | Where-Object layer -EQ 'total'
    Check 'Census sorts guards by kind and skips tests and temp' (
        $total.movable -eq 5 -and $total.plain -eq 4 -and $total.kept -eq 2 -and $total.nonFilesystem -eq 1 -and $total.inString -eq 1 -and
        ($seen.layers | Where-Object layer -EQ 'spec-catalog').movable -eq 4 -and ($seen.layers | Where-Object layer -EQ 'hooks-templates').movable -eq 1
    ) ($total | ConvertTo-Json -Compress)
    $done = & $census -Root $tree -Layer spec-catalog -Rewrite -Json | ConvertFrom-Json
    $after = [IO.File]::ReadAllBytes($guards)
    $afterText = [Text.Encoding]::UTF8.GetString($after, 3, $after.Length - 3)
    $wantText = $guardText.Replace('if (Test-Path -LiteralPath $a)', 'if (Test-SzaFileDoPath -Path $a)').
        Replace('if ((Test-Path -LiteralPath (Join-Path $a ''x'') -PathType Leaf)', 'if ((Test-SzaFileDoPath -Path (Join-Path $a ''x'') -PathType Leaf)').
        Replace('$c = Test-Path -PathType Container -LiteralPath "$env:TEMP\x"', '$c = (Test-SzaFileDoPath -Path "$env:TEMP\x" -PathType Container)')
    Check 'Census -Rewrite converts the plain form only, keeps BOM and CRLF' (
        $done.rewritten -eq 3 -and $after[0] -eq 0xEF -and $afterText -ceq $wantText -and
        [IO.File]::ReadAllText((Join-Path $tree 'hooks\h.ps1')) -ceq 'if (Test-Path -LiteralPath $h) { 1 }'
    ) "rewritten=$($done.rewritten) text=$afterText"
    Check 'Census -Rewrite lists a file with no library load' (@($done.needLoad) -contains 'tools/harness/spec_catalog/a.ps1')

    # .NET existence checks are their own census kind (CANONR-0905); lib/filedo-fast-build.ps1 is wrapper-internal (CANONR-0900)
    $netTree = Join-Path $scratch 'census-0905'
    foreach ($d in 'tools', 'tools\harness\lib') { [void][IO.Directory]::CreateDirectory((Join-Path $netTree $d)) }
    $netFile = Join-Path $netTree 'tools\n.ps1'
    $netText = @(
        'if ([IO.File]::Exists($a)) { 1 }'
        'foreach ($i in $l) { $x = -not [System.IO.Directory]::Exists((Join-Path $i ''d'')) }'
        '$y = [IO.File]::Exists($a.FullName) # native-guard: hot path'
        '$s = ''[IO.File]::Exists guest'''
        ''
    ) -join "`n"
    [IO.File]::WriteAllText($netFile, $netText)
    [IO.File]::WriteAllText((Join-Path $netTree 'tools\harness\lib\filedo-fast-build.ps1'), "if ([IO.File]::Exists(`$a)) { 1 }`n")
    $net = & $census -Root $netTree -Json | ConvertFrom-Json
    $total = $net.layers | Where-Object layer -EQ 'total'
    Check 'Census counts .NET existence checks as their own kind' (
        $total.movable -eq 0 -and $total.dotnet -eq 2 -and $total.dotnetInLoop -eq 1 -and $total.kept -eq 1 -and
        $total.wrapperInternal -eq 1 -and $total.inString -eq 1 -and
        @($net.sites | Where-Object kind -EQ 'dotnet-movable').Count -eq 2
    ) ($total | ConvertTo-Json -Compress)
    $null = & $census -Root $netTree -Rewrite -Json
    $wantText = $netText.Replace('if ([IO.File]::Exists($a))', 'if (Test-SzaFileDoPath -Path $a -PathType Leaf -DotNet)').
        Replace('[System.IO.Directory]::Exists((Join-Path $i ''d''))', '(Test-SzaFileDoPath -Path (Join-Path $i ''d'') -PathType Container -DotNet)')
    Check 'Census -Rewrite converts .NET checks with -DotNet' ([IO.File]::ReadAllText($netFile) -ceq $wantText) ([IO.File]::ReadAllText($netFile))

    # 12. Create-new, atomic replace and last write time, with and without FileDO (CANONR-0885)
    foreach ($mode in 'filedo', 'fallback') {
        if ($mode -eq 'fallback') { $env:FILEDO_CLI_DISABLE = '1' } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
        Reset-SzaFileDoCliCache
        $box = Join-Path $scratch "w3-$mode"
        [void][IO.Directory]::CreateDirectory((Join-Path $box 'dir'))
        $new = Join-Path $box 'lock.txt'
        Check "$mode New-SzaFileDoTextFile creates exact bytes" ((New-SzaFileDoTextFile -Path $new -Content 'one') -and [Convert]::ToHexString([IO.File]::ReadAllBytes($new)) -ceq '6F6E65')
        Check "$mode New-SzaFileDoTextFile answers false and keeps an existing file" ((-not (New-SzaFileDoTextFile -Path $new -Content 'two')) -and [IO.File]::ReadAllText($new) -ceq 'one')
        $got = try { $null = New-SzaFileDoTextFile -Path (Join-Path $box 'dir'); 'none' } catch [UnauthorizedAccessException] { 'unauthorized' }
        Check "$mode New-SzaFileDoTextFile on a folder throws UnauthorizedAccessException" ($got -eq 'unauthorized') $got
        $got = try { $null = New-SzaFileDoTextFile -Path (Join-Path $box 'absent\x.txt'); 'none' } catch [IO.DirectoryNotFoundException] { 'no-parent' }
        Check "$mode New-SzaFileDoTextFile without a parent folder throws" ($got -eq 'no-parent' -and -not [IO.Directory]::Exists((Join-Path $box 'absent'))) $got

        Set-SzaFileDoTextAtomic -Path $new -Content 'three'
        Check "$mode Set-SzaFileDoTextAtomic replaces and leaves no staging file" ([IO.File]::ReadAllText($new) -ceq 'three' -and [IO.Directory]::GetFiles($box).Length -eq 1)
        Set-SzaFileDoTextAtomic -Path $new -Content 'three'
        Check "$mode Set-SzaFileDoTextAtomic with equal content leaves no staging file" ([IO.Directory]::GetFiles($box).Length -eq 1)
        $held = [IO.File]::Open($new, 'Open', 'Read', 'None')
        try {
            $got = try { Set-SzaFileDoTextAtomic -Path $new -Content 'four' 3>$null; 'none' } catch [IO.IOException] { 'io' } catch [UnauthorizedAccessException] { 'unauthorized' }
        } finally { $held.Dispose() }
        Check "$mode Set-SzaFileDoTextAtomic over a held file throws a typed exception" ($got -ne 'none' -and [IO.File]::ReadAllText($new) -ceq 'three' -and [IO.Directory]::GetFiles($box).Length -eq 1) $got
        $got = try { Move-SzaFileDoReplace -Source (Join-Path $box 'absent.txt') -Destination $new; 'none' } catch [IO.FileNotFoundException] { 'not-found' }
        Check "$mode Move-SzaFileDoReplace of a missing source throws FileNotFoundException" ($got -eq 'not-found') $got
        $got = try { Move-SzaFileDoReplace -Source $new -Destination (Join-Path $box 'dir'); 'none' } catch [UnauthorizedAccessException] { 'unauthorized' }
        Check "$mode Move-SzaFileDoReplace onto a folder does not nest" ($got -eq 'unauthorized' -and [IO.File]::Exists($new)) $got

        $stamp = [DateTime]::SpecifyKind([DateTime]'2025-03-04T05:06:07.1234567', [DateTimeKind]::Utc)
        [IO.File]::SetLastWriteTimeUtc($new, $stamp)
        $read = Get-SzaFileDoLastWriteTimeUtc -Path $new
        Check "$mode Get-SzaFileDoLastWriteTimeUtc keeps every tick" ($read.Ticks -eq $stamp.Ticks -and $read.Kind -eq 'Utc') "$($read.ToString('o'))"
        [IO.File]::SetAttributes($new, [IO.FileAttributes]::Hidden)
        Check "$mode Get-SzaFileDoLastWriteTimeUtc reads a hidden file" ((Get-SzaFileDoLastWriteTimeUtc -Path $new).Ticks -eq $stamp.Ticks)
        [IO.File]::SetAttributes($new, [IO.FileAttributes]::Normal)
        foreach ($gone in (Join-Path $box 'absent.txt'), (Join-Path $box 'absent\x.txt')) {
            Check "$mode Get-SzaFileDoLastWriteTimeUtc missing answers as native ($gone)" ((Get-SzaFileDoLastWriteTimeUtc -Path $gone).Ticks -eq [IO.File]::GetLastWriteTimeUtc($gone).Ticks)
        }
    }
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
    Reset-SzaFileDoCliCache

    # 13. Move-SzaFileDoExact, single-call Set-SzaFileDoTextAtomic, and Invoke-SzaFileDoVmAction (CANONR-0903)
    foreach ($mode in 'filedo', 'older', 'fallback') {
        $savedMoveOpts = $null
        $cliRef = $null
        if ($mode -eq 'fallback') {
            $env:FILEDO_CLI_DISABLE = '1'
            Reset-SzaFileDoCliCache
        } else {
            Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue
            Reset-SzaFileDoCliCache
            $cliRef = Resolve-SzaFileDoCli
            if ($mode -eq 'older' -and $null -ne $cliRef) {
                $null = Test-SzaFileDoCliOption -Operation 'move' -Option '--exact'
                $savedMoveOpts = $cliRef.Options['move']
                $cliRef.Options['move'] = @($savedMoveOpts | Where-Object { $_ -ne '--exact' })
            }
        }
        try {
            $exBox = Join-Path $scratch "exact-$mode"
            [void][IO.Directory]::CreateDirectory($exBox)
            $dSrc = Join-Path $exBox 'd-src'
            $dDst = Join-Path $exBox 'd-dst'
            $dExist = Join-Path $exBox 'd-exist'
            [void][IO.Directory]::CreateDirectory($dSrc)
            [IO.File]::WriteAllText((Join-Path $dSrc 'a.txt'), 'ok')
            [void][IO.Directory]::CreateDirectory($dExist)
            $got = try { Move-SzaFileDoExact -Source $dSrc -Destination $dExist; 'none' } catch [IO.IOException] { 'io' }
            Check "$mode Move-SzaFileDoExact dir->existing dir refuses without nesting" ($got -eq 'io' -and [IO.Directory]::Exists($dSrc) -and -not [IO.Directory]::Exists((Join-Path $dExist 'd-src'))) $got
            Move-SzaFileDoExact -Source $dSrc -Destination $dDst
            Check "$mode Move-SzaFileDoExact dir->new dir moves" ((-not [IO.Directory]::Exists($dSrc)) -and [IO.File]::Exists((Join-Path $dDst 'a.txt')))

            $fSrc = Join-Path $exBox 'f1.txt'
            $fExist = Join-Path $exBox 'f2.txt'
            $fNew = Join-Path $exBox 'f3.txt'
            [IO.File]::WriteAllText($fSrc, 'one')
            [IO.File]::WriteAllText($fExist, 'two')
            $got = try { Move-SzaFileDoExact -Source $fSrc -Destination $fExist; 'none' } catch [IO.IOException] { 'io' }
            Check "$mode Move-SzaFileDoExact file->existing file refuses" ($got -eq 'io' -and [IO.File]::Exists($fSrc) -and [IO.File]::ReadAllText($fExist) -ceq 'two') $got
            $got = try { Move-SzaFileDoExact -Source $fSrc -Destination $dExist; 'none' } catch [IO.IOException] { 'io' }
            Check "$mode Move-SzaFileDoExact file->existing dir refuses without nesting" ($got -eq 'io' -and [IO.File]::Exists($fSrc) -and -not [IO.File]::Exists((Join-Path $dExist 'f1.txt'))) $got
            $got = try { Move-SzaFileDoExact -Source $fSrc -Destination (Join-Path $exBox 'no-parent\f4.txt'); 'none' } catch [IO.DirectoryNotFoundException] { 'no-parent' }
            Check "$mode Move-SzaFileDoExact missing parent throws DirectoryNotFoundException" ($got -eq 'no-parent' -and [IO.File]::Exists($fSrc)) $got
            Move-SzaFileDoExact -Source $fSrc -Destination $fNew
            Check "$mode Move-SzaFileDoExact file->new file moves" ((-not [IO.File]::Exists($fSrc)) -and [IO.File]::ReadAllText($fNew) -ceq 'one')

            if ($mode -eq 'filedo' -and (Test-SzaFileDoCliOption -Operation 'move' -Option '--exact')) {
                $atomStat = Join-Path $exBox 'atom-stats.jsonl'
                $prevStat = $env:FILEDO_CLI_STATS_LOG
                $env:FILEDO_CLI_STATS_LOG = $atomStat
                try {
                    Set-SzaFileDoTextAtomic -Path $fNew -Content 'atomic-one-call'
                    $rows = @([IO.File]::ReadAllLines($atomStat) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.step -in @('write-text', 'create-new', 'move-replace') })
                    Check 'filedo Set-SzaFileDoTextAtomic uses single write-text call' ($rows.Count -eq 1 -and $rows[0].step -eq 'write-text' -and [IO.File]::ReadAllText($fNew) -ceq 'atomic-one-call') (($rows | ForEach-Object step) -join ',')
                } finally {
                    $env:FILEDO_CLI_STATS_LOG = $prevStat
                }
            } elseif ($mode -eq 'older') {
                Set-SzaFileDoTextAtomic -Path $fNew -Content 'atomic-older'
                Check 'older Set-SzaFileDoTextAtomic still replaces via staging' ([IO.File]::ReadAllText($fNew) -ceq 'atomic-older')
            }
        } finally {
            if ($null -ne $savedMoveOpts -and $null -ne $cliRef) { $cliRef.Options['move'] = $savedMoveOpts }
        }
    }
    Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue

    # 13b. Invoke-SzaFileDoVmAction with fake filedo.cmd shim (exit 0, exit 12 switch-off, exit 11, missing op)
    $vmShimDir = Join-Path $scratch 'vm-shim'
    [void][IO.Directory]::CreateDirectory($vmShimDir)
    $vmShim = Join-Path $vmShimDir 'filedo.cmd'
    $vmShimBody = @'
@echo off
if "%1"=="commands" (
  echo {"schemaVersion":1,"families":[{"name":"vm","operations":[{"name":"vm start","options":["--wait","--json","nohist"]},{"name":"vm restart","options":["--force","--wait","--json","nohist"]},{"name":"vm resume","options":["--wait","--json","nohist"]}]}]}
  exit /b 0
)
if "%1"=="vm" if "%2"=="start" (
  echo {"schemaVersion":1,"command":"vm start","status":"done","exitCode":0}
  exit /b 0
)
if "%1"=="vm" if "%2"=="restart" (
  echo {"schemaVersion":1,"command":"vm restart","status":"refused","exitCode":12,"reason":"switch-off","message":"external switch is off"}
  exit /b 12
)
if "%1"=="vm" if "%2"=="resume" (
  echo {"schemaVersion":1,"command":"vm resume","status":"not-proven","exitCode":11,"reason":"target-missing","message":"guest not found"}
  exit /b 11
)
exit /b 10
'@
    [IO.File]::WriteAllText($vmShim, $vmShimBody, [Text.Encoding]::ASCII)
    $savedExe = $env:FILEDO_CLI_EXE
    $savedProbe = $env:FILEDO_CLI_PROBE_CACHE
    try {
        $env:FILEDO_CLI_EXE = $vmShim
        $env:FILEDO_CLI_PROBE_CACHE = '0'
        Reset-SzaFileDoCliCache
        $r0 = Invoke-SzaFileDoVmAction -Name 'STUB' -Action 'start'
        Check 'Invoke-SzaFileDoVmAction exit 0 returns Handled+Ok' ($r0.Handled -and $r0.Ok) ($r0 | ConvertTo-Json -Compress)
        $r12 = Invoke-SzaFileDoVmAction -Name 'STUB' -Action 'restart' -Force
        Check 'Invoke-SzaFileDoVmAction exit 12 switch-off returns Handled=$false' ((-not $r12.Handled) -and (-not $r12.Ok) -and $r12.Reason -eq 'switch-off') ($r12 | ConvertTo-Json -Compress)
        $rMiss = Invoke-SzaFileDoVmAction -Name 'STUB' -Action 'save'
        Check 'Invoke-SzaFileDoVmAction missing vm save returns Handled=$false' ((-not $rMiss.Handled) -and (-not $rMiss.Ok)) ($rMiss | ConvertTo-Json -Compress)
        $r11 = Invoke-SzaFileDoVmAction -Name 'STUB' -Action 'resume'
        Check 'Invoke-SzaFileDoVmAction exit 11 returns Handled+!Ok' ($r11.Handled -and (-not $r11.Ok) -and $r11.Reason -eq 'target-missing') ($r11 | ConvertTo-Json -Compress)
    } finally {
        if ($null -ne $savedExe) { $env:FILEDO_CLI_EXE = $savedExe } else { Remove-Item Env:FILEDO_CLI_EXE -ErrorAction SilentlyContinue }
        if ($null -ne $savedProbe) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbe } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
        Reset-SzaFileDoCliCache
    }

    # File-step census on a small tree (CANONR-0885); lib/filedo-fast-build.ps1 is wrapper-internal (CANONR-0922)
    $stepTree = Join-Path $scratch 'census-0885'
    foreach ($d in 'tools\harness\locks', 'tools\harness\portfolio\lib', 'tools\harness\lib', 'tests') { [void][IO.Directory]::CreateDirectory((Join-Path $stepTree $d)) }
    [IO.File]::WriteAllText((Join-Path $stepTree 'tools\harness\locks\a.ps1'), (@(
                'Get-Content $a'
                '[IO.File]::Move($a, $b) # native-guard: held handle'
                'if (Test-SzaFileDoCliOperation x) { 1 } else { Remove-Item $a }'
                'Get-Item Env:\PATH'
                'foreach ($f in $all) { [System.IO.File]::GetLastWriteTimeUtc($f) }'
                '''Get-Content in a string'''
            ) -join "`n"))
    [IO.File]::WriteAllText((Join-Path $stepTree 'tools\harness\portfolio\lib\events.ps1'), '"x" > $log; dir 2> $null')
    [IO.File]::WriteAllText((Join-Path $stepTree 'tools\harness\lib\filedo-fast-build.ps1'), "[IO.File]::Move(`$a, `$b)`n")
    [IO.File]::WriteAllText((Join-Path $stepTree 'tests\t.ps1'), 'Get-Content $x')
    $stepCensus = Join-Path $repoRoot 'tools\census-file-steps.ps1'
    $steps = & $stepCensus -Root $stepTree -Json | ConvertFrom-Json
    $sum = $steps.layers | Where-Object layer -EQ 'total'
    Check 'File-step census sorts sites by kind and layer' (
        $sum.movable -eq 4 -and $sum.kept -eq 1 -and $sum.beside -eq 1 -and $sum.nonFilesystem -eq 1 -and $sum.wrapperInternal -eq 1 -and $sum.inLoop -eq 1 -and
        ($steps.layers | Where-Object layer -EQ 'locks-devices').movable -eq 2 -and ($steps.layers | Where-Object layer -EQ 'pq-data').movable -eq 2
    ) ($sum | ConvertTo-Json -Compress)
    $one = & $stepCensus -Root $stepTree -Layer pq-data -Json | ConvertFrom-Json
    Check 'File-step census -Layer reads one layer' (@($one.layers).Count -eq 2 -and @($one.sites | Where-Object layer -NE 'pq-data').Count -eq 0)
} finally {
    if ($null -ne $savedDisable) { $env:FILEDO_CLI_DISABLE = $savedDisable } else { Remove-Item Env:FILEDO_CLI_DISABLE -ErrorAction SilentlyContinue }
    if ($null -ne $savedLog) { $env:FILEDO_CLI_FRICTION_LOG = $savedLog } else { Remove-Item Env:FILEDO_CLI_FRICTION_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedStatsLog) { $env:FILEDO_CLI_STATS_LOG = $savedStatsLog } else { Remove-Item Env:FILEDO_CLI_STATS_LOG -ErrorAction SilentlyContinue }
    if ($null -ne $savedProbeCache) { $env:FILEDO_CLI_PROBE_CACHE = $savedProbeCache } else { Remove-Item Env:FILEDO_CLI_PROBE_CACHE -ErrorAction SilentlyContinue }
    Reset-SzaFileDoCliCache
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

$ran = $script:pass + $script:fail
if ($script:fail -eq 0) {
    Write-Host "filedo-cli.tests: OK ($ran cases)" -ForegroundColor Green
    exit 0
}
Write-Host "filedo-cli.tests: FAILED ($($script:fail) failed, $($script:pass) passed)" -ForegroundColor Red
exit 1
