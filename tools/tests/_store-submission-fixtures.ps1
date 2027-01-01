# Fixtures shared by store-submission.tests.ps1 and store-submission-process.tests.ps1 (CANONR-1584): a stub MSIX
# and the submission JSON the Store would return. Dot-sourced; it runs nothing by itself.
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

# Listing languages the stub Store holds beside en-us and uk.
$script:extraListingKeys = @()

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
    foreach ($key in $script:extraListingKeys) {
        $obj.Listings[$key] = [ordered]@{ BaseListing = [ordered]@{ Description = "$key description"; ReleaseNotes = $ExistingNotes } }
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
