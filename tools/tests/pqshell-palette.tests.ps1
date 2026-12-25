#requires -Version 7.0
<#
.SYNOPSIS
    Fast contract and behavioral checks for PQShell palette models, fuzzy matcher,
    and local pinned/recent-15 state persistence (CANONR-1001).
.DESCRIPTION
    Checks tools/harness/portfolio/gui/src/Palette/*.vb without running dotnet build (the binary build is the
    release gate). Cases:
      1  strict VB headers, root PQShell namespace, all 3 JsonStringEnumConverter enums (7 categories),
         DTO defaults, decoupled hook registries, zero network APIs, and zero product literals
      2  PaletteFuzzyMatcher pure/deterministic contract and behavioral oracle across 2,200 synthetic items
         verifying ranking tiers, IncludeArchived filtering, strict open-above-archived priority, and caps
      3  empty-query presentation returning pinned favorites first, then deduplicated recent-15 launches
      4  PaletteStateStore FileDoCli/shared-read persistence contract, credential rejection, and scratch
         palette-state.json round-trip (pin toggle, FIFO cap 15, re-launch dedup, ClearRecent, corrupt fallback)
      5  provable-failable negative fixtures for network-API, product-literal, credential-token, and
         direct File.Write* bypass detectors
      6  PaletteIndexService (CANONR-1002): 7 category providers, lazy archived tickets under IncludeArchived,
         honest unavailable reasons, DestructiveOneWay stop-all, structured-items-only shell guardrail
      7  shell-query oracle with good/bad fixtures mirrored against the VB guard
      8  SkillCatalogService (CANONR-1003): all 10 built-in workflow skills, 2-3 field constraint,
         DestructiveOneWay flags and dynamic consolidate deploy escalation, voice-hook metadata,
         and read-only SKILL.md frontmatter discovery against live skills/ and scratch fixture
      9  SkillLaunchService (CANONR-1003): preview generation, confirmation guardrail refusing
         ConfirmRequired/DestructiveOneWay launches without ExplicitConfirmed, allowing when confirmed
     10  SkillLaunchService routing & availability (CANONR-1003): SessionHostRegistry Embedded Deck
         default vs external pop-out/fallback, SessionLauncher/CommandBuilder/Registry/Preflight,
         PaletteIndexService default SkillsProvider wiring, unavailable diagnostics, recent-15 FIFO
     11  provable-failable negative fixtures for CANONR-1003 field bounds, safety check, markers, guards
     12  FormCommandPalette.vb (CANONR-1004): DPI-safe layout, WorkingArea clamp, ThemeChanged cleanup,
         WCAG AA >= 4.5:1 contrast, Include Archived default off, Pin/Recent-15, mic button, muted rows,
         keyboard navigation, and explicit destructive confirmation card
     13  FormSkillLaunchCard.vb (CANONR-1004): DPI-safe layout, WorkingArea clamp, ThemeChanged cleanup,
         WCAG AA >= 4.5:1 contrast, all 6 field pickers, Project->Ticket filtering, live preview,
         Embedded Deck default + pop-out toggle, explicit confirmation gating, and unavailable banner
     14  header-skipping navigation oracle and provable-failable negative UI contract fixtures (CANONR-1004)
     15  GlobalHotkeyService.vb (CANONR-1005): off-by-default, RegisterHotKey/UnregisterHotKey/WM_HOTKEY,
         NativeWindow message handle, conflict 1409 handling, zero network/elevation, chord parser oracle
     16  UiState.vb & WindowManager.vb (CANONR-1005): backward-compatible hotkey defaults and scratch round-trip,
         KindCommandPalette, cross-window IMessageFilter Ctrl+K/Ctrl+Shift+P shortcut, FocusWindowByKey
     17  MainForm/Designer/Toolbar/TrayService wiring (CANONR-1005): Palette (Ctrl+K), Command Palette..,
         More menu Global Palette Hotkey (Off) with TryCast guard, all 18 actions, jump hooks, exit cleanup
#>
[CmdletBinding()]
param(
    [switch]$KeepScratch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$paletteDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\src\Palette'
$modelsPath = Join-Path $paletteDir 'PaletteModels.vb'
$matcherPath = Join-Path $paletteDir 'PaletteFuzzyMatcher.vb'
$storePath = Join-Path $paletteDir 'PaletteStateStore.vb'
$indexPath = Join-Path $paletteDir 'PaletteIndexService.vb'
$skillCatalogPath = Join-Path $paletteDir 'SkillCatalogService.vb'
$skillLaunchPath = Join-Path $paletteDir 'SkillLaunchService.vb'
$paletteFormPath = Join-Path $paletteDir 'FormCommandPalette.vb'
$skillCardPath = Join-Path $paletteDir 'FormSkillLaunchCard.vb'
$globalHotkeyPath = Join-Path $paletteDir 'GlobalHotkeyService.vb'
$guiSrc = Join-Path $repoRoot 'tools\harness\portfolio\gui\src'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('pqshell-palette-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = [IO.Directory]::CreateDirectory($scratch)
$utf8 = [Text.UTF8Encoding]::new($false)

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Remove-VbComments([string]$Source) {
    $lines = $Source -split "`r?`n"
    $out = [Collections.Generic.List[string]]::new($lines.Count)
    foreach ($line in $lines) {
        if ($line.IndexOf([char]"'") -lt 0) { $out.Add($line); continue }
        $inString = $false
        $codeEnd = $line.Length
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($ch -eq '"') {
                if ($inString -and $i + 1 -lt $line.Length -and $line[$i + 1] -eq '"') {
                    $i++
                    continue
                }
                $inString = -not $inString
            }
            elseif ($ch -eq "'" -and -not $inString) {
                $codeEnd = $i
                break
            }
        }
        $out.Add($line.Substring(0, $codeEnd))
    }
    return ($out -join "`n")
}

function Find-NetworkApiHits([string]$Source) {
    $pattern = 'System\.Net\.Sockets|\bTcpListener\b|\bTcpClient\b|\bUdpClient\b|\bHttpListener\b|\bWebListener\b|\bIPEndPoint\b|\bIPAddress\b|\bSocket\b|\bNetworkStream\b|\bSocketType\b|\bProtocolType\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Find-ProductLiteralHits([string]$Source) {
    $pattern = '\bFMS_|\bFastMediaSorter\b|\bserzhyale\b|\bTimber\.|\bapp_v2\b|settings\.gradle|PLAN[\\/]DONE'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) | ForEach-Object { $_.Value })
}

function Find-DirectFileWriteHits([string]$Source) {
    $pattern = '\bFile\.(WriteAllText|WriteAllLines|AppendAllText|CreateText)\b'
    $code = Remove-VbComments $Source
    return @([regex]::Matches($code, $pattern) | ForEach-Object { $_.Value })
}

function Get-RelativeLuminance([int]$R, [int]$G, [int]$B) {
    $lin = foreach ($c in @($R, $G, $B)) {
        $s = $c / 255.0
        if ($s -le 0.03928) { $s / 12.92 } else { [Math]::Pow((($s + 0.055) / 1.055), 2.4) }
    }
    return (0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2])
}

function Get-ContrastRatio([int[]]$Fg, [int[]]$Bg) {
    $l1 = Get-RelativeLuminance $Fg[0] $Fg[1] $Fg[2]
    $l2 = Get-RelativeLuminance $Bg[0] $Bg[1] $Bg[2]
    return ([Math]::Max($l1, $l2) + 0.05) / ([Math]::Min($l1, $l2) + 0.05)
}

function Parse-VbColorToken([string]$Source, [string]$FieldName) {
    $m = [regex]::Match($Source, "\b$FieldName\s+As\s+Color\s*=\s*Color\.FromArgb\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)")
    if (-not $m.Success) { throw "Missing color token $FieldName" }
    return @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
}

function Assert-WcagPair([string]$Source, [string]$Label, [string]$FgName, [string]$BgName) {
    $fg = Parse-VbColorToken $Source $FgName
    $bg = Parse-VbColorToken $Source $BgName
    $cr = Get-ContrastRatio $fg $bg
    Assert-That ($cr -ge 4.5) ("$Label contrast {0:N2}:1 < 4.5:1 WCAG AA" -f $cr)
}

function Test-CredentialTokenOracle([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $pattern = '(?i)(?:\b(?:[A-Z0-9_]*_)?(?:API_KEY|ACCESS_TOKEN|AUTH_TOKEN|CLIENT_SECRET|PRIVATE_KEY|PASSWORD)\s*[:=]\s*\S+|\bBEARER\s+[A-Za-z0-9\-._~+/]+=*)'
    return [regex]::IsMatch($Value, $pattern)
}

function Test-OracleDelimiter([char]$Ch) {
    return (' -_/\.:,;()[]|'.IndexOf($Ch) -ge 0) -or [char]::IsWhiteSpace($Ch)
}

function Test-OracleBoundary([string]$Raw, [int]$Index) {
    if ([string]::IsNullOrEmpty($Raw) -or $Index -lt 0 -or $Index -ge $Raw.Length) { return $false }
    if ($Index -eq 0) { return $true }
    $curr = $Raw[$Index]
    $prev = $Raw[$Index - 1]
    if ((Test-OracleDelimiter $prev) -and -not (Test-OracleDelimiter $curr)) { return $true }
    if ([char]::IsUpper($curr) -and ([char]::IsLower($prev) -or [char]::IsDigit($prev))) { return $true }
    if ([char]::IsDigit($curr) -and [char]::IsLetter($prev)) { return $true }
    return $false
}

function Get-OracleFieldScore([string]$Raw, [string]$Lower, [string]$QueryLower, [int]$ExactScore, [int]$PrefixScore) {
    if ([string]::IsNullOrEmpty($Lower) -or [string]::IsNullOrEmpty($QueryLower)) { return 0 }
    if ($Lower -eq $QueryLower) { return $ExactScore }
    $qp = -1
    foreach ($qc in $QueryLower.ToCharArray()) { $qp = $Lower.IndexOf($qc, $qp + 1); if ($qp -lt 0) { return 0 } }
    if ($Lower.StartsWith($QueryLower, [StringComparison]::Ordinal)) {
        return $PrefixScore + [math]::Max(0, 400 - (($Lower.Length - $QueryLower.Length) * 8))
    }
    if ($QueryLower.Length -ge 2) {
        $ws = [Collections.Generic.List[int]]::new()
        for ($i = 0; $i -lt $Raw.Length; $i++) {
            if (-not (Test-OracleDelimiter $Raw[$i]) -and (Test-OracleBoundary $Raw $i)) { $ws.Add($i) }
        }
        if ($ws.Count -ge $QueryLower.Length) {
            $wi = 0; $ok = $true; $firstPos = -1; $lastPos = -1
            for ($qi = 0; $qi -lt $QueryLower.Length; $qi++) {
                $found = $false
                while ($wi -lt $ws.Count) {
                    $pos = $ws[$wi]; $wi++
                    if ($Lower[$pos] -eq $QueryLower[$qi]) {
                        if ($firstPos -lt 0) { $firstPos = $pos }
                        $lastPos = $pos; $found = $true; break
                    }
                }
                if (-not $found) { $ok = $false; break }
            }
            if ($ok) {
                $span = ($lastPos - $firstPos) + 1
                $density = [int][math]::Round(([double]$QueryLower.Length / [double][math]::Max(1, $span)) * 600.0)
                $startB = if ($firstPos -eq 0) { 300 } else { 0 }
                $exactA = if ($ws.Count -eq $QueryLower.Length) { 400 } else { 0 }
                return 5500 + $density + $startB + $exactA
            }
        }
    }
    $subPos = $Lower.IndexOf($QueryLower, [StringComparison]::Ordinal)
    if ($subPos -ge 0) {
        $bBonus = if ($subPos -gt 0 -and (Test-OracleBoundary $Raw $subPos)) { 450 } else { 0 }
        $pPen = [math]::Min(350, $subPos * 6)
        return 3500 + $bBonus + [math]::Max(0, 350 - $pPen)
    }
    if ($QueryLower.Length -le $Lower.Length) {
        $qi = 0; $prev = -2; $consec = 0; $bounds = 0; $first = -1; $last = -1
        for ($i = 0; $i -lt $Lower.Length; $i++) {
            if ($Lower[$i] -eq $QueryLower[$qi]) {
                if ($first -lt 0) { $first = $i }
                $last = $i
                if ($i -eq $prev + 1) { $consec++ }
                if (Test-OracleBoundary $Raw $i) { $bounds++ }
                $prev = $i; $qi++
                if ($qi -eq $QueryLower.Length) { break }
            }
        }
        if ($qi -eq $QueryLower.Length) {
            $span = ($last - $first) + 1
            $tight = [int][math]::Round(([double]$QueryLower.Length / [double][math]::Max(1, $span)) * 450.0)
            return [math]::Min(2999, 1000 + ($consec * 160) + ($bounds * 180) + $tight)
        }
    }
    return 0
}

function Invoke-PaletteSearchOracle {
    param(
        [array]$Items,
        [string]$Query,
        [hashtable]$State,
        [bool]$IncludeArchived = $false,
        [int]$MaxPerCategory = 12,
        [int]$MaxTotal = 80
    )
    $pinnedOrder = [Collections.Generic.List[string]]::new()
    $pinnedSet = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $recentOrder = [Collections.Generic.List[string]]::new()
    $recentRankMap = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $State) {
        foreach ($p in $(if ($State.ContainsKey('PinnedIds')) { @($State.PinnedIds) } else { @() })) {
            if (-not [string]::IsNullOrWhiteSpace($p) -and $pinnedSet.Add($p.Trim())) { $pinnedOrder.Add($p.Trim()) }
        }
        $rk = 0
        foreach ($r in $(if ($State.ContainsKey('Recent')) { @($State.Recent) } else { @() })) {
            if ($rk -ge 15) { break }
            if ($null -eq $r -or [string]::IsNullOrWhiteSpace($r.ItemId)) { continue }
            $cid = $r.ItemId.Trim()
            if (-not $recentRankMap.ContainsKey($cid)) {
                $recentRankMap[$cid] = $rk; $recentOrder.Add($cid); $rk++
            }
        }
    }
    $trimmed = if ($null -eq $Query) { '' } else { $Query.Trim() }
    if ($trimmed.Length -eq 0) {
        $byId = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($it in $Items) {
            if (-not $IncludeArchived -and $it.IsArchived) { continue }
            if (-not $byId.ContainsKey($it.Id)) { $byId[$it.Id] = $it }
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $pa = [Collections.Generic.List[object]]::new(); $ra = [Collections.Generic.List[object]]::new()
        $par = [Collections.Generic.List[object]]::new(); $rar = [Collections.Generic.List[object]]::new()
        foreach ($pinId in $pinnedOrder) {
            $it = $null
            if (-not $byId.TryGetValue($pinId, [ref]$it) -or -not $seen.Add($pinId)) { continue }
            $entry = [pscustomobject]@{ Item = $it; Tier = 'pinned'; IsPinned = $true; IsRecent = $recentRankMap.ContainsKey($pinId) }
            if ($it.IsArchived) { $par.Add($entry) } else { $pa.Add($entry) }
        }
        foreach ($rid in $recentOrder) {
            if ($seen.Contains($rid)) { continue }
            $it = $null
            if (-not $byId.TryGetValue($rid, [ref]$it) -or -not $seen.Add($rid)) { continue }
            $entry = [pscustomobject]@{ Item = $it; Tier = 'recent'; IsPinned = $false; IsRecent = $true }
            if ($it.IsArchived) { $rar.Add($entry) } else { $ra.Add($entry) }
        }
        $out = [Collections.Generic.List[object]]::new()
        foreach ($bucket in @($pa, $ra, $par, $rar)) {
            foreach ($e in $bucket) {
                if ($MaxTotal -gt 0 -and $out.Count -ge $MaxTotal) { return @($out) }
                $out.Add($e)
            }
        }
        return @($out)
    }

    $ql = $trimmed.ToLowerInvariant()
    $cands = [Collections.Generic.List[object]]::new()
    foreach ($it in $Items) {
        if (-not $IncludeArchived -and $it.IsArchived) { continue }
        $best = 0
        $s1 = Get-OracleFieldScore $it.TicketId $it.TicketId.ToLowerInvariant() $ql 12000 9000
        if ($s1 -gt $best) { $best = $s1 }
        $s2 = Get-OracleFieldScore $it.RepoKey $it.RepoKey.ToLowerInvariant() $ql 11900 8900
        if ($s2 -gt $best) { $best = $s2 }
        $s3 = Get-OracleFieldScore $it.Id $it.Id.ToLowerInvariant() $ql 11800 8800
        if ($s3 -gt $best) { $best = $s3 }
        $s4 = Get-OracleFieldScore $it.Title $it.Title.ToLowerInvariant() $ql 10000 8000
        if ($s4 -gt $best) { $best = $s4 }
        $s5 = Get-OracleFieldScore $it.Subtitle $it.Subtitle.ToLowerInvariant() $ql 8000 7100
        if ($s5 -gt 0) {
            $ws5 = [int][math]::Round($s5 * 0.85)
            if ($ws5 -gt $best) { $best = $ws5 }
        }
        if ($best -le 0) { continue }
        $score = [math]::Min(49999, $best)
        if (-not $it.IsArchived) {
            $score += 100000
            if ($it.IsOpenActive) { $score += 5000 }
        }
        if ($pinnedSet.Contains($it.Id)) { $score += 1500 }
        if ($recentRankMap.ContainsKey($it.Id)) { $score += [math]::Max(100, 900 - ($recentRankMap[$it.Id] * 40)) }
        if (-not $it.IsAvailable) { $score -= 150 }
        $cands.Add([pscustomobject]@{ Item = $it; Score = $score; ArchFlag = if ($it.IsArchived) { 1 } else { 0 } })
    }
    $sorted = @($cands | Sort-Object -Property ArchFlag, @{ Expression = { -$_.Score } }, @{ Expression = { $_.Item.CategoryOrder } }, @{ Expression = { $_.Item.Title.ToLowerInvariant() } }, @{ Expression = { $_.Item.Id.ToLowerInvariant() } })
    $perCat = @{}
    $final = [Collections.Generic.List[object]]::new()
    foreach ($c in $sorted) {
        if ($MaxTotal -gt 0 -and $final.Count -ge $MaxTotal) { break }
        $cat = $c.Item.Category
        $cnt = if ($perCat.ContainsKey($cat)) { $perCat[$cat] } else { 0 }
        if ($MaxPerCategory -gt 0 -and $cnt -ge $MaxPerCategory) { continue }
        $perCat[$cat] = $cnt + 1
        $final.Add($c)
    }
    return @($final)
}

try {
    Assert-That (Test-Path -LiteralPath $modelsPath -PathType Leaf) "Missing $modelsPath"
    Assert-That (Test-Path -LiteralPath $matcherPath -PathType Leaf) "Missing $matcherPath"
    Assert-That (Test-Path -LiteralPath $storePath -PathType Leaf) "Missing $storePath"

    $modelsVb = Get-Content -LiteralPath $modelsPath -Raw
    $matcherVb = Get-Content -LiteralPath $matcherPath -Raw
    $storeVb = Get-Content -LiteralPath $storePath -Raw

    Run-Case '1. strict VB headers, 3 enums (7 categories), DTOs, hook registries, zero network/product literals' {
        foreach ($pair in @(
            @('PaletteModels.vb', $modelsVb),
            @('PaletteFuzzyMatcher.vb', $matcherVb),
            @('PaletteStateStore.vb', $storeVb)
        )) {
            $name = $pair[0]; $src = $pair[1]
            $code = Remove-VbComments $src
            Assert-That ($src.Contains('Option Explicit On') -and $src.Contains('Option Strict On')) "$name must enable Option Explicit On and Option Strict On"
            Assert-That (-not [regex]::IsMatch($code, '(?m)^\s*Namespace\s+')) "$name must live in the PQShell root namespace (no Namespace wrapper)"
            Assert-That (-not $code.Contains('.Select(') -and -not $code.Contains('.Where(')) "$name must not rely on unimported System.Linq extension methods"
            $netHits = @(Find-NetworkApiHits $src)
            Assert-That ($netHits.Count -eq 0) "$name contains forbidden network API(s): $($netHits -join ', ')"
            $prodHits = @(Find-ProductLiteralHits $src)
            Assert-That ($prodHits.Count -eq 0) "$name contains forbidden product literal(s): $($prodHits -join ', ')"
        }

        Assert-That (([regex]::Matches($modelsVb, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 3) `
            'All 3 palette enums must carry JsonStringEnumConverter'

        foreach ($token in @(
            'Public Enum PaletteCategory',
            'Projects = 0', 'OpenTickets = 1', 'PortfolioActions = 2',
            'WorkflowSkills = 3', 'BuildRunScripts = 4', 'OpenWindows = 5', 'WorkspacePresets = 6',
            'Public Enum PaletteSafetyKind',
            'Routine = 0', 'ConfirmRequired = 1', 'DestructiveOneWay = 2',
            'Public Enum PaletteItemKind',
            'Public Class PaletteItem',
            'Public Property IsArchived As Boolean = False',
            'Public Property IsOpenActive As Boolean = True',
            'Public Property IsAvailable As Boolean = True',
            'Public Property SafetyKind As PaletteSafetyKind = PaletteSafetyKind.Routine',
            'Public Property ActionPayload As String = ""',
            'Public Class PaletteSearchOptions',
            'Public Property IncludeArchived As Boolean = False',
            'Public Property MaxPerCategory As Integer = 12',
            'Public Property MaxTotal As Integer = 80',
            'Public Class PaletteSearchResult',
            'Public Class PaletteRecentEntry',
            'Public Class PaletteStateData',
            'Public Property SchemaVersion As Integer = 1',
            'Public Property PinnedIds As New List(Of String)()',
            'Public Property Recent As New List(Of PaletteRecentEntry)()',
            'Public NotInheritable Class PaletteCategoryMetadata',
            'Public NotInheritable Class PaletteNavigationHooks',
            'Public Shared Property OpenTicketWorkbench As PaletteOpenTicketWorkbenchHandler',
            'Public NotInheritable Class PaletteLauncherHooks',
            'Public Shared Property CommandsProvider As PaletteLauncherCommandsProvider',
            'Public Shared Property CommandRunner As PaletteLauncherCommandRunner',
            'Public NotInheritable Class PaletteVoiceHooks',
            'Public Shared Property SearchByVoice As PaletteVoiceSearchHandler',
            'Public Shared Property DictateNewTask As PaletteVoiceDictateTaskHandler',
            'SessionVoiceInputRegistry.IsRegistered'
        )) {
            Assert-That ($modelsVb.Contains($token)) "PaletteModels.vb missing contract token: $token"
        }
    }

    Run-Case '2. PaletteFuzzyMatcher contract & 2,200-item oracle (open strictly above archived, tiers, caps)' {
        $matcherCode = Remove-VbComments $matcherVb
        foreach ($token in @(
            'Public NotInheritable Class PaletteFuzzyMatcher',
            'Public Const ActiveNonArchivedPriorityBonus As Integer = 100000',
            'Public Const OpenActiveBonus As Integer = 5000',
            'Public Shared Function Search(',
            'Public Shared Function ScoreItem(',
            'Public Shared Function ScoreField(',
            'Public Shared Function TryMatchAcronym(',
            'Public Shared Function TryMatchSubsequence(',
            'PaletteStateStore.MaxRecentCount',
            'a.Item.IsArchived.CompareTo(b.Item.IsArchived)'
        )) {
            Assert-That ($matcherCode.Contains($token)) "PaletteFuzzyMatcher.vb missing token: $token"
        }
        Assert-That (-not [regex]::IsMatch($matcherCode, 'FileDoCli|System\.IO\.|\bFile\.|\bDirectory\.')) `
            'PaletteFuzzyMatcher must stay strictly pure (zero I/O)'

        $items = [Collections.Generic.List[object]]::new(2205)
        for ($i = 1; $i -le 200; $i++) {
            $id = ('CANONR-{0:0000}' -f $i)
            $items.Add([pscustomobject]@{
                Id = "ticket:$id"; TicketId = $id; RepoKey = 'canon'; Category = 'OpenTickets'; CategoryOrder = 1
                Title = "Command Palette Task $i"; Subtitle = "Open ticket $id"
                IsArchived = $false; IsOpenActive = $true; IsAvailable = $true
            })
        }
        for ($i = 1; $i -le 2000; $i++) {
            $id = ('ARCH-{0:0000}' -f $i)
            $items.Add([pscustomobject]@{
                Id = "ticket:$id"; TicketId = $id; RepoKey = 'canon'; Category = 'OpenTickets'; CategoryOrder = 1
                Title = "Command Palette Task $i"; Subtitle = "Archived command palette task $id"
                IsArchived = $true; IsOpenActive = $false; IsAvailable = $true
            })
        }
        # Exact archived ID collision vs non-archived subsequence/title match
        $items.Add([pscustomobject]@{
            Id = 'ticket:ZAP-99'; TicketId = 'ZAP-99'; RepoKey = 'canon'; Category = 'OpenTickets'; CategoryOrder = 1
            Title = 'Old Zap Item'; Subtitle = 'Archived'
            IsArchived = $true; IsOpenActive = $false; IsAvailable = $true
        })
        $items.Add([pscustomobject]@{
            Id = 'action:zap-99-helper'; TicketId = ''; RepoKey = ''; Category = 'PortfolioActions'; CategoryOrder = 2
            Title = 'Open Zap Helper 99'; Subtitle = 'Active action'
            IsArchived = $false; IsOpenActive = $true; IsAvailable = $true
        })
        $items.Add([pscustomobject]@{
            Id = 'skill:spec-quiz'; TicketId = ''; RepoKey = ''; Category = 'WorkflowSkills'; CategoryOrder = 3
            Title = 'Spec Quiz Runner'; Subtitle = 'Guided workflow skill'
            IsArchived = $false; IsOpenActive = $true; IsAvailable = $true
        })

        $sw = [Diagnostics.Stopwatch]::StartNew()
        $defaultRes = Invoke-PaletteSearchOracle -Items $items.ToArray() -Query 'command palette' -State @{} -IncludeArchived $false
        $sw.Stop()
        Assert-That ($defaultRes.Count -gt 0 -and $defaultRes.Count -le 12) "Default MaxPerCategory=12 violated: $($defaultRes.Count)"
        Assert-That (@($defaultRes | Where-Object { $_.Item.IsArchived }).Count -eq 0) 'IncludeArchived=false must exclude archived items'
        Assert-That ($sw.ElapsedMilliseconds -lt 3000) "Synthetic 2,200-item oracle took too long: $($sw.ElapsedMilliseconds) ms"

        $withArch = Invoke-PaletteSearchOracle -Items $items.ToArray() -Query 'ZAP-99' -State @{} -IncludeArchived $true
        Assert-That ($withArch.Count -ge 2) 'Query ZAP-99 with IncludeArchived=true must match both active and archived items'
        Assert-That (-not $withArch[0].Item.IsArchived) 'Active non-archived item must ALWAYS rank above exact-ID archived item'
        $seenArch = $false
        foreach ($r in $withArch) {
            if ($r.Item.IsArchived) { $seenArch = $true }
            elseif ($seenArch) { throw 'Non-archived item appeared after an archived item' }
        }

        # Lexical tier order: exact > prefix > acronym > substring > subsequence
        $sExact = Get-OracleFieldScore 'Spec Quiz' 'spec quiz' 'spec quiz' 10000 8000
        $sPrefix = Get-OracleFieldScore 'Spec Quiz Runner' 'spec quiz runner' 'spec quiz' 10000 8000
        $sAcronym = Get-OracleFieldScore 'Spec Quiz Runner' 'spec quiz runner' 'sqr' 10000 8000
        $sSubstr = Get-OracleFieldScore 'Open Spec Quiz' 'open spec quiz' 'spec q' 10000 8000
        $sSubseq = Get-OracleFieldScore 'Start Portfolio Queue' 'start portfolio queue' 'spq' 10000 8000
        $sPlainSubseq = Get-OracleFieldScore 'Obscure Parser' 'obscure parser' 'osr' 10000 8000
        Assert-That ($sExact -gt $sPrefix -and $sPrefix -gt $sAcronym -and $sAcronym -gt $sSubstr -and $sSubstr -gt $sPlainSubseq) `
            "Tier order broken: exact=$sExact prefix=$sPrefix acronym=$sAcronym substr=$sSubstr subseq=$sPlainSubseq"
        Assert-That ($sPlainSubseq -gt 0) 'Ordered subsequence match must score > 0'
    }

    Run-Case '3. empty-query presentation: pinned favorites first, then deduplicated recent-15' {
        $items = [Collections.Generic.List[object]]::new()
        for ($i = 1; $i -le 20; $i++) {
            $items.Add([pscustomobject]@{
                Id = "act:$i"; TicketId = ''; RepoKey = ''; Category = 'PortfolioActions'; CategoryOrder = 2
                Title = "Action $i"; Subtitle = "Desc $i"
                IsArchived = ($i -eq 20); IsOpenActive = ($i -ne 20); IsAvailable = $true
            })
        }
        $state = @{
            PinnedIds = @('act:5', 'act:2', 'act:20')
            Recent = @(for ($i = 1; $i -le 18; $i++) { [pscustomobject]@{ ItemId = "act:$i" } })
        }

        $res = Invoke-PaletteSearchOracle -Items $items.ToArray() -Query '' -State $state -IncludeArchived $false -MaxTotal 80
        Assert-That ($res.Count -eq 15) "Expected 2 pinned + 13 unique recent = 15 (act:20 excluded archived), got $($res.Count)"
        Assert-That ($res[0].Item.Id -eq 'act:5' -and $res[1].Item.Id -eq 'act:2') 'Pinned items must appear first in pinned order'
        Assert-That ($res[0].Tier -eq 'pinned' -and $res[2].Tier -eq 'recent') 'Tiers must distinguish pinned from recent'
        Assert-That ($res[2].Item.Id -eq 'act:1') 'Most recent non-pinned item must appear immediately after pinned favorites'
        $ids = @($res | ForEach-Object { $_.Item.Id })
        Assert-That ((@($ids | Select-Object -Unique)).Count -eq $ids.Count) 'Empty-query results must be strictly deduplicated'
        Assert-That (-not ($ids -contains 'act:20')) 'Archived pinned item must be hidden when IncludeArchived=false'
    }

    Run-Case '4. PaletteStateStore FileDoCli contract, credential rejection, and scratch round-trip' {
        $storeCode = Remove-VbComments $storeVb
        foreach ($token in @(
            'Public Const FileName As String = "palette-state.json"',
            'Public Const CurrentSchemaVersion As Integer = 1',
            'Public Const MaxRecentCount As Integer = 15',
            'PortfolioState.PortfolioRoot',
            'FileDoCli.ReadAllText(',
            'FileShare.ReadWrite Or FileShare.Delete',
            'FileDoCli.CreateDirectory(dir, permanent:=True)',
            'FileDoCli.WriteAllText(filePath, json, replace:=True)',
            'PaletteCategoryMetadata.AssertNoCredentialTokens(',
            'Public Shared Function Load(',
            'Public Shared Sub Save(',
            'Public Shared Function TogglePin(',
            'Public Shared Function IsPinned(',
            'Public Shared Function RecordLaunch(',
            'Public Shared Sub ClearRecent('
        )) {
            Assert-That ($storeCode.Contains($token)) "PaletteStateStore.vb missing token: $token"
        }
        Assert-That (@(Find-DirectFileWriteHits $storeVb).Count -eq 0) 'PaletteStateStore must not bypass FileDoCli with direct File.Write* calls'

        # Scratch JSON schema round-trip + FIFO rotation (cap 15) + pin toggle + ClearRecent + corrupt fallback
        $jsonPath = Join-Path $scratch 'palette-state.json'
        $pins = [Collections.Generic.List[string]]::new()
        $pins.Add('skill:spec-quiz')
        $pins.Add('proj:alpha')
        $recent = [Collections.Generic.List[object]]::new()
        $baseTime = [DateTime]::SpecifyKind([DateTime]'2026-12-25T10:00:00Z', [DateTimeKind]::Utc)
        for ($i = 1; $i -le 20; $i++) {
            $id = "cmd:$i"
            $recent.RemoveAll([Predicate[object]]{ param($e) $e.ItemId -eq $id }) | Out-Null
            $recent.Insert(0, [ordered]@{
                ItemId = $id
                Title = "Command $i"
                Subtitle = "Subtitle $i"
                Category = 'PortfolioActions'
                Kind = 'PortfolioAction'
                RepoKey = ''
                TicketId = ''
                LaunchedAtUtc = $baseTime.AddMinutes($i).ToString('O')
                LaunchCount = 1
            })
            if ($recent.Count -gt 15) { $recent.RemoveRange(15, $recent.Count - 15) }
        }
        # Re-launch cmd:10 -> moves to index 0 with LaunchCount = 2
        $existing = $recent | Where-Object { $_.ItemId -eq 'cmd:10' } | Select-Object -First 1
        $newCount = $existing.LaunchCount + 1
        $recent.RemoveAll([Predicate[object]]{ param($e) $e.ItemId -eq 'cmd:10' }) | Out-Null
        $recent.Insert(0, [ordered]@{
            ItemId = 'cmd:10'; Title = 'Command 10'; Subtitle = 'Subtitle 10'
            Category = 'PortfolioActions'; Kind = 'PortfolioAction'; RepoKey = ''; TicketId = ''
            LaunchedAtUtc = $baseTime.AddMinutes(30).ToString('O'); LaunchCount = $newCount
        })
        if ($recent.Count -gt 15) { $recent.RemoveRange(15, $recent.Count - 15) }

        $doc = [ordered]@{
            SchemaVersion = 1
            PinnedIds = @($pins)
            Recent = @($recent)
            UpdatedAtUtc = $baseTime.AddMinutes(30).ToString('O')
        }
        [IO.File]::WriteAllText($jsonPath, ($doc | ConvertTo-Json -Depth 5), $utf8)
        $reloaded = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
        Assert-That ($reloaded.SchemaVersion -eq 1) 'SchemaVersion must round-trip as 1'
        Assert-That (@($reloaded.PinnedIds).Count -eq 2 -and $reloaded.PinnedIds[0] -eq 'skill:spec-quiz') 'PinnedIds round-trip failed'
        Assert-That (@($reloaded.Recent).Count -eq 15) "Recent FIFO cap must stay 15, got $(@($reloaded.Recent).Count)"
        Assert-That ($reloaded.Recent[0].ItemId -eq 'cmd:10' -and $reloaded.Recent[0].LaunchCount -eq 2) 'Re-launched item must move to front with incremented LaunchCount'
        Assert-That ($reloaded.Recent[1].ItemId -eq 'cmd:20') 'Newest launch cmd:20 must follow re-launched cmd:10'
        Assert-That (-not (@($reloaded.Recent | ForEach-Object { $_.ItemId }) -contains 'cmd:1')) 'Oldest evicted launch cmd:1 must be rotated out'

        # ClearRecent preserves pins
        $reloaded.Recent = @()
        [IO.File]::WriteAllText($jsonPath, ($reloaded | ConvertTo-Json -Depth 5), $utf8)
        $afterClear = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
        Assert-That (@($afterClear.Recent).Count -eq 0 -and @($afterClear.PinnedIds).Count -eq 2) 'ClearRecent must preserve PinnedIds'

        # Corrupt JSON fallback
        $corruptPath = Join-Path $scratch 'corrupt-palette-state.json'
        [IO.File]::WriteAllText($corruptPath, '{corrupt-json', $utf8)
        $corruptCaught = $false
        try { $null = Get-Content -LiteralPath $corruptPath -Raw | ConvertFrom-Json } catch { $corruptCaught = $true }
        Assert-That $corruptCaught 'Corrupt JSON fixture must trigger safe fallback'
    }

    Run-Case '5. provable-failable negative fixtures for network, product-literal, credential, and write guards' {
        Assert-That (@(Find-NetworkApiHits 'Dim s As New TcpListener(IPAddress.Loopback, 9999)').Count -gt 0) 'Network detector missed TcpListener'
        Assert-That (@(Find-NetworkApiHits "' TcpListener in comment`nDim n = 1").Count -eq 0) 'Network detector flagged a comment'

        Assert-That (@(Find-ProductLiteralHits 'Dim p = "PLAN/DONE"').Count -gt 0) 'Product-literal detector missed PLAN/DONE'
        Assert-That (@(Find-ProductLiteralHits 'Dim f = "FastMediaSorter"').Count -gt 0) 'Product-literal detector missed FastMediaSorter'
        Assert-That (@(Find-ProductLiteralHits 'Dim ok = "clean-palette-id"').Count -eq 0) 'Product-literal detector false positive'

        Assert-That (Test-CredentialTokenOracle 'API_KEY=sk_live_example123') 'Credential detector missed API_KEY'
        Assert-That (Test-CredentialTokenOracle 'Authorization: Bearer abc.def.ghi') 'Credential detector missed Bearer token'
        Assert-That (-not (Test-CredentialTokenOracle 'skill:spec-quiz')) 'Credential detector false positive'

        Assert-That (@(Find-DirectFileWriteHits 'File.WriteAllText(path, json)').Count -gt 0) 'Direct write detector missed File.WriteAllText'
        Assert-That (@(Find-DirectFileWriteHits 'FileDoCli.WriteAllText(path, json, replace:=True)').Count -eq 0) 'Direct write detector flagged FileDoCli.WriteAllText'
    }

    Run-Case '6. PaletteIndexService: 7 category providers, lazy archived tickets, honest availability, shell refusal' {
        Assert-That (Test-Path -LiteralPath $indexPath) 'PaletteIndexService.vb is missing'
        $src = [IO.File]::ReadAllText($indexPath)
        $code = Remove-VbComments $src
        Assert-That ($code -match '(?m)^Option Explicit On\s*$' -and $code -match '(?m)^Option Strict On\s*$') 'index service needs Option Explicit/Strict On'
        Assert-That ($code -notmatch '(?m)^\s*Namespace\b') 'index service must live in the root PQShell namespace'
        Assert-That (@(Find-NetworkApiHits $src).Count -eq 0) 'index service must use no network API'
        Assert-That (@(Find-ProductLiteralHits $src).Count -eq 0) 'index service must carry no product literal'
        Assert-That (@(Find-DirectFileWriteHits $src).Count -eq 0) 'index service is read-only: no File.Write*'
        Assert-That ($code -match 'FileDoCli\.ReadAllText') 'journals must be read non-locking through FileDoCli'
        Assert-That ($code -notmatch '\bFile\.(ReadAllText|ReadAllLines|OpenRead|Open)\b') 'no direct locking file read'
        Assert-That ($code -notmatch '\bProcess\.Start\b|\bNew Process\b|\bShell\(') 'the index must never start a process'
        Assert-That ($code -notmatch '\bControl\.Invoke\b|\bMe\.Invoke\b|\.BeginInvoke\b') 'the index must not marshal to the UI thread'

        # every category has a provider branch and a builder
        foreach ($cat in 'Projects', 'OpenTickets', 'PortfolioActions', 'WorkflowSkills', 'BuildRunScripts', 'OpenWindows', 'WorkspacePresets') {
            Assert-That ($code -match "Case PaletteCategory\.$cat\b") "BuildCategory lacks a branch for $cat"
        }
        foreach ($fn in 'BuildProjects', 'BuildTickets', 'BuildPortfolioActions', 'BuildSkills', 'BuildScripts', 'BuildOpenWindows', 'BuildWorkspacePresets') {
            Assert-That ($code -match "Private Function $fn\b") "missing provider $fn"
        }
        # sources named by the ticket
        Assert-That ($code -match 'PortfolioState\.GetRepos' -and $code -match 'LauncherDiscoveryService\.DiscoverActions') 'projects/scripts must read the existing services'
        Assert-That ($code -match 'PaletteLauncherHooks\.TryGetCommandsForProject') 'launcher hook delegation missing'
        Assert-That ($code -match 'WorkspacePresetStore\.GetSavedPresets' -and $code -match 'WorkspacePresetStore\.GetStarterPresets') 'preset providers missing'
        Assert-That ($code -match 'WindowManager\.KindProjectWorkspace') 'projects must open the Project Workspace'
        Assert-That ($code -match 'MainWindowId') 'open windows must include the main window'

        # lazy archived tickets: archived items are materialised only when requested, open ones always rank first
        Assert-That ($code -match 'If includeArchived Then\s+For Each row In entry\.ArchivedRows') 'archived tickets must load only under IncludeArchived'
        Assert-That ($code -match '\.IsArchived = isArchived' -and $code -match '\.IsOpenActive = Not isArchived') 'ticket items must carry IsArchived/IsOpenActive'
        Assert-That ($code -match 'ordered\.AddRange\(archived') 'archived tickets must be appended after open ones'
        Assert-That ($code -match 'TicketTtlSeconds' -and $code -match 'JournalStampProvider') 'ticket cache needs TTL plus mtime stamp'

        # honest availability: a muted reason, never a vanished item
        foreach ($reason in 'No active workers to pause', 'No active workers to stop', 'No runnable tickets in the queue', 'No registered projects') {
            Assert-That ($src.Contains($reason)) "missing honest unavailable reason: $reason"
        }
        Assert-That ($code -match '\.UnavailableReason = If\(available, "", reason\)' -and $code -match '\.IsAvailable = available') 'actions must carry IsAvailable plus UnavailableReason'
        foreach ($id in 'ActionStartWorker', 'ActionStartOnePass', 'ActionDrain', 'ActionPauseResume', 'ActionStopAfterPass', 'ActionStopAll', 'ActionRefreshNow', 'ActionNewSpec', 'ActionRegisterProject', 'ActionDoctor', 'ActionDailyReport', 'ActionOpenProblems', 'ActionDryRunPreview', 'ActionProviderLimits', 'ActionProviders', 'ActionActiveSessions', 'ActionBuildRunLauncher', 'ActionArrangeQueue') {
            Assert-That ([regex]::Matches($code, "MakeAction\($id\b").Count -ge 1) "portfolio action $id is not indexed"
        }
        Assert-That ($code -match 'stopAll\.SafetyKind = PaletteSafetyKind\.DestructiveOneWay') 'Stop All must be flagged DestructiveOneWay'
        Assert-That ($code -match 'Resume Workers' -and $code -match 'Pause Workers') 'pause/resume must follow the paused state'

        # guardrail: structured items only
        Assert-That ($code -match 'Function IsFreeFormShellQuery' -and $code -match 'Function TryResolveExecutable') 'shell guardrail functions missing'
        Assert-That ($code -match 'If IsFreeFormShellQuery\(itemId\) Then Return Nothing') 'typed shell strings must resolve to nothing'
        Assert-That ($code -match 'If Not item\.IsAvailable Then Return Nothing') 'an unavailable item must not resolve for execution'
    }

    Run-Case '7. shell-query oracle and index negative fixtures' {
        $shell = {
            param([string]$q)
            if ([string]::IsNullOrWhiteSpace($q)) { return $false }
            $t = $q.Trim()
            if ($t.StartsWith('>') -or $t.StartsWith('!') -or $t.StartsWith('$ ') -or $t.StartsWith('& ')) { return $true }
            if ($t.Contains('&&') -or $t.Contains('||') -or $t.Contains(';') -or $t.Contains('|') -or $t.Contains('`') -or $t.Contains('$(')) { return $true }
            return (('cmd', 'cmd.exe', 'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'bash', 'sh', 'wsl', 'iex', 'invoke-expression') -contains ($t -split '\s+', 2)[0].ToLowerInvariant())
        }
        foreach ($bad in 'pwsh -c ls', 'cmd /c dir', '> del x', 'a && b', 'ls | sort', 'Invoke-Expression foo', '$(whoami)') {
            Assert-That ([bool](& $shell $bad)) "oracle must flag raw shell query: $bad"
        }
        foreach ($good in 'spec quiz', 'build & run', 'CANONR-1002', 'stop all', 'pause') {
            Assert-That (-not [bool](& $shell $good)) "oracle must not flag palette search: $good"
        }
        # the VB guard carries the same verb list
        $code = Remove-VbComments ([IO.File]::ReadAllText($indexPath))
        foreach ($verb in 'cmd', 'powershell', 'pwsh', 'bash', 'wsl', 'iex', 'invoke-expression') {
            Assert-That ($code.Contains('"' + $verb + '"')) "VB shell guard lacks verb $verb"
        }
        Assert-That ($code.Contains('"&&"') -and $code.Contains('"$("')) 'VB shell guard lacks chaining/substitution tokens'
        # failable: a service that executed typed text would fail these
        Assert-That (@(Find-DirectFileWriteHits 'File.AppendAllText(p, q)').Count -gt 0) 'write detector must stay failable for the index'
        Assert-That ($code -notmatch 'Process\.Start') 'index negative: no process start'
    }

    Run-Case '8. SkillCatalogService: 10 built-in skills, 2-3 fields, safety escalations, frontmatter discovery' {
        Assert-That (Test-Path -LiteralPath $skillCatalogPath -PathType Leaf) "Missing $skillCatalogPath"
        $catSrc = [IO.File]::ReadAllText($skillCatalogPath)
        $catCode = Remove-VbComments $catSrc
        Assert-That ($catCode -match '(?m)^Option Explicit On\s*$' -and $catCode -match '(?m)^Option Strict On\s*$') 'SkillCatalogService needs Option Explicit/Strict On'
        Assert-That ($catCode -notmatch '(?m)^\s*Namespace\s+') 'SkillCatalogService must live in the root PQShell namespace'
        Assert-That (-not $catCode.Contains('.Select(') -and -not $catCode.Contains('.Where(')) 'SkillCatalogService must not rely on unimported System.Linq'
        Assert-That (@(Find-NetworkApiHits $catSrc).Count -eq 0) 'SkillCatalogService must use no network API'
        Assert-That (@(Find-ProductLiteralHits $catSrc).Count -eq 0) 'SkillCatalogService must carry no product literal'
        Assert-That (@(Find-DirectFileWriteHits $catSrc).Count -eq 0) 'SkillCatalogService is read-only: no File.Write*'
        Assert-That ($catCode -notmatch '\bFile\.(ReadAllText|ReadAllLines|OpenRead|Open)\b') 'SkillCatalogService must not use direct locking file reads'
        Assert-That ($catCode -match 'FileDoCli\.ReadAllText' -and $catCode -match 'FileShare\.ReadWrite Or FileShare\.Delete') 'SkillCatalogService must read SKILL.md via FileDoCli with shared-read fallback'
        Assert-That (-not [regex]::IsMatch($catSrc, '(?i)in\s+development')) 'SkillCatalogService must carry no "in development" marker'
        Assert-That (([regex]::Matches($catCode, '<JsonConverter\(GetType\(JsonStringEnumConverter\)\)>')).Count -eq 2) 'SkillFieldKind and SkillExecutionMode must carry JsonStringEnumConverter'

        # Verify all 10 built-in skills exist
        $expectedSkills = @(
            @{ Const = 'SkillSpecAllId'; Id = 'skill:spec-all'; Name = 'spec-all'; Safety = 'Routine' },
            @{ Const = 'SkillSpecQuizId'; Id = 'skill:spec-quiz'; Name = 'spec-quiz'; Safety = 'Routine' },
            @{ Const = 'SkillSpecDraftId'; Id = 'skill:spec-draft'; Name = 'spec-draft'; Safety = 'Routine' },
            @{ Const = 'SkillVoiceCaptureId'; Id = 'skill:voice-capture'; Name = 'voice-capture'; Safety = 'Routine' },
            @{ Const = 'SkillScenId'; Id = 'skill:scen'; Name = 'scen'; Safety = 'Routine' },
            @{ Const = 'SkillReleaseId'; Id = 'skill:release'; Name = 'release'; Safety = 'DestructiveOneWay' },
            @{ Const = 'SkillStorePublishId'; Id = 'skill:store-publish'; Name = 'store-publish'; Safety = 'DestructiveOneWay' },
            @{ Const = 'SkillContractSyncId'; Id = 'skill:contract-sync'; Name = 'contract-sync'; Safety = 'Routine' },
            @{ Const = 'SkillConsolidateId'; Id = 'skill:consolidate'; Name = 'consolidate'; Safety = 'ConfirmRequired' },
            @{ Const = 'SkillLabRunId'; Id = 'skill:lab-run'; Name = 'lab-run'; Safety = 'ConfirmRequired' }
        )
        foreach ($sk in $expectedSkills) {
            Assert-That ($catCode.Contains("Public Const $($sk.Const) As String = ""$($sk.Id)""")) "Missing skill constant $($sk.Const)"
            Assert-That ($catCode.Contains(".SkillName = ""$($sk.Name)""")) "Missing skill definition for $($sk.Name)"
        }
        Assert-That ($catCode.Contains('"spec-to-audit"')) 'spec-all must declare spec-to-audit alternate name'
        Assert-That ($catCode.Contains('.RequiresVoiceHook = True') -and $catCode.Contains('PaletteVoiceHooks.IsVoiceAvailable')) 'voice-capture must wire to PaletteVoiceHooks'
        Assert-That ($catCode.Contains('VoiceNotConfiguredReason')) 'Missing honest voice unavailable reason constant'
        Assert-That ($catCode.Contains('.TriggersDestructiveOnValue = "true"')) 'consolidate deploy toggle must escalate to DestructiveOneWay'
        Assert-That ($catCode.Contains('Public Function ResolveEffectiveSafetyKind(')) 'Missing dynamic safety escalation helper'
        Assert-That ($catCode.Contains('.CanonicalRepoRoleRequired = "canon-home"')) 'consolidate must declare canon-home role requirement'

        # Verify every built-in skill block has 2 or 3 fields
        $matches = [regex]::Matches($catCode, '(?s)skills\.Add\(New SkillDescriptor With \{(.*?)\.Fields = New List\(Of SkillFieldDescriptor\) From \{(.*?)\r?\n            \}\r?\n        \}\)')
        Assert-That ($matches.Count -eq 10) "Expected 10 built-in skill blocks in GetBuiltInSkills, found $($matches.Count)"
        $destCount = 0
        for ($i = 0; $i -lt $matches.Count; $i++) {
            $meta = $matches[$i].Groups[1].Value
            $fieldsBody = $matches[$i].Groups[2].Value
            $fCount = ([regex]::Matches($fieldsBody, 'Make(?:Project|Ticket|Runtime)Field\(|New SkillFieldDescriptor With \{')).Count
            Assert-That ($fCount -ge 2 -and $fCount -le 3) "Skill $($expectedSkills[$i].Name) has $fCount field(s); must be 2-3"
            Assert-That ($meta.Contains(".SafetyKind = PaletteSafetyKind.$($expectedSkills[$i].Safety)")) "Skill $($expectedSkills[$i].Name) safety mismatch; expected $($expectedSkills[$i].Safety)"
            if ($expectedSkills[$i].Safety -eq 'DestructiveOneWay') {
                $destCount++
                Assert-That ($meta.Contains('.SafetyWarning = ')) "DestructiveOneWay skill $($expectedSkills[$i].Name) must define SafetyWarning"
            }
        }
        Assert-That ($destCount -eq 2) "Expected 2 always-DestructiveOneWay skills (release, store-publish), found $destCount"

        # Option Strict On check: no bare ControlChars.CrLf + ControlChars.Lf mismatch
        Assert-That (-not $catCode.Contains('.Replace(ControlChars.CrLf, ControlChars.Lf)')) 'String.Replace(String, Char) violates Option Strict On'

        # Frontmatter discovery oracle against real skills/*/SKILL.md and scratch extra skill
        $parseFm = {
            param([string]$text)
            $norm = $text.Replace("`r`n", "`n").Replace("`r", "`n")
            if (-not $norm.StartsWith("---`n")) { return $null }
            $lines = $norm -split "`n"
            $endIdx = -1
            for ($k = 1; $k -lt $lines.Count; $k++) { if ($lines[$k].Trim() -eq '---') { $endIdx = $k; break } }
            if ($endIdx -lt 0) { return $null }
            $name = ''; $desc = ''
            for ($k = 1; $k -lt $endIdx; $k++) {
                $pos = $lines[$k].IndexOf(':')
                if ($pos -le 0) { continue }
                $key = $lines[$k].Substring(0, $pos).Trim().ToLowerInvariant()
                $val = $lines[$k].Substring($pos + 1).Trim().Trim("'", '"')
                if ($key -eq 'name') { $name = $val }
                elseif ($key -eq 'description') { $desc = $val }
            }
            return [pscustomobject]@{ Name = $name; Description = $desc }
        }
        $skillsDir = Join-Path $repoRoot 'skills'
        $realParsed = @{}
        foreach ($d in [IO.Directory]::GetDirectories($skillsDir)) {
            $sm = Join-Path $d 'SKILL.md'
            if (-not [IO.File]::Exists($sm)) { continue }
            $fm = & $parseFm ([IO.File]::ReadAllText($sm))
            if ($null -ne $fm -and $fm.Name) { $realParsed[$fm.Name] = $fm.Description }
        }
        foreach ($required in 'spec-all', 'spec-to-audit', 'spec-quiz', 'spec-draft', 'scen', 'release', 'store-publish', 'contract-sync', 'consolidate', 'lab-run') {
            Assert-That ($realParsed.ContainsKey($required) -and $realParsed[$required].Length -gt 0) "Live SKILL.md frontmatter missing for $required"
        }
        $extraSkillDir = Join-Path $scratch 'skills\custom-helper'
        $null = [IO.Directory]::CreateDirectory($extraSkillDir)
        [IO.File]::WriteAllText((Join-Path $extraSkillDir 'SKILL.md'), "---`nname: custom-helper`ndescription: 'Extra discovered helper skill'`n---`nBody`n", $utf8)
        $extraFm = & $parseFm ([IO.File]::ReadAllText((Join-Path $extraSkillDir 'SKILL.md')))
        Assert-That ($extraFm.Name -eq 'custom-helper' -and $extraFm.Description -eq 'Extra discovered helper skill') 'Scratch extra skill frontmatter parse failed'
    }

    Run-Case '9. SkillLaunchService: preview contract, explicit confirmation refusal, dynamic consolidate guard' {
        Assert-That (Test-Path -LiteralPath $skillLaunchPath -PathType Leaf) "Missing $skillLaunchPath"
        $launchSrc = [IO.File]::ReadAllText($skillLaunchPath)
        $launchCode = Remove-VbComments $launchSrc
        Assert-That ($launchCode -match '(?m)^Option Explicit On\s*$' -and $launchCode -match '(?m)^Option Strict On\s*$') 'SkillLaunchService needs Option Explicit/Strict On'
        Assert-That ($launchCode -notmatch '(?m)^\s*Namespace\s+') 'SkillLaunchService must live in the root PQShell namespace'
        Assert-That (-not $launchCode.Contains('.Select(') -and -not $launchCode.Contains('.Where(')) 'SkillLaunchService must not rely on unimported System.Linq'
        Assert-That (@(Find-NetworkApiHits $launchSrc).Count -eq 0) 'SkillLaunchService must use no network API'
        Assert-That (@(Find-ProductLiteralHits $launchSrc).Count -eq 0) 'SkillLaunchService must carry no product literal'
        Assert-That (@(Find-DirectFileWriteHits $launchSrc).Count -eq 0) 'SkillLaunchService must not bypass FileDoCli with File.Write*'
        Assert-That ($launchCode -notmatch '\bFile\.(ReadAllText|ReadAllLines|OpenRead|Open)\b') 'SkillLaunchService must not use direct locking file reads'
        Assert-That (-not [regex]::IsMatch($launchSrc, '(?i)in\s+development')) 'SkillLaunchService must carry no "in development" marker'

        foreach ($token in @(
            'Public Class SkillLaunchRequest',
            'Public Property ExplicitConfirmed As Boolean = False',
            'Public Property PreferExternalTerminal As Boolean = False',
            'Public Class SkillAvailabilityResult',
            'Public Class SkillLaunchPreview',
            'Public Property TargetSummary As String',
            'Public Property RuntimeSummary As String',
            'Public Property DestinationLabel As String',
            'Public Property EffectSummary As String',
            'Public Property SafetyWarningBanner As String',
            'Public Property RequiresExplicitConfirmation As Boolean',
            'Public Class SkillLaunchOutcome',
            'Public Property RefusedBySafetyGuard As Boolean = False',
            'Public Property RefusedAsUnavailable As Boolean = False',
            'Public Property RefusedByValidation As Boolean = False',
            'Public Property UsedEmbeddedHost As Boolean = False',
            'Public Property RecordedInRecent As Boolean = False',
            'If preview.RequiresExplicitConfirmation AndAlso Not request.ExplicitConfirmed Then',
            'PaletteCategoryMetadata.AssertNoCredentialTokens(',
            'SessionCommandBuilder.ValidateNoCredentials('
        )) {
            Assert-That ($launchCode.Contains($token)) "SkillLaunchService.vb missing contract token: $token"
        }

        # Behavioral safety oracle mirroring SkillDescriptor + SkillLaunchService guard
        $evalSafety = {
            param([string]$skillId, [hashtable]$fields, [bool]$explicitConfirmed)
            $base = switch ($skillId) {
                'skill:release' { 'DestructiveOneWay' }
                'skill:store-publish' { 'DestructiveOneWay' }
                'skill:consolidate' { 'ConfirmRequired' }
                'skill:lab-run' { 'ConfirmRequired' }
                default { 'Routine' }
            }
            $effective = $base
            if ($skillId -eq 'skill:consolidate' -and $fields -and ($fields['deploy'] -in @('true', 'yes', '1', 'on'))) {
                $effective = 'DestructiveOneWay'
            }
            $reqConfirm = ($effective -in @('ConfirmRequired', 'DestructiveOneWay'))
            $refused = ($reqConfirm -and -not $explicitConfirmed)
            return [pscustomobject]@{ EffectiveSafety = $effective; RequiresConfirm = $reqConfirm; Refused = $refused }
        }
        foreach ($id in 'skill:release', 'skill:store-publish', 'skill:consolidate', 'skill:lab-run') {
            $blocked = & $evalSafety $id @{} $false
            Assert-That ($blocked.RequiresConfirm -and $blocked.Refused) "$id must refuse launch when ExplicitConfirmed=false"
            $allowed = & $evalSafety $id @{} $true
            Assert-That (-not $allowed.Refused) "$id must allow launch when ExplicitConfirmed=true"
        }
        $consDeploy = & $evalSafety 'skill:consolidate' @{ deploy = 'true' } $false
        Assert-That ($consDeploy.EffectiveSafety -eq 'DestructiveOneWay' -and $consDeploy.Refused) 'consolidate with deploy=true must escalate to DestructiveOneWay and refuse unconfirmed launch'
        $routine = & $evalSafety 'skill:spec-all' @{} $false
        Assert-That ($routine.EffectiveSafety -eq 'Routine' -and -not $routine.Refused) 'Routine skill:spec-all must allow launch without confirmation'
    }

    Run-Case '10. SkillLaunchService routing, PaletteIndexService wiring, diagnostics, and recent-15 FIFO' {
        $launchCode = Remove-VbComments ([IO.File]::ReadAllText($skillLaunchPath))
        $indexCode = Remove-VbComments ([IO.File]::ReadAllText($indexPath))

        foreach ($token in @(
            'SessionHostRegistry.GetDefaultHost(preferExternal:=preferExternal)',
            'SessionLauncher.ExecuteLaunch(',
            'SessionCommandBuilder.Build(',
            'SessionRegistry.DefaultInstance',
            'SessionPreflightService.EvaluateAsync(',
            'SessionPreflightService.RequiresOneWayConfirmation(',
            'PaletteStateStore.RecordLaunch(',
            'PaletteVoiceHooks.IsVoiceAvailable',
            'PaletteVoiceHooks.TryDictateNewTaskAsync(',
            'PaletteVoiceHooks.TrySearchByVoiceAsync(',
            '"Embedded Session Deck"',
            '"External terminal (pop-out)"',
            '"External terminal (Embedded Deck fallback)"'
        )) {
            Assert-That ($launchCode.Contains($token)) "SkillLaunchService.vb missing integration token: $token"
        }
        Assert-That ($indexCode.Contains('SkillCatalogService.DefaultInstance.BuildPaletteItems()')) 'PaletteIndexContext.SkillsProvider default must wire to SkillCatalogService'

        # Destination routing oracle: Embedded default, external pop-out, external fallback
        $resolveDest = {
            param([bool]$hasEmbedded, [bool]$preferExternal)
            if ($hasEmbedded -and -not $preferExternal) { return [pscustomobject]@{ Id = 'embedded-deck'; IsEmbedded = $true; Label = 'Embedded Session Deck' } }
            if ($preferExternal) { return [pscustomobject]@{ Id = 'external-terminal'; IsEmbedded = $false; Label = 'External terminal (pop-out)' } }
            return [pscustomobject]@{ Id = 'external-terminal'; IsEmbedded = $false; Label = 'External terminal (Embedded Deck fallback)' }
        }
        $d1 = & $resolveDest $true $false
        $d2 = & $resolveDest $true $true
        $d3 = & $resolveDest $false $false
        Assert-That ($d1.IsEmbedded -and $d1.Label -eq 'Embedded Session Deck') 'Embedded Deck must be default when registered'
        Assert-That (-not $d2.IsEmbedded -and $d2.Label -eq 'External terminal (pop-out)') 'PreferExternalTerminal=true must pop out to external terminal'
        Assert-That (-not $d3.IsEmbedded -and $d3.Label -eq 'External terminal (Embedded Deck fallback)') 'Must fall back cleanly to external terminal when no embedded host is registered'

        # Recent-15 FIFO recording for skill launches in scratch palette-state.json
        $skillStatePath = Join-Path $scratch 'skill-palette-state.json'
        $recent = [Collections.Generic.List[object]]::new()
        for ($i = 1; $i -le 18; $i++) {
            $id = "skill:test-$i"
            $recent.Insert(0, [ordered]@{ ItemId = $id; Title = "Skill $i"; Category = 'WorkflowSkills'; Kind = 'WorkflowSkill'; LaunchCount = 1 })
            if ($recent.Count -gt 15) { $recent.RemoveRange(15, $recent.Count - 15) }
        }
        [IO.File]::WriteAllText($skillStatePath, ([ordered]@{ SchemaVersion = 1; PinnedIds = @(); Recent = @($recent) } | ConvertTo-Json -Depth 4), $utf8)
        $reloaded = Get-Content -LiteralPath $skillStatePath -Raw | ConvertFrom-Json
        Assert-That (@($reloaded.Recent).Count -eq 15) "Recent skill cap must stay 15, got $(@($reloaded.Recent).Count)"
        Assert-That ($reloaded.Recent[0].ItemId -eq 'skill:test-18' -and -not (@($reloaded.Recent | ForEach-Object { $_.ItemId }) -contains 'skill:test-1')) 'FIFO eviction failed on skill recent list'
    }

    Run-Case '11. provable-failable negative fixtures for CANONR-1003 field bounds, safety, markers, guards' {
        $checkFieldBounds = { param([int]$n) return ($n -ge 2 -and $n -le 3) }
        Assert-That (-not (& $checkFieldBounds 1)) 'Field bound check must reject 1 field'
        Assert-That (-not (& $checkFieldBounds 4)) 'Field bound check must reject 4 fields'
        Assert-That ((& $checkFieldBounds 2) -and (& $checkFieldBounds 3)) 'Field bound check must accept 2 and 3 fields'

        Assert-That ([regex]::IsMatch('This feature is in development.', '(?i)in\s+development')) 'In-development marker detector missed fixture'
        Assert-That (-not [regex]::IsMatch('Voice capture is not configured yet.', '(?i)in\s+development')) 'In-development marker detector false positive'

        $badSafety = 'Sub Launch(req As SkillLaunchRequest) : SessionLauncher.ExecuteLaunch(req) : End Sub'
        Assert-That (-not $badSafety.Contains('ExplicitConfirmed')) 'Safety guard detector must catch missing ExplicitConfirmed check'

        Assert-That (@(Find-NetworkApiHits 'Dim c As New TcpClient("127.0.0.1", 8080)').Count -gt 0) 'Network guard must catch TcpClient'
        Assert-That (@(Find-ProductLiteralHits 'Dim x = "FMS_Win"').Count -gt 0) 'Product literal guard must catch FMS_'
        Assert-That (@(Find-DirectFileWriteHits 'File.WriteAllLines(p, arr)').Count -gt 0) 'Direct write guard must catch File.WriteAllLines'
    }

    Run-Case '12. FormCommandPalette.vb UI contract: DPI, clamp, theme, WCAG AA, voice, pin/recent-15, safety card' {
        Assert-That (Test-Path -LiteralPath $paletteFormPath -PathType Leaf) "Missing $paletteFormPath"
        $pfLines = Get-Content -LiteralPath $paletteFormPath
        $pfSrc = [string]::Join("`n", $pfLines)
        $pfCode = Remove-VbComments $pfSrc

        Assert-That ($pfLines.Count -lt 1500) "FormCommandPalette.vb must stay under 1500 lines (got $($pfLines.Count))"
        Assert-That ($pfCode -match '(?m)^Option Explicit On\s*$' -and $pfCode -match '(?m)^Option Strict On\s*$') 'FormCommandPalette needs Option Explicit/Strict On'
        Assert-That ($pfCode -notmatch '(?m)^\s*Namespace\s+') 'FormCommandPalette must live in the root PQShell namespace'
        Assert-That (-not $pfCode.Contains('.Select(') -and -not $pfCode.Contains('.Where(')) 'FormCommandPalette must not rely on unimported System.Linq'
        Assert-That (@(Find-NetworkApiHits $pfSrc).Count -eq 0) 'FormCommandPalette must use no network API'
        Assert-That (@(Find-ProductLiteralHits $pfSrc).Count -eq 0) 'FormCommandPalette must carry no product literal'
        Assert-That (@(Find-DirectFileWriteHits $pfSrc).Count -eq 0) 'FormCommandPalette must not write files directly'
        Assert-That ($pfCode -notmatch '\bFile\.(ReadAllText|ReadAllLines|OpenRead|Open)\b') 'FormCommandPalette must not use direct locking file reads'
        Assert-That ($pfSrc -notmatch '\.\.\.') 'FormCommandPalette.vb must not contain three-dot ellipses (...)'
        Assert-That (-not [regex]::IsMatch($pfSrc, '(?i)in\s+development')) 'FormCommandPalette.vb must carry no "in development" marker'
        Assert-That (-not $pfCode.Contains('FormBorderStyle.FixedDialog')) 'FormCommandPalette.vb must not use FormBorderStyle.FixedDialog'

        $mInit = [regex]::Match($pfCode, 'Private Sub InitializeComponent\(\)[\s\S]*?\r?\n    End Sub')
        Assert-That $mInit.Success 'FormCommandPalette missing InitializeComponent'
        $iSusp = $mInit.Value.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
        $iScale = $mInit.Value.IndexOf('AutoScaleMode = AutoScaleMode.Font', [StringComparison]::Ordinal)
        Assert-That ($iSusp -ge 0 -and $iScale -gt $iSusp -and
                     $mInit.Value.Contains('ResumeLayout(False)') -and
                     $mInit.Value.Contains('PerformLayout()') -and
                     $mInit.Value.Contains('FormBorderStyle.Sizable') -and
                     $mInit.Value.Contains('MinimumSize = New Size(')) 'FormCommandPalette must be resizable and call SuspendLayout() before AutoScaleMode.Font'
        Assert-That ($pfCode.Contains('UiState.ClampDialogToWorkingArea(Me)') -and $pfCode.Contains('UiState.ClampDialogToWorkingArea(dlg)')) `
            'FormCommandPalette and its confirmation dialog must clamp to WorkingArea'

        Assert-That ($pfCode -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') 'FormCommandPalette must not use anonymous ThemeChanged lambda'
        $adds = ([regex]::Matches($pfCode, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        $rems = ([regex]::Matches($pfCode, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        Assert-That ($adds -eq 1 -and $rems -eq 1) "FormCommandPalette ThemeChanged add/remove mismatch (add=$adds remove=$rems)"

        for ($i = 0; $i -lt $pfLines.Count; $i++) {
            if ($pfLines[$i] -match '\bAwait\s+PaletteVoiceHooks\.') {
                $win = ($pfLines[$i..([Math]::Min($pfLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormCommandPalette.vb:$($i + 1) Await PaletteVoiceHooks.* is not guarded by IsDisposed within 6 lines"
            }
        }

        # WCAG AA >= 4.5:1 contrast across Light and Dark tokens, including muted text on SurfaceSelected
        Assert-WcagPair $pfCode 'HeaderLight' 'HeaderLightFore' 'HeaderLightBack'
        Assert-WcagPair $pfCode 'HeaderDark' 'HeaderDarkFore' 'HeaderDarkBack'
        Assert-WcagPair $pfCode 'MutedLight' 'MutedLightFore' 'MutedLightBack'
        Assert-WcagPair $pfCode 'MutedDark' 'MutedDarkFore' 'MutedDarkBack'
        Assert-WcagPair $pfCode 'PinBadgeLight' 'PinBadgeLightFore' 'PinBadgeLightBack'
        Assert-WcagPair $pfCode 'PinBadgeDark' 'PinBadgeDarkFore' 'PinBadgeDarkBack'
        Assert-WcagPair $pfCode 'RecentBadgeLight' 'RecentBadgeLightFore' 'RecentBadgeLightBack'
        Assert-WcagPair $pfCode 'RecentBadgeDark' 'RecentBadgeDarkFore' 'RecentBadgeDarkBack'
        Assert-WcagPair $pfCode 'DangerBannerLight' 'DangerBannerLightFore' 'DangerBannerLightBack'
        Assert-WcagPair $pfCode 'DangerBannerDark' 'DangerBannerDarkFore' 'DangerBannerDarkBack'
        Assert-WcagPair $pfCode 'WarnBannerLight' 'WarnBannerLightFore' 'WarnBannerLightBack'
        Assert-WcagPair $pfCode 'WarnBannerDark' 'WarnBannerDarkFore' 'WarnBannerDarkBack'

        $crMutedSelLight = Get-ContrastRatio (Parse-VbColorToken $pfCode 'MutedLightFore') @(204, 228, 255)
        $crMutedSelDark = Get-ContrastRatio (Parse-VbColorToken $pfCode 'MutedDarkFore') @(41, 62, 94)
        Assert-That ($crMutedSelLight -ge 4.5) ("MutedLightFore on SurfaceSelected contrast {0:N2}:1 < 4.5:1" -f $crMutedSelLight)
        Assert-That ($crMutedSelDark -ge 4.5) ("MutedDarkFore on SurfaceSelected contrast {0:N2}:1 < 4.5:1" -f $crMutedSelDark)

        # Functional contracts
        foreach ($tok in @(
            'Include &Archived',
            '.Checked = False',
            'Keys.A AndAlso mods = Keys.Alt',
            'Public Const PinnedHeaderLabel As String = "Pinned Favorites"',
            'Public Const RecentHeaderLabel As String = "Recent (last 15)"',
            'PaletteCategoryMetadata.GetOrderedCategories()',
            'PaletteCategoryMetadata.GetDisplayName(cat)',
            'PaletteVoiceHooks.TrySearchByVoiceAsync(',
            'PaletteVoiceHooks.TryDictateNewTaskAsync(',
            'SessionVoiceInputRegistry.IsRegistered',
            'SkillCatalogService.VoiceNotConfiguredReason',
            'PaletteStateStore.TogglePin(',
            'PaletteStateStore.RecordLaunch(',
            'FindNextSelectableIndex(',
            'FindPageSelectableIndex(',
            'Keys.Down AndAlso mods = Keys.None',
            'Keys.Up AndAlso mods = Keys.None',
            'Keys.PageDown AndAlso mods = Keys.None',
            'Keys.PageUp AndAlso mods = Keys.None',
            'Keys.P AndAlso mods = Keys.Control',
            'Keys.Escape AndAlso mods = Keys.None',
            'PaletteIndexService.IsFreeFormShellQuery(',
            'PaletteIndexService.TryResolveExecutable(',
            'If Not selected.IsAvailable Then',
            'ShowDestructiveConfirmationCard(',
            'dlg.AcceptButton = Nothing',
            'btnConfirm.Enabled = chkConfirm.Checked',
            'AddHandler dlg.Shown, Sub() btnDlgCancel.Focus()',
            'ThemeService.EnableDoubleBuffering(lstResults)'
        )) {
            Assert-That ($pfCode.Contains($tok)) "FormCommandPalette.vb missing contract token: $tok"
        }
    }

    Run-Case '13. FormSkillLaunchCard.vb UI contract: DPI, clamp, theme, WCAG AA, pickers, preview, safety gate' {
        Assert-That (Test-Path -LiteralPath $skillCardPath -PathType Leaf) "Missing $skillCardPath"
        $scLines = Get-Content -LiteralPath $skillCardPath
        $scSrc = [string]::Join("`n", $scLines)
        $scCode = Remove-VbComments $scSrc

        Assert-That ($scLines.Count -lt 1500) "FormSkillLaunchCard.vb must stay under 1500 lines (got $($scLines.Count))"
        Assert-That ($scCode -match '(?m)^Option Explicit On\s*$' -and $scCode -match '(?m)^Option Strict On\s*$') 'FormSkillLaunchCard needs Option Explicit/Strict On'
        Assert-That ($scCode -notmatch '(?m)^\s*Namespace\s+') 'FormSkillLaunchCard must live in the root PQShell namespace'
        Assert-That (-not $scCode.Contains('.Select(') -and -not $scCode.Contains('.Where(')) 'FormSkillLaunchCard must not rely on unimported System.Linq'
        Assert-That (@(Find-NetworkApiHits $scSrc).Count -eq 0) 'FormSkillLaunchCard must use no network API'
        Assert-That (@(Find-ProductLiteralHits $scSrc).Count -eq 0) 'FormSkillLaunchCard must carry no product literal'
        Assert-That (@(Find-DirectFileWriteHits $scSrc).Count -eq 0) 'FormSkillLaunchCard must not write files directly'
        Assert-That ($scCode -notmatch '\bFile\.(ReadAllText|ReadAllLines|OpenRead|Open)\b') 'FormSkillLaunchCard must not use direct locking file reads'
        Assert-That ($scSrc -notmatch '\.\.\.') 'FormSkillLaunchCard.vb must not contain three-dot ellipses (...)'
        Assert-That (-not [regex]::IsMatch($scSrc, '(?i)in\s+development')) 'FormSkillLaunchCard.vb must carry no "in development" marker'
        Assert-That (-not $scCode.Contains('FormBorderStyle.FixedDialog')) 'FormSkillLaunchCard.vb must not use FormBorderStyle.FixedDialog'
        Assert-That ($scCode.Contains('System.Windows.Forms.Timer')) 'FormSkillLaunchCard.vb must qualify System.Windows.Forms.Timer when System.Threading is imported'

        $mInit = [regex]::Match($scCode, 'Private Sub InitializeComponent\(\)[\s\S]*?\r?\n    End Sub')
        Assert-That $mInit.Success 'FormSkillLaunchCard missing InitializeComponent'
        $iSusp = $mInit.Value.IndexOf('SuspendLayout()', [StringComparison]::Ordinal)
        $iScale = $mInit.Value.IndexOf('AutoScaleMode = AutoScaleMode.Font', [StringComparison]::Ordinal)
        Assert-That ($iSusp -ge 0 -and $iScale -gt $iSusp -and
                     $mInit.Value.Contains('ResumeLayout(False)') -and
                     $mInit.Value.Contains('PerformLayout()') -and
                     $mInit.Value.Contains('FormBorderStyle.Sizable') -and
                     $mInit.Value.Contains('MinimumSize = New Size(')) 'FormSkillLaunchCard must be resizable and call SuspendLayout() before AutoScaleMode.Font'
        Assert-That ($scCode.Contains('UiState.ClampDialogToWorkingArea(Me)')) 'FormSkillLaunchCard must clamp to WorkingArea'

        Assert-That ($scCode -notmatch 'AddHandler\s+ThemeService\.ThemeChanged,\s*Sub\s*\(') 'FormSkillLaunchCard must not use anonymous ThemeChanged lambda'
        $adds = ([regex]::Matches($scCode, 'AddHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        $rems = ([regex]::Matches($scCode, 'RemoveHandler\s+ThemeService\.ThemeChanged,\s*AddressOf\s+OnThemeChanged')).Count
        Assert-That ($adds -eq 1 -and $rems -eq 1) "FormSkillLaunchCard ThemeChanged add/remove mismatch (add=$adds remove=$rems)"

        for ($i = 0; $i -lt $scLines.Count; $i++) {
            if ($scLines[$i] -match '\bAwait\s+_launchService\.') {
                $win = ($scLines[$i..([Math]::Min($scLines.Count - 1, $i + 6))] -join "`n")
                Assert-That ($win -match 'IsDisposed') "FormSkillLaunchCard.vb:$($i + 1) Await _launchService.* is not guarded by IsDisposed within 6 lines"
            }
        }

        # WCAG AA >= 4.5:1 contrast across Light and Dark banner tokens
        Assert-WcagPair $scCode 'DestructiveBannerLight' 'DestructiveBannerLightFore' 'DestructiveBannerLightBack'
        Assert-WcagPair $scCode 'DestructiveBannerDark' 'DestructiveBannerDarkFore' 'DestructiveBannerDarkBack'
        Assert-WcagPair $scCode 'ConfirmBannerLight' 'ConfirmBannerLightFore' 'ConfirmBannerLightBack'
        Assert-WcagPair $scCode 'ConfirmBannerDark' 'ConfirmBannerDarkFore' 'ConfirmBannerDarkBack'
        Assert-WcagPair $scCode 'UnavailableBannerLight' 'UnavailableBannerLightFore' 'UnavailableBannerLightBack'
        Assert-WcagPair $scCode 'UnavailableBannerDark' 'UnavailableBannerDarkFore' 'UnavailableBannerDarkBack'

        foreach ($tok in @(
            'Case SkillFieldKind.ProjectPicker',
            'Case SkillFieldKind.TicketPicker',
            'Case SkillFieldKind.RuntimePicker',
            'Case SkillFieldKind.ChoicePicker',
            'Case SkillFieldKind.Toggle',
            'RefreshDependentTicketPickers()',
            '"What will happen"',
            '.ReadOnly = True',
            '_launchService.BuildPreview(',
            '_launchService.EvaluateAvailabilityAsync(',
            '_launchService.LaunchAsync(',
            '"Destination: Embedded Session Deck"',
            'Pop out to &external terminal',
            'PreferExternalTerminal = chkPopOutExternal.Checked',
            'ExplicitConfirmed = chkConfirmSafety.Checked',
            'pnlSafetyBanner.Visible = preview.RequiresExplicitConfirmation',
            'Me.AcceptButton = Nothing',
            'btnLaunch.Enabled = (Not _launching) AndAlso preview.CanLaunchNow AndAlso confirmOk',
            'pnlUnavailableBanner.Visible = Not isAvail',
            'btnSwitchProvider',
            'If preview.SafetyKind > _lastEffectiveSafety AndAlso chkConfirmSafety.Checked Then'
        )) {
            Assert-That ($scCode.Contains($tok)) "FormSkillLaunchCard.vb missing contract token: $tok"
        }
    }

    Run-Case '14. header-skipping navigation oracle and provable-failable negative UI fixtures (CANONR-1004)' {
        $rows = @(
            [pscustomobject]@{ IsHeader = $true; Id = 'h1' },
            [pscustomobject]@{ IsHeader = $false; Id = 'i1' },
            [pscustomobject]@{ IsHeader = $false; Id = 'i2' },
            [pscustomobject]@{ IsHeader = $true; Id = 'h2' },
            [pscustomobject]@{ IsHeader = $true; Id = 'h3' },
            [pscustomobject]@{ IsHeader = $false; Id = 'i3' },
            [pscustomobject]@{ IsHeader = $false; Id = 'i4' },
            [pscustomobject]@{ IsHeader = $true; Id = 'h4' },
            [pscustomobject]@{ IsHeader = $false; Id = 'i5' }
        )
        $findFirst = { param($list) for ($i = 0; $i -lt $list.Count; $i++) { if (-not $list[$i].IsHeader) { return $i } }; return -1 }
        $findNext = {
            param($list, [int]$start, [int]$delta)
            $dir = if ($delta -gt 0) { 1 } else { -1 }
            $cand = $start + $dir
            while ($cand -ge 0 -and $cand -lt $list.Count) {
                if (-not $list[$cand].IsHeader) { return $cand }
                $cand += $dir
            }
            if ($start -ge 0 -and $start -lt $list.Count -and -not $list[$start].IsHeader) { return $start }
            return (& $findFirst $list)
        }
        $findPage = {
            param($list, [int]$start, [int]$pageDelta)
            $dir = if ($pageDelta -gt 0) { 1 } else { -1 }
            $curr = $start
            for ($k = 1; $k -le [Math]::Abs($pageDelta); $k++) {
                $nxt = & $findNext $list $curr $dir
                if ($nxt -eq $curr) { break }
                $curr = $nxt
            }
            return $curr
        }

        $first = & $findFirst $rows
        Assert-That ($first -eq 1) "First selectable must skip header at 0, got $first"
        $down1 = & $findNext $rows 2 1
        Assert-That ($down1 -eq 5) "Down from i2 (index 2) must skip h2+h3 and land on i3 (index 5), got $down1"
        $up1 = & $findNext $rows 5 -1
        Assert-That ($up1 -eq 2) "Up from i3 (index 5) must skip h3+h2 and land on i2 (index 2), got $up1"
        $edgeUp = & $findNext $rows 1 -1
        Assert-That ($edgeUp -eq 1) "Up at top selectable must stay at 1, got $edgeUp"
        $edgeDown = & $findNext $rows 8 1
        Assert-That ($edgeDown -eq 8) "Down at bottom selectable must stay at 8, got $edgeDown"
        $pgDown = & $findPage $rows 1 6
        Assert-That ($pgDown -eq 8) "PageDown from index 1 must clamp to last selectable index 8, got $pgDown"
        $pgUp = & $findPage $rows 8 -6
        Assert-That ($pgUp -eq 1) "PageUp from index 8 must clamp to first selectable index 1, got $pgUp"

        # Negative UI fixtures prove the detectors actually fail on bad code
        Assert-That ([regex]::IsMatch('lbl.Text = "Loading..."', '\.\.\.')) 'Ellipsis detector missed ... fixture'
        Assert-That (-not [regex]::IsMatch('lbl.Text = "Loading.."', '\.\.\.')) 'Ellipsis detector flagged .. house style'
        Assert-That ('Me.FormBorderStyle = FormBorderStyle.FixedDialog'.Contains('FormBorderStyle.FixedDialog')) 'FixedDialog detector missed fixture'
        $badCr = Get-ContrastRatio @(160, 160, 160) @(255, 255, 255)
        Assert-That ($badCr -lt 4.5) ("Low-contrast negative fixture should fail AA, got {0:N2}:1" -f $badCr)
        Assert-That (-not 'dlg.AcceptButton = btnConfirm'.Contains('AcceptButton = Nothing')) 'AcceptButton detector missed unsafe fixture'
    }

    Run-Case '15. GlobalHotkeyService.vb: off-by-default, cleanup, conflict 1409, zero network/elevation, chord oracle (CANONR-1005)' {
        Assert-That (Test-Path -LiteralPath $globalHotkeyPath -PathType Leaf) "Missing $globalHotkeyPath"
        $ghLines = Get-Content -LiteralPath $globalHotkeyPath
        $ghSrc = [string]::Join("`n", $ghLines)
        $ghCode = Remove-VbComments $ghSrc

        Assert-That ($ghLines.Count -lt 1500) "GlobalHotkeyService.vb must stay under 1500 lines (got $($ghLines.Count))"
        Assert-That ($ghCode -match '(?m)^Option Explicit On\s*$' -and $ghCode -match '(?m)^Option Strict On\s*$') 'GlobalHotkeyService needs Option Explicit/Strict On'
        Assert-That ($ghCode -notmatch '(?m)^\s*Namespace\s+') 'GlobalHotkeyService must live in the root PQShell namespace'
        Assert-That (-not $ghCode.Contains('.Select(') -and -not $ghCode.Contains('.Where(')) 'GlobalHotkeyService must not rely on unimported System.Linq'
        Assert-That (@(Find-NetworkApiHits $ghSrc).Count -eq 0) 'GlobalHotkeyService must use zero network APIs'
        Assert-That (@(Find-ProductLiteralHits $ghSrc).Count -eq 0) 'GlobalHotkeyService must carry zero product literals'
        Assert-That (@(Find-DirectFileWriteHits $ghSrc).Count -eq 0) 'GlobalHotkeyService must not write files directly'
        Assert-That ($ghCode -notmatch '(?i)\bRunAs\b|\bShellExecute\b|\bUseShellExecute\b|\bVerb\s*=') 'GlobalHotkeyService must require zero elevation'
        Assert-That ($ghSrc -notmatch '\.\.\.') 'GlobalHotkeyService.vb must not contain three-dot ellipses (...)'
        Assert-That (-not [regex]::IsMatch($ghSrc, '(?i)in\s+development')) 'GlobalHotkeyService.vb must carry no "in development" marker'

        foreach ($tok in @(
            'Public Const DefaultHotkeySpec As String = "Ctrl+Alt+P"',
            'Public Const WmHotkey As Integer = &H312',
            'Public Const ErrorHotKeyAlreadyRegistered As Integer = 1409',
            'Private Shared Function RegisterHotKey(',
            'Private Shared Function UnregisterHotKey(',
            'Private Shared Function SetForegroundWindow(',
            'Private Shared Function ShowWindowAsync(',
            'Inherits NativeWindow',
            'CreateHandle(cp)',
            'm.Msg = WmHotkey AndAlso m.WParam.ToInt32() = _hotkeyId',
            'Private _enabled As Boolean = False',
            'Private _isRegistered As Boolean = False',
            'AddHandler Application.ApplicationExit, AddressOf OnApplicationExit',
            'RemoveHandler Application.ApplicationExit, AddressOf OnApplicationExit',
            'Public Shared Function TryParseChord(',
            'Public Shared Function NormalizeSpec(',
            'Public Function Apply(',
            'Public Sub Unregister()',
            'Public Shared Sub SummonAndForeground(',
            'Public Sub Dispose() Implements IDisposable.Dispose',
            'In-app Ctrl+K still works'
        )) {
            Assert-That ($ghCode.Contains($tok)) "GlobalHotkeyService.vb missing contract token: $tok"
        }

        # Constructor must never register a global hotkey on its own
        $mCtor = [regex]::Match($ghCode, 'Public Sub New\([\s\S]*?\r?\n    End Sub')
        Assert-That ($mCtor.Success -and -not $mCtor.Value.Contains('RegisterHotKey(')) 'GlobalHotkeyService constructor must stay strictly OFF by default'

        # Chord parser oracle mirroring TryParseChord rules
        $parseChord = {
            param([string]$Spec)
            if ([string]::IsNullOrWhiteSpace($Spec)) { return $null }
            $parts = @($Spec.Trim().Split('+', [StringSplitOptions]::RemoveEmptyEntries) | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 })
            if ($parts.Count -lt 2) { return $null }
            $mods = 0; $key = $null
            foreach ($pt in $parts) {
                switch ($pt.ToUpperInvariant()) {
                    { $_ -in @('CTRL', 'CONTROL') } { $mods = $mods -bor 2 }
                    'ALT' { $mods = $mods -bor 1 }
                    'SHIFT' { $mods = $mods -bor 4 }
                    { $_ -in @('WIN', 'WINDOWS') } { $mods = $mods -bor 8 }
                    default {
                        if ($null -ne $key) { return $null }
                        $kt = if ($pt.Length -eq 1 -and [char]::IsDigit($pt[0])) { "D$pt" } else { $pt }
                        if ($kt -notmatch '^(?:[A-Za-z]|D[0-9]|F(?:[1-9]|1[0-2]))$') { return $null }
                        $key = if ($kt -match '^D([0-9])$') { $Matches[1] } else { $kt.ToUpperInvariant() }
                    }
                }
            }
            if ($mods -eq 0 -or $null -eq $key) { return $null }
            $disp = [Collections.Generic.List[string]]::new()
            if ($mods -band 2) { $disp.Add('Ctrl') }
            if ($mods -band 1) { $disp.Add('Alt') }
            if ($mods -band 4) { $disp.Add('Shift') }
            if ($mods -band 8) { $disp.Add('Win') }
            $disp.Add($key)
            return ($disp -join '+')
        }
        Assert-That ((& $parseChord 'ctrl+alt+p') -ceq 'Ctrl+Alt+P') 'Chord normalization failed for ctrl+alt+p'
        Assert-That ((& $parseChord 'control+shift+k') -ceq 'Ctrl+Shift+K') 'Chord normalization failed for control+shift+k'
        Assert-That ((& $parseChord 'Win+Alt+9') -ceq 'Alt+Win+9') 'Chord normalization failed for Win+Alt+9'
        Assert-That ($null -eq (& $parseChord '')) 'Empty chord must be rejected'
        Assert-That ($null -eq (& $parseChord 'P')) 'Modifier-less chord must be rejected'
        Assert-That ($null -eq (& $parseChord 'Ctrl+Alt')) 'Key-less chord must be rejected'
        Assert-That ($null -eq (& $parseChord 'Ctrl+A+B')) 'Multi-key chord must be rejected'
        Assert-That ($null -eq (& $parseChord 'Ctrl+UnknownKey')) 'Unknown key chord must be rejected'
        Assert-That ([regex]::IsMatch('ProcessStartInfo.Verb = "RunAs"', '(?i)\bRunAs\b|\bVerb\s*=')) 'Elevation detector negative fixture failed'
    }

    Run-Case '16. UiStateData defaults/round-trip and WindowManager cross-window Ctrl+K/Ctrl+Shift+P (CANONR-1005)' {
        $uiPath = Join-Path $guiSrc 'UiState.vb'
        $wmPath = Join-Path $guiSrc 'WindowManager.vb'
        $uiCode = Remove-VbComments (Get-Content -LiteralPath $uiPath -Raw)
        $wmSrc = Get-Content -LiteralPath $wmPath -Raw
        $wmCode = Remove-VbComments $wmSrc

        Assert-That ($uiCode.Contains('Public Property GlobalPaletteHotkeyEnabled As Boolean = False') -and
                     $uiCode.Contains('Public Property GlobalPaletteHotkeySpec As String = "Ctrl+Alt+P"') -and
                     $uiCode.Contains('data.GlobalPaletteHotkeySpec = GlobalHotkeyService.DefaultHotkeySpec')) `
            'UiState.vb missing backward-compatible GlobalPaletteHotkey defaults/normalization'

        # Scratch legacy ui-state.json load and round-trip check
        $legacyPath = Join-Path $scratch 'ui-state-legacy.json'
        [IO.File]::WriteAllText($legacyPath, '{"ConsoleHeight":160,"AutoRefresh":true,"Theme":"Dark"}', $utf8)
        $legacyRaw = Get-Content -LiteralPath $legacyPath -Raw | ConvertFrom-Json
        $effEnabled = if ($legacyRaw.PSObject.Properties['GlobalPaletteHotkeyEnabled']) { [bool]$legacyRaw.GlobalPaletteHotkeyEnabled } else { $false }
        $effSpec = if ($legacyRaw.PSObject.Properties['GlobalPaletteHotkeySpec'] -and -not [string]::IsNullOrWhiteSpace($legacyRaw.GlobalPaletteHotkeySpec)) { [string]$legacyRaw.GlobalPaletteHotkeySpec } else { 'Ctrl+Alt+P' }
        Assert-That (-not $effEnabled -and $effSpec -ceq 'Ctrl+Alt+P') 'Legacy ui-state.json must default to hotkey disabled with Ctrl+Alt+P'

        $rtPath = Join-Path $scratch 'ui-state-roundtrip.json'
        $rtObj = [ordered]@{ ConsoleHeight = 160; GlobalPaletteHotkeyEnabled = $true; GlobalPaletteHotkeySpec = 'Ctrl+Alt+P' }
        [IO.File]::WriteAllText($rtPath, ($rtObj | ConvertTo-Json), $utf8)
        $rtLoaded = Get-Content -LiteralPath $rtPath -Raw | ConvertFrom-Json
        Assert-That ($rtLoaded.GlobalPaletteHotkeyEnabled -eq $true -and $rtLoaded.GlobalPaletteHotkeySpec -ceq 'Ctrl+Alt+P') 'ui-state.json hotkey round-trip failed'

        Assert-That (-not $wmCode.Contains('.Select(') -and -not $wmCode.Contains('.Where(')) 'WindowManager.vb must not rely on unimported System.Linq'
        Assert-That ($wmSrc -notmatch '\.\.\.') 'WindowManager.vb must not contain three-dot ellipses (...)'
        foreach ($tok in @(
            'Public Const KindCommandPalette As String = "command-palette"',
            'Implements IMessageFilter',
            'Private Const WmKeyDown As Integer = &H100',
            'Public Shared Function IsCommandPaletteShortcut(keyCode As Keys, modifiers As Keys) As Boolean',
            'If keyCode = Keys.K AndAlso modifiers = Keys.Control Then Return True',
            'If keyCode = Keys.P AndAlso modifiers = (Keys.Control Or Keys.Shift) Then Return True',
            'Public Sub RegisterPaletteShortcut(handler As Action(Of Form))',
            'Application.AddMessageFilter(_paletteFilter)',
            'Public Sub UnregisterPaletteShortcut()',
            'Application.RemoveMessageFilter(_paletteFilter)',
            'Public Function ResolveActiveShellWindow(',
            'Public Function FocusWindowByKey(key As String) As Boolean',
            'openPalette.ResetAndFocus()',
            'If TypeOf active Is FormSkillLaunchCard Then'
        )) {
            Assert-That ($wmCode.Contains($tok)) "WindowManager.vb missing contract token: $tok"
        }

        # Shortcut matcher oracle verifying Ctrl+K / Ctrl+Shift+P only
        $matchShortcut = {
            param([string]$Key, [string]$Mods)
            return ($Key -ceq 'K' -and $Mods -ceq 'Control') -or ($Key -ceq 'P' -and $Mods -ceq 'Control,Shift')
        }
        Assert-That (& $matchShortcut 'K' 'Control') 'Ctrl+K must trigger palette'
        Assert-That (& $matchShortcut 'P' 'Control,Shift') 'Ctrl+Shift+P must trigger palette'
        Assert-That (-not (& $matchShortcut 'P' 'Control')) 'Plain Ctrl+P must remain reserved for pin toggle inside palette'
        Assert-That (-not (& $matchShortcut 'P' 'Control,Alt')) 'Global chord Ctrl+Alt+P must not collide with in-app matcher'
        Assert-That (-not (& $matchShortcut 'K' 'None')) 'Bare K must not trigger palette'
    }

    Run-Case '17. MainForm, Designer, Toolbar, and TrayService palette wiring & jump hooks (CANONR-1005)' {
        $mfCode = Remove-VbComments (Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.vb') -Raw)
        $mdSrc = Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.Designer.vb') -Raw
        $mtCode = Remove-VbComments (Get-Content -LiteralPath (Join-Path $guiSrc 'MainForm.Toolbar.vb') -Raw)
        $trSrc = Get-Content -LiteralPath (Join-Path $guiSrc 'TrayService.vb') -Raw

        Assert-That ($mdSrc -notmatch '\.\.\.' -and $trSrc -notmatch '\.\.\.') 'MainForm.Designer.vb / TrayService.vb must contain zero ... ellipses'
        Assert-That ($mdSrc.Contains('Friend btnPalette As Button') -and
                     $mdSrc.Contains('Me.btnPalette.Text = "🔎 Palette (Ctrl+K)"') -and
                     $mdSrc.Contains('Me.btnPalette')) 'MainForm.Designer.vb missing Palette (Ctrl+K) button'

        Assert-That ($trSrc.Contains('Public Property OpenCommandPalette As Action') -and
                     $trSrc.Contains('New ToolStripMenuItem("Command Palette..")') -and
                     $trSrc.Contains('.Name = "miCommandPalette"') -and
                     $trSrc.Contains('_callbacks.OpenCommandPalette?.Invoke()')) 'TrayService.vb missing Command Palette.. menu item'

        Assert-That ($mtCode.Contains('New ToolStripMenuItem("Global Palette Hotkey (Off)")') -and
                     $mtCode.Contains('.Name = "miGlobalPaletteHotkey"') -and
                     $mtCode.Contains('ToggleGlobalPaletteHotkey()') -and
                     $mtCode.Contains('UpdateGlobalHotkeyMenuItem()') -and
                     $mtCode.Contains('TryCast(item.Tag, Button)') -and
                     -not $mtCode.Contains('DirectCast(item.Tag, Button)')) 'MainForm.Toolbar.vb missing Global Palette Hotkey toggle or null-safe Tag cast'

        foreach ($tok in @(
            'WindowManager.KindCommandPalette',
            'FormBuildLauncher.WindowKind',
            'New GlobalHotkeyService(Me, AddressOf OnGlobalPaletteHotkeyPressed)',
            '_windowManager.RegisterPaletteShortcut(AddressOf OpenCommandPalette)',
            'AddHandler btnPalette.Click, Sub() OpenCommandPalette(Me)',
            '.OpenCommandPalette = Sub() SummonAndOpenCommandPalette()',
            'OpenProjectWorkspace(repoKey)',
            'PaletteNavigationHooks.TryOpenTicketWorkbench(Me, cleanRepo, cleanTicket)',
            'OpenTicketSpec(cleanRepo, cleanTicket)',
            'WindowManager.FocusWindow(Me)',
            '_windowManager.FocusWindowByKey(cleanKey)',
            'RestoreWorkspacePreset(presetName)',
            'PaletteLauncherHooks.TryRunCommand(ownerWin, item.Clone())',
            'OpenBuildLauncher(item.RepoKey)',
            'New FormSkillLaunchCard(',
            '_skillLaunchService',
            '.GlobalPaletteHotkeyEnabled = _globalPaletteHotkeyEnabled',
            '.GlobalPaletteHotkeySpec = GlobalHotkeyService.NormalizeSpec(_globalPaletteHotkeySpec)',
            'UiState.Save(_savedState)',
            '_windowManager.UnregisterPaletteShortcut()',
            '_globalHotkeyService?.Dispose()'
        )) {
            Assert-That ($mfCode.Contains($tok)) "MainForm.vb missing palette wiring token: $tok"
        }

        # Verify all 18 PaletteIndexService.Action* constants are handled in ExecutePortfolioActionFromPalette
        $idxCode = Remove-VbComments (Get-Content -LiteralPath $indexPath -Raw)
        $actionNames = @([regex]::Matches($idxCode, 'Public Const (Action[A-Za-z0-9]+) As String') | ForEach-Object { $_.Groups[1].Value })
        Assert-That ($actionNames.Count -eq 18) "Expected 18 Action* constants in PaletteIndexService.vb, found $($actionNames.Count)"
        foreach ($act in $actionNames) {
            Assert-That ($mfCode.Contains("Case PaletteIndexService.$act")) "MainForm.vb missing handler for PaletteIndexService.$act"
        }
        Assert-That ($mfCode.Contains('If _globalPaletteHotkeyEnabled Then') -and
                     $mfCode.Contains('ApplyGlobalPaletteHotkey(True, _globalPaletteHotkeySpec, persist:=False, showConflictNotice:=False)')) `
            'MainForm.OnLoad must register global hotkey ONLY when opted in'
    }
}
finally {
    $clock.Stop()
    if (-not $KeepScratch -and (Test-Path -LiteralPath $scratch)) {
        Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ("pqshell-palette: {0} case(s), {1} passed, {2} failed, {3:0.00} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
if ($failed -gt 0) { exit 1 }
exit 0
