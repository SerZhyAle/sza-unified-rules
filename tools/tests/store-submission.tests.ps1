#requires -Version 7.0
# CANONR-0499: stub suite for tools/Store-Submission.ps1 covering WINDOWS-STORE 0.4 rules 19-26
# and 0.7 item E (refusals, manual fallback, metadata caps/replace, >65 KB UTF-8 stdin,
# commit confirmation / pre-authorization, robot guard, hygiene, and rule-26 evidence).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$submissionScript = Join-Path $PSScriptRoot '..\Store-Submission.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('sza-store-submission-' + [guid]::NewGuid().ToString('N'))
$savedTicketSource = $env:SZA_TICKET_SOURCE
$savedPath = $env:PATH
# Package reads use the native fallback, which keeps the suite fast (FileDO would start twice a case); one case
# below goes through FileDO, the way a release reads a package.
$savedFileDo = $env:FILEDO_CLI_DISABLE
$env:FILEDO_CLI_DISABLE = '1'

function Assert-Sub($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function New-StubMsix {
    param(
        [string]$Path,
        [string]$Name = 'SZA.Sample',
        [string]$Publisher = 'CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD',
        [string]$Version = '2.0.0.0',
        [switch]$Signed,
        [switch]$NoManifest
    )
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $fs = [IO.File]::Create($Path)
    $zip = [IO.Compression.ZipArchive]::new($fs, [IO.Compression.ZipArchiveMode]::Create)
    try {
        if (-not $NoManifest) {
            $e = $zip.CreateEntry('AppxManifest.xml')
            $w = [IO.StreamWriter]::new($e.Open(), [Text.UTF8Encoding]::new($false))
            try {
                $w.Write("<Package><Identity Name=`"$Name`" Publisher=`"$Publisher`" Version=`"$Version`" /></Package>")
            } finally { $w.Dispose() }
        }
        if ($Signed) {
            $null = $zip.CreateEntry('AppxSignature.p7x')
        }
    } finally {
        $zip.Dispose()
        $fs.Dispose()
    }
}

try {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $null = [IO.Directory]::CreateDirectory($scratch)

    $env:SZA_TICKET_SOURCE = ''
    . $submissionScript -StoreId 'ABCDEFGHIJKL' -ProductName 'Sample' -Package (Join-Path $scratch 'placeholder.msix')

    $identityFile = Join-Path $scratch 'identity.json'
    [IO.File]::WriteAllText($identityFile, '{"IdentityName":"SZA.Sample","Publisher":"CN=F98ACEDB-1E22-4C39-AF63-F9FCFE807DCD","StoreId":"ABCDEFGHIJKL","PackageFamilyName":"SZA.Sample_hash"}', [Text.UTF8Encoding]::new($false))

    $goodPkg = Join-Path $scratch 'Sample_2.0.0.0_x64.msix'
    New-StubMsix -Path $goodPkg -Version '2.0.0.0'

    $script:cliPresent = $true
    $script:confirmReply = ''
    $script:calls = [System.Collections.Generic.List[string]]::new()
    $script:lastStdin = ''
    $script:storeState = @{}

    function Get-Command {
        param([string]$Name, $ErrorAction)
        if ($Name -eq 'msstore') {
            if ($script:cliPresent) { return [pscustomobject]@{ Name = 'msstore'; Source = 'msstore' } }
            return $null
        }
        Microsoft.PowerShell.Core\Get-Command -Name $Name -ErrorAction $ErrorAction
    }

    function Read-StoreCommitConfirmation {
        param([string]$StoreId, [string]$PackageVersion)
        return $script:confirmReply
    }

    # CANONR-0606: the msstore CLI pretty-prints the JSON and wraps each logical line at the
    # 80-column console width - a separator space that fits inside the width stays at the end of
    # the line, one that would fall past it is consumed by the break, and a whitespace-free run
    # longer than 80 columns (escaped non-Latin text, a SAS upload URL) is folded at column 80.
    function Wrap-Cli80 {
        param([Parameter(Mandatory)][AllowEmptyString()][string]$Line)
        if ($Line.Length -le 80) { return @($Line) }
        $out = [System.Collections.Generic.List[string]]::new()
        $buf = ''
        foreach ($word in ($Line -split ' ')) {
            if (-not $buf) { $buf = $word; continue }
            if ($buf.Length + 1 + $word.Length -le 80) { $buf = "$buf $word"; continue }
            if ($word.Length -gt 80) {
                if ($buf.Length + 1 -le 80) { $buf = "$buf " }
                $out.Add($buf)
                $rest = $word
                while ($rest.Length -gt 80) { $out.Add($rest.Substring(0, 80)); $rest = $rest.Substring(80) }
                $buf = $rest
                continue
            }
            if ($buf.Length + 1 -le 80) { $buf = "$buf " }
            $out.Add($buf)
            $buf = $word
        }
        if ($buf) {
            while ($buf.Length -gt 80) { $out.Add($buf.Substring(0, 80)); $buf = $buf.Substring(80) }
            $out.Add($buf)
        }
        return @($out)
    }

    function New-SubmissionJson {
        param(
            [string]$Status = 'Published',
            [string]$Id = '11111111-2222-3333-4444-555555555555',
            [string]$Price = 'Free',
            [string]$PkgVersion = '1.0.0.0',
            [switch]$Mandatory,
            [switch]$Consumables,
            [switch]$NoPrice,
            [string]$ExistingNotes = '',
            [string]$FriendlyName = "Submission 8`r`nsecond",
            [string]$StatusDetails = '',
            [object[]]$Packages = $null,
            [switch]$Wrap80
        )
        $obj = [ordered]@{
            Id           = $Id
            FriendlyName = $FriendlyName
            Status       = $Status
            sellerId     = 'SELLER-SECRET-DO-NOT-ECHO'
            tenantId     = 'TENANT-SECRET-DO-NOT-ECHO'
            clientId     = 'CLIENT-SECRET-DO-NOT-ECHO'
            fileUploadUrl = 'https://storeblob.blob.core.windows.net/upload/pkg.zip?sv=2026&sig=SECRETVALUE'
            AgeRatings   = @{ RatingId = 'IARC-3PLUS' }
            Availability = @{ Markets = @('US', 'UA') }
            Listings     = [ordered]@{
                'en-us' = [ordered]@{
                    BaseListing = [ordered]@{
                        Title            = 'Sample'
                        Description      = 'Standing description'
                        ShortDescription = 'Standing short'
                        ReleaseNotes     = $ExistingNotes
                        Features         = @('Feature A')
                        Keywords         = @('utility')
                        Images           = @(@{ FileName = 'shot1.png'; ImageType = 'Screenshot' })
                    }
                    UnknownLocaleMeta = 'keep-me'
                }
                'uk' = [ordered]@{
                    BaseListing = [ordered]@{
                        Title            = 'Sample'
                        Description      = 'Ukrainian description'
                        ShortDescription = 'Ukrainian short'
                        ReleaseNotes     = $ExistingNotes
                        Features         = @('Функція 1')
                        Keywords         = @('утиліта')
                        Images           = @(@{ FileName = 'shot_uk.png'; ImageType = 'Screenshot' })
                    }
                }
            }
            UnknownRootField = @{ PreserveMe = $true }
        }
        if (-not $NoPrice) { $obj['Pricing'] = @{ PriceId = $Price; IsAdvancedPricingModel = $true } }
        if ($null -ne $Packages) {
            $obj['ApplicationPackages'] = @($Packages)
        } else {
            $pkgObj = @{ Version = $PkgVersion; FileName = 'Sample.msix' }
            if ($Mandatory) { $pkgObj['MandatoryUpdate'] = $true }
            $obj['ApplicationPackages'] = @($pkgObj)
        }
        if ($Consumables) { $obj['HasStoreManagedConsumables'] = $true }
        if ($StatusDetails) { $obj['StatusDetails'] = $StatusDetails }
        if ($Wrap80) {
            $json = ConvertTo-Json -InputObject $obj -Depth 12
            $physical = foreach ($logical in ($json -split "`r?`n")) { Wrap-Cli80 -Line $logical }
            return (@($physical) -join "`n")
        }
        return (ConvertTo-Json -InputObject $obj -Depth 12 -Compress)
    }

    function Reset-MockStore {
        param(
            [string]$LiveStatus = 'Published',
            [string]$LiveId = '11111111-2222-3333-4444-555555555555',
            [string]$Price = 'Free',
            [string]$LiveVersion = '1.0.0.0',
            [switch]$Mandatory,
            [switch]$Consumables,
            [switch]$NoPrice,
            [string]$ExistingNotes = '',
            [string]$PostCommitStatus = 'CommitStarted',
            [string]$PostCommitDetails = ''
        )
        $script:calls.Clear()
        $script:lastStdin = ''
        $script:cliPresent = $true
        $script:confirmReply = ''
        $script:StoreCliMockExact = $null
        $script:storeState = @{
            GetResponse              = ''
            GetExit                  = 0
            PublishExit              = 0
            PublishText              = 'Draft created'
            UpdateExit               = 0
            UpdateText               = 'Updated'
            CommitExit               = 0
            CommitText               = 'Committed'
            PollExit                 = 0
            PollText                 = 'Polled'
            StatusExit               = 0
            StatusText               = "Status: $PostCommitStatus"
            DraftJson                = $null
            PostCommitStatus         = $PostCommitStatus
            PostCommitDetails        = $PostCommitDetails
            ExistingNotes            = $ExistingNotes
            CorruptReadbackVer       = $false
            CorruptReadbackNotes     = $false
            CorruptReadbackUntouched = $false
            PubDraftId               = '22222222-3333-4444-5555-666666666666'
            PubDraftPackages         = $null
        }
        $body = New-SubmissionJson -Status $LiveStatus -Id $LiveId -Price $Price -PkgVersion $LiveVersion `
            -Mandatory:$Mandatory -Consumables:$Consumables -NoPrice:$NoPrice -ExistingNotes $ExistingNotes
        $prefix = if ($LiveStatus -ceq 'Published') {
            'Could not find a Pending Submission, but found the Last Published Submission'
        } else {
            'Found a Pending Submission'
        }
        $script:storeState.GetResponse = "$prefix`n$body"
    }

    function global:msstore {
        $stdinText = (@($input) -join "`n")
        $cmdLine = ($args -join ' ')
        $script:calls.Add($cmdLine)
        if ($args.Count -ge 2 -and $args[0] -ceq 'submission' -and $args[1] -ceq 'get') {
            $global:LASTEXITCODE = $script:storeState.GetExit
            if ($null -ne $script:storeState.DraftJson) {
                $outJson = $script:storeState.DraftJson
                if ($script:storeState.CorruptReadbackVer) {
                    $outJson = $outJson.Replace('"Version":"2.0.0.0"', '"Version":"1.9.0.0"')
                }
                if ($script:storeState.CorruptReadbackNotes) {
                    $outJson = $outJson.Replace('New notes', 'Tampered notes')
                }
                if ($script:storeState.CorruptReadbackUntouched -and $script:lastStdin) {
                    $outJson = $outJson.Replace('Ukrainian description', 'Ukrainian  description')
                }
                return "Found a Pending Submission`n$outJson"
            }
            return $script:storeState.GetResponse
        }
        if ($args.Count -ge 5 -and $args[0] -ceq 'publish' -and $args[4] -ceq '-nc') {
            $global:LASTEXITCODE = $script:storeState.PublishExit
            if ($script:storeState.PublishExit -eq 0) {
                $script:storeState.DraftJson = New-SubmissionJson -Status 'PendingCommit' -Id $script:storeState.PubDraftId -PkgVersion '2.0.0.0' -ExistingNotes $script:storeState.ExistingNotes -Packages $script:storeState.PubDraftPackages
            }
            return $script:storeState.PublishText
        }
        if ($args.Count -ge 2 -and $args[0] -ceq 'submission' -and $args[1] -ceq 'updateMetadata') {
            $script:lastStdin = $stdinText
            $global:LASTEXITCODE = $script:storeState.UpdateExit
            if ($script:storeState.UpdateExit -eq 0) {
                $script:storeState.DraftJson = $stdinText
            }
            return $script:storeState.UpdateText
        }
        if ($args.Count -ge 2 -and $args[0] -ceq 'submission' -and $args[1] -ceq 'publish') {
            $global:LASTEXITCODE = $script:storeState.CommitExit
            if ($script:storeState.CommitExit -eq 0) {
                $script:storeState.DraftJson = New-SubmissionJson -Status $script:storeState.PostCommitStatus -Id '22222222-3333-4444-5555-666666666666' -PkgVersion '2.0.0.0' -StatusDetails $script:storeState.PostCommitDetails
            }
            return $script:storeState.CommitText
        }
        if ($args.Count -ge 2 -and $args[0] -ceq 'submission' -and $args[1] -ceq 'poll') {
            $global:LASTEXITCODE = $script:storeState.PollExit
            return $script:storeState.PollText
        }
        if ($args.Count -ge 2 -and $args[0] -ceq 'submission' -and $args[1] -ceq 'status') {
            $global:LASTEXITCODE = $script:storeState.StatusExit
            return $script:storeState.StatusText
        }
        throw "Unexpected msstore invocation: $cmdLine"
    }

    function Run-Case {
        param([string]$Name, [int]$Expected, [string]$Pattern, [hashtable]$Params)
        $res = @(Invoke-StoreSubmission @Params)
        $code = [int]$res[-1]
        $msg = ($res | Select-Object -SkipLast 1) -join ' | '
        Assert-Sub ($code -eq $Expected) "$Name exited $code (expected $Expected): $msg"
        if ($Pattern) {
            Assert-Sub ($msg -match $Pattern) "$Name output '$msg' missing pattern '$Pattern'"
        }
        return $msg
    }

    # --- 1. Rule 20: CLI allow-list boundary ---
    foreach ($badOp in @(
        @('submission', 'delete', 'ABCDEFGHIJKL'),
        @('submission', 'rollout', 'ABCDEFGHIJKL'),
        @('reconfigure'),
        @('publish', $goodPkg, '-id', 'ABCDEFGHIJKL')
    )) {
        $threw = $false
        try { $null = Invoke-StoreCli -Arguments $badOp } catch {
            if ($_.Exception.Message -eq 'Store operation is not allowed.') { $threw = $true }
        }
        Assert-Sub $threw "allow-list failed to refuse: $($badOp -join ' ')"
    }

    # --- 2. Rule 19 & 23(c): Identity file & package checks ---
    Reset-MockStore
    Run-Case 'missing identity file' 1 'identity file is missing' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = (Join-Path $scratch 'absent.json') } | Out-Null
    $badJsonId = Join-Path $scratch 'bad-id.json'
    [IO.File]::WriteAllText($badJsonId, '{bad')
    Run-Case 'malformed identity file' 1 'does not parse' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $badJsonId } | Out-Null
    $noStoreId = Join-Path $scratch 'no-storeid.json'
    [IO.File]::WriteAllText($noStoreId, '{"IdentityName":"SZA.Sample"}')
    Run-Case 'missing StoreId in file' 1 'carries no StoreId' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $noStoreId } | Out-Null
    Run-Case 'StoreId mismatch' 1 'disagrees with the identity file' @{ StoreId = 'ZZZZZZZZZZZZ'; ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    $wrongNamePkg = Join-Path $scratch 'wrong-name.msix'
    New-StubMsix -Path $wrongNamePkg -Name 'SZA.Other'
    $env:FILEDO_CLI_DISABLE = $savedFileDo
    Run-Case 'package IdentityName mismatch' 1 'disagrees with identity file' @{ ProductName = 'Sample'; Package = $wrongNamePkg; IdentityFile = $identityFile } | Out-Null
    $env:FILEDO_CLI_DISABLE = '1'

    $wrongPubPkg = Join-Path $scratch 'wrong-pub.msix'
    New-StubMsix -Path $wrongPubPkg -Publisher 'CN=Other'
    Run-Case 'package Publisher mismatch' 1 'Publisher disagrees' @{ ProductName = 'Sample'; Package = $wrongPubPkg; IdentityFile = $identityFile } | Out-Null

    $signedPkg = Join-Path $scratch 'signed.msix'
    New-StubMsix -Path $signedPkg -Signed
    Run-Case 'signed package (23c)' 1 'AppxSignature\.p7x' @{ ProductName = 'Sample'; Package = $signedPkg; IdentityFile = $identityFile } | Out-Null

    $corruptPkg = Join-Path $scratch 'corrupt.msix'
    [IO.File]::WriteAllText($corruptPkg, 'not-a-zip')
    Run-Case 'corrupt package' 1 'cannot read the package' @{ ProductName = 'Sample'; Package = $corruptPkg; IdentityFile = $identityFile } | Out-Null
    Run-Case 'missing package' 1 'package to upload is missing' @{ ProductName = 'Sample'; Package = (Join-Path $scratch 'missing.msix'); IdentityFile = $identityFile } | Out-Null
    Run-Case 'version mismatch' 1 'disagrees with manifest Version' @{ ProductName = 'Sample'; Package = $goodPkg; PackageVersion = '3.0.0.0'; IdentityFile = $identityFile } | Out-Null
    Assert-Sub ($script:calls.Count -eq 0) 'local package/identity refusals must not call msstore'

    # --- 3. Rule 21: credential expiry & unavailable channel ---
    Reset-MockStore
    Run-Case 'unparseable expiry' 1 'does not parse as a date' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; CredentialExpiry = 'bad-date' } | Out-Null
    Run-Case 'expired credential' 2 'manual.*expired' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; CredentialExpiry = '2026-01-01' } | Out-Null
    Assert-Sub ($script:calls.Count -eq 0) 'expired credential must not call msstore'

    $script:cliPresent = $false
    Run-Case 'missing CLI' 2 'manual' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null
    $script:cliPresent = $true

    Reset-MockStore
    $script:storeState.GetExit = 1
    $script:storeState.GetResponse = 'SellerId is not set'
    Run-Case 'unconfigured CLI' 2 'manual' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore
    $script:storeState.GetExit = 1
    $script:storeState.GetResponse = 'HTTP 401 unauthorized token refused'
    Run-Case 'token refused 401' 2 'manual' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore
    $script:storeState.PublishExit = 1
    $script:storeState.PublishText = "bearer tokensecret`nhttps://blob.core.windows.net/x?sig=XYZ`nSellerId is not set"
    $preWriteMsg = Run-Case 'pre-write publish channel error' 2 'manual' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile }
    Assert-Sub ($preWriteMsg -notmatch 'sig=XYZ|tokensecret') 'pre-write diagnostics leaked token or SAS'

    # --- 4. Rules 23(a)-(f) & 25 ---
    Reset-MockStore
    $script:storeState.GetResponse = 'Could not find a pending submission or published submission'
    Run-Case 'no live submission (rule 25)' 1 'no live submission' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore -LiveStatus 'PendingCommit'
    Run-Case 'pending console draft (23a)' 1 'pending or non-published submission' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null
    Run-Case 'ResumeChannelDraft refuses console draft' 1 'pending or non-published submission' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ResumeChannelDraft = $true } | Out-Null

    Reset-MockStore -LiveStatus 'Certification' -LiveId 'CHAN-ID-1'
    Run-Case 'pending Certification (23a)' 1 'pending or non-published submission' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ChannelSubmissionIds = @('CHAN-ID-1'); ResumeChannelDraft = $true } | Out-Null

    Reset-MockStore -LiveStatus 'PendingCommit' -LiveId 'CHAN-ID-1' -LiveVersion '2.0.0.0'
    Run-Case 'channel draft without -ResumeChannelDraft (23f)' 1 'pending channel-created submission' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ChannelSubmissionIds = @('CHAN-ID-1') } | Out-Null

    Reset-MockStore
    # CANONR-1412: wrapped 80-column JSON must be rejected strictly (no heuristic space guessing).
    $longDescJson = ConvertTo-Json -InputObject ([ordered]@{ Description = ('Standing description word ' * 6) }) -Compress
    $wrappedSample = (Wrap-Cli80 -Line $longDescJson) -join "`n"
    $wrappedParsed = ConvertFrom-StoreCliJson -Text $wrappedSample -What 'wrapped-json refusal'
    Assert-Sub (-not $wrappedParsed.Ok) '80-column wrapped JSON must be rejected by strict ConvertFrom-StoreCliJson'

    $foldEscaped = '{"v":"' + ('\u0440' * 20) + '"}'
    $foldEscLines = for ($i = 0; $i -lt $foldEscaped.Length; $i += 80) { $foldEscaped.Substring($i, [Math]::Min(80, $foldEscaped.Length - $i)) }
    $foldEscParsed = ConvertFrom-StoreCliJson -Text ($foldEscLines -join "`n") -What 'wrapped-escape refusal'
    Assert-Sub (-not $foldEscParsed.Ok) '80-column wrapped \uXXXX JSON must be rejected by strict ConvertFrom-StoreCliJson'

    # CANONR-1412: Compare-StoreSubmissionObject catches untouched-field differences and allows SAS query rotation only.
    $cmpA = New-SubmissionJson -Status 'PendingCommit' -PkgVersion '2.0.0.0' | ConvertFrom-Json
    $cmpB = New-SubmissionJson -Status 'PendingCommit' -PkgVersion '2.0.0.0' | ConvertFrom-Json
    $cmpDiffs = [System.Collections.Generic.List[string]]::new()
    Compare-StoreSubmissionObject -Expected $cmpA -Actual $cmpB -Diffs $cmpDiffs
    Assert-Sub ($cmpDiffs.Count -eq 0) "identical submission objects must have 0 diffs (got: $($cmpDiffs -join '; '))"
    $cmpB.fileUploadUrl = 'https://storeblob.blob.core.windows.net/upload/pkg.zip?sv=2026&sig=ROTATED'
    Compare-StoreSubmissionObject -Expected $cmpA -Actual $cmpB -Diffs $cmpDiffs
    Assert-Sub ($cmpDiffs.Count -eq 0) 'SAS query rotation on same base fileUploadUrl must be tolerated'
    $cmpB.Listings.uk.BaseListing.Description = 'Ukrainian  description'
    Compare-StoreSubmissionObject -Expected $cmpA -Actual $cmpB -Diffs $cmpDiffs
    Assert-Sub ($cmpDiffs.Count -eq 1 -and $cmpDiffs[0] -ceq 'Listings.uk.BaseListing.Description differs') "untouched locale Description diff not reported: $($cmpDiffs -join '; ')"

    Reset-MockStore
    $script:storeState.GetResponse = "Found pending submission`n" + (New-SubmissionJson -Status 'Published')
    Run-Case 'conflicting preamble' 1 'conflicting submission state' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore -LiveVersion '2.0.0.0'
    Run-Case 'equal live version (23b)' 1 'not strictly greater' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null
    Reset-MockStore -LiveVersion '3.0.0.0'
    Run-Case 'older than live version (23b)' 1 'not strictly greater' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    foreach ($pState in @('Base', '')) {
        Reset-MockStore -Price $pState
        Run-Case "non-Free pricing '$pState' (23d)" 1 'not confirmed Free' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null
    }
    Reset-MockStore -NoPrice
    Run-Case 'missing pricing (23d)' 1 'not confirmed Free' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore -Mandatory
    Run-Case 'mandatory update (23e)' 1 'mandatory update' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore -Consumables
    Run-Case 'store-managed consumables (23e)' 1 'Store-managed consumables' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile } | Out-Null

    Reset-MockStore
    Run-Case 'csv-import refused (23f/24)' 1 'csv-import cannot be combined' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'csv-import' } | Out-Null

    # --- 5. Rule 24: Listing copy validation, caps, replace guard, whole-object preservation ---
    $listingJson = Join-Path $scratch 'listing.json'
    $overCap = ('A' * 1501)
    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'en-us' = @{ ReleaseNotes = $overCap } }))
    Reset-MockStore
    Run-Case 'over-cap ReleaseNotes' 1 'exceeds 1500' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson } | Out-Null

    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'en-us' = @{ Keywords = @('1','2','3','4','5','6','7','8') } }))
    Run-Case 'over 7 search terms' 1 'exceeding max 7' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson } | Out-Null

    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'en-us' = @{ Keywords = @('Alpha', 'alpha') } }))
    Run-Case 'duplicate search term' 1 'duplicate search term' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson } | Out-Null

    $twentyTwoWords = ((1..22 | ForEach-Object { "w$_" }) -join ' ')
    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'en-us' = @{ Keywords = @($twentyTwoWords) } }))
    Run-Case 'over 21 search-term words' 1 'exceeding 21-word cap' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson } | Out-Null

    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'en-us' = @{ Description = 'Great IPTV stream app' } }))
    Run-Case 'forbidden term' 1 'forbidden Store term' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson; ForbiddenTerms = @('IPTV') } | Out-Null
    Assert-Sub ($script:calls.Count -eq 0) 'local listing cap checks must not call msstore'

    [IO.File]::WriteAllText($listingJson, (ConvertTo-Json @{ 'fr' = @{ ReleaseNotes = 'Nouveautes' } }))
    Reset-MockStore
    Run-Case 'missing draft locale (rule 7/24)' 1 'no listing column for: fr' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingJson = $listingJson } | Out-Null

    # Deck dir test + replace guard (rule 12) + whole-object preservation
    $deckDir = Join-Path $scratch 'decks'
    $null = [IO.Directory]::CreateDirectory($deckDir)
    [IO.File]::WriteAllText((Join-Path $deckDir 'en.txt'), "@@ReleaseNotes`nNew notes`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $deckDir 'uk.txt'), "@@ReleaseNotes`nНові нотатки`n", [Text.UTF8Encoding]::new($false))

    Reset-MockStore -ExistingNotes 'Old standing notes'
    Run-Case 'refuse standing copy replace without -ReplaceExisting' 1 'without -ReplaceExisting' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir } | Out-Null

    Reset-MockStore -ExistingNotes 'Old standing notes'
    $evPath = Join-Path $scratch 'evidence.jsonl'
    $repMsg = Run-Case 'replace with -ReplaceExisting & default prepare-only' 0 'Store draft prepared.*partner\.microsoft\.com/dashboard/products/ABCDEFGHIJKL' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; ReplaceExisting = $true; EvidencePath = $evPath
    }
    Assert-Sub ($repMsg -match 'replaced listing fields: en-us\.ReleaseNotes \(18 -> 9\)') 'replace log missing lengths'
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ' }).Count -eq 0) 'prepare-only must never call submission publish'
    $sentObj = $script:lastStdin | ConvertFrom-Json
    Assert-Sub ($sentObj.Pricing.PriceId -ceq 'Free' -and $sentObj.AgeRatings.RatingId -ceq 'IARC-3PLUS' -and $sentObj.UnknownRootField.PreserveMe -eq $true) 'whole submission fields not preserved'
    Assert-Sub ($sentObj.Listings.'en-us'.UnknownLocaleMeta -ceq 'keep-me' -and $sentObj.Listings.'en-us'.BaseListing.Images[0].FileName -ceq 'shot1.png') 'locale untouched fields not preserved'
    Assert-Sub ($sentObj.Listings.'en-us'.BaseListing.ReleaseNotes -ceq 'New notes' -and $sentObj.Listings.uk.BaseListing.ReleaseNotes -ceq 'Нові нотатки') 'updated ReleaseNotes not written'

    # Read-back mismatch refusal before commit (planned field AND untouched field)
    Reset-MockStore
    $script:storeState.CorruptReadbackNotes = $true
    Run-Case 'read-back mismatch refuses before commit' 1 'draft read-back mismatch' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; Commit = $true; PreAuthorized = $true; PreAuthorizationRef = 'CANONR-0499' } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ' }).Count -eq 0) 'read-back mismatch must block commit'

    # CANONR-1412: whole-object read-back catches damage in an untouched locale/field and blocks commit
    Reset-MockStore
    $script:storeState.CorruptReadbackUntouched = $true
    Run-Case 'untouched-field read-back mismatch refuses before commit' 1 'Listings\.uk\.BaseListing\.Description differs' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; Commit = $true; PreAuthorized = $true; PreAuthorizationRef = 'CANONR-1412' } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ' }).Count -eq 0) 'untouched-field mismatch must block commit'

    # CANONR-1412: non-exact draft read refuses to write metadata
    Reset-MockStore
    $script:StoreCliMockExact = $false
    Run-Case 'non-exact draft read refuses metadata write' 1 'draft read is not proven exact' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission updateMetadata ' }).Count -eq 0) 'non-exact read must never call updateMetadata'
    $script:StoreCliMockExact = $null

    # Resume own channel draft with -ResumeChannelDraft (skips publish -nc)
    Reset-MockStore -LiveStatus 'PendingCommit' -LiveId '22222222-3333-4444-5555-666666666666' -LiveVersion '2.0.0.0'
    Run-Case 'resume channel draft from evidence file' 0 'Store draft prepared' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; ReplaceExisting = $true; EvidencePath = $evPath; ResumeChannelDraft = $true
    } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^publish ' }).Count -eq 0) 'resumed channel draft must not re-run publish -nc'

    # CANONR-1412: -ResumeChannelDraft with already-matching listing skips updateMetadata (never re-damages a corrected draft)
    $correctedObj = New-SubmissionJson -Status 'PendingCommit' -Id '22222222-3333-4444-5555-666666666666' -PkgVersion '2.0.0.0' | ConvertFrom-Json
    $correctedObj.Listings.'en-us'.BaseListing.ReleaseNotes = 'New notes'
    $correctedObj.Listings.uk.BaseListing.ReleaseNotes = 'Нові нотатки'
    Reset-MockStore
    $script:storeState.GetResponse = "Found a Pending Submission`n" + ($correctedObj | ConvertTo-Json -Depth 12 -Compress)
    Run-Case 'resume corrected draft with matching listing skips updateMetadata' 0 'listing copy already matches draft; skipping metadata update' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; EvidencePath = $evPath; ResumeChannelDraft = $true
    } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission updateMetadata ' }).Count -eq 0) 'matching resumed draft must not call updateMetadata'
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^publish ' }).Count -eq 0) 'matching resumed draft must not call publish -nc'

    # --- 5b. CANONR-0506: PendingUpload draft acceptance & post-draft evidence recording ---
    $pendingPkgs = @(
        @{ Version = '1.0.0.0'; FileName = 'Sample_1.0.0.0_x64.msix'; FileStatus = 'PendingDelete' },
        @{ Version = ''; FileName = 'Sample_2.0.0.0_x64.msix'; FileStatus = 'PendingUpload' }
    )
    $evPending = Join-Path $scratch 'evidence-pending.jsonl'
    Reset-MockStore -ExistingNotes 'Old standing notes'
    $script:storeState.PubDraftId = '1152921505702738677'
    $script:storeState.PubDraftPackages = $pendingPkgs
    Run-Case 'PendingUpload draft with empty Version accepted across publish and updateMetadata read-back' 0 'Store draft prepared \(submission 1152921505702738677' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; ReplaceExisting = $true; EvidencePath = $evPending
    } | Out-Null
    Assert-Sub (([IO.File]::ReadAllText($evPending)) -match '"submissionId":"1152921505702738677"') 'PendingUpload draft submissionId missing from evidence'

    # Resume PendingUpload draft from evidence file
    $pendingDraftBody = New-SubmissionJson -Status 'PendingCommit' -Id '1152921505702738677' -Packages $pendingPkgs
    Reset-MockStore
    $script:storeState.GetResponse = "Found a Pending Submission`n$pendingDraftBody"
    Run-Case 'resume PendingUpload channel draft from evidence' 0 'Store draft prepared \(submission 1152921505702738677' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; ReplaceExisting = $true; EvidencePath = $evPending; ResumeChannelDraft = $true
    } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^publish ' }).Count -eq 0) 'resumed PendingUpload draft must not re-run publish -nc'

    # Negative: PendingUpload with wrong FileName refused AND submissionId recorded in evidence
    $evRefuse = Join-Path $scratch 'evidence-refuse.jsonl'
    Reset-MockStore
    $script:storeState.PubDraftId = '9999999999999999991'
    $script:storeState.PubDraftPackages = @(@{ Version = ''; FileName = 'Other_2.0.0.0_x64.msix'; FileStatus = 'PendingUpload' })
    Run-Case 'PendingUpload wrong FileName refused and recorded' 1 'created draft 9999999999999999991 does not contain uploaded package version 2\.0\.0\.0' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'; EvidencePath = $evRefuse
    } | Out-Null
    $evRefuseText = [IO.File]::ReadAllText($evRefuse)
    Assert-Sub ($evRefuseText -match '"submissionId":"9999999999999999991"' -and $evRefuseText -match '"refusal":"readback-package"') 'readback-package refusal must record submissionId in evidence'

    # Negative: PendingUpload with non-empty wrong Version refused
    Reset-MockStore
    $script:storeState.PubDraftPackages = @(@{ Version = '1.9.0.0'; FileName = 'Sample_2.0.0.0_x64.msix'; FileStatus = 'PendingUpload' })
    Run-Case 'PendingUpload non-empty wrong Version refused' 1 'does not contain uploaded package version 2\.0\.0\.0' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'
    } | Out-Null

    # Negative: PendingDelete entry with matching Version ignored
    Reset-MockStore
    $script:storeState.PubDraftPackages = @(@{ Version = '2.0.0.0'; FileName = 'Sample_2.0.0.0_x64.msix'; FileStatus = 'PendingDelete' })
    Run-Case 'PendingDelete matching Version refused' 1 'does not contain uploaded package version 2\.0\.0\.0' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'
    } | Out-Null

    # Post-draft replace-not-authorized records submissionId so -ResumeChannelDraft -ReplaceExisting recovers
    $evRecover = Join-Path $scratch 'evidence-recover.jsonl'
    Reset-MockStore -ExistingNotes 'Old standing notes'
    $script:storeState.PubDraftId = '9999999999999999992'
    $script:storeState.PubDraftPackages = $pendingPkgs
    Run-Case 'post-draft replace-not-authorized records submissionId' 1 'without -ReplaceExisting' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; EvidencePath = $evRecover
    } | Out-Null
    $evRecoverText = [IO.File]::ReadAllText($evRecover)
    Assert-Sub ($evRecoverText -match '"submissionId":"9999999999999999992"' -and $evRecoverText -match '"refusal":"replace-not-authorized"') 'replace-not-authorized refusal must record submissionId in evidence'
    $script:calls.Clear()
    Run-Case 'recover refused draft via -ResumeChannelDraft -ReplaceExisting' 0 'Store draft prepared \(submission 9999999999999999992' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingDir = $deckDir; ReplaceExisting = $true; EvidencePath = $evRecover; ResumeChannelDraft = $true
    } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^publish ' }).Count -eq 0) 'recovery via -ResumeChannelDraft must not re-run publish -nc'

    # --- 6. Rule 22, 0.7 item E, and Rule 26 ---
    Reset-MockStore
    Run-Case '-PreAuthorized without -Commit refused' 1 '-PreAuthorized requires -Commit' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; PreAuthorized = $true; PreAuthorizationRef = 'E0156' } | Out-Null
    Run-Case '-PreAuthorized without ref refused' 1 'requires a non-empty -PreAuthorizationRef' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; Commit = $true; PreAuthorized = $true } | Out-Null

    $env:SZA_TICKET_SOURCE = 'robot'
    Run-Case 'robot pass refuses -Commit' 1 'forbidden inside an unattended robot pass' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; Commit = $true; PreAuthorized = $true; PreAuthorizationRef = 'E0156' } | Out-Null
    $env:SZA_TICKET_SOURCE = ''

    Reset-MockStore
    $script:confirmReply = 'WRONG'
    Run-Case 'commit refused on wrong confirmation' 1 'commit not confirmed' @{ ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'; Commit = $true } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ' }).Count -eq 0) 'wrong confirmation must not call submission publish'

    Reset-MockStore
    $script:confirmReply = 'ABCDEFGHIJKL 2.0.0.0'
    Run-Case 'commit succeeds on exact confirmation' 0 'Store submission 22222222-3333-4444-5555-666666666666 committed' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'; Commit = $true; EvidencePath = $evPath
    } | Out-Null
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ABCDEFGHIJKL$' }).Count -eq 1) 'submission publish not called once'

    # Post-commit *Failed status: exit 1, recorded, zero retry
    Reset-MockStore -PostCommitStatus 'CertificationFailed' -PostCommitDetails 'Package error at https://storeblob.blob.core.windows.net/x?sig=LEAK sellerId=12345'
    $failMsg = Run-Case 'post-commit CertificationFailed stops without retry' 1 'ended in CertificationFailed' @{
        ProductName = 'Sample'; Package = $goodPkg; IdentityFile = $identityFile; ListingPath = 'none'; Commit = $true; PreAuthorized = $true; PreAuthorizationRef = 'E0156 2026-11-17'; EvidencePath = $evPath
    }
    Assert-Sub ($failMsg -notmatch 'sig=LEAK|sellerId=12345') 'post-commit StatusDetails leaked SAS or sellerId'
    Assert-Sub (@($script:calls | Where-Object { $_ -cmatch '^submission publish ABCDEFGHIJKL$' }).Count -eq 1) 'failed submission must not be retried'

    $evText = [IO.File]::ReadAllText($evPath)
    Assert-Sub ($evText -notmatch 'SELLER-SECRET|TENANT-SECRET|CLIENT-SECRET|sig=SECRETVALUE|sig=LEAK|blob\.core\.windows\.net|fileUploadUrl') 'evidence JSONL leaked identifier or upload URL'
    Assert-Sub ($evText -match '"preAuthorized":true' -and $evText -match '"mode":"committed"' -and $evText -match '"mode":"failed"') 'evidence JSONL missing expected records'

    # --- 7. Process-level tests: >65,000-char UTF-8 stdin, -Json, non-interactive commit refusal, manual fallback ---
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

    Write-Host 'PASS: store-submission rules 19-26, 0.7 pre-auth, >65KB UTF-8 stdin, refusals, manual fallback, hygiene'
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
    Remove-Item function:global:msstore -ErrorAction SilentlyContinue
    if ([IO.Directory]::Exists($scratch)) { [IO.Directory]::Delete($scratch, $true) }
}
