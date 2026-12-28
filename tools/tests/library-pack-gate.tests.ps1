#requires -Version 7.0
<#
.SYNOPSIS
    Fixture suite for tools/harness/libraries/pack-gate.ps1 (contract LIBRARY-PACKAGE 0.2).

.DESCRIPTION
    Builds throwaway .nupkg/.jar/.aar archives, published stores, vector reports, and a minimal
    contracts catalog under the system temp directory; calls pack-gate.ps1 in-process and cleans
    up on exit. Cases: 1 valid .nupkg with empty contracts and no SZA_CONTRACTS_ROOT; 2 valid
    per-module .jar and .aar (with clean classes.jar) plus legacy META-INF/sza-library.json
    compatibility; 3 missing, misplaced, nested-subdir, wrong-case, mixed/duplicate, filename
    mismatch, non-Maven libraryId, and AAR classes.jar nesting failures; 4 malformed JSON, bad
    schemaVersion, libraryId, version, sourceCommit, contracts, duplicate contract id, and unknown
    additive member; 5 .nuspec and -Expected* mismatches; 5b NuGet-normalized (leading-zero-free)
    date version; 6 immutability (new version, same hash, archive conflict, in-place overwrite vs
    .sha256, corrupt .sha256, renamed archive with matching legacy/per-module manifest, JSON
    array/object/JSONL index, classifier JAR ignored); 7 catalog vectors (unknown id, version
    mismatch, missing/wrong-version/zero/failed/skipped run, unvectored and PROVENANCE-only
    contracts reported as NO_VECTORS, shared-domain isolation, failed run on unvectored contract);
    7b self-described vector files outside a vector folder (contract + check, *-vectors.json, another
    contract's file ignored); 8 clean -Json stdout and exit 2 error paths.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression.FileSystem
$gate = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\harness\libraries\pack-gate.ps1'))
$utf8 = [Text.UTF8Encoding]::new($false)
$shaA = '0123456789abcdef0123456789abcdef01234567'
$shaB = 'fedcba9876543210fedcba9876543210fedcba98'

$run = 0; $passed = 0; $failed = 0
function Assert-That([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try { & $Body; $script:passed++; Write-Host 'PASS' -ForegroundColor Green }
    catch { $script:failed++; Write-Host 'FAIL' -ForegroundColor Red; Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed }
}

function Invoke-Gate([hashtable]$Params) {
    $global:LASTEXITCODE = 0
    $info = $null
    $std = @(& $gate @Params 6>&1 | ForEach-Object {
        if ($_ -is [Management.Automation.InformationRecord]) { [string]$_.MessageData } else { "$_" }
    })
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = @($std); Text = ($std -join "`n") }
}

function Invoke-GateJson([hashtable]$Params) {
    $p = @{}
    foreach ($k in $Params.Keys) { $p[$k] = $Params[$k] }
    $p['Json'] = [switch]$true
    $global:LASTEXITCODE = 0
    $stdout = @(& $gate @p)
    $code = $LASTEXITCODE
    $raw = ($stdout -join "`n")
    return [pscustomobject]@{ Exit = $code; Raw = $raw; Json = ($raw | ConvertFrom-Json -DateKind String) }
}

function Write-Utf8([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function New-Archive([string]$Path, [System.Collections.IDictionary]$Entries, [array]$RawEntries = @()) {
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $Entries.Keys) {
            $e = $zip.CreateEntry([string]$k)
            $s = $e.Open()
            try {
                $bytes = $utf8.GetBytes([string]$Entries[$k])
                $s.Write($bytes, 0, $bytes.Length)
            } finally { $s.Dispose() }
        }
        foreach ($pair in $RawEntries) {
            $e = $zip.CreateEntry([string]$pair[0])
            $s = $e.Open()
            try {
                if ($pair[1] -is [byte[]]) {
                    $s.Write($pair[1], 0, $pair[1].Length)
                } else {
                    $bytes = $utf8.GetBytes([string]$pair[1])
                    $s.Write($bytes, 0, $bytes.Length)
                }
            } finally { $s.Dispose() }
        }
    } finally { $zip.Dispose() }
}

function New-ZipBytes([System.Collections.IDictionary]$Entries) {
    $ms = [IO.MemoryStream]::new()
    try {
        $z = [IO.Compression.ZipArchive]::new($ms, [IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($k in $Entries.Keys) {
                $e = $z.CreateEntry([string]$k)
                $s = $e.Open()
                try {
                    $bytes = $utf8.GetBytes([string]$Entries[$k])
                    $s.Write($bytes, 0, $bytes.Length)
                } finally { $s.Dispose() }
            }
        } finally { $z.Dispose() }
        return ,$ms.ToArray()
    } finally { $ms.Dispose() }
}

function New-ManifestJson {
    param(
        [string]$LibraryId = 'Example.Lib',
        [string]$Version = '26.1227.0900',
        [string]$Commit = $shaA,
        [array]$Contracts = @(),
        [hashtable]$Extra = @{}
    )
    $o = [ordered]@{
        schemaVersion = 1
        libraryId     = $LibraryId
        version       = $Version
        sourceCommit  = $Commit
        contracts     = @($Contracts)
    }
    foreach ($k in $Extra.Keys) { $o[$k] = $Extra[$k] }
    return ($o | ConvertTo-Json -Depth 10)
}

function New-Nuspec([string]$Id, [string]$Version) {
    return "<?xml version=`"1.0`" encoding=`"utf-8`"?><package xmlns=`"http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd`"><metadata><id>$Id</id><version>$Version</version></metadata></package>"
}

function Get-Hex([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('libgate-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$prevContractsEnv = $env:SZA_CONTRACTS_ROOT
try {
    $cat = Join-Path $scratch 'catalog'
    Write-Utf8 (Join-Path $cat '_meta/REGISTRY.md') @"
# Test Registry

## 1. Contracts

| Id | Folder | Version | Status | Owner | Wire carrier | Conformance artifacts |
| --- | --- | --- | --- | --- | --- | --- |
| ``VEC-ONE`` | [``vec-one/``](../vec-one/README.md) | 1.6 | active | shared | none | [``vectors/``](../vec-one/vectors/) |
| ``REF-ONLY`` | [``shared-ui/REF-ONLY.md``](../shared-ui/REF-ONLY.md) | 0.4 | draft | shared | none | [``reference/ref.json``](../shared-ui/reference/ref.json) |
| ``SHARED-VEC`` | [``shared-ui/SHARED-VEC.md``](../shared-ui/SHARED-VEC.md) | 0.5 | draft | shared | none | [``vectors/grid.json``](../shared-ui/vectors/grid.json) |
| ``PROV-ONLY`` | [``prov-only/``](../prov-only/README.md) | 1.0 | draft | shared | none | [``vectors/``](../prov-only/vectors/) |
| ``CONF-DIR`` | [``conf-dir/``](../conf-dir/README.md) | 0.2 | draft | shared | none | ``conformance/valid.json`` |
| ``NONE-ART`` | [``none-art/``](../none-art/README.md) | 0.1 | draft | shared | none | none yet |
"@
    Write-Utf8 (Join-Path $cat 'vec-one/README.md') "``````contract`nid: VEC-ONE`nversion: 1.6`nstatus: active`nartifacts: vectors/`n``````"
    Write-Utf8 (Join-Path $cat 'vec-one/vectors/sample.json') '{"ok":true}'
    Write-Utf8 (Join-Path $cat 'shared-ui/REF-ONLY.md') "``````contract`nid: REF-ONLY`nversion: 0.4`nstatus: draft`nartifacts: reference/ref.json`n``````"
    Write-Utf8 (Join-Path $cat 'shared-ui/reference/ref.json') '{"ref":true}'
    Write-Utf8 (Join-Path $cat 'shared-ui/SHARED-VEC.md') "``````contract`nid: SHARED-VEC`nversion: 0.5`nstatus: draft`nartifacts: vectors/grid.json`n``````"
    Write-Utf8 (Join-Path $cat 'shared-ui/vectors/grid.json') '{"rows":[]}'
    Write-Utf8 (Join-Path $cat 'prov-only/README.md') "``````contract`nid: PROV-ONLY`nversion: 1.0`nstatus: draft`nartifacts: vectors/`n``````"
    Write-Utf8 (Join-Path $cat 'prov-only/vectors/PROVENANCE.txt') 'generated later'
    Write-Utf8 (Join-Path $cat 'conf-dir/README.md') "``````contract`nid: CONF-DIR`nversion: 0.2`nstatus: draft`nartifacts: none`n``````"
    Write-Utf8 (Join-Path $cat 'conf-dir/conformance/valid.json') '{"ok":true}'
    Write-Utf8 (Join-Path $cat 'none-art/README.md') "``````contract`nid: NONE-ART`nversion: 0.1`nstatus: draft`nartifacts: none`n``````"

    $pubEmpty = Join-Path $scratch 'pub-empty'
    New-Item -ItemType Directory -Force -Path $pubEmpty | Out-Null
    $vecPass = Join-Path $scratch 'vec-pass.json'
    Write-Utf8 $vecPass (@{ schemaVersion = 1; results = @(@{ id = 'VEC-ONE'; version = '1.6'; ran = 4; failed = 0 }) } | ConvertTo-Json -Depth 5)

    Run-Case '1 valid nupkg with empty contracts passes without SZA_CONTRACTS_ROOT' {
        Remove-Item Env:SZA_CONTRACTS_ROOT -ErrorAction SilentlyContinue
        $pkg = Join-Path $scratch 'Example.Lib.26.1227.0900.nupkg'
        New-Archive $pkg @{
            'sza-library.json'   = New-ManifestJson -Extra @{ note = 'additive' }
            'Example.Lib.nuspec' = New-Nuspec 'Example.Lib' '26.1227.0900'
        }
        $r = Invoke-GateJson @{ PackagePath = $pkg; PublishedDir = $pubEmpty; ExpectedLibraryId = 'example.lib'; ExpectedVersion = '26.1227.0900'; ExpectedSourceCommit = $shaA.ToUpperInvariant() }
        Assert-That ($r.Exit -eq 0) "expected exit 0, got $($r.Exit): $($r.Raw)"
        Assert-That ($r.Json.verdict -eq 'pass' -and $r.Json.immutability -eq 'new-version' -and $r.Json.contractsChecked -eq 0) "unexpected json: $($r.Raw)"
    }

    Run-Case '2 valid per-module jar/aar (clean classes.jar) and legacy META-INF/sza-library.json' {
        $env:SZA_CONTRACTS_ROOT = $cat
        $jar = Join-Path $scratch 'core-exchange-26.1227.0900.jar'
        $aar = Join-Path $scratch 'mod-b-26.1227.0900.aar'
        $legJar = Join-Path $scratch 'legacy-26.1227.0900.jar'
        $mfJar = New-ManifestJson -LibraryId 'com.sza.core:core-exchange' -Contracts @(@{ id = 'VEC-ONE'; version = '1.6' })
        $mfAar = New-ManifestJson -LibraryId 'org.example:mod-b' -Contracts @(@{ id = 'CONF-DIR'; version = '0.2' })
        $mfLeg = New-ManifestJson -LibraryId 'com.sza.streams:streams-catalog'
        $cleanClasses = New-ZipBytes @{ 'META-INF/sza-core/org.example_mod-b.properties' = "sourceCommit=$shaA`n" }
        New-Archive $jar @{ 'META-INF/sza-library/com.sza.core_core-exchange.json' = $mfJar }
        New-Archive $aar @{ 'META-INF/sza-library/org.example_mod-b.json' = $mfAar } @(,@('classes.jar', $cleanClasses))
        New-Archive $legJar @{ 'META-INF/sza-library.json' = $mfLeg }
        $vrConf = Join-Path $scratch 'vec-conf.json'
        Write-Utf8 $vrConf (@{ schemaVersion = 1; results = @(@{ id = 'CONF-DIR'; version = '0.2'; ran = 1; failed = 0; skipped = 0 }) } | ConvertTo-Json -Depth 5)
        $r1 = Invoke-GateJson @{ PackagePath = $jar; PublishedDir = $pubEmpty; VectorResults = $vecPass }
        $r2 = Invoke-GateJson @{ PackagePath = $aar; PublishedDir = $pubEmpty; VectorResults = $vrConf }
        $r3 = Invoke-GateJson @{ PackagePath = $legJar; PublishedDir = $pubEmpty }
        Assert-That ($r1.Exit -eq 0 -and $r1.Json.manifestFormat -eq 'per-module' -and $r1.Json.manifestPath -eq 'META-INF/sza-library/com.sza.core_core-exchange.json' -and @($r1.Json.vectorsPassed).Count -eq 1 -and @($r1.Json.noVectors).Count -eq 0) "per-module jar failed: $($r1.Raw)"
        Assert-That ($r2.Exit -eq 0 -and $r2.Json.manifestFormat -eq 'per-module' -and @($r2.Json.vectorsPassed).Count -eq 1) "per-module aar failed: $($r2.Raw)"
        Assert-That ($r3.Exit -eq 0 -and $r3.Json.manifestFormat -eq 'legacy' -and $r3.Json.manifestPath -eq 'META-INF/sza-library.json') "legacy jar failed: $($r3.Raw)"
    }

    Run-Case '3 missing, misplaced, wrong-case, duplicate, mixed, mismatch, and nested classes.jar manifests fail' {
        $pMiss = Join-Path $scratch 'miss.nupkg'; New-Archive $pMiss @{ 'a.txt' = 'x' }
        $pSub = Join-Path $scratch 'sub.nupkg'; New-Archive $pSub @{ 'lib/net10.0/sza-library.json' = New-ManifestJson }
        $pJarRoot = Join-Path $scratch 'jarroot.jar'; New-Archive $pJarRoot @{ 'sza-library.json' = New-ManifestJson -LibraryId 'org.example:j' }
        $pCase = Join-Path $scratch 'case.nupkg'; New-Archive $pCase @{ 'SZA-LIBRARY.JSON' = New-ManifestJson }
        $pDup = Join-Path $scratch 'dup.nupkg'; New-Archive $pDup @{} @(@('sza-library.json', (New-ManifestJson)), @('sza-library.json', (New-ManifestJson)))
        $pCasePm = Join-Path $scratch 'case-pm.jar'; New-Archive $pCasePm @{ 'meta-inf/sza-library/org.example_j.json' = New-ManifestJson -LibraryId 'org.example:j' }
        $pNestPm = Join-Path $scratch 'nest-pm.jar'; New-Archive $pNestPm @{ 'META-INF/sza-library/sub/org.example_j.json' = New-ManifestJson -LibraryId 'org.example:j' }
        $pMix = Join-Path $scratch 'mix.jar'; New-Archive $pMix @{ 'META-INF/sza-library/org.example_j.json' = New-ManifestJson -LibraryId 'org.example:j'; 'META-INF/sza-library.json' = New-ManifestJson -LibraryId 'org.example:j' }
        $pTwoPm = Join-Path $scratch 'twopm.jar'; New-Archive $pTwoPm @{ 'META-INF/sza-library/org.example_a.json' = New-ManifestJson -LibraryId 'org.example:a'; 'META-INF/sza-library/org.example_b.json' = New-ManifestJson -LibraryId 'org.example:b' }
        $pMismatch = Join-Path $scratch 'mm.jar'; New-Archive $pMismatch @{ 'META-INF/sza-library/org.example_wrong.json' = New-ManifestJson -LibraryId 'org.example:right' }
        $pBadCoord = Join-Path $scratch 'badcoord.jar'; New-Archive $pBadCoord @{ 'META-INF/sza-library/org.example.json' = New-ManifestJson -LibraryId 'org.example' }
        $badClasses = New-ZipBytes @{ 'META-INF/sza-library/org.example_aar.json' = New-ManifestJson -LibraryId 'org.example:aar' }
        $pAarNested = Join-Path $scratch 'aar-nest.aar'; New-Archive $pAarNested @{ 'META-INF/sza-library/org.example_aar.json' = New-ManifestJson -LibraryId 'org.example:aar' } @(,@('classes.jar', $badClasses))
        foreach ($p in $pMiss, $pSub, $pJarRoot, $pCase, $pDup, $pCasePm, $pNestPm, $pMix, $pTwoPm, $pMismatch, $pBadCoord, $pAarNested) {
            $r = Invoke-Gate @{ PackagePath = $p; PublishedDir = $pubEmpty }
            Assert-That ($r.Exit -eq 1) "$p expected exit 1, got $($r.Exit): $($r.Text)"
            if ($p -eq $pAarNested) {
                Assert-That ($r.Text -match 'never inside classes\.jar') "nested classes.jar reason missing: $($r.Text)"
            }
        }
    }

    Run-Case '4 malformed JSON and invalid manifest members fail' {
        $pJson = Join-Path $scratch 'bad-json.nupkg'; New-Archive $pJson @{ 'sza-library.json' = '{bad' }
        Assert-That ((Invoke-Gate @{ PackagePath = $pJson; PublishedDir = $pubEmpty }).Exit -eq 1) 'bad json must fail'

        $pArr = Join-Path $scratch 'bad-arr.nupkg'; New-Archive $pArr @{ 'sza-library.json' = '[]' }
        Assert-That ((Invoke-Gate @{ PackagePath = $pArr; PublishedDir = $pubEmpty }).Exit -eq 1) 'top-level array must fail'

        $pMultiA = Join-Path $scratch 'bad-a.nupkg'
        New-Archive $pMultiA @{ 'sza-library.json' = '{"schemaVersion":"1","libraryId":"Bad Id","version":"0.19.2","sourceCommit":"abcdef0123"}' }
        $rA = Invoke-Gate @{ PackagePath = $pMultiA; PublishedDir = $pubEmpty }
        foreach ($want in "'schemaVersion'", "'libraryId'", "'version'", "'sourceCommit'", "missing required member 'contracts'") {
            Assert-That ($rA.Exit -eq 1 -and $rA.Text.Contains($want)) "multi-A missing $want in: $($rA.Text)"
        }

        $pMultiB = Join-Path $scratch 'bad-b.nupkg'
        New-Archive $pMultiB @{ 'sza-library.json' = '{"schemaVersion":1.0,"libraryId":"A","version":"26.0230.1200","sourceCommit":"' + $shaA + '","contracts":null}' }
        $rB = Invoke-Gate @{ PackagePath = $pMultiB; PublishedDir = $pubEmpty }
        foreach ($want in "'schemaVersion'", "'version'", "'contracts' must be a JSON array") {
            Assert-That ($rB.Exit -eq 1 -and $rB.Text.Contains($want)) "multi-B missing $want in: $($rB.Text)"
        }

        $pMultiC = Join-Path $scratch 'bad-c.nupkg'
        New-Archive $pMultiC @{ 'sza-library.json' = '{"schemaVersion":2,"libraryId":"A","version":"26.1227.0900","sourceCommit":"' + $shaA + '","contracts":{}}' }
        $rC = Invoke-Gate @{ PackagePath = $pMultiC; PublishedDir = $pubEmpty }
        foreach ($want in "'schemaVersion'", "'contracts' must be a JSON array") {
            Assert-That ($rC.Exit -eq 1 -and $rC.Text.Contains($want)) "multi-C missing $want in: $($rC.Text)"
        }

        $pMultiD = Join-Path $scratch 'bad-d.nupkg'
        New-Archive $pMultiD @{ 'sza-library.json' = New-ManifestJson -Contracts @(@{ id = 'NONE-ART'; version = '0.1' }, @{ id = 'NONE-ART'; version = '0.1' }, @{ id = 'bad-id'; version = '0.1.0' }) }
        $rD = Invoke-Gate @{ PackagePath = $pMultiD; PublishedDir = $pubEmpty; CatalogRoot = $cat }
        foreach ($want in 'duplicate contract id', 'must match ^[A-Z]', 'must match MAJOR.MINOR') {
            Assert-That ($rD.Exit -eq 1 -and $rD.Text.Contains($want)) "multi-D missing $want in: $($rD.Text)"
        }
    }

    Run-Case '5 nuspec and Expected* mismatches fail' {
        $p = Join-Path $scratch 'ns-bad.nupkg'
        New-Archive $p @{ 'sza-library.json' = New-ManifestJson -LibraryId 'Example.Lib' -Version '26.1227.0900'; 'Example.Lib.nuspec' = New-Nuspec 'Other.Lib' '26.1227.0800' }
        $r = Invoke-Gate @{ PackagePath = $p; PublishedDir = $pubEmpty }
        Assert-That ($r.Exit -eq 1 -and $r.Text -match 'NUSPEC: id' -and $r.Text -match 'NUSPEC: version') "nuspec mismatch not caught: $($r.Text)"
        $pOk = Join-Path $scratch 'exp.nupkg'
        New-Archive $pOk @{ 'sza-library.json' = New-ManifestJson -LibraryId 'Example.Lib' -Version '26.1227.0900' -Commit $shaA }
        $r2 = Invoke-Gate @{ PackagePath = $pOk; PublishedDir = $pubEmpty; ExpectedLibraryId = 'Wrong'; ExpectedVersion = '26.1227.0901'; ExpectedSourceCommit = $shaB }
        Assert-That ($r2.Exit -eq 1 -and $r2.Text -match 'libraryId' -and $r2.Text -match 'version' -and $r2.Text -match 'sourceCommit') "expected mismatch not caught: $($r2.Text)"
    }

    Run-Case '5b NuGet-normalized date version matches the manifest and stays immutable' {
        $pub = Join-Path $scratch 'pub-norm'
        New-Item -ItemType Directory -Force -Path $pub | Out-Null
        $pkg = Join-Path $scratch 'Example.Lib.26.105.942.nupkg'
        New-Archive $pkg @{ 'sza-library.json' = New-ManifestJson -Version '26.0105.0942'; 'Example.Lib.nuspec' = New-Nuspec 'Example.Lib' '26.105.942' }
        $r = Invoke-GateJson @{ PackagePath = $pkg; PublishedDir = $pubEmpty; ExpectedVersion = '26.105.942' }
        Assert-That ($r.Exit -eq 0) "normalized version refused: $($r.Raw)"

        $old = 'a' * 64
        Write-Utf8 (Join-Path $pub 'Example.Lib.26.105.942.nupkg.sha256') $old
        $rSc = Invoke-Gate @{ PackagePath = $pkg; PublishedDir = $pub }
        Assert-That ($rSc.Exit -eq 1 -and $rSc.Text -match 'IMMUTABLE') "normalized sidecar missed: $($rSc.Text)"

        $ren = Join-Path $scratch 'pub-norm-ren'
        New-Archive (Join-Path $ren 'renamed-26.105.942.nupkg') @{ 'sza-library.json' = New-ManifestJson -Version '26.0105.0942'; 'z' = 'old' }
        $rRen = Invoke-Gate @{ PackagePath = $pkg; PublishedDir = $ren }
        Assert-That ($rRen.Exit -eq 1 -and $rRen.Text -match 'IMMUTABLE') "renamed archive missed: $($rRen.Text)"

        $idx = Join-Path $scratch 'idx-norm.jsonl'
        Write-Utf8 $idx "{`"libraryId`":`"Example.Lib`",`"version`":`"26.105.942`",`"sha256`":`"$old`"}`n"
        $rIdx = Invoke-Gate @{ PackagePath = $pkg; PublishedIndex = $idx }
        Assert-That ($rIdx.Exit -eq 1 -and $rIdx.Text -match 'IMMUTABLE') "normalized index row missed: $($rIdx.Text)"
    }

    Run-Case '6 immutability covers same hash, dir conflict, overwrite vs sidecar, corrupt sidecar, renamed archive, index JSON/JSONL, and classifiers' {
        $pub = Join-Path $scratch 'pub'
        New-Item -ItemType Directory -Force -Path $pub | Out-Null
        $orig = Join-Path $pub 'Example.Lib.26.1227.0900.nupkg'
        New-Archive $orig @{ 'sza-library.json' = New-ManifestJson -LibraryId 'Example.Lib' -Version '26.1227.0900'; 'b.txt' = 'v1' }
        $origHash = Get-Hex $orig
        Write-Utf8 "$orig.sha256" "$origHash  Example.Lib.26.1227.0900.nupkg`n"

        # Same hash passes (both sidecar and archive)
        $rSame = Invoke-GateJson @{ PackagePath = $orig; PublishedDir = $pub }
        Assert-That ($rSame.Exit -eq 0 -and $rSame.Json.immutability -eq 'same-hash') "same hash failed: $($rSame.Raw)"

        # Different bytes at a different path
        $repack = Join-Path $scratch 'Example.Lib.26.1227.0900.nupkg'
        New-Archive $repack @{ 'sza-library.json' = New-ManifestJson -LibraryId 'Example.Lib' -Version '26.1227.0900'; 'b.txt' = 'v2' }
        $rDiff = Invoke-Gate @{ PackagePath = $repack; PublishedDir = $pub }
        Assert-That ($rDiff.Exit -eq 1 -and $rDiff.Text -match 'IMMUTABLE') "repack conflict missed: $($rDiff.Text)"

        # Overwritten in place vs existing .sha256 (per-module manifest)
        $inPlace = Join-Path $pub 'org-mod-26.1227.1000.jar'
        New-Archive $inPlace @{ 'META-INF/sza-library/org.example_mod.json' = New-ManifestJson -LibraryId 'org.example:mod' -Version '26.1227.1000'; 'x' = '1' }
        Write-Utf8 "$inPlace.sha256" (Get-Hex $inPlace)
        New-Archive $inPlace @{ 'META-INF/sza-library/org.example_mod.json' = New-ManifestJson -LibraryId 'org.example:mod' -Version '26.1227.1000'; 'x' = '2' }
        $rOv = Invoke-Gate @{ PackagePath = $inPlace; PublishedDir = $pub }
        Assert-That ($rOv.Exit -eq 1 -and $rOv.Text -match 'IMMUTABLE') "in-place overwrite missed: $($rOv.Text)"

        # Renamed per-module jar with matching manifest and different hash
        $renJarPub = Join-Path $scratch 'pub-ren-jar'
        New-Item -ItemType Directory -Force -Path $renJarPub | Out-Null
        New-Archive (Join-Path $renJarPub 'renamed-26.1227.1000.jar') @{ 'META-INF/sza-library/org.example_mod.json' = New-ManifestJson -LibraryId 'org.example:mod' -Version '26.1227.1000'; 'x' = 'old' }
        $rRenJar = Invoke-Gate @{ PackagePath = $inPlace; PublishedDir = $renJarPub }
        Assert-That ($rRenJar.Exit -eq 1 -and $rRenJar.Text -match 'IMMUTABLE') "renamed per-module jar conflict missed: $($rRenJar.Text)"

        # Corrupt .sha256 sidecar
        $corruptPub = Join-Path $scratch 'pub-corrupt'
        New-Item -ItemType Directory -Force -Path $corruptPub | Out-Null
        Write-Utf8 (Join-Path $corruptPub 'Example.Lib.26.1227.0900.nupkg.sha256') 'not-a-hash'
        $rCorrupt = Invoke-Gate @{ PackagePath = $repack; PublishedDir = $corruptPub }
        Assert-That ($rCorrupt.Exit -eq 1 -and $rCorrupt.Text -match 'invalid sidecar') "corrupt sidecar missed: $($rCorrupt.Text)"

        # Renamed archive containing matching manifest with different hash
        $renPub = Join-Path $scratch 'pub-ren'
        New-Item -ItemType Directory -Force -Path $renPub | Out-Null
        New-Archive (Join-Path $renPub 'renamed-26.1227.0900.nupkg') @{ 'sza-library.json' = New-ManifestJson -LibraryId 'Example.Lib' -Version '26.1227.0900'; 'z' = 'old' }
        $rRen = Invoke-Gate @{ PackagePath = $repack; PublishedDir = $renPub }
        Assert-That ($rRen.Exit -eq 1 -and $rRen.Text -match 'IMMUTABLE') "renamed archive conflict missed: $($rRen.Text)"

        # PublishedIndex JSON array, object, and JSONL
        $fakeHash = 'a' * 64
        $idxArr = Join-Path $scratch 'idx-arr.json'
        $idxObj = Join-Path $scratch 'idx-obj.json'
        $idxJsonl = Join-Path $scratch 'idx.jsonl'
        Write-Utf8 $idxArr (@(@{ libraryId = 'Example.Lib'; version = '26.1227.0900'; sha256 = $fakeHash }) | ConvertTo-Json -AsArray)
        Write-Utf8 $idxObj (@{ packages = @(@{ libraryId = 'Example.Lib'; version = '26.1227.0900'; sha256 = $fakeHash }) } | ConvertTo-Json -Depth 5)
        Write-Utf8 $idxJsonl ("{`"libraryId`":`"Example.Lib`",`"version`":`"26.1227.0900`",`"sha256`":`"$fakeHash`"}" + "`n")
        foreach ($idx in $idxArr, $idxObj, $idxJsonl) {
            $ri = Invoke-Gate @{ PackagePath = $repack; PublishedIndex = $idx }
            Assert-That ($ri.Exit -eq 1 -and $ri.Text -match 'IMMUTABLE') "index $idx conflict missed: $($ri.Text)"
        }

        # Classifier jar (-sources.jar) is ignored
        $clsPub = Join-Path $scratch 'pub-cls'
        New-Item -ItemType Directory -Force -Path $clsPub | Out-Null
        New-Archive (Join-Path $clsPub 'mod-26.1227.1100-sources.jar') @{ 'src.txt' = 'source' }
        $mainJar = Join-Path $scratch 'mod-26.1227.1100.jar'
        New-Archive $mainJar @{ 'META-INF/sza-library/org.example_mod.json' = New-ManifestJson -LibraryId 'org.example:mod' -Version '26.1227.1100' }
        $rCls = Invoke-GateJson @{ PackagePath = $mainJar; PublishedDir = $clsPub }
        Assert-That ($rCls.Exit -eq 0 -and $rCls.Json.immutability -eq 'new-version') "classifier jar caused conflict: $($rCls.Raw)"
    }

    Run-Case '7 catalog vector checks enforce runs, failures, skips, versions, and NO_VECTORS honesty' {
        $pBadCtr = Join-Path $scratch 'bad-ctr.nupkg'
        New-Archive $pBadCtr @{ 'sza-library.json' = New-ManifestJson -Contracts @(@{ id = 'NO-SUCH'; version = '1.0' }, @{ id = 'VEC-ONE'; version = '1.5' }) }
        $rBadCtr = Invoke-Gate @{ PackagePath = $pBadCtr; PublishedDir = $pubEmpty; CatalogRoot = $cat; VectorResults = $vecPass }
        Assert-That ($rBadCtr.Exit -eq 1 -and $rBadCtr.Text -match 'unknown contract' -and $rBadCtr.Text -match 'does not match catalog version') "bad contracts missed: $($rBadCtr.Text)"

        $pVec = Join-Path $scratch 'vec.nupkg'
        New-Archive $pVec @{ 'sza-library.json' = New-ManifestJson -Contracts @(@{ id = 'VEC-ONE'; version = '1.6' }, @{ id = 'CONF-DIR'; version = '0.2' }, @{ id = 'SHARED-VEC'; version = '0.5' }) }
        Assert-That ((Invoke-Gate @{ PackagePath = $pVec; PublishedDir = $pubEmpty; CatalogRoot = $cat }).Exit -eq 1) 'missing VectorResults must fail'

        $vrWrongVer = Join-Path $scratch 'vr-wv.json'; Write-Utf8 $vrWrongVer (@{ schemaVersion = 1; results = @(@{ id = 'VEC-ONE'; version = '1.5'; ran = 2; failed = 0 }) } | ConvertTo-Json -Depth 5)
        $rWv = Invoke-Gate @{ PackagePath = $pVec; PublishedDir = $pubEmpty; CatalogRoot = $cat; VectorResults = $vrWrongVer }
        Assert-That ($rWv.Exit -eq 1 -and $rWv.Text -match 'results contain version') "wrong vector version missed: $($rWv.Text)"

        $vrMix = Join-Path $scratch 'vr-mix.json'
        Write-Utf8 $vrMix (@{
            schemaVersion = 1
            results = @(
                @{ id = 'VEC-ONE'; version = '1.6'; ran = 0; failed = 0 },
                @{ id = 'CONF-DIR'; version = '0.2'; ran = 2; failed = 1 },
                @{ id = 'SHARED-VEC'; version = '0.5'; ran = 1; failed = 0; skipped = 1 }
            )
        } | ConvertTo-Json -Depth 5)
        $rMix = Invoke-Gate @{ PackagePath = $pVec; PublishedDir = $pubEmpty; CatalogRoot = $cat; VectorResults = $vrMix }
        Assert-That ($rMix.Exit -eq 1 -and $rMix.Text -match '0 vectors run' -and $rMix.Text -match '1 failed vector' -and $rMix.Text -match '1 skipped vector') "mix vector failures missed: $($rMix.Text)"

        # Unvectored contracts (REF-ONLY sharing dir with SHARED-VEC, PROV-ONLY, NONE-ART) -> NO_VECTORS, not passed
        $pNv = Join-Path $scratch 'nv.nupkg'
        New-Archive $pNv @{
            'sza-library.json' = New-ManifestJson -Contracts @(
                @{ id = 'REF-ONLY'; version = '0.4' },
                @{ id = 'PROV-ONLY'; version = '1.0' },
                @{ id = 'NONE-ART'; version = '0.1' }
            )
        }
        $rNv = Invoke-GateJson @{ PackagePath = $pNv; PublishedDir = $pubEmpty; CatalogRoot = $cat }
        Assert-That ($rNv.Exit -eq 0 -and @($rNv.Json.vectorsPassed).Count -eq 0 -and @($rNv.Json.noVectors).Count -eq 3) "unvectored reporting wrong: $($rNv.Raw)"

        # A failed entry for an unvectored contract still fails the gate
        $vrUnvecFail = Join-Path $scratch 'vr-uf.json'; Write-Utf8 $vrUnvecFail (@{ schemaVersion = 1; results = @(@{ id = 'NONE-ART'; version = '0.1'; ran = 1; failed = 1 }) } | ConvertTo-Json -Depth 5)
        Assert-That ((Invoke-Gate @{ PackagePath = $pNv; PublishedDir = $pubEmpty; CatalogRoot = $cat; VectorResults = $vrUnvecFail }).Exit -eq 1) 'failed unvectored run must fail'
    }

    Run-Case '7b self-described vectors outside a vector folder must be run' {
        $selfCat = Join-Path $scratch 'catalog-self'
        Write-Utf8 (Join-Path $selfCat '_meta/REGISTRY.md') @"
## 1. Contracts

| Id | Folder | Version | Status | Owner | Wire carrier | Conformance artifacts |
| --- | --- | --- | --- | --- | --- | --- |
| ``DIAG`` | [``diag/``](../diag/README.md) | 0.17 | draft | shared | none | none |
| ``NAMED`` | [``named/``](../named/README.md) | 1.0 | draft | shared | none | none |
| ``NEIGHBOUR`` | [``diag/NEIGHBOUR.md``](../diag/NEIGHBOUR.md) | 0.1 | draft | shared | none | none |
"@
        Write-Utf8 (Join-Path $selfCat 'diag/README.md') "``````contract`nid: DIAG`nversion: 0.17`nstatus: draft`nartifacts: reference/ in this folder`n``````"
        Write-Utf8 (Join-Path $selfCat 'diag/NEIGHBOUR.md') "``````contract`nid: NEIGHBOUR`nversion: 0.1`nstatus: draft`nartifacts: reference/ in this folder`n``````"
        Write-Utf8 (Join-Path $selfCat 'diag/reference/redaction-lines.json') '{"contract":"DIAG","check":"redact","cases":[]}'
        Write-Utf8 (Join-Path $selfCat 'diag/reference/envelope.json') '{"schemaVersion":1}'
        Write-Utf8 (Join-Path $selfCat 'named/README.md') "``````contract`nid: NAMED`nversion: 1.0`nstatus: draft`nartifacts: reference/siren-vectors.json (generated by reference/gen.ps1)`n``````"
        Write-Utf8 (Join-Path $selfCat 'named/reference/siren-vectors.json') '{"contract":"NAMED","rules":[]}'
        Write-Utf8 (Join-Path $selfCat 'named/reference/gen.ps1') '# generator'

        $p = Join-Path $scratch 'self.nupkg'
        New-Archive $p @{ 'sza-library.json' = New-ManifestJson -Contracts @(@{ id = 'DIAG'; version = '0.17' }, @{ id = 'NAMED'; version = '1.0' }, @{ id = 'NEIGHBOUR'; version = '0.1' }) }
        $rNone = Invoke-GateJson @{ PackagePath = $p; PublishedDir = $pubEmpty; CatalogRoot = $selfCat }
        Assert-That ($rNone.Exit -eq 1 -and @($rNone.Json.failures).Count -eq 2 -and @($rNone.Json.noVectors).Count -eq 1 -and @($rNone.Json.noVectors)[0].id -eq 'NEIGHBOUR') "unrun self-described vectors missed: $($rNone.Raw)"

        $vrSelf = Join-Path $scratch 'vr-self.json'
        Write-Utf8 $vrSelf (@{ schemaVersion = 1; results = @(@{ id = 'DIAG'; version = '0.17'; ran = 3; failed = 0 }, @{ id = 'NAMED'; version = '1.0'; ran = 2; failed = 0 }) } | ConvertTo-Json -Depth 5)
        $rRun = Invoke-GateJson @{ PackagePath = $p; PublishedDir = $pubEmpty; CatalogRoot = $selfCat; VectorResults = $vrSelf }
        Assert-That ($rRun.Exit -eq 0 -and @($rRun.Json.vectorsPassed).Count -eq 2) "run vectors not counted: $($rRun.Raw)"
    }

    Run-Case '8 exit 2 error paths' {
        Remove-Item Env:SZA_CONTRACTS_ROOT -ErrorAction SilentlyContinue
        $pOk = Join-Path $scratch 'e2.nupkg'; New-Archive $pOk @{ 'sza-library.json' = New-ManifestJson }
        $pCtr = Join-Path $scratch 'e2c.nupkg'; New-Archive $pCtr @{ 'sza-library.json' = New-ManifestJson -Contracts @(@{ id = 'VEC-ONE'; version = '1.6' }) }
        $pZip = Join-Path $scratch 'e2.zip'; New-Archive $pZip @{ 'sza-library.json' = New-ManifestJson }
        $badVr = Join-Path $scratch 'bad-vr.json'; Write-Utf8 $badVr '{"schemaVersion":2,"results":[]}'
        Assert-That ((Invoke-Gate @{ PackagePath = (Join-Path $scratch 'nope.nupkg'); PublishedDir = $pubEmpty }).Exit -eq 2) 'missing package must exit 2'
        Assert-That ((Invoke-Gate @{ PackagePath = $pZip; PublishedDir = $pubEmpty }).Exit -eq 2) 'unsupported ext must exit 2'
        Assert-That ((Invoke-Gate @{ PackagePath = $pOk }).Exit -eq 2) 'missing published source must exit 2'
        Assert-That ((Invoke-Gate @{ PackagePath = $pCtr; PublishedDir = $pubEmpty }).Exit -eq 2) 'missing catalog root must exit 2'
        Assert-That ((Invoke-Gate @{ PackagePath = $pOk; PublishedDir = $pubEmpty; VectorResults = $badVr }).Exit -eq 2) 'bad vector results must exit 2'
        $rJ = Invoke-GateJson @{ PackagePath = $pOk }
        Assert-That ($rJ.Exit -eq 2 -and $rJ.Json.verdict -eq 'error') "json error path wrong: $($rJ.Raw)"
    }
} finally {
    if ($null -eq $prevContractsEnv) { Remove-Item Env:SZA_CONTRACTS_ROOT -ErrorAction SilentlyContinue }
    else { $env:SZA_CONTRACTS_ROOT = $prevContractsEnv }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "library-pack-gate: $passed of $run passed"
if ($failed -gt 0) { exit 1 }
exit 0
