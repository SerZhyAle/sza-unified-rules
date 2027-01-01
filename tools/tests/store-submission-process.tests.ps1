#requires -Version 7.0
# CANONR-0499, CANONR-1584: process-level half of the tools/Store-Submission.ps1 suite. Starts child pwsh processes
# against a stub msstore in a scratch folder: >65,000-char UTF-8 stdin and -Json output, wide-console overflow,
# redirected-stdin commit refusal, a session confirmation through `pwsh -File`, manual fallback, a .ps1 stand-in.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$submissionScript = Join-Path $PSScriptRoot '..\Store-Submission.ps1'
. (Join-Path $PSScriptRoot '_store-submission-fixtures.ps1')
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-store-process-' + [guid]::NewGuid().ToString('N'))
$savedTicketSource = $env:SZA_TICKET_SOURCE
$savedPath = $env:PATH
$savedFileDo = $env:FILEDO_CLI_DISABLE
$env:FILEDO_CLI_DISABLE = '1'

try {
    $null = [IO.Directory]::CreateDirectory($scratch)
    $env:SZA_TICKET_SOURCE = ''
    . $submissionScript -StoreId 'ABCDEFGHIJKL' -ProductName 'Sample' -Package (Join-Path $scratch 'placeholder.msix')

    $identityFile = Join-Path $scratch 'identity.json'
    [IO.File]::WriteAllText($identityFile, '{"IdentityName":"SZA.Sample","Publisher":"CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD","StoreId":"ABCDEFGHIJKL","PackageFamilyName":"SZA.Sample_hash"}', [Text.UTF8Encoding]::new($false))
    $goodPkg = Join-Path $scratch 'Sample_2.0.0.0_x64.msix'
    New-StubMsix -Path $goodPkg -Version '2.0.0.0'
    $deckDir = Join-Path $scratch 'decks'
    $null = [IO.Directory]::CreateDirectory($deckDir)
    [IO.File]::WriteAllText((Join-Path $deckDir 'en.txt'), "@@ReleaseNotes`nNew notes`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $deckDir 'uk.txt'), "@@ReleaseNotes`nНові нотатки`n", [Text.UTF8Encoding]::new($false))

    $stubDir = Join-Path $scratch 'stub'
    $null = [IO.Directory]::CreateDirectory($stubDir)
    $pyHelper = Join-Path $stubDir 'msstore_stdin.py'
    $liveFile = Join-Path $scratch 'stub-live.txt'
    $draftFile = Join-Path $scratch 'stub-draft.txt'
    $stdinLenFile = Join-Path $scratch 'stub-stdin-len.txt'
    [IO.File]::WriteAllText($pyHelper, @'
import sys, os, json
payload = sys.stdin.buffer.read().decode('utf-8')
with open(os.environ['SZA_TEST_STDIN_LEN'], 'w', encoding='utf-8') as f:
    f.write(str(len(payload)))
pretty = json.dumps(json.loads(payload), indent=2, ensure_ascii=True)
with open(os.environ['SZA_TEST_DRAFT_FILE'], 'w', encoding='utf-8') as f:
    f.write('Found a Pending Submission\n' + pretty)
print('Updated')
'@, [Text.UTF8Encoding]::new($false))

    @'
@echo off
if "%SZA_TEST_STUB_MODE%"=="manual" (
    echo SellerId is not set
    exit /b 1
)
if "%1"=="submission" if "%2"=="get" (
    if exist "%SZA_TEST_DRAFT_FILE%" (
        type "%SZA_TEST_DRAFT_FILE%"
    ) else (
        type "%SZA_TEST_LIVE_FILE%"
    )
    exit /b 0
)
if "%1"=="publish" (
    copy /y "%SZA_TEST_PUB_DRAFT_FILE%" "%SZA_TEST_DRAFT_FILE%" >nul
    echo Draft created
    exit /b 0
)
if "%1"=="submission" if "%2"=="updateMetadata" (
    python "%~dp0msstore_stdin.py"
    exit /b %ERRORLEVEL%
)
if "%1"=="submission" if "%2"=="publish" (
    echo Committed
    exit /b 0
)
exit /b 1
'@ | Set-Content -LiteralPath (Join-Path $stubDir 'msstore.cmd') -Encoding ascii

    $pubDraftFile = Join-Path $scratch 'stub-pub-draft.txt'
    $env:PATH = "$stubDir;$savedPath"
    $env:SZA_TEST_LIVE_FILE = $liveFile
    $env:SZA_TEST_DRAFT_FILE = $draftFile
    $env:SZA_TEST_PUB_DRAFT_FILE = $pubDraftFile
    $env:SZA_TEST_STDIN_LEN = $stdinLenFile
    $liveObjJson = New-SubmissionJson -Status 'Published' -PkgVersion '1.0.0.0'
    $scriptFull = (Resolve-Path -LiteralPath $submissionScript).Path

    # 7a: Process run with >65,000-char UTF-8 (Cyrillic + Chinese) metadata + -Json output via wide console
    $bigListingJson = Join-Path $scratch 'big-listing.json'
    $bigFiller = 'Привет мир 你好世界 ' * 400
    [IO.File]::WriteAllText($bigListingJson, (ConvertTo-Json @{ 'en-us' = @{ Description = $bigFiller.Substring(0, 4500); ReleaseNotes = 'Привет мир 你好世界' }; 'uk' = @{ ReleaseNotes = 'Оновлення' } }), [Text.UTF8Encoding]::new($false))
    $padObj = $liveObjJson | ConvertFrom-Json
    for ($pi = 1; $pi -le 5; $pi++) {
        $padObj | Add-Member -Name "LargeExistingPad$pi" -Value ('X' * 14000) -MemberType NoteProperty -Force
    }
    $paddedLiveJson = $padObj | ConvertTo-Json -Depth 12
    $pubDraftObj = $paddedLiveJson | ConvertFrom-Json
    $pubDraftObj.Status = 'PendingCommit'
    $pubDraftObj.Id = '33333333-4444-5555-6666-777777777777'
    $pubDraftObj.ApplicationPackages = @(@{ Version = '2.0.0.0'; FileName = 'Sample.msix' })
    $pubDraftJson = $pubDraftObj | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($liveFile, "Could not find a Pending Submission, but found the Last Published Submission`n$paddedLiveJson", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($pubDraftFile, "Found a Pending Submission`n$pubDraftJson", [Text.UTF8Encoding]::new($false))
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }

    $env:SZA_TEST_STUB_MODE = 'ok'
    $procOut = & pwsh -NoProfile -File $scriptFull -IdentityFile $identityFile -ProductName Sample -Package $goodPkg -ListingJson $bigListingJson -ReplaceExisting -Json 2>&1
    $procExit = $LASTEXITCODE
    Assert-Sub ($procExit -eq 0) "process prepare-only >65KB failed ($procExit): $($procOut -join ' | ')"
    $procJson = ($procOut | Where-Object { "$_" -match '^\{' } | Select-Object -Last 1) | ConvertFrom-Json
    Assert-Sub ($procJson.mode -ceq 'prepared' -and $procJson.submissionId -ceq '33333333-4444-5555-6666-777777777777') 'process -Json output unexpected'
    Assert-Sub (($procOut -join ' ') -notmatch 'SELLER-SECRET|TENANT-SECRET|CLIENT-SECRET|sig=SECRETVALUE') 'process -Json leaked secret/SAS'
    $stdinLen = [int]([IO.File]::ReadAllText($stdinLenFile).Trim())
    Assert-Sub ($stdinLen -gt 65000) "stdin payload was not >65000 chars (got $stdinLen)"

    # 7d: CANONR-1412 wide-console overflow detection (margin hit -> Exact=$false)
    $overflowFile = Join-Path $scratch 'stub-overflow.txt'
    [IO.File]::WriteAllText($overflowFile, ('{"v":"' + ('A' * 450) + '"}'), [Text.UTF8Encoding]::new($false))
    $env:SZA_TEST_LIVE_FILE = $overflowFile
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }
    $wcOverflow = Invoke-StoreCliWideConsole -ExecutablePath (Join-Path $stubDir 'msstore.cmd') -Arguments @('submission', 'get', 'ABCDEFGHIJKL') -Width 400 -Height 400
    Assert-Sub (-not $wcOverflow.Exact -and $wcOverflow.ExactReason -match 'margin') "wide-console overflow must return Exact=false (got Exact=$($wcOverflow.Exact) Reason=$($wcOverflow.ExactReason))"
    $env:SZA_TEST_LIVE_FILE = $liveFile

    # 7b + 7c: Child pwsh with redirected stdin tests non-interactive -Commit refusal (exit 1) and manual fallback (exit 2, single line)
    [IO.File]::WriteAllText($liveFile, "Could not find a Pending Submission, but found the Last Published Submission`n$liveObjJson", [Text.UTF8Encoding]::new($false))
    $pubDraftSmall = New-SubmissionJson -Status 'PendingCommit' -Id '33333333-4444-5555-6666-777777777777' -PkgVersion '2.0.0.0'
    [IO.File]::WriteAllText($pubDraftFile, "Found a Pending Submission`n$pubDraftSmall", [Text.UTF8Encoding]::new($false))
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }
    $childCmd = @"
`$ErrorActionPreference = 'Stop'
`$env:SZA_TEST_STUB_MODE = 'ok'
`$cOut = @(& '$($scriptFull.Replace("'","''"))' -IdentityFile '$($identityFile.Replace("'","''"))' -ProductName Sample -Package '$($goodPkg.Replace("'","''"))' -ListingPath none -Commit 2>&1)
if (`$LASTEXITCODE -ne 1 -or (`$cOut -join ' ') -notmatch 'commit not confirmed') { throw "redirected commit failed: `$LASTEXITCODE `$(`$cOut -join ' | ')" }
`$env:SZA_TEST_STUB_MODE = 'manual'
`$mOut = @(& '$($scriptFull.Replace("'","''"))' -IdentityFile '$($identityFile.Replace("'","''"))' -ProductName Sample -Package '$($goodPkg.Replace("'","''"))' -ListingPath none 2>&1 | Where-Object { "`$_" })
if (`$LASTEXITCODE -ne 2 -or `$mOut.Count -ne 1 -or `$mOut[0] -notmatch 'manual') { throw "manual fallback failed: `$LASTEXITCODE lines=`$(`$mOut.Count) `$(`$mOut -join ' | ')" }
"@
    $encodedChild = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($childCmd + "`nexit 0"))
    $childRes = '' | & pwsh -NoProfile -EncodedCommand $encodedChild 2>&1
    Assert-Sub ($LASTEXITCODE -eq 0) "process 7b/7c failed ($LASTEXITCODE): $($childRes -join ' | ')"

    # 7f: CANONR-1584 the owner's words typed in a session commit through `pwsh -File` with redirected stdin
    $evSession = Join-Path $scratch 'evidence-session.jsonl'
    $env:SZA_TEST_STUB_MODE = 'ok'
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }
    $sessionOut = '' | & pwsh -NoProfile -File $scriptFull -IdentityFile $identityFile -ProductName Sample -Package $goodPkg -ListingPath none -EvidencePath $evSession -Commit -SessionConfirmation 'ABCDEFGHIJKL 2.0.0.0' -SessionConfirmationRef 'SAMPLE-0001 session 2027-01-01' -Json 2>&1
    Assert-Sub ($LASTEXITCODE -eq 0) "process session confirmation failed ($LASTEXITCODE): $($sessionOut -join ' | ')"
    Assert-Sub (($sessionOut -join ' ') -match '"mode":"committed"') "process session confirmation output unexpected: $($sessionOut -join ' | ')"
    Assert-Sub (([IO.File]::ReadAllText($evSession)) -match '"ownerConfirmation":"session"') 'process session evidence missing'

    # 7e: CANONR-1482 .ps1 stand-in via -MsstoreCommand (space in path, Unicode, exit propagation, end-to-end)
    $ps1Stub = Join-Path $stubDir 'msstore stub.ps1'
    $ps1Log = Join-Path $scratch 'stub-ps1-calls.log'
    [IO.File]::WriteAllText($ps1Stub, @'
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(ValueFromPipeline = $true)][object]$StdinLine,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
begin { $stdinBuf = [System.Collections.Generic.List[string]]::new() }
process { if ($null -ne $StdinLine) { $stdinBuf.Add("$StdinLine") } }
end {
    $utf8NoBom = [Text.UTF8Encoding]::new($false)
    if ($env:SZA_TEST_PS1_LOG) {
        [IO.File]::AppendAllText($env:SZA_TEST_PS1_LOG, ($Rest -join ' ') + "`n", $utf8NoBom)
    }
    if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'submission' -and $Rest[1] -ceq 'get') {
        if ($env:SZA_TEST_PS1_MODE -eq 'fail') {
            Write-Output 'SellerId is not set'
            exit 4
        }
        $src = if ($env:SZA_TEST_DRAFT_FILE -and (Test-Path -LiteralPath $env:SZA_TEST_DRAFT_FILE)) {
            $env:SZA_TEST_DRAFT_FILE
        } else {
            $env:SZA_TEST_LIVE_FILE
        }
        Write-Output ([IO.File]::ReadAllText($src, $utf8NoBom))
        exit 0
    }
    if ($Rest.Count -ge 1 -and $Rest[0] -ceq 'publish') {
        [IO.File]::Copy($env:SZA_TEST_PUB_DRAFT_FILE, $env:SZA_TEST_DRAFT_FILE, $true)
        Write-Output 'Draft created'
        exit 0
    }
    if ($Rest.Count -ge 2 -and $Rest[0] -ceq 'submission' -and $Rest[1] -ceq 'updateMetadata') {
        $payload = ($stdinBuf -join "`n")
        $obj = $payload | ConvertFrom-Json -ErrorAction Stop
        $pretty = $obj | ConvertTo-Json -Depth 12
        [IO.File]::WriteAllText($env:SZA_TEST_DRAFT_FILE, "Found a Pending Submission`n$pretty", $utf8NoBom)
        Write-Output 'Updated'
        exit 0
    }
    exit 1
}
'@, [Text.UTF8Encoding]::new($false))

    $utf8NoBomTest = [Text.UTF8Encoding]::new($false)
    $env:SZA_TEST_PS1_LOG = $ps1Log
    $env:SZA_TEST_PS1_MODE = 'ok'
    $unicodePayload = [ordered]@{
        en = 'Hello world'
        ru = 'Привет мир'
        uk = 'Оновлення'
        zh = '你好世界 13 种语言'
    } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($liveFile, "Found a Pending Submission`n$unicodePayload", $utf8NoBomTest)
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }
    if (Test-Path -LiteralPath $ps1Log) { Remove-Item -LiteralPath $ps1Log -Force }

    $ps1Wc = Invoke-StoreCliWideConsole -ExecutablePath $ps1Stub -Arguments @('submission', 'get', 'ABCDEFGHIJKL')
    Assert-Sub ($ps1Wc.ExitCode -eq 0) "ps1 wide-console get exited $($ps1Wc.ExitCode): $($ps1Wc.ExactReason)"
    Assert-Sub $ps1Wc.Exact "ps1 wide-console get was not exact: $($ps1Wc.ExactReason)"
    $ps1Parsed = ConvertFrom-StoreCliJson -Text $ps1Wc.Text -What 'ps1 wide-console unicode'
    if (-not $ps1Parsed.Ok) { throw "ps1 wide-console JSON did not parse: $($ps1Parsed.Error)" }
    Assert-Sub ($ps1Parsed.Data.ru -ceq 'Привет мир' -and $ps1Parsed.Data.uk -ceq 'Оновлення' -and $ps1Parsed.Data.zh -ceq '你好世界 13 种语言') 'ps1 wide-console non-Latin text mismatch'

    $env:SZA_TEST_PS1_MODE = 'fail'
    $ps1Fail = Invoke-StoreCliWideConsole -ExecutablePath $ps1Stub -Arguments @('submission', 'get', 'ABCDEFGHIJKL')
    Assert-Sub ($ps1Fail.ExitCode -eq 4) "ps1 wide-console fail exited $($ps1Fail.ExitCode) (expected 4): $($ps1Fail.ExactReason)"
    Assert-Sub ($ps1Fail.Text -match 'SellerId is not set') "ps1 wide-console fail missing stderr/stdout text: $($ps1Fail.Text)"

    $env:SZA_TEST_PS1_MODE = 'ok'
    [IO.File]::WriteAllText($liveFile, "Could not find a Pending Submission, but found the Last Published Submission`n$liveObjJson", $utf8NoBomTest)
    [IO.File]::WriteAllText($pubDraftFile, "Found a Pending Submission`n$pubDraftSmall", $utf8NoBomTest)
    if (Test-Path -LiteralPath $draftFile) { Remove-Item -LiteralPath $draftFile -Force }
    if (Test-Path -LiteralPath $ps1Log) { Remove-Item -LiteralPath $ps1Log -Force }

    $ps1E2EOut = & pwsh -NoProfile -File $scriptFull -MsstoreCommand $ps1Stub -IdentityFile $identityFile -ProductName Sample -Package $goodPkg -ListingDir $deckDir -ReplaceExisting -Json 2>&1
    $ps1E2EExit = $LASTEXITCODE
    Assert-Sub ($ps1E2EExit -eq 0) "ps1 stub end-to-end prepare failed ($ps1E2EExit): $($ps1E2EOut -join ' | ')"
    $ps1E2EJson = ($ps1E2EOut | Where-Object { "$_" -match '^\{' } | Select-Object -Last 1) | ConvertFrom-Json
    Assert-Sub ($ps1E2EJson.mode -ceq 'prepared' -and $ps1E2EJson.submissionId -ceq '33333333-4444-5555-6666-777777777777') 'ps1 stub end-to-end -Json output unexpected'
    $ps1Calls = @([IO.File]::ReadAllLines($ps1Log, $utf8NoBomTest) | Where-Object { $_.Trim() })
    Assert-Sub (@($ps1Calls | Where-Object { $_ -cmatch '^submission get ' }).Count -eq 3) "expected 3 submission get calls in ps1 stub log, got: $($ps1Calls -join '; ')"
    Assert-Sub (@($ps1Calls | Where-Object { $_ -cmatch '^publish ' }).Count -eq 1) "expected 1 publish call in ps1 stub log, got: $($ps1Calls -join '; ')"
    Assert-Sub (@($ps1Calls | Where-Object { $_ -cmatch '^submission updateMetadata ' }).Count -eq 1) "expected 1 updateMetadata call in ps1 stub log, got: $($ps1Calls -join '; ')"
    $ps1DraftParsed = ConvertFrom-StoreCliJson -Text ([IO.File]::ReadAllText($draftFile, $utf8NoBomTest)) -What 'ps1 stub updated draft'
    if (-not $ps1DraftParsed.Ok) { throw "ps1 stub updated draft did not parse: $($ps1DraftParsed.Error)" }
    Assert-Sub ($ps1DraftParsed.Data.Listings.'en-us'.BaseListing.Description -ceq 'Standing description') 'ps1 stub updated draft lost en-us Description'
    Assert-Sub ($ps1DraftParsed.Data.Listings.uk.BaseListing.Description -ceq 'Ukrainian description') 'ps1 stub updated draft lost uk Description'
    Assert-Sub ($ps1DraftParsed.Data.Listings.'en-us'.BaseListing.ReleaseNotes -ceq 'New notes') 'ps1 stub updated draft missing en-us ReleaseNotes'
    Assert-Sub ($ps1DraftParsed.Data.Listings.uk.BaseListing.ReleaseNotes -ceq 'Нові нотатки') 'ps1 stub updated draft missing uk ReleaseNotes'

    Write-Host 'PASS: store-submission process-level cases'
} finally {
    $env:SZA_TICKET_SOURCE = $savedTicketSource
    $env:PATH = $savedPath
    $env:FILEDO_CLI_DISABLE = $savedFileDo
    Remove-Item Env:SZA_TEST_STUB_MODE -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_LIVE_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_DRAFT_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_PUB_DRAFT_FILE -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_STDIN_LEN -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_PS1_MODE -ErrorAction SilentlyContinue
    Remove-Item Env:SZA_TEST_PS1_LOG -ErrorAction SilentlyContinue
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
