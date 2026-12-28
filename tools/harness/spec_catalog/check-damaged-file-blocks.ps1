<#
Recheck repository repair DOs. Exit 0 for completed scans, 1 for a refused write
or scan failure, 2 for invalid arguments or an unknown ticket.
#>
param([string]$Id, [switch]$AllRepos, [switch]$DryRun, [switch]$NoCompile,
      [switch]$Json, [switch]$Help, [Parameter(ValueFromRemainingArguments)]$Extra)
$ErrorActionPreference = 'Stop'
if ($Help) {
    'check-damaged-file-blocks.ps1 [-Id <id> | -AllRepos] [-DryRun] [-NoCompile] [-Json] [-Help]'
    exit 0
}
if ($Extra -or ($AllRepos -and $Id) -or ($PSBoundParameters.ContainsKey('Id') -and !$Id.Trim())) { exit 2 }
$rows = [Collections.Generic.List[object]]::new()
$rc = 0
if ($AllRepos) {
    . (Join-Path $PSScriptRoot '../lib/filedo-cli.ps1')
    $portfolio = if ($env:SZA_PORTFOLIO_ROOT) { $env:SZA_PORTFOLIO_ROOT } else { Join-Path $HOME '.sza/portfolio' }
    $savedRoot = $env:SZA_PROJECT_ROOT
    $savedProfile = $env:SZA_PROFILE_PATH
    try {
        $repos = (Get-SzaFileDoText -Path (Join-Path $portfolio 'repos.json') | ConvertFrom-Json).repos
        foreach ($repo in $repos) {
            if ($repo.PSObject.Properties['enabled']?.Value -eq $false) { continue }
            if (!$repo.path -or !(Test-SzaFileDoPath -Path (Join-Path $repo.path '.sza-profile.json') -PathType Leaf)) { continue }
            $env:SZA_PROJECT_ROOT = $repo.path
            $env:SZA_PROFILE_PATH = $null
            $global:LASTEXITCODE = 0
            try {
                $child = & $PSCommandPath -DryRun:$DryRun -NoCompile:$NoCompile -Json
                if ($LASTEXITCODE) { $rc = 1 }
                foreach ($row in ($child | ConvertFrom-Json)) {
                    $row.repo = $repo.key
                    $rows.Add($row)
                }
            } catch { [Console]::Error.WriteLine($_.Exception.Message); $rc = 1 }
        }
    } finally {
        $env:SZA_PROJECT_ROOT = $savedRoot
        $env:SZA_PROFILE_PATH = $savedProfile
    }
} else {
    . (Join-Path $PSScriptRoot '_lib.ps1')
    . (Join-Path $PSScriptRoot '_damaged-file-blocks.ps1')
    $root = Get-SzaProjectRoot
    $today = Get-Date -Format yyyy-MM-dd
    $compile = [string](Get-SzaProfileValue 'commands.compileCheck')
    $records = Read-Catalog
    if ($Id -and !($records | Where-Object id -eq $Id)) {
        [Console]::Error.WriteLine("Unknown ticket: $Id")
        exit 2
    }
    foreach ($rec in $records) {
        if ($rec.status -ne 'BlockQuestions' -or ($Id -and $Id -ne $rec.id)) { continue }
        $file = Resolve-SpecPath -PathRef $rec.file
        if (!$file -or !(Test-SzaFileDoPath -Path $file -PathType Leaf)) { continue }
        $original = (Get-SzaFileDoTextExact -Path $file).Text
        $quiz = @{
            Note = [string]$rec.PSObject.Properties['statusNote']?.Value
            Updated = $rec.updated
            Lines = $original -split '\r?\n'
            IncludeCurrentBlock = $true
        }
        $src = Get-OpenQuizItemSources @quiz
        $actions = @($src.noteActions + $src.ownerActions + $src.blockActions | Where-Object {
            Test-DamagedFileDoAction $_
        } | Select-Object -Unique)
        if (!$actions.Count) { continue }
        $paths = @(Get-DamagedFileDoPaths -RepoRoot $root -Texts $actions)
        # A clean named file cannot prove a second, pathless request.
        $needsCompile = $false
        foreach ($action in $actions) {
            if (!@(Get-DamagedFileDoPaths -RepoRoot $root -Texts $action).Count) { $needsCompile = $true }
        }
        $disk = Test-DamagedFileDiskState -RepoRoot $root -Paths $paths -CompileCommand $compile -NoCompile:$NoCompile -RequireCompile:$needsCompile
        $row = [pscustomobject]@{
            repo = Split-Path -Leaf $root
            id = $rec.id
            paths = $paths
            state = $disk.state
            evidence = $disk.evidence
            action = $disk.state
        }
        $rows.Add($row)
        if ($disk.state -ne 'whole') { continue }
        $repair = @{ File = $file; DoTexts = $actions; Date = $today; Evidence = $disk.evidence }
        $preview = Resolve-DamagedFileDoSpec @repair -Preview
        $quiz.Lines = $preview -split '\r?\n'
        $other = @(Get-OpenQuizItems @quiz)
        $row.action = if ($other.Count) { 'partial-cleared' } elseif ($DryRun) { 'would-move' } else { 'moved' }
        if ($DryRun) { continue }

        # Compilation runs outside the writer lock. Revalidate the snapshot before marking any DO.
        $written = $null
        Enter-CatalogLock
        try {
            $live = Find-Record -Id $rec.id
            if ($live.status -ne 'BlockQuestions' -or $live.updated -ne $rec.updated -or
                $live.file -ne $rec.file -or [string]$live.PSObject.Properties['statusNote']?.Value -cne $quiz.Note -or
                (Get-SzaFileDoTextExact -Path $file).Text -cne $original) {
                throw "Ticket $($rec.id) changed during re-check"
            }
            $written = Resolve-DamagedFileDoSpec @repair -DiskNote:(!$other.Count)
            if (!$other.Count) {
                $global:LASTEXITCODE = 0
                $log = & (Join-Path $PSScriptRoot 'update.ps1') -Id $rec.id -Status Partial -ExpectedStatus BlockQuestions *>&1
                if ($LASTEXITCODE) { throw "Status update refused: $log" }
            }
        } catch {
            # Keep a refused transition retryable without overwriting a concurrent spec edit.
            if ($written -and !$other.Count -and (Find-Record -Id $rec.id).status -eq 'BlockQuestions') {
                $current = Get-SzaFileDoTextExact -Path $file
                if ($current.Text -ceq $written) {
                    Set-SzaFileDoTextAtomic -Path $file -Content $original -Bom:$current.HasBom
                }
            }
            $row.action = 'failed'
            $rc = 1
            [Console]::Error.WriteLine($_.Exception.Message)
        } finally { Exit-CatalogLock }
    }
}
if ($Json) { ConvertTo-Json -InputObject $rows.ToArray() -Depth 6 }
else { foreach ($row in $rows) { "$($row.repo) $($row.id) $($row.action) ($($row.evidence))" } }
exit $rc
