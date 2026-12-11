# Tests for CANONR-0395: tools/check-walk-scope.ps1 diff-backed per-section device-walk planner.
#
# Cases:
#   1. Unchanged section -> carry with diff range reason; changed layout path -> run naming matched path.
#   2. Module-scoped sharedGroups stales only sections referencing that group; other module stays carry.
#   3. String-key narrowing: values-ru/strings.xml edit to compass_title stales only compass-ru (not compass-en or settings-ru).
#   4. Unrelated key edit in values/strings.xml keeps stringKeys sections carry; malformed XML falls back conservatively to run.
#   5. New section without lastValidWalk -> run (no valid prior walk).
#   6. Invalid prior walk (lastValidWalk.valid=false or -PriorInvalid) -> run even with zero diff.
#   7. File rename into/out of section path -> run; -RunOnly and -Markdown output formats verified.
#   8. Inline -Section/-Shared CLI, -IncludeWorkingTree uncommitted edit, bad BaseRef -> exit 2, -Help -> exit 0, and subprocess CLI check.
#
# Touches: throwaway git repository under $env:TEMP (removed unless -KeepScratch).

[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$gateScript = Join-Path $repoRoot 'tools\check-walk-scope.ps1'

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Name,
        [string]$Detail = ''
    )
    if ($Condition) {
        $script:Passed++
        Write-Output "PASS: $Name"
    }
    else {
        $script:Failed++
        Write-Output "FAIL: $Name$(if ($Detail) { " - $Detail" })"
    }
}

function Write-RepoFile {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RelPath,
        [Parameter(Mandatory)][string]$Content
    )
    $full = Join-Path $Root ($RelPath -replace '/', '\')
    $dir = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $dir -Force)
    }
    [IO.File]::WriteAllText($full, $Content, [Text.UTF8Encoding]::new($false))
}

function Invoke-Scope {
    param([hashtable]$Params)
    $global:LASTEXITCODE = 0
    $out = & $gateScript @Params 2>$null
    $ec = $LASTEXITCODE
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    $parsed = $null
    if ($Params.ContainsKey('Json') -and $Params['Json']) {
        $parsed = $text | ConvertFrom-Json
    }
    return [pscustomobject]@{ ExitCode = $ec; Text = $text; Data = $parsed }
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('walk-scope-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch -Force

try {
    $repo = Join-Path $scratch 'repo'
    $null = New-Item -ItemType Directory -Path $repo -Force
    & git -C $repo init -q | Out-Null
    & git -C $repo config user.email 'test@example.com' | Out-Null
    & git -C $repo config user.name 'Test' | Out-Null

    # Commit 1 (baseline valid walk)
    Write-RepoFile $repo 'phone/src/main/res/layout/activity_compass.xml' '<FrameLayout/>'
    Write-RepoFile $repo 'phone/src/main/res/layout/activity_settings.xml' '<LinearLayout/>'
    Write-RepoFile $repo 'phone/src/main/res/values/strings.xml' '<resources><string name="compass_title">Compass</string><string name="settings_title">Settings</string><string name="unrelated_key">Keep</string></resources>'
    Write-RepoFile $repo 'phone/src/main/res/values-ru/strings.xml' '<resources><string name="compass_title">Kompas</string><string name="settings_title">Nastroiki</string></resources>'
    Write-RepoFile $repo 'wear/src/main/res/values/themes.xml' '<resources/>'
    Write-RepoFile $repo 'wear/src/main/java/HomeScreen.kt' 'fun HomeScreen() {}'
    Write-RepoFile $repo 'wear/src/main/java/OldNote.kt' 'fun OldNote() {}'
    & git -C $repo add -A | Out-Null
    & git -C $repo commit -q -m 'c1 baseline' | Out-Null
    $c1 = (& git -C $repo rev-parse HEAD).Trim()

    # Commit 2: edit phone settings layout, wear themes, values-ru compass_title, and unrelated key in values/strings.xml
    Write-RepoFile $repo 'phone/src/main/res/layout/activity_settings.xml' '<LinearLayout android:padding="8dp"/>'
    Write-RepoFile $repo 'phone/src/main/res/values/strings.xml' '<resources><string name="compass_title">Compass</string><string name="settings_title">Settings</string><string name="unrelated_key">Changed</string></resources>'
    Write-RepoFile $repo 'phone/src/main/res/values-ru/strings.xml' '<resources><string name="compass_title">Kompas 2</string><string name="settings_title">Nastroiki</string></resources>'
    Write-RepoFile $repo 'wear/src/main/res/values/themes.xml' '<resources><style name="W"/></resources>'
    & git -C $repo add -A | Out-Null
    & git -C $repo commit -q -m 'c2 edits' | Out-Null
    $c2 = (& git -C $repo rev-parse HEAD).Trim()

    $cfgPath = Join-Path $scratch 'walk-config.json'
    $cfgObj = @{
        schemaVersion = 1
        sharedPaths   = @('build.gradle.kts')
        sharedGroups  = @{
            'wear-theme' = @('wear/src/main/res/values/themes.xml')
        }
        sections      = @(
            @{
                id         = 'compass-en'
                kind       = 'surface'
                locale     = 'en'
                paths      = @('phone/src/main/res/layout/activity_compass.xml')
                stringKeys = @('compass_title')
            },
            @{
                id         = 'compass-ru'
                kind       = 'locale'
                locale     = 'ru'
                paths      = @('phone/src/main/res/layout/activity_compass.xml')
                stringKeys = @('compass_title')
            },
            @{
                id         = 'settings-ru'
                kind       = 'locale'
                locale     = 'ru'
                paths      = @('phone/src/main/res/layout/activity_settings.xml')
                stringKeys = @('settings_title')
            },
            @{
                id     = 'wear-home'
                kind   = 'module'
                groups = @('wear-theme')
                paths  = @('wear/src/main/java/HomeScreen.kt')
            },
            @{
                id            = 'new-screen'
                kind          = 'screen'
                paths         = @('phone/src/main/res/layout/activity_new.xml')
                lastValidWalk = @{ commit = ''; valid = $true }
            },
            @{
                id            = 'bad-wear-walk'
                kind          = 'module'
                paths         = @('wear/src/main/java/OldNote.kt')
                lastValidWalk = @{ commit = $c2; valid = $false; reason = 'prior walk ran on notround AVD' }
            }
        )
    }
    [IO.File]::WriteAllText($cfgPath, ($cfgObj | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))

    # Cases 1-6 on c1..c2
    $r1 = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c1; HeadRef = $c2; Config = $cfgPath; Json = $true }
    $byId = @{}
    foreach ($s in $r1.Data.sections) { $byId[$s.id] = $s }

    Assert-True ($r1.ExitCode -eq 0 -and $r1.Data.verdict -eq 'PASS') 'Case 1a: JSON PASS verdict at c2' "ec=$($r1.ExitCode)"
    Assert-True ($byId['compass-en'].action -eq 'carry' -and $byId['compass-en'].reason -match 'unchanged') 'Case 1b/4: unchanged layout + unrelated values/strings.xml edit stays carry' "action=$($byId['compass-en'].action) reason=$($byId['compass-en'].reason)"
    Assert-True ($byId['settings-ru'].action -eq 'run' -and ($byId['settings-ru'].matchedPaths -contains 'phone/src/main/res/layout/activity_settings.xml')) 'Case 1c: changed layout triggers run with path' "action=$($byId['settings-ru'].action)"
    Assert-True ($byId['wear-home'].action -eq 'run' -and $byId['wear-home'].reason -match 'shared input changed') 'Case 2: sharedGroups wear-theme stales wear-home while phone compass-en stays carry' "action=$($byId['wear-home'].action)"
    Assert-True ($byId['compass-ru'].action -eq 'run' -and ($byId['compass-ru'].matchedKeys -contains 'compass_title')) 'Case 3: values-ru compass_title edit stales only compass-ru' "keys=$($byId['compass-ru'].matchedKeys -join ',')"
    Assert-True ($byId['new-screen'].action -eq 'run' -and $byId['new-screen'].reason -match 'no valid prior walk') 'Case 5: new section without lastValidWalk runs' "reason=$($byId['new-screen'].reason)"
    Assert-True ($byId['bad-wear-walk'].action -eq 'run' -and $byId['bad-wear-walk'].reason -match 'prior walk invalid') 'Case 6a: lastValidWalk.valid=false forces run even with zero diff' "reason=$($byId['bad-wear-walk'].reason)"

    # Case 6b: -PriorInvalid CLI override on zero-diff range
    $rZero = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c2; HeadRef = $c2; Config = $cfgPath; PriorInvalid = @('compass-en'); Json = $true }
    $zCompass = @($rZero.Data.sections | Where-Object id -eq 'compass-en')[0]
    Assert-True ($zCompass.action -eq 'run' -and $zCompass.reason -match 'prior walk invalid') 'Case 6b: -PriorInvalid overrides zero diff' "action=$($zCompass.action)"

    # Case 7: file rename + malformed XML fallback + -RunOnly / -Markdown
    & git -C $repo mv 'wear/src/main/java/OldNote.kt' 'wear/src/main/java/RenamedNote.kt' | Out-Null
    Write-RepoFile $repo 'phone/src/main/res/values/strings.xml' '<resources><broken'
    & git -C $repo add -A | Out-Null
    & git -C $repo commit -q -m 'c3 rename and broken xml' | Out-Null
    $c3 = (& git -C $repo rev-parse HEAD).Trim()

    $r3 = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c2; HeadRef = $c3; Config = $cfgPath; Json = $true }
    $byId3 = @{}
    foreach ($s in $r3.Data.sections) { $byId3[$s.id] = $s }
    Assert-True ($byId3['compass-en'].action -eq 'run' -and $byId3['compass-en'].reason -match 'unparsed string-file edit') 'Case 4b: malformed strings.xml conservatively forces run' "reason=$($byId3['compass-en'].reason)"

    $rRename = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c2; HeadRef = $c3; Section = @('old-note=wear/src/main/java/OldNote.kt', 'wear-home=wear/src/main/java/HomeScreen.kt'); Json = $true }
    $oldNoteSec = @($rRename.Data.sections | Where-Object id -eq 'old-note')[0]
    $wearHomeSec = @($rRename.Data.sections | Where-Object id -eq 'wear-home')[0]
    Assert-True ($oldNoteSec.action -eq 'run' -and $wearHomeSec.action -eq 'carry') 'Case 7a: git mv rename triggers run on old path and keeps untouched carry' "old=$($oldNoteSec.action) home=$($wearHomeSec.action)"

    $rRunOnly = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c2; HeadRef = $c3; Section = @('old-note=wear/src/main/java/OldNote.kt', 'wear-home=wear/src/main/java/HomeScreen.kt'); RunOnly = $true }
    Assert-True ($rRunOnly.ExitCode -eq 0 -and $rRunOnly.Text.Trim() -eq 'old-note') 'Case 7b: -RunOnly prints only run section id' "text=$($rRunOnly.Text)"

    $rMd = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c2; HeadRef = $c3; Section = @('old-note=wear/src/main/java/OldNote.kt', 'wear-home=wear/src/main/java/HomeScreen.kt'); Markdown = $true }
    Assert-True ($rMd.ExitCode -eq 0 -and $rMd.Text -match '\| old-note \|' -and $rMd.Text -match 'walk-scope: PASS') 'Case 7c: -Markdown prints summary table and verdict'

    # Case 8: -IncludeWorkingTree, bad BaseRef exit 2, -Help exit 0, and 1 subprocess check
    Write-RepoFile $repo 'wear/src/main/java/HomeScreen.kt' 'fun HomeScreen() { val x = 1 }'
    $rWt = Invoke-Scope @{ RepoRoot = $repo; BaseRef = $c3; HeadRef = $c3; IncludeWorkingTree = $true; Section = @('wear-home=wear/src/main/java/HomeScreen.kt'); Json = $true }
    Assert-True ($rWt.ExitCode -eq 0 -and $rWt.Data.runIds -contains 'wear-home') 'Case 8a: -IncludeWorkingTree catches uncommitted change'

    $rBad = Invoke-Scope @{ RepoRoot = $repo; BaseRef = 'nonexistent-ref-xyz'; Section = @('a=b/**'); Json = $true }
    Assert-True ($rBad.ExitCode -eq 2 -and $rBad.Data.verdict -eq 'COULD NOT VERIFY') 'Case 8b: unresolvable BaseRef exits 2' "ec=$($rBad.ExitCode)"

    $subOut = & pwsh -NoProfile -File $gateScript -Help 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0 -and $subOut -match 'Syntax:') 'Case 8c: subprocess -Help exits 0' "ec=$LASTEXITCODE"
}
finally {
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:Failed -gt 0) { exit 1 }
exit 0
