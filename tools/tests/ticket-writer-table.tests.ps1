#requires -Version 7.0
<#
.SYNOPSIS
    The writer table of CANONR-1548 against the tree (CANONR-1569): no writer of a ledger or a ticket file is left out.
.DESCRIPTION
    Every script under tools/harness that writes a file stands in exactly one of two lists:
      - the "Writer table" section of the CANONR-1548 ticket - it writes a ticket ledger or a ticket file;
      - tools/tests/data/ticket-writers-other.txt - it writes other files only.
    A script that calls a ledger or ticket writing function must be in the table. A listed script that is gone or
    writes nothing any more fails too. lib/filedo-*.ps1, the file layer every write goes through, is not judged.
    Exit 0 when the lists match the tree, 1 otherwise.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$harness = Join-Path $repo 'tools\harness'

# Calls that change a ticket ledger or a ticket file.
$ticketCall = [regex]('(?<![\w-])(Write-Catalog|Write-ArchiveCatalog|Add-ArchiveRecord|Add-BurnedIds|Move-SpecToStatusHome|Sync-SpecHeaderStatus|' +
    'Update-SpecSelfCitations|Update-SpecRelativeLinks|Write-ReleaseQueue|Write-ReleaseFile|Update-ReleasePlan|Save-LegacyPlanImport|' +
    'Add-ExtBlockSpecNote|Set-DraftApprovalBody|Add-DraftOwnerText|Add-DraftAttachmentLinks|Copy-DraftAttachments|Write-BlFile|' +
    'Remove-AfterReleaseHeaders|Set-PqSpecComplexity|Write-CampaignTable|Resolve-DamagedFileDoSpec|Set-PqOneDigitGrade)(?![\w-])')
# Any file write. FileDO wrappers, .NET and the built-in commands.
$fileWrite = [regex]('(?i)(?<![\w-])(Set-SzaFileDoText(Atomic)?|Add-SzaFileDoText(?!Cache)|Set-SzaFileDoBytes|New-SzaFileDoTextFile|Move-SzaFileDoItem|' +
    'Move-SzaFileDoReplace|Move-ReplaceFile|Move-PathWithRetry|Set-Content|Add-Content|Out-File|Move-Item|Copy-Item)(?![\w-])|' +
    '::(WriteAll\w+|AppendAll\w+)|\[(IO|System\.IO)\.File\]::(Move|Copy|Replace)\(')

$found = @{}
foreach ($file in [IO.Directory]::GetFiles($harness, '*.ps1', 'AllDirectories')) {
    $name = [IO.Path]::GetRelativePath($harness, $file).Replace('\', '/')
    if ($name -like 'lib/filedo-*') { continue }
    $ticket = $false
    $write = $false
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        $code = $line.TrimStart()
        if ($code.StartsWith('#') -or $code.StartsWith('function ')) { continue }
        if (-not $ticket -and $ticketCall.IsMatch($code)) { $ticket = $true }
        if (-not $write -and $fileWrite.IsMatch($code)) { $write = $true }
    }
    if ($ticket -or $write) { $found[$name] = $ticket }
}

$failures = [Collections.Generic.List[string]]::new()
$table = @{}
$ticketFile = @('PLAN', 'PLAN\DONE', 'PLAN\archive') | ForEach-Object { Join-Path $repo $_ } | Where-Object { [IO.Directory]::Exists($_) } |
    ForEach-Object { [IO.Directory]::GetFiles($_, 'CANONR-1548_*.md') } | Select-Object -First 1
if (-not $ticketFile) { Write-Host 'ticket-writer-table: FAIL - no CANONR-1548 ticket under PLAN/'; exit 1 }
$inside = $false
foreach ($line in [IO.File]::ReadAllLines($ticketFile)) {
    if ($line.StartsWith('## ')) { $inside = $line -ceq '## Writer table'; continue }
    if (-not $inside -or $line -notmatch '^\| `([^`]+\.ps1)` \|') { continue }
    $name = $Matches[1]
    $cells = @($line.Trim('|').Split('|') | ForEach-Object { $_.Trim() })
    if ($table.ContainsKey($name)) { $failures.Add("two table rows: $name") }
    $table[$name] = $true
    if ($cells.Count -ne 4 -or $cells[2] -notin 'program', 'inside', 'script' -or -not $cells[3]) {
        $failures.Add("table row needs script, writes, program|inside|script and a reason: $name")
    }
}

$otherFile = Join-Path $PSScriptRoot 'data\ticket-writers-other.txt'
$other = @{}
foreach ($line in [IO.File]::ReadAllLines($otherFile)) {
    if ($line -and -not $line.StartsWith('#')) { $other[$line.Trim()] = $true }
}

foreach ($name in $found.Keys | Sort-Object) {
    if ($table.ContainsKey($name)) { continue }
    if ($found[$name]) { $failures.Add("writes a ledger or a ticket file and has no row in the writer table: $name") }
    elseif (-not $other.ContainsKey($name)) { $failures.Add("writes a file and is in neither list: $name") }
}
foreach ($name in @($table.Keys) + @($other.Keys) | Sort-Object -Unique) {
    if (-not $found.ContainsKey($name)) { $failures.Add("listed, but writes nothing or is gone: $name") }
    elseif ($table.ContainsKey($name) -and $other.ContainsKey($name)) { $failures.Add("in both lists: $name") }
}

foreach ($failure in $failures) { Write-Host "FAIL: $failure" -ForegroundColor Red }
Write-Host "ticket-writer-table: $($table.Count) table rows, $($other.Count) other writers, $($failures.Count) failures"
exit ([int]($failures.Count -gt 0))
