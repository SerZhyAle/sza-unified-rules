#requires -Version 7.0
<#
    Fast sandbox suite for CANONR-0711 (TASK-FLOW 0.82 section 57 item D): the '## Release note' closing gate and
    the collector. Cases run through the real status gates (Assert-ClosingGates) of two throwaway repositories,
    one that adopted releaseNote.gate and one that did not. Touches no real repository. -KeepScratch keeps it.
#>
[CmdletBinding()]
param([switch]$KeepScratch)

$ErrorActionPreference = 'Stop'
$harness = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tools/harness'
$pwshExe = (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('release-note-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

function Write-Utf8([string]$Path, [string]$Text) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

$full = "## Release note`n`n- **Surfaces:** main-window`n- **For the user:** Sort by size.`n- **Now false:** the list is unsorted (help/main.md)`n"
$second = "## Release note`n`n- **Surfaces:** main-window, Graphics (folder row, drawing); `"File, Save`"`n- **For the user:** Filter by name.`n- **Now false:** nothing`n"
$noNowFalse = "## Release note`n`n- **Surfaces:** main-window`n- **Now false:** <sentences>`n"
$none = "## Release note`n`nNone - internal refactoring`n"
$audit = "## Last Audit`n`n- ``src/app.cs:3`` sorts the list.`n- ``pwsh -File tools/run.ps1`` - exit 0`n"
# id -> note text, pass result files ('' = no pass result), audit text, refused by the gate
$cases = [ordered]@{
    'S0001' = @{ note = '';           files = @('src/app.cs'); audit = '';     refused = $true;  why = 'product file, no note' }
    'S0002' = @{ note = $full;        files = @('src/app.cs'); audit = '';     refused = $false; why = 'full note' }
    'S0003' = @{ note = $none;        files = @('src/app.cs'); audit = '';     refused = $false; why = 'None - reason' }
    'S0004' = @{ note = $noNowFalse;  files = @('src/app.cs'); audit = '';     refused = $true;  why = 'Now false missing' }
    'S0005' = @{ note = '';           files = @('PLAN/x.md', 'dev/y.md'); audit = ''; refused = $false; why = 'no product files' }
    'S0006' = @{ note = '';           files = @();             audit = $audit; refused = $true;  why = 'audit references a product file' }
    'S0007' = @{ note = '';           files = @();             audit = '';     refused = $true;  why = 'neither source: asked' }
    'S0008' = @{ note = $second;      files = @('src/app.cs'); audit = '';     refused = $false; why = 'second note on one window' }
}

function New-Repo([string]$Name, [bool]$Gate) {
    $dir = Join-Path $scratch $Name
    Write-Utf8 (Join-Path $dir '.sza-profile.json') (@{ version = '1'; projectName = $Name; probes = @{ enabled = $false }; releaseNote = @{ gate = $Gate } } | ConvertTo-Json -Depth 4)
    Write-Utf8 (Join-Path $dir 'src/app.cs') 'class App {}'
    Write-Utf8 (Join-Path $dir 'tools/run.ps1') 'exit 0'
    $rows = foreach ($id in $cases.Keys) {
        $c = $cases[$id]
        $file = "PLAN/${id}_case.md"
        Write-Utf8 (Join-Path $dir $file) "# ${id}_case`n`n**Status:** In Progress`n`n$($c.note)`n$($c.audit)"
        if ($c.files.Count) { Write-Utf8 (Join-Path $dir "temp/$id/pass-1/result.json") (@{ summary = 's'; files = $c.files } | ConvertTo-Json) }
        @{ id = $id; name = 'case'; status = 'In Progress'; priority = 50; file = $file; created = '2026-12-23'; updated = '2026-12-23 00:00' } | ConvertTo-Json -Compress
    }
    Write-Utf8 (Join-Path $dir 'PLAN/spec-catalog.jsonl') (($rows -join "`n") + "`n")
    Write-Utf8 (Join-Path $dir 'PLAN/RELEASE_QUEUE.md') "current-next-release: 3`n`n3`n`n$((@('S0002', 'S0003', 'S0007', 'S0008') | ForEach-Object { "${_}_case 26-12-23 10:00 In Progress" }) -join "`n")`n"
    return $dir
}

# One child per repository: the status gates for the ids of -Gated (one refused, one passing), the checker itself
# for the rest. Prints one JSON map "<id> <status>" -> refused by the release-note checker.
$probe = @'
param($Harness, $Gated, $Direct)
$ErrorActionPreference = 'Stop'
. (Join-Path $Harness '_profile.ps1')
. (Join-Path $Harness 'spec_catalog/_lib.ps1')
$out = @{}
foreach ($id in $Gated -split ',') {
    foreach ($status in 'Implemented', 'Verified', 'BlockNeedUserTest') {
        $text = ''
        try { Assert-ClosingGates -Id $id -OldStatus 'In Progress' -NewStatus $status -StatusNote 'x' -NoteSupplied $true -DeferProbeExit 6>$null }
        catch { $text = "$_" }
        $out["$id $status"] = $text.Contains('check-release-note.ps1')
    }
}
foreach ($id in @($Direct -split ',' | Where-Object { $_ })) {
    $null = & (Join-Path $Harness 'spec_catalog/check-release-note.ps1') -Id $id
    $out["$id checker"] = ($LASTEXITCODE -eq 1)
}
'RESULT ' + (ConvertTo-Json $out -Compress)
'@

$failures = [Collections.Generic.List[string]]::new()
$count = 0
function Assert-That([bool]$Condition, [string]$Reason) {
    $script:count++
    if (-not $Condition) { $script:failures.Add($Reason); Write-Host "FAIL  $Reason" -ForegroundColor Red }
}

$saved = $env:SZA_PROJECT_ROOT
try {
    $adopted = New-Repo 'adopted' $true
    $plain = New-Repo 'plain' $false
    Write-Utf8 (Join-Path $scratch 'probe.ps1') $probe

    foreach ($repo in @($adopted, $plain)) {
        $env:SZA_PROJECT_ROOT = $repo
        $gated = if ($repo -eq $adopted) { 'S0001,S0002' } else { 'S0001' }
        $direct = if ($repo -eq $adopted) { @($cases.Keys | Select-Object -Skip 2) -join ',' } else { 'S0007' }
        $lines = & $pwshExe -NoProfile -File (Join-Path $scratch 'probe.ps1') $harness $gated $direct
        $json = @($lines | Where-Object { "$_".StartsWith('RESULT ') })
        if ($json.Count -ne 1) { throw "probe printed no result: $($lines -join ' ')" }
        $map = $json[0].Substring(7) | ConvertFrom-Json -AsHashtable
        foreach ($key in $map.Keys) {
            $id = ($key -split ' ')[0]
            $expected = ($repo -eq $adopted) -and $cases[$id].refused
            Assert-That ($map[$key] -eq $expected) "$(Split-Path -Leaf $repo) $key ($($cases[$id].why)): refused=$($map[$key]), expected $expected"
        }
    }

    $env:SZA_PROJECT_ROOT = $adopted
    $refusal = (& $pwshExe -NoProfile -File (Join-Path $harness 'spec_catalog/check-release-note.ps1') -Id S0001) -join "`n"
    Assert-That ($LASTEXITCODE -eq 1 -and $refusal.Contains('- **Now false:**') -and $refusal.Contains('source: pass result')) "refusal prints the form and the source: $refusal"

    $snapshot = { (Get-ChildItem -LiteralPath $adopted -Recurse -File | ForEach-Object { "$($_.FullName)|$((Get-FileHash -LiteralPath $_.FullName).Hash)" }) -join "`n" }
    $before = & $snapshot
    $text = (& $pwshExe -NoProfile -File (Join-Path $harness 'spec_catalog/release-notes.ps1')) -join "`n"
    Assert-That ($LASTEXITCODE -eq 0) "collector exit $LASTEXITCODE : $text"
    Assert-That ($before -ceq (& $snapshot)) 'collector wrote into the repository'
    $groups = @($text -split '\r?\n' | Where-Object { $_ -like '## Surface: *' })
    Assert-That ($groups.Count -eq 3 -and $groups -contains '## Surface: Graphics (folder row, drawing)' -and
        $groups -contains '## Surface: "File, Save"') "collector split a surface name: $groups"
    $at = @('## Now false', '## Surface: main-window', '### S0002', '### S0008', '## No visible change', '## Without a note', '- S0007') |
        ForEach-Object { $text.IndexOf($_) }
    Assert-That ($at -notcontains -1 -and (($at | Sort-Object) -join ',') -ceq ($at -join ',')) "collector order ($($at -join ',')): $text"
}
finally {
    $env:SZA_PROJECT_ROOT = $saved
    if (-not $KeepScratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    else { Write-Host "scratch: $scratch" }
}

Write-Host "release-note: $($count - $failures.Count)/$count passed"
if ($failures.Count) { exit 1 }
exit 0
