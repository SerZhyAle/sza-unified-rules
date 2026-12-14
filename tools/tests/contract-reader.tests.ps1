#requires -Version 7.0
<# Replay generated catalog vectors and registry-reader negatives. Codes: 0 pass, 1 fail, 2 unavailable. #>
[CmdletBinding()]
param(
    [string]$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),
    [string]$CatalogRoot,
    [string]$ExportDirectory
)
$ErrorActionPreference = 'Stop'
$run = 0
$failed = 0
$savedRoot = $env:SZA_PROJECT_ROOT
$savedProfile = $env:SZA_PROFILE_PATH
function Assert-That([bool]$Condition, [string]$Reason) { if (-not $Condition) { throw $Reason } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    try { & $Body; "OK $Name" }
    catch { $script:failed++; "FAIL $Name - $($_.Exception.Message)" }
}
# Source files are fingerprinted with CRLF read as LF: the same file checked out under a different
# autocrlf setting - which is how an installed plugin copy differs from the working tree - is the same
# source (the core digest normalizes newlines for the same reason, RULE-DELIVERY rule 3).
function Get-TextHash([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $normalized = [System.Text.Encoding]::Latin1.GetBytes([System.Text.Encoding]::Latin1.GetString($bytes).Replace("`r`n", "`n"))
    [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::HashData($normalized)).Replace('-', '')
}
function Invoke-Child([string]$Path, [string[]]$Arguments) {
    $output = & pwsh -NoProfile -File $Path @Arguments 2>&1 | Out-String
    [pscustomobject]@{ code = $LASTEXITCODE; output = $output.Trim() }
}
function Write-Json([string]$Path, $Value) {
    $Value | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $Path -Encoding utf8
}
function ConvertTo-PluginVersion([string]$CanonVersion) {
    if ($CanonVersion -notmatch '^(\d{4})\.(\d{2})\.(\d{2})\.(\d+)$') { throw "Invalid CANON_VERSION: $CanonVersion" }
    return "$($Matches[1]).$([int]$Matches[2])$($Matches[3]).$($Matches[4])"
}
try {
    $contractVersions = @{ 'REPO-STAMP' = '0.14'; 'HARNESS-PROFILE' = '0.28'; 'RULE-DELIVERY' = '0.13' }
    $deliveryRecord = [ordered]@{
        rung = 4
        description = 'Recorded real installed-plugin delivery (RULE-DELIVERY rules 1 and 2)'
        rows = @(
            [ordered]@{
                recordedOn = '2026-10-26'
                ticket = 'S0012'
                commit = 'd4d69229511e2069d7d65ae592f971cd257221da'
                command = 'claude plugin update sza@sza-unified-rules; pwsh -NoProfile -File tools/tests/verify-delivery.ps1 -IncludeHarness'
                sourceRecord = 'docs/PROGRESS_CONTRACT-DELIVERY-S0012.md'
                before = [ordered]@{
                    canonVersion = '2026.10.21.2'
                    pluginVersion = '2026.1021.2'
                    coreDigest = 'sha256:a68993630be3f1748d7d9be44540c2b2301dc5bd737e8ec1e058dfcc1b3c5d35'
                    readerEquality = '0 of 8'
                    verdict = 'NOT DELIVERED'
                    exitCode = 1
                }
                after = [ordered]@{
                    canonVersion = '2026.10.26.1'
                    pluginVersion = '2026.1026.1'
                    coreDigest = 'sha256:bfa85c0bf9bdb08e8d1d1aa6f2d12904b3ea2a745e9ba05df30aea1014b8a071'
                    readerEquality = '8 of 8'
                    verdict = 'DELIVERED'
                    exitCode = 0
                }
            }
        )
    }
    $lifecycleSkill = 'skills/spec-to-audit/SKILL.md'
    $sources = @('tools/check-compliance.ps1', 'tools/harness/_profile.ps1', 'tools/lib/schema-carrier.ps1',
        'tools/lib/registry-tables.ps1', 'tools/check-contracts.ps1', 'tools/contract-lag.ps1',
        'templates/.sza-canon.json', 'tools/tests/contract-reader.tests.ps1', $lifecycleSkill)
    foreach ($file in $sources) {
        if (-not (Test-Path (Join-Path $SourceRoot $file))) { throw "Missing prerequisite: $file" }
    }
    $skillText = Get-Content -LiteralPath (Join-Path $SourceRoot $lifecycleSkill) -Raw
    $unattended = [regex]::Match($skillText, '(?ms)^## Unattended pass[^\r\n]*\r?\n(.*?)(?=^## |\z)').Groups[1].Value
    Assert-That ($unattended -match 'commands\.compileCheck' -and $unattended -match 'no compile command') 'Unattended guidance lost the compile gate'
    $scratch = Join-Path $PSScriptRoot ('../../temp/S0011_contract-reader-follow-up/readers-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $scratch | Out-Null
    $env:SZA_PROFILE_PATH = $null
    $gate = Join-Path $SourceRoot 'tools/check-compliance.ps1'
    $profile = Join-Path $SourceRoot 'tools/harness/_profile.ps1'
    $loader = Join-Path $scratch 'load.ps1'
    @'
param($Harness)
$ErrorActionPreference = 'Stop'
try { . $Harness; Get-SzaProfile | ConvertTo-Json -Depth 30 -Compress; exit 0 }
catch { Write-Output $_.Exception.Message; exit 2 }
'@ | Set-Content $loader
    $digestRun = Invoke-Child $gate @('-PrintDigest')
    Assert-That ($digestRun.code -eq 0 -and $digestRun.output -match 'sha256:[0-9a-f]{64}') 'Digest unavailable'
    $digest = $Matches[0]
    if ($CatalogRoot) {
        $vectorDir = Join-Path $CatalogRoot 'rule-adoption/vectors'
        $manifest = Get-Content (Join-Path $vectorDir 'manifest.json') -Raw | ConvertFrom-Json
        foreach ($id in $contractVersions.Keys) {
            Assert-That ($manifest.contracts.$id -eq $contractVersions[$id]) "Stale catalog version for $id"
        }
        Assert-That ($manifest.files.Count -eq 3 -and $manifest.sources.Count -eq $sources.Count) 'Incomplete artifact manifest'
        foreach ($entry in $manifest.files) {
            Assert-That ($entry.path -in @('reader-cases.json', 'reader-verdicts.json', 'delivery-record.json')) 'Unexpected vector artifact path'
            Assert-That ((Get-FileHash (Join-Path $vectorDir $entry.path) -Algorithm SHA256).Hash -eq $entry.sha256) "Vector hash mismatch: $($entry.path)"
        }
        Assert-That ($manifest.PSObject.Properties.Name -contains 'sourceHash') 'Manifest predates newline-normalized source hashes; regenerate artifacts with the owner implementation'
        foreach ($entry in $manifest.sources) {
            Assert-That ($entry.path -in $sources) 'Unexpected source artifact path'
            Assert-That ((Get-TextHash (Join-Path $SourceRoot $entry.path)) -eq $entry.sha256) "Source hash mismatch: $($entry.path); regenerate artifacts with the owner implementation"
        }
        $cases = @(Get-Content (Join-Path $vectorDir 'reader-cases.json') -Raw | ConvertFrom-Json -AsHashtable)
        Assert-That ($cases.Count -ge 53) 'Incomplete catalog reader cases'
        $expectedVerdicts = @(Get-Content (Join-Path $vectorDir 'reader-verdicts.json') -Raw | ConvertFrom-Json)
        Assert-That ($expectedVerdicts.Count -eq $cases.Count) 'Incomplete observed verdicts'
        $catalogDelivery = Get-Content (Join-Path $vectorDir 'delivery-record.json') -Raw | ConvertFrom-Json
    } else {
        $cases = [System.Collections.Generic.List[object]]::new()
        foreach ($kind in @('stamp', 'profile')) {
            $key = if ($kind -eq 'stamp') { 'schemaVersion' } else { 'version' }
            foreach ($carrier in @('absent', '1', '1.0', '1.999999999999999999999', '2.0', '999999999999999999.0', '0.9', 'bad', '01.0', '1.0.1', '', $null, 1)) {
                $inputData = @{}
                if ($carrier -cne 'absent') { $inputData[$key] = $carrier }
                if ($kind -eq 'profile') { $inputData['future'] = 42; $inputData['modules'] = @{ names = @() }; $inputData['paths'] = @{ changelog = $null } }
                $accepted = $carrier -in @('absent', '1', '1.0', '1.999999999999999999999') -and $carrier -is [string]
                $type = if ($null -eq $carrier) { 'null' } else { $carrier.GetType().Name }
                $cases.Add(@{ name = "$kind carrier [$carrier] ($type)"; kind = $kind; input = $inputData; accepted = $accepted })
            }
            foreach ($raw in @('null', '[]', 'false', '"text"')) {
                $cases.Add(@{ name = "$kind non-object $raw"; kind = $kind; input = @{}; raw = $raw; accepted = $false })
            }
        }
        $cases.Add(@{ name = 'unknown role and unknown key'; kind = 'stamp'; input = @{ role = 'prodcut'; future = 42 }; accepted = $true; unknownRole = $true })
        $cases.Add(@{ name = 'maximal stamp'; kind = 'stamp'; input = (Get-Content (Join-Path $SourceRoot 'templates/.sza-canon.json') -Raw | ConvertFrom-Json -AsHashtable); accepted = $true; maximal = $true })
        foreach ($age in @('old', 'reconciled', 'unknown')) {
            $cases.Add(@{ name = "delivery age $age"; kind = 'stamp'; input = @{}; accepted = $true; age = $age })
        }
        # S0040 (HARNESS-PROFILE 0.15, rule 11): the optional compile-only command and its absence have
        # explicit meanings, and the default unattended prompt names the key in both cases.
        $cases.Add(@{ name = 'profile commands.compileCheck declared'; kind = 'profile'; accepted = $true; compileCheck = $true;
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null }; commands = @{ compileCheck = 'pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Build modern' } } })
        $cases.Add(@{ name = 'profile commands.compileCheck absent'; kind = 'profile'; accepted = $true; compileCheck = $false;
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null } } })
        # S0041 (HARNESS-PROFILE 0.16, rule 12): the optional robot effort map and its absence. A declared
        # object merges key by key over the shipped default (rule 3), so one declared model overrides that
        # alias alone and the other two keep the shipped values; the shipped default argsTemplate carries
        # --effort {effort} in both cases, dropped when no effort resolves.
        $cases.Add(@{ name = 'profile runner.effortByModel declared'; kind = 'profile'; accepted = $true; effortByModel = $true;
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null }; runner = @{ effortByModel = @{ sonnet = 'high' } } } })
        $cases.Add(@{ name = 'profile runner.effortByModel absent'; kind = 'profile'; accepted = $true; effortByModel = $false;
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null } } })
        $cases.Add(@{ name = 'profile runner.passCeiling partial override'; kind = 'profile'; accepted = $true; ceiling = 'partial';
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null }; runner = @{ passCeiling = @{ minutes = 2.5 } } } })
        $cases.Add(@{ name = 'profile runner.passCeiling disabled'; kind = 'profile'; accepted = $true; ceiling = 'disabled';
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = $null }; runner = @{ passCeiling = $null } } })
        $cases.Add(@{ name = 'profile runner.passCeiling malformed usd'; kind = 'profile'; accepted = $false; refusal = 'runner.passCeiling.usd';
            input = @{ runner = @{ passCeiling = @{ usd = '15' } } } })
        # Rung 6 (HARNESS-PROFILE 0.11/0.12, rule 2 + 2026-10-17 amendment): a repository with no profile
        # resolves paths.changelog from the stamp per ledgerShape without writing anything; an explicit profile value wins.
        $cases.Add(@{ name = 'no-profile ledgerShape 1'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = '1'; ledgerFile = 'CHANGELOG.md' }; expectedChangelog = 'dev/CHANGELOG.md' })
        $cases.Add(@{ name = 'no-profile ledgerShape 2 default'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = '2' }; expectedChangelog = 'dev/CHANGELOG.md' })
        $cases.Add(@{ name = 'no-profile ledgerShape 2 ledgerFile'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = '2'; ledgerFile = 'dev/DEV_LOG.md' }; expectedChangelog = 'dev/DEV_LOG.md' })
        $cases.Add(@{ name = 'no-profile ledgerShape 3'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = '3'; ledgerFile = 'docs/INVENTORY.md' }; expectedChangelog = 'dev/CHANGELOG.md' })
        $cases.Add(@{ name = 'no-profile ledgerShape 4'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = '4' }; expectedChangelog = '' })
        $cases.Add(@{ name = 'no-profile ledgerShape none'; kind = 'no-profile'; accepted = $true;
            stamp = @{ ledgerShape = 'none' }; expectedChangelog = '' })
        $cases.Add(@{ name = 'profile paths.changelog overrides stamp'; kind = 'profile'; accepted = $true;
            stamp = @{ ledgerShape = '4' }; expectedChangelog = 'dev/CUSTOM_LOG.md';
            input = @{ future = 42; modules = @{ names = @() }; paths = @{ changelog = 'dev/CUSTOM_LOG.md' } } })
    }
    $observed = [System.Collections.Generic.List[object]]::new()
    foreach ($case in $cases) {
        Test-Case $case.name {
            $root = Join-Path $scratch "case-$run"
            New-Item -ItemType Directory $root | Out-Null
            $env:SZA_PROJECT_ROOT = $root
            $stamp = @{ canon = @{ version = '2026.01.01.1'; coreDigest = $digest; model = 'reference' }; overlay = @(); ledgerShape = 'none'; role = 'canon-home' }
            if ($case.ContainsKey('stamp') -and $null -ne $case.stamp) {
                foreach ($k in $case.stamp.Keys) { $stamp[$k] = $case.stamp[$k] }
            }
            if ($case.kind -eq 'stamp') {
                foreach ($k in $case.input.Keys) { $stamp[$k] = $case.input[$k] }
                if ($case.maximal) { $stamp.canon.coreDigest = $digest }
            } elseif ($case.kind -eq 'profile') { Write-Json (Join-Path $root '.sza-profile.json') $case.input }
            if ($case.age) {
                $stamp.canon.coreDigest = 'sha256:old'
                $stamp.role = 'portfolio'   # canon-home owes no staleness finding (REPO-STAMP 0.14); the age cases need another role
                if ($case.age -ne 'unknown') { $stamp.canon.adoptedOn = '2000-01-01' }
                if ($case.age -eq 'reconciled') { $stamp.canon.reconciledOn = (Get-Date).ToString('yyyy-MM-dd') }
            }
            Write-Json (Join-Path $root '.sza-canon.json') $stamp
            if ($case.raw) {
                $fileName = if ($case.kind -eq 'stamp') { '.sza-canon.json' } else { '.sza-profile.json' }
                $case.raw | Set-Content (Join-Path $root $fileName)
            }
            if ($case.kind -eq 'stamp') {
                $result = Invoke-Child $gate @('-RepoRoot', $root, '-Json')
                Assert-That ($result.code -ne 2) $result.output
                $findings = @(($result.output | ConvertFrom-Json).findings)
                $refusals = @($findings | Where-Object { $_.id -eq 'SZA-CANON02' -and $_.message -match 'REPO-STAMP' })
                Assert-That (($refusals.Count -eq 0) -eq [bool]$case.accepted) $result.output
                if (-not $case.accepted) { Assert-That ($findings.Count -eq 1 -and $refusals[0].message -match 'update') 'Refusal applied partial checks or omitted update remedy' }
                if ($case.unknownRole) {
                    Assert-That (@($findings | Where-Object id -eq 'SZA-CANON08').Count -eq 1) 'Missing role diagnostic'
                    Assert-That (@($findings | Where-Object id -eq 'SZA-CANON04').Count -eq 1) 'Unknown role bypassed product overlay check'
                }
                if ($case.age) {
                    $ageFinding = @($findings | Where-Object id -eq 'SZA-CANON03')
                    $expected = 'warn'   # RULE-DELIVERY 0.13: a differing digest is a warning at any age
                    Assert-That ($ageFinding.Count -eq 1 -and $ageFinding[0].severity -eq $expected) $result.output
                }
                # The harness's stamp reader must refuse before deriving even an explicit path.
                $loaded = Invoke-Child $loader @($profile)
                Assert-That (($loaded.code -eq 0) -eq [bool]$case.accepted) $loaded.output
            } elseif ($case.kind -eq 'no-profile') {
                $result = Invoke-Child $loader @($profile)
                Assert-That ($result.code -eq 0) $result.output
                $p = $result.output | ConvertFrom-Json
                Assert-That ([string]$p.paths.changelog -ceq [string]$case.expectedChangelog) "Expected paths.changelog '$($case.expectedChangelog)', got '$($p.paths.changelog)'"
            } else {
                $result = Invoke-Child $loader @($profile)
                Assert-That (($result.code -eq 0) -eq [bool]$case.accepted) $result.output
                if ($case.accepted) {
                    $p = $result.output | ConvertFrom-Json
                    switch ($case.ceiling) {
                        'partial' { Assert-That ($p.runner.passCeiling.minutes -eq 2.5 -and $p.runner.passCeiling.usd.hard -eq 15 -and $p.runner.passCeiling.usd.light -eq 10) 'Partial ceiling did not merge' }
                        'disabled' { Assert-That ($null -eq $p.runner.passCeiling) 'Null ceiling did not disable both limits' }
                        # HARNESS-PROFILE 0.26: usd by level, light 10, medium 10, hard 15.
                        default { Assert-That ($p.runner.passCeiling.minutes -eq 45 -and $p.runner.passCeiling.usd.light -eq 10 -and $p.runner.passCeiling.usd.medium -eq 10 -and $p.runner.passCeiling.usd.hard -eq 15) 'Pass ceiling defaults changed' }
                    }
                    if ($case.ContainsKey('expectedChangelog')) {
                        Assert-That ($p.modules.names.Count -eq 0 -and [string]$p.paths.changelog -ceq [string]$case.expectedChangelog -and $p.future -eq 42) 'Explicit paths.changelog override failed'
                    } else {
                        Assert-That ($p.modules.names.Count -eq 0 -and $null -eq $p.paths.changelog -and $p.future -eq 42) 'Payload replacement changed'
                    }
                    Assert-That ([string]$p.runner.promptTemplate -match '^/sza:spec-to-audit .*"Unattended pass"') 'Default prompt no longer points to the unattended guidance'
                    if ($case.compileCheck) {
                        Assert-That ([string]$p.commands.compileCheck -ceq 'pwsh -NoProfile -File tools/Invoke-Tests.ps1 -Build modern' -and
                            $null -ne $p.commands.statusCommands.Implemented -and $null -ne $p.commands.aliases) 'commands.compileCheck declared case wrong'
                    } else {
                        Assert-That ([string]$p.commands.compileCheck -ceq '') 'commands.compileCheck absence does not read as declared-none'
                    }
                    # S0041: the effort map, declared or absent, reads beside the shipped default, and
                    # the shipped template carries the substitution the map fills.
                    Assert-That (@([string[]]$p.runner.argsTemplate) -contains '--effort' -and
                        @([string[]]$p.runner.argsTemplate) -contains '{effort}') 'the shipped template lost --effort {effort}'
                    if ($case.effortByModel) {
                        Assert-That ([string]$p.runner.effortByModel.sonnet -ceq 'high' -and
                            [string]$p.runner.effortByModel.opus -ceq 'medium' -and
                            [string]$p.runner.effortByModel.haiku -ceq 'xhigh') 'the declared effort map did not merge over the shipped default'
                    } else {
                        Assert-That ([string]$p.runner.effortByModel.sonnet -ceq 'xhigh' -and
                            [string]$p.runner.effortByModel.haiku -ceq 'xhigh' -and
                            [string]$p.runner.effortByModel.opus -ceq 'medium') 'the shipped effort default is wrong'
                    }
                } else {
                    $refusal = if ($case.refusal) { '^sza-profile: ' + [regex]::Escape($case.refusal) } else { '^HARNESS-PROFILE:.*update' }
                    Assert-That ($result.output -match $refusal -and $result.output -notmatch '"paths"') $result.output
                }
            }
            Assert-That (-not (Test-Path (Join-Path $root 'dev'))) 'Reader wrote data'
            $obs = [ordered]@{ name = $case.name; accepted = [bool]$case.accepted; result = 'PASS'; writes = 0 }
            if ($case.ContainsKey('expectedChangelog')) { $obs['changelog'] = [string]$p.paths.changelog }
            $observed.Add($obs)
        }
    }
    $activeDelivery = if ($CatalogRoot) { $catalogDelivery } else { $deliveryRecord }
    Test-Case 'recorded delivery row (rung 4)' {
        Assert-That ($activeDelivery.rung -eq 4) 'Delivery record rung must be 4'
        $rows = @($activeDelivery.rows)
        Assert-That ($rows.Count -ge 1) 'Delivery record has no rows'
        foreach ($row in $rows) {
            Assert-That (-not [string]::IsNullOrWhiteSpace([string]$row.recordedOn)) 'Missing recordedOn'
            Assert-That ((ConvertTo-PluginVersion $row.before.canonVersion) -ceq $row.before.pluginVersion) "Before version pair does not derive: $($row.before.canonVersion) vs $($row.before.pluginVersion)"
            Assert-That ((ConvertTo-PluginVersion $row.after.canonVersion) -ceq $row.after.pluginVersion) "After version pair does not derive: $($row.after.canonVersion) vs $($row.after.pluginVersion)"
            Assert-That ($row.before.pluginVersion -cne $row.after.pluginVersion) 'Delivery row did not move pluginVersion'
            Assert-That ($row.before.coreDigest -match '^sha256:[0-9a-f]{64}$' -and $row.after.coreDigest -match '^sha256:[0-9a-f]{64}$') 'Invalid coreDigest format'
            Assert-That ($row.before.coreDigest -cne $row.after.coreDigest) 'Delivery row coreDigest did not change'
            Assert-That ($row.before.verdict -ceq 'NOT DELIVERED' -and $row.after.verdict -ceq 'DELIVERED') 'Delivery verdicts unexpected'
        }
    }
    if ($CatalogRoot) {
        Test-Case 'catalog observed verdict replay' {
            Assert-That ($observed.Count -eq $expectedVerdicts.Count) 'Some catalog cases did not produce a verdict'
            for ($i = 0; $i -lt $observed.Count; $i++) {
                $a = $observed[$i]; $b = $expectedVerdicts[$i]
                Assert-That ($a.name -ceq $b.name -and $a.accepted -eq $b.accepted -and $b.result -eq 'PASS' -and $b.writes -eq 0) "Observed verdict differs: $($a.name)"
                if ($a.Contains('changelog')) {
                    Assert-That ([string]$a['changelog'] -ceq [string]$b.changelog) "Observed changelog differs: $($a.name)"
                }
            }
        }
    }
    foreach ($order in @('original', 'reordered')) {
        foreach ($expired in @($false, $true)) {
            Test-Case "registry $order expired=$expired" {
                $catalog = Join-Path $scratch "catalog-$run"
                New-Item -ItemType Directory -Force (Join-Path $catalog '_meta'), (Join-Path $catalog 'fixture') | Out-Null
                foreach ($name in @('RULES.md', 'VERSIONING.md', 'CONTRACT_TEMPLATE.md', 'PROJECT_PROMPT.md')) { 'Fixture' | Set-Content (Join-Path $catalog "_meta/$name") }
                @'
```contract
id: FIXTURE
version: 0.1
status: draft
owner: fixture
since: 2026-10-23
wire: none
consumers: fixture
artifacts: none
```
'@ | Set-Content (Join-Path $catalog 'fixture/README.md')
                $until = if ($expired) { '2000-01-01' } else { '2999-01-01' }
                $tables = @(
                    @{ heading = 'Contracts'; headers = @('Id','Folder','Version','Status','Future'); cells = @('`FIXTURE`','[`fixture/`](../fixture/README.md)','0.1','draft','unknown') },
                    @{ heading = 'Adoption'; headers = @('Contract','Product','Role','Implements','Reads','Verified','Future'); cells = @('`FIXTURE`','fixture','C','-','0.1','pending','unknown') },
                    @{ heading = 'Exceptions'; headers = @('Contract','Product','Deviation','Reason','Until','Future'); cells = @('`FIXTURE`','fixture','fixture','fixture',$until,'unknown') }
                )
                $lines = @()
                $n = 0
                foreach ($table in $tables) {
                    $n++
                    $indices = @(0..($table.headers.Count-1))
                    if ($order -eq 'reordered') { [array]::Reverse($indices) }
                    $lines += "## $n. $($table.heading)", '', ('| ' + (($indices | ForEach-Object { $table.headers[$_] }) -join ' | ') + ' |'),
                        ('| ' + (($indices | ForEach-Object { '---' }) -join ' | ') + ' |'),
                        ('| ' + (($indices | ForEach-Object { $table.cells[$_] }) -join ' | ') + ' |'), ''
                }
                $registryFile = Join-Path $catalog '_meta/REGISTRY.md'
                $lines | Set-Content $registryFile
                $result = Invoke-Child (Join-Path $SourceRoot 'tools/check-contracts.ps1') @('-CatalogRoot', $catalog, '-Json')
                # Nothing in the catalog expires (RULES.md section 7, 2026-11-16): a date in the past never turns the gate red.
                Assert-That ($result.code -eq 0) $result.output
                $findings = @($result.output | ConvertFrom-Json)
                Assert-That (@($findings | Where-Object id -eq 'CTR-EXPIRE').Count -eq 0) $result.output
                Assert-That (@($findings | Where-Object id -eq 'CTR-STALE').Count -eq 1) 'Pending column missed'
                $lag = Invoke-Child (Join-Path $SourceRoot 'tools/contract-lag.ps1') @('-CatalogRoot', $catalog, '-Json')
                Assert-That ($lag.code -eq 0) $lag.output
                $report = $lag.output | ConvertFrom-Json
                Assert-That ($report.rows.Count -eq 1 -and $report.rows[0].state -eq 'pending' -and $report.rows[0].current -eq '0.1') $lag.output
                # Missing required header is an unavailable read, never a clean empty registry.
                ($lines -replace '\bVerified\b', 'Renamed') | Set-Content $registryFile
                foreach ($script in @('tools/contract-lag.ps1', 'tools/check-contracts.ps1')) {
                    $bad = Invoke-Child (Join-Path $SourceRoot $script) @('-CatalogRoot', $catalog)
                    Assert-That ($bad.code -eq 2 -and $bad.output -match "missing 'Verified'") $bad.output
                }
            }
        }
    }
    Test-Case 'registry note size is one aggregated warning' {
        $catalog = Join-Path $scratch "catalog-$run"
        New-Item -ItemType Directory -Force (Join-Path $catalog '_meta'), (Join-Path $catalog 'fixture') | Out-Null
        foreach ($name in @('RULES.md', 'VERSIONING.md', 'CONTRACT_TEMPLATE.md', 'PROJECT_PROMPT.md')) { 'Fixture' | Set-Content (Join-Path $catalog "_meta/$name") }
        @('```contract', 'id: FIXTURE', 'version: 0.1', 'status: draft', 'owner: fixture', 'since: 2026-10-23', 'wire: none',
            'consumers: fixture', 'artifacts: none', '```') | Set-Content (Join-Path $catalog 'fixture/README.md')
        $tail = ' | `FIXTURE` | fixture | C | - | 0.1 | 2026-11-18 |'
        # Notes is the FIRST column here: the check must find it by name. Two cells of 301, one of exactly 300.
        @('## 1. Contracts', '', '| Id | Folder | Version | Status |', '| --- | --- | --- | --- |',
            '| `FIXTURE` | [`fixture/`](../fixture/README.md) | 0.1 | draft |', '', '## 2. Adoption', '',
            '| Notes | Contract | Product | Role | Implements | Reads | Verified |', '| --- | --- | --- | --- | --- | --- | --- |',
            ('| ' + ('x' * 301) + $tail), ('| ' + ('y' * 301) + $tail), ('| ' + ('z' * 300) + $tail), '') |
            Set-Content (Join-Path $catalog '_meta/REGISTRY.md')
        $result = Invoke-Child (Join-Path $SourceRoot 'tools/check-contracts.ps1') @('-CatalogRoot', $catalog, '-Json')
        Assert-That ($result.code -eq 0) $result.output
        $notes = @(@($result.output | ConvertFrom-Json) | Where-Object id -eq 'CTR-NOTE')
        Assert-That ($notes.Count -eq 1 -and $notes[0].severity -eq 'warn') $result.output
        Assert-That ($notes[0].message -match '^2 of 3 adoption rows carry a Notes cell above 300 characters') $notes[0].message
    }
    if ($run -eq 0) { throw 'No cases executed' }
    if ($ExportDirectory -and $failed -eq 0) {
        New-Item -ItemType Directory -Force $ExportDirectory | Out-Null
        $file = Join-Path $ExportDirectory 'reader-cases.json'
        Write-Json $file @($cases.ToArray())
        $verdictFile = Join-Path $ExportDirectory 'reader-verdicts.json'
        Write-Json $verdictFile @($observed.ToArray())
        $deliveryFile = Join-Path $ExportDirectory 'delivery-record.json'
        Write-Json $deliveryFile $deliveryRecord
        $sourceHashes = foreach ($source in $sources) { @{ path = $source; sha256 = (Get-TextHash (Join-Path $SourceRoot $source)) } }
        Write-Json (Join-Path $ExportDirectory 'manifest.json') @{
            contracts = $contractVersions
            command = 'pwsh -NoProfile -File tools/tests/export-contract-vectors.ps1 -CatalogRoot <catalog>'
            sourceHash = 'SHA-256 of the source file with CRLF read as LF, so a checkout under any autocrlf setting matches; the files below are catalog-resident and hashed as stored'
            sources = @($sourceHashes); files = @(
                @{ path = 'reader-cases.json'; sha256 = (Get-FileHash $file -Algorithm SHA256).Hash },
                @{ path = 'reader-verdicts.json'; sha256 = (Get-FileHash $verdictFile -Algorithm SHA256).Hash },
                @{ path = 'delivery-record.json'; sha256 = (Get-FileHash $deliveryFile -Algorithm SHA256).Hash })
            scope = 'Stamp/profile readers (rungs 1-3), recorded delivery row (rung 4), delivery age ladder (rungs 5 and 7), and no-profile ledger-shape derivation (rung 6); no wider layout/writer generator or live-agent claim.'
        }
        "Artifacts written: $ExportDirectory"
    }
    $verdict = if ($failed) { 'FAIL' } else { 'PASS' }
    "contract-reader-tests: $verdict (run=$run skipped=0)"
    exit $(if ($failed) { 1 } else { 0 })
} catch {
    $_.Exception.Message
    "contract-reader-tests: COULD NOT VERIFY (run=$run skipped=0)"
    exit 2
} finally { $env:SZA_PROJECT_ROOT = $savedRoot; $env:SZA_PROFILE_PATH = $savedProfile }
