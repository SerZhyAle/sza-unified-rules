#requires -Version 7.0
<#
.SYNOPSIS
    Write, close and find talk records: what the owner and an agent weighed in a chat, kept in the canon ledger.

.DESCRIPTION
    Works from any folder: the ledger is the one of the canon checkout this script lies in.

    Write:  -Slug <topic> -TextFile <file> with exactly one of -Outcome or -Waiting.
    Close:  -Close <id> -Outcome <line>, for a record that waited for the owner's decision.
    Find:   -Find <word>[,<word>..], open and archived records alike; a record matches on any of the words.

    A record is an ordinary canon ticket named talk-<topic>. It is born in BlockQuestions, so no picker offers it at
    any moment; with -Outcome it is archived in the same call, the outcome as its reason. The pickers also skip the
    talk- name whatever the status. The body follows templates/talk-record.md and every `## ` heading of that form
    must be in it. One topic is one record: a second write of the same topic is refused and names the file to extend.

.PARAMETER Slug
    The topic in kebab case, with or without the talk- prefix.

.PARAMETER TextFile
    UTF-8 file with the filled body of the record.

.PARAMETER Outcome
    One line, up to 250 characters: what the talk came to.

.PARAMETER Waiting
    One line: the question the owner has to decide. The record stays in BlockQuestions.

.PARAMETER Close
    Id of a talk record to archive with -Outcome.

.PARAMETER Find
    Words to look for in the records, case-insensitive; e and yo are the same letter.

.PARAMETER CanonRoot
    The canon checkout whose ledger is used. Default: the one holding this script. For fixtures.

.PARAMETER Help
    Print this help.

.EXAMPLE
    pwsh -NoProfile -File talk.ps1 -Find exchange,server

.EXAMPLE
    pwsh -NoProfile -File talk.ps1 -Slug watch-remote-app -TextFile C:\tmp\talk.md -Outcome "dropped: no watch owner"

Exit codes: 0 done, a search with no hit included; 1 the catalog refused; 2 bad invocation, a body without a
required heading, or no canon checkout; 3 a record of this topic already exists; 4 the robot filing throttle.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string[]] $Find = @(),
    [string] $Slug = '',
    [string] $TextFile = '',
    [string] $Outcome = '',
    [string] $Waiting = '',
    [string] $Close = '',
    [string] $CanonRoot = '',
    [switch] $Help
)

if ($Help) {
    . (Join-Path $PSScriptRoot 'harness/_help.ps1')
    Show-SzaHelp $PSCommandPath
    exit 0
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'harness/lib/filedo-cli.ps1')

function Stop-Talk([int] $Code, [string] $Message) {
    Write-Host "talk: $Message" -ForegroundColor Red
    exit $Code
}

$root = [IO.Path]::GetFullPath($(if ($CanonRoot) { $CanonRoot } else { Split-Path -Parent $PSScriptRoot }))
$plan = Join-Path $root 'PLAN'
# The profile is local to a checkout, so a plugin-cache copy of this script refuses instead of filing into the cache.
if (-not [IO.File]::Exists((Join-Path $root '.sza-profile.json'))) {
    Stop-Talk 2 "'$root' is not a canon checkout with a ticket ledger (no .sza-profile.json) - run the checkout's tools/talk.ps1"
}

function Get-TalkRecords {
    if (-not [IO.Directory]::Exists($plan)) { return }
    foreach ($path in [IO.Directory]::EnumerateFiles($plan, '*_talk-*.md', [IO.SearchOption]::AllDirectories)) {
        $m = [regex]::Match([IO.Path]::GetFileName($path), '^(?<id>[A-Z]+-?\d+)_(?<name>talk-[a-z0-9_-]+)\.md$')
        if ($m.Success) { [pscustomobject]@{ id = $m.Groups['id'].Value; name = $m.Groups['name'].Value; path = $path } }
    }
}

function Get-HeaderValue([string] $Text, [string] $Field) {
    $m = [regex]::Match($Text, "(?m)^\*\*$($Field):\*\*[ \t]*([^\r\n]*)")
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return ''
}

function Assert-OneLine([string] $Value, [string] $Switch, [int] $Max) {
    if ($Value -match '[\x00-\x1f]') { Stop-Talk 2 "$Switch is one line" }
    if ($Value.Length -gt $Max) { Stop-Talk 2 "$Switch is $($Value.Length) characters, $Max at most" }
}

# One catalog script in its own process, pointed at the canon ledger whatever the caller's session points at.
function Invoke-Catalog([string] $Script, [string[]] $Arguments) {
    $psi = [Diagnostics.ProcessStartInfo]::new([Environment]::ProcessPath)
    foreach ($a in @('-NoProfile', '-File', (Join-Path $PSScriptRoot "harness/spec_catalog/$Script")) + $Arguments) {
        $psi.ArgumentList.Add([string]$a)
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = $root
    $psi.Environment['SZA_PROJECT_ROOT'] = $root
    foreach ($name in 'SZA_PROFILE_PATH', 'SZA_SPEC_CATALOG_DIR') { [void]$psi.Environment.Remove($name) }
    $proc = [Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEndAsync()
    $err = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    return [pscustomobject]@{ code = $proc.ExitCode; out = $out.Result; text = ($out.Result + $err.Result).Trim() }
}

function Close-TalkRecord([string] $Id) {
    $run = Invoke-Catalog 'archive.ps1' @('-Id', $Id, '-Reason', "not needed: talk record - $Outcome")
    if ($run.code -ne 0) {
        Stop-Talk 1 "$Id is written but was not archived; repeat with -Close $Id -Outcome .. after fixing:`n$($run.text)"
    }
}

function Write-TalkResult([string] $Id) {
    $record = @(Get-TalkRecords | Where-Object id -CEQ $Id)[0]
    $status = Get-HeaderValue (Get-SzaFileDoText -Path $record.path) 'Status'
    Write-Host "talk $Id $status file=$($record.path)"
}

$words = @($Find | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$modes = @(@(($words.Count -gt 0), [bool]$Close, [bool]($Slug -or $TextFile -or $Waiting)) | Where-Object { $_ })
if ($modes.Count -ne 1) { Stop-Talk 2 'give one of: -Find <word>; -Close <id> -Outcome <line>; -Slug <topic> -TextFile <file> with -Outcome or -Waiting' }

if ($words.Count -gt 0) {
    $needles = @($words | ForEach-Object { $_.ToLowerInvariant().Replace([char]0x451, [char]0x435) })
    $hits = 0
    foreach ($record in @(Get-TalkRecords | Sort-Object id)) {
        $text = Get-SzaFileDoText -Path $record.path
        $hay = "$($record.name)`n$text".ToLowerInvariant().Replace([char]0x451, [char]0x435)
        if (@($needles | Where-Object { $hay.Contains($_) }).Count -eq 0) { continue }
        $hits++
        Write-Host "$($record.id)  $(Get-HeaderValue $text 'Status')  $(Get-HeaderValue $text 'Created')  $($record.name)"
        $note = Get-HeaderValue $text 'Status note'
        if ($note) { Write-Host "  $note" }
        Write-Host "  $($record.path)"
    }
    if ($hits -eq 0) { Write-Host "talk: no record mentions $($words -join ', ')" }
    exit 0
}

if ($Close) {
    if (-not $Outcome -or $Waiting -or $Slug -or $TextFile) { Stop-Talk 2 '-Close takes -Outcome and nothing else' }
    Assert-OneLine $Outcome '-Outcome' 250
    $record = @(Get-TalkRecords | Where-Object id -EQ $Close)
    if ($record.Count -eq 0) { Stop-Talk 2 "$Close is not a talk record" }
    Close-TalkRecord $record[0].id
    Write-TalkResult $record[0].id
    exit 0
}

if ([bool]$Outcome -eq [bool]$Waiting) { Stop-Talk 2 'give exactly one of -Outcome and -Waiting' }
if ($Outcome) { Assert-OneLine $Outcome '-Outcome' 250 } else { Assert-OneLine $Waiting '-Waiting' 250 }
$name = 'talk-' + ($Slug -creplace '^talk-', '')
if ($name -cnotmatch '^talk-[a-z0-9]([a-z0-9_-]*[a-z0-9])?$') { Stop-Talk 2 "invalid -Slug '$Slug' - the topic in kebab case, [a-z0-9_-]" }
if (-not $TextFile -or -not (Test-SzaFileDoPath -Path $TextFile -PathType Leaf)) { Stop-Talk 2 "-TextFile '$TextFile' does not exist" }
$body = Get-SzaFileDoText -Path (Resolve-SzaFileDoRealPath -Path $TextFile) -PreserveEol

$form = Get-SzaFileDoText -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'templates/talk-record.md')
$headings = @([regex]::Matches([regex]::Replace($form, '(?s)<!--.*?-->', ''), '(?m)^## +([^\r\n]+?)[ \t]*\r?$') | ForEach-Object { $_.Groups[1].Value })
$missing = @($headings | Where-Object { $body -notmatch "(?m)^## +$([regex]::Escape($_))[ \t]*\r?$" })
if ($missing.Count -gt 0) { Stop-Talk 2 "the body lacks the heading(s) of templates/talk-record.md: $($missing -join '; ')" }

$existing = @(Get-TalkRecords | Where-Object name -CEQ $name)
if ($existing.Count -gt 0) {
    Stop-Talk 3 "$($existing[0].id) already holds this topic - add a dated part to it: $($existing[0].path)"
}

$question = ''
if ($Waiting) { $question = $Waiting.Trim().TrimEnd('?') + '?' }
# Born in BlockQuestions, never in Draft: no picker can take it, not even between these two writes.
$note = if ($Waiting) { "Q: $question" } else { 'DO: close the talk record with its outcome' }
$run = Invoke-Catalog 'insert.ps1' @('-Name', $name, '-Slug', $name, '-Status', 'BlockQuestions', '-StatusNote', $note, '-Priority', '0')
if ($run.code -ne 0) { Stop-Talk $(if ($run.code -eq 4) { 4 } else { 1 }) "the catalog refused the record:`n$($run.text)" }
$id = @($run.out -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ -cmatch '^[A-Z]+-?\d+$' }) | Select-Object -Last 1
if (-not $id) { Stop-Talk 1 "insert.ps1 printed no ticket id:`n$($run.text)" }

$today = Get-Date -Format 'yyyy-MM-dd'
$eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
$lines = @(
    "# $($id)_$name"
    ''
    '**Status:** BlockQuestions'
    "**Created:** $today"
    '**Complexity:** 0 - talk record, no work to do'
    ''
    ($body -replace '(?s)^\s*<!--.*?-->\s*', '').TrimEnd()
)
if ($Waiting) { $lines += @('', "<!-- BlockQuestions entered: $today -->", '', "### Questions (v1, $today)", '', "- Q: $question") }
$specPath = Join-Path $plan "$($id)_$name.md"
Set-SzaFileDoText -Path $specPath -Content (($lines -join $eol) + $eol)

if ($Outcome) { Close-TalkRecord $id }
Write-TalkResult $id
exit 0
