# Temporary repository: declarations, plan boundaries, exclusions, pairing and profile isolation.
# Exit 0 on success, 1 on any failed assertion.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../harness/locks/agent-lock.ps1"
$before = Get-SzaProfile
$table = $script:AgentLockDomainTable
. "$PSScriptRoot/../harness/locks/ticket-domains.ps1"
$repo = [IO.Directory]::CreateTempSubdirectory('ticket-domains-').FullName
$spec = Join-Path $repo 'ticket.md'
function Assert-Claim($case, $body, $expected, $build = '') {
    Set-Content -LiteralPath $spec -Value $body
    $claim = Resolve-SzaTicketLockDomains -RepoPath $repo -SpecPath 'ticket.md'
    if ($claim.exclusive -ne ($expected -eq 'Code') -or ($claim.domains -join ',') -ne $expected -or
        ($claim.buildDomains -join ',') -ne $build -or $claim.domains -isnot [array] -or $claim.buildDomains -isnot [array]) {
        throw "$case expected $expected / $build, got $($claim | ConvertTo-Json -Compress)"
    }
    "PASS $case"
}
try {
    $rank = 0
    $domains = foreach ($name in 'Code.A','Code.B','Code.Scripts','Code.Canon','Build.A','Build.B','Build.Scripts','Build.Canon') {
        @{name=$name; type=$name.Split('.')[0]; rank=++$rank}
    }
    $rules = @(@{pattern='^a/';domain='Code.A'},@{pattern='^b/';domain='Code.B'},
        @{pattern='^tools/';domain='Code.Scripts'},@{pattern='^docs/';domain='Code.Canon'})
    @{locks=@{domains=$domains;pathRules=$rules};paths=@{specsDir='tasks';specArchiveDir='archive'}} |
        ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $repo '.sza-profile.json')
    Assert-Claim header '**Domains:** Code.B, Code.A' 'Code.A,Code.B' 'Build.A,Build.B'
    Assert-Claim none '**Domains:** none' ''
    Assert-Claim bare '**Domains:** Code' Code
    Assert-Claim invalid '**Domains:** Code.Missing' Code
    Assert-Claim limit (("x`n"*39)+'**Domains:** Code.A') Code.A Build.A
    Assert-Claim late (("x`n"*40)+'**Domains:** Code.A') Code
    Assert-Claim quotedHeader "## 0. Request`n**Domains:** none" Code
    Assert-Claim extensionless '**Files touched:** a/file.cs other/Makefile' Code
    Assert-Claim empty '' Code
    Assert-Claim prose 'Fix a/foo.kt' Code
    Assert-Claim boundaries "## 0. Request`n**Files touched:** b/no.kt`n## Plan`na\yes.kt`n## Last Audit`n**Files touched:** b/no.kt" Code.A Build.A
    Assert-Claim inline "## Tactical Plan`n- a/x.kt, b/y.kt" 'Code.A,Code.B' 'Build.A,Build.B'
    Assert-Claim planOnly '**Files touched:** PLAN/task.md' ''
    Assert-Claim custom '**Files touched:** tasks/task.md' ''
    Assert-Claim tooling "## Files Touched`ntools/x.ps1 docs/file.md" 'Code.Scripts,Code.Canon'
    Assert-Claim unknown '**Files touched:** a/x.kt unknown/x.kt' Code
    Assert-Claim shared "**Domains:** Code.A`n## Plan`na/build.gradle.kts" Code
    Assert-Claim mismatch "**Domains:** none`n## Plan`na/x.kt" Code
    Assert-Claim traversal '**Files touched:** a/../b/x.kt' Code
    foreach ($path in ('a/build.gradle a/settings.gradle.kts gradle.properties libs.versions.toml pom.xml a/x.sln a/y.csproj Directory.Build.props package.json package-lock.json go.mod go.sum Cargo.toml Cargo.lock AndroidManifest.xml Package.appxmanifest a/strings.xml a/x.resx a/i18n/en.json locales/en.txt docs/DOCUMENT_REGISTRY.jsonl docs/DOCS_MAP.md .sza-profile.json .sza-canon.json CANON_VERSION history.json hooks/hooks.json hooks/agy-hook.cjs tools/rules-size-budget.json' -split ' ')) {
        if (!(Test-SzaSharedExcludedPath $path)) { throw "Missed $path" }
    }
    'PASS exclusion families'
    $folder = [IO.Directory]::CreateDirectory((Join-Path $repo 'ticket')).FullName
    Set-Content "$folder/INDEX.md" '`a/file.cs`'
    Set-Content "$folder/PHASE_01__edit.md" "- b/new.cs`n## Last Audit`nunknown/old.cs"
    Set-Content "$folder/notes.md" 'unknown/notes.cs'
    Assert-Claim folder '## 0. Owner request' 'Code.A,Code.B' 'Build.A,Build.B'
    if (![object]::ReferenceEquals($before,(Get-SzaProfile)) -or ![object]::ReferenceEquals($table,$script:AgentLockDomainTable)) {
        throw 'Caller profile or table replaced'
    }
    'PASS profile isolation'
} finally {
    [IO.Directory]::Delete($repo,$true)
}
