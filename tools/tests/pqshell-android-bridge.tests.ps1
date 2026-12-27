#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural and wire-parity gate for the PQ Control Android direct TLS Remote Bridge client (CANONR-1025).
.DESCRIPTION
    Verifies file layout, .gitignore safety, API 24 NewApi guards, house style, byte-level wire-protocol parity
    against CANONR-0943 C# RemoteBridge sources, TLS 1.2/1.3 pinning and Android Keystore security guards
    (with negative fixtures), LAN->WAN->Offline endpoint selection and delta reducer wiring, revoked/missing-grant
    zero-silent-retry invariants, guided pairing UI wiring, manifest permission invariance, and JVM test presence.
    Runs in-process with zero Gradle execution.
    Cases:
      1  file layout, no *token*/*secret* names, API 24 NewApi guard (no java.util.Base64), house style
      2  wire-protocol parity against CANONR-0943 C# RemoteBridge sources
      3  TLS 1.2/1.3-only, constant-time pinning, Android Keystore ECDSA/AES-GCM, and negative fixture
      4  endpoint selector (LAN->WAN->Offline), backoff policy, delta reducer, and auto queue flush
      5  revoked-key/401 and missing-grant/403 zero-silent-retry and setup-verb refusal, with negative fixture
      6  guided pairing UI, BridgeClientSeam wiring, and AndroidManifest normal-only invariant
      7  four JVM unit test suites covering pairing, pinning/signing, endpoint/offline, and delta/revocation
      8  personal-mode grant-text policy (refusal-only, relink/mode-change guidance) and negative fixture
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_pqshell-android-text.ps1')

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$appRoot = Join-Path $androidRoot 'app'
$mainRoot = Join-Path $appRoot 'src\main'
$srcRoot = Join-Path $mainRoot 'java\com\sza\pqcontrol'
$bridgeDir = Join-Path $srcRoot 'data\bridge'
$testRoot = Join-Path $appRoot 'src\test\java\com\sza\pqcontrol'
$csBridgeDir = Join-Path $repoRoot 'tools\harness\portfolio\gui\modern\RemoteBridge'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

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

function Test-TlsPinningSource([string]$SourceText) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($SourceText -match '"TLSv1"|\"TLSv1\.1\"|"SSLv3"') {
        $problems.Add('legacy TLS/SSL protocol literal forbidden')
    }
    if (-not $SourceText.Contains('MessageDigest.isEqual')) {
        $problems.Add('missing constant-time MessageDigest.isEqual comparison')
    }
    if (-not ($SourceText.Contains('TLSv1.3') -and $SourceText.Contains('TLSv1.2'))) {
        $problems.Add('must explicitly allow TLSv1.3 and TLSv1.2')
    }
    if ($SourceText -match 'checkServerTrusted\([^)]*\)\s*\{\s*\}') {
        $problems.Add('empty trust-all checkServerTrusted is forbidden')
    }
    return @($problems)
}

function Test-AuthSafetySource([string]$ClassifierText, [string]$SignerText) {
    $problems = [Collections.Generic.List[string]]::new()
    if (-not $ClassifierText.Contains('shouldRetry = false')) {
        $problems.Add('classifier must set shouldRetry = false on auth/grant rejection')
    }
    if (-not $ClassifierText.Contains('canWidenPermissions: Boolean = false')) {
        $problems.Add('classifier must forbid permission widening')
    }
    if ($ClassifierText.Contains('canWidenPermissions = true')) {
        $problems.Add('permission widening must never be true')
    }
    if (-not $SignerText.Contains('isForbiddenSetupVerb')) {
        $problems.Add('signer must refuse local setup verbs')
    }
    return @($problems)
}

Run-Case '1. bridge file layout, no *token*/*secret* names, API 24 guard, house style' {
    $required = @(
        'domain\model\BridgeModels.kt',
        'data\bridge\Base64Codec.kt',
        'data\bridge\PairingPayloadParser.kt',
        'data\bridge\TlsPinValidator.kt',
        'data\bridge\DeviceKeyProvider.kt',
        'data\bridge\BridgeProfileStore.kt',
        'data\bridge\BridgeWireProtocol.kt',
        'data\bridge\BridgeRequestSigner.kt',
        'data\bridge\BridgeAuthClassifier.kt',
        'data\bridge\EndpointSelector.kt',
        'data\bridge\ReconnectBackoffPolicy.kt',
        'data\bridge\BridgeDeltaReducer.kt',
        'data\bridge\DirectTlsBridgeTransport.kt',
        'data\bridge\AndroidNetworkMonitor.kt',
        'data\bridge\BridgeConnectionManager.kt',
        'ui\pairing\GmsQrCodeScanner.kt',
        'ui\pairing\PairingFlowDialog.kt'
    )
    foreach ($rel in $required) {
        Assert-That (Test-Path -LiteralPath (Join-Path $srcRoot $rel) -PathType Leaf) "missing source file: $rel"
    }

    $badFiles = @(Get-ChildItem -LiteralPath $androidRoot -Recurse -File | Where-Object { $_.Name -match 'token|secret' })
    Assert-That ($badFiles.Count -eq 0) ("filename matches *token*/*secret*: " + (($badFiles | ForEach-Object { $_.Name }) -join ', '))

    $allKt = @(Get-ChildItem -LiteralPath $appRoot -Recurse -Filter '*.kt')
    foreach ($f in $allKt) {
        $txt = Get-Content -LiteralPath $f.FullName -Raw
        Assert-That (-not $txt.Contains('java.util.Base64')) "$($f.Name) uses java.util.Base64 (API 26+, violates minSdk 24)"
        Assert-That (-not $txt.Contains('TODO(')) "$($f.Name) contains TODO()"
        Assert-That (-not $txt.Contains('GlobalScope')) "$($f.Name) uses GlobalScope"
        Assert-That (-not $txt.Contains('...')) "$($f.Name) contains ... ellipsis"
        Assert-That (-not [regex]::IsMatch($txt, '[\u2013\u2014]')) "$($f.Name) contains em/en-dash"
    }

    $stringsXml = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    Assert-That (-not $stringsXml.Contains('...')) 'strings.xml contains ... ellipsis'
    Assert-That (-not [regex]::IsMatch($stringsXml, '[\u2013\u2014]')) 'strings.xml contains em/en-dash'
}

Run-Case '2. wire-protocol parity with CANONR-0943 C# RemoteBridge sources' {
    $csPairing = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemotePairingService.cs') -Raw
    $csAuth = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteRequestAuthenticator.cs') -Raw
    $csServer = Get-Content -LiteralPath (Join-Path $csBridgeDir 'RemoteBridgeServer.cs') -Raw

    $ktPairing = Get-Content -LiteralPath (Join-Path $bridgeDir 'PairingPayloadParser.kt') -Raw
    $ktSigner = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeRequestSigner.kt') -Raw
    $ktWire = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeWireProtocol.kt') -Raw

    foreach ($lit in @('pqshell-pair://v1?')) {
        Assert-That ($csPairing.Contains($lit) -and $ktPairing.Contains($lit)) "pairing URI prefix mismatch: $lit"
    }
    foreach ($lit in @('pqshell-remote-v1')) {
        Assert-That ($csAuth.Contains($lit) -and $ktSigner.Contains($lit)) "signing domain tag mismatch: $lit"
    }
    foreach ($lit in @('/v1/pair', '/v1/command', '/v1/stream', '/v1/health')) {
        Assert-That ($csServer.Contains($lit) -and $ktWire.Contains($lit)) "endpoint mismatch: $lit"
    }
    foreach ($num in @('65536', '131072', '262144')) {
        Assert-That ($csServer.Contains($num) -and $ktWire.Contains($num)) "frame limit mismatch: $num"
    }
    Assert-That ($ktWire.Contains('Deflater(Deflater.DEFAULT_COMPRESSION, true)') -and $ktWire.Contains('Inflater(true)')) `
        'BridgeWireProtocol must use raw RFC 1951 deflate (nowrap=true) matching C# DeflateStream'
    Assert-That ($ktWire.Contains('@SerialName("token")')) 'WirePairingEnrollmentRequest must map pairingCode to wire field "token"'
    Assert-That ($ktSigner.Contains('SSS') -and $ktSigner.Contains('0000+00:00')) `
        'BridgeRequestSigner must format UTC timestamps in .NET "O" 7-fraction-digit shape'
}

Run-Case '3. TLS 1.2/1.3 pinning, Keystore ECDSA/AES-GCM, and negative fixture' {
    $tlsText = Get-Content -LiteralPath (Join-Path $bridgeDir 'TlsPinValidator.kt') -Raw
    $issues = @(Test-TlsPinningSource $tlsText)
    Assert-That ($issues.Count -eq 0) ("TlsPinValidator violations: " + ($issues -join '; '))

    $badTls = $tlsText + "`nval legacy = `"TLSv1`"`noverride fun checkServerTrusted(c: Array<X509Certificate>?, a: String?) {}"
    $badIssues = @(Test-TlsPinningSource $badTls)
    Assert-That ($badIssues.Count -ge 2) "negative TLS fixture must catch injected flaws, got: $($badIssues -join '; ')"

    $keyText = Get-Content -LiteralPath (Join-Path $bridgeDir 'DeviceKeyProvider.kt') -Raw
    Assert-That ($keyText.Contains('AndroidKeyStore') -and $keyText.Contains('secp256r1') -and $keyText.Contains('derToIeeeP1363')) `
        'DeviceKeyProvider must use AndroidKeyStore secp256r1 and convert signatures to IEEE P1363'
    Assert-That (-not $keyText.Contains('privateKey.encoded')) 'private key bytes must never be exported'

    $storeText = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeProfileStore.kt') -Raw
    Assert-That ($storeText.Contains('AndroidKeyStore') -and $storeText.Contains('AES/GCM/NoPadding') -and $storeText.Contains('fd.sync()')) `
        'BridgeProfileStore must encrypt profile with Keystore AES-256-GCM and fsync writes'
}

Run-Case '4. endpoint selector, backoff policy, delta reducer, and auto queue flush' {
    $selector = Get-Content -LiteralPath (Join-Path $bridgeDir 'EndpointSelector.kt') -Raw
    foreach ($tok in @('NetworkEnvironment.AIRPLANE_MODE', 'NetworkEnvironment.OFFLINE', 'NetworkEnvironment.CELLULAR', 'NetworkEnvironment.WIFI', 'EndpointKind.LAN', 'EndpointKind.WAN')) {
        Assert-That ($selector.Contains($tok)) "EndpointSelector missing $tok"
    }
    $backoff = Get-Content -LiteralPath (Join-Path $bridgeDir 'ReconnectBackoffPolicy.kt') -Raw
    Assert-That ($backoff.Contains('baseDelayMs') -and $backoff.Contains('maxDelayMs')) 'ReconnectBackoffPolicy missing bounds'

    $reducer = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeDeltaReducer.kt') -Raw
    foreach ($ev in @('portfolio.summary', 'portfolio.stop-state', 'workers.delta', 'queues.delta', 'event.seq <= current.snapshotSeq')) {
        Assert-That ($reducer.Contains($ev)) "BridgeDeltaReducer missing $ev"
    }

    $mgr = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeConnectionManager.kt') -Raw
    foreach ($tok in @('snapshotCache.save(', 'queueFlusher.flushPending()', 'ConnectionState.Offline', 'resync.required', 'OfflineQueueFlusher')) {
        Assert-That ($mgr.Contains($tok)) "BridgeConnectionManager missing $tok"
    }
}

Run-Case '5. revoked-key/401 and missing-grant/403 zero-silent-retry and negative fixture' {
    $clfText = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeAuthClassifier.kt') -Raw
    $signerText = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeRequestSigner.kt') -Raw
    $issues = @(Test-AuthSafetySource $clfText $signerText)
    Assert-That ($issues.Count -eq 0) ("auth safety violations: " + ($issues -join '; '))

    $badIssues = @(Test-AuthSafetySource ($clfText.Replace('canWidenPermissions: Boolean = false', 'canWidenPermissions = true')) ($signerText.Replace('isForbiddenSetupVerb', 'ignoredSetupVerb')))
    Assert-That ($badIssues.Count -ge 2) "negative auth fixture must flag injected flaws, got: $($badIssues -join '; ')"

    foreach ($tok in @('device-revoked', 'unknown-device', 'key-changed', 'no-grant', 'setup-is-local-only', '401', '403')) {
        Assert-That ($clfText.Contains($tok)) "BridgeAuthClassifier missing $tok"
    }
    $mgrText = Get-Content -LiteralPath (Join-Path $bridgeDir 'BridgeConnectionManager.kt') -Raw
    Assert-That ($mgrText.Contains('profileStore.markRevoked(') -and $mgrText.Contains('shouldContinueLoop = false')) `
        'BridgeConnectionManager must mark revoked devices and halt reconnect loop immediately'
}

Run-Case '6. guided pairing UI, BridgeClientSeam wiring, and manifest invariance' {
    $pairingUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\pairing\PairingFlowDialog.kt') -Raw
    foreach ($tok in @(
        'interface QrScannerSeam', 'GuidedPairingDialog', 'PairingEntryMode.QR_URI',
        'PairingEntryMode.MANUAL', 'ButtonBehavior.EXCLUSIVE_CHOICE',
        'PairingScanFlow.launchAndPair', 'onSubmitPayload', 'showAdvanced', 'qrScanner?.isAvailable == true'
    )) {
        Assert-That ($pairingUi.Contains($tok)) "PairingFlowDialog missing $tok"
    }
    $gmsScanner = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\pairing\GmsQrCodeScanner.kt') -Raw
    foreach ($tok in @(
        ': QrScannerSeam', 'GmsBarcodeScanning', 'GmsBarcodeScannerOptions',
        'Barcode.FORMAT_QR_CODE', 'GoogleApiAvailability', 'ConnectionResult.SUCCESS'
    )) {
        Assert-That ($gmsScanner.Contains($tok)) "GmsQrCodeScanner missing $tok"
    }
    $libsToml = Get-Content -LiteralPath (Join-Path $androidRoot 'gradle\libs.versions.toml') -Raw
    Assert-That ($libsToml.Contains('com.google.android.gms') -and $libsToml.Contains('play-services-code-scanner')) `
        'libs.versions.toml must declare com.google.android.gms:play-services-code-scanner'
    $appGradle = Get-Content -LiteralPath (Join-Path $appRoot 'build.gradle.kts') -Raw
    Assert-That ($appGradle.Contains('play.services.code.scanner')) `
        'app/build.gradle.kts must depend on libs.play.services.code.scanner'
    $mainAct = Get-Content -LiteralPath (Join-Path $srcRoot 'MainActivity.kt') -Raw
    foreach ($tok in @('BridgeConnectionManager', 'AndroidKeyStoreDeviceKeyProvider', 'EncryptedFileBridgeProfileStore', 'BridgeClientSeam', 'GmsQrCodeScanner', 'qrScanner = qrScanner')) {
        Assert-That ($mainAct.Contains($tok)) "MainActivity missing $tok"
    }
    $shellKt = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\shell\PqControlShell.kt') -Raw
    Assert-That ($shellKt.Contains('qrScanner = qrScanner')) 'PqControlShell must forward qrScanner to GuidedPairingDialog'
    $vm = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\PqControlViewModel.kt') -Raw
    Assert-That ($vm.Contains('pairedProfileFlow') -and $vm.Contains('submitPairingPayload') -and $vm.Contains('unpairBridge')) `
        'PqControlViewModel missing live bridge/pairing wiring'

    $manifest = Get-Content -LiteralPath (Join-Path $mainRoot 'AndroidManifest.xml') -Raw
    Assert-That (-not $manifest.Contains('CAMERA')) 'AndroidManifest.xml must not eagerly request CAMERA permission'
    Assert-That ($manifest.Contains('usesCleartextTraffic="false"')) 'AndroidManifest.xml must keep usesCleartextTraffic=false'
}

Run-Case '7. JVM unit test suites cover pairing, pinning/signing, endpoint/offline, delta/revocation' {
    $expectedTests = @{
        'PairingPayloadAndFlowTest.kt' = @('parsesFullValidPairingUriWithLanAndWan', 'detectsExpiredAndMalformedPairingUris', 'clientRefusesLocalSetupVerbsBeforeSigning', 'scanToPairSubmitsValidScannedUriImmediatelyInOneAct', 'scanToPairRejectsExpiredInvalidAndUnavailableScannerWithoutPairing')
        'TlsPinningAndSigningTest.kt' = @('certAndSpkiPinValidatorMatchesAndFailsClosed', 'canonicalPayloadAndEcdsaP1363SignatureMatchSpec', 'wireFramingRoundTripsNoneGzipAndRawDeflateAndRejectsInvalidFrames')
        'EndpointSelectorAndOfflineTest.kt' = @('selectsLanFirstOnWifiFallsBackToWanAndHandlesCellularAndAirplane', 'offlineModePreservesSnapshotAndFlushesQueuedTasksOnReconnect')
        'DeltaStreamAndRevocationTest.kt' = @('deltaReducerAppliesOrderedEventsAndIgnoresStaleCursor', 'backoffPolicyFollowsBoundedExponentialCurve', 'revokedStreamDisconnectStopsLoopAndMissingGrantReturnsNoRetry')
    }
    foreach ($entry in $expectedTests.GetEnumerator()) {
        $p = Join-Path $testRoot $entry.Key
        Assert-That (Test-Path -LiteralPath $p -PathType Leaf) "missing JVM test file: $($entry.Key)"
        $txt = Get-Content -LiteralPath $p -Raw
        Assert-That ($txt.Contains('@Test')) "$($entry.Key) has no @Test cases"
        foreach ($fn in $entry.Value) {
            Assert-That ($txt.Contains("fun $fn(")) "$($entry.Key) missing test method: $fn"
        }
    }
}

function Test-PersonalModeGrantText(
    [string]$WorkersUiText,
    [hashtable]$StringsMap,
    [hashtable]$RefusalTexts
) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($WorkersUiText.Contains('R.string.force_kill_high_risk_note')) {
        $problems.Add('LiveWorkersScreen must not show proactive force_kill_high_risk_note before refusal')
    }
    foreach ($proactiveKey in @('force_kill_high_risk_note', 'runner_double_confirm_note')) {
        if (-not $StringsMap.ContainsKey($proactiveKey)) {
            $problems.Add("strings.xml missing $proactiveKey")
        }
        elseif ($StringsMap[$proactiveKey] -match 'разрешен') {
            $problems.Add("strings.xml $proactiveKey must not mention PC grants proactively")
        }
    }
    foreach ($refKey in @('build_grant_missing_notice', 'sessions_grant_missing_no_self_widen', 'lab_grant_no_self_widen')) {
        if (-not $StringsMap.ContainsKey($refKey)) {
            $problems.Add("strings.xml missing $refKey")
        }
        elseif (-not ($StringsMap[$refKey].Contains('Свяжите телефон заново') -and $StringsMap[$refKey].Contains('режим'))) {
            $problems.Add("strings.xml $refKey must direct relinking or changing the PC access mode")
        }
    }
    foreach ($kv in $RefusalTexts.GetEnumerator()) {
        if (-not ($kv.Value.Contains('Свяжите телефон заново') -and $kv.Value.Contains('режим'))) {
            $problems.Add("$($kv.Key) must direct relinking or changing the PC access mode on refusal")
        }
    }
    return @($problems)
}

Run-Case '8. personal-mode grant-text policy: refusal-only and relink/mode-change guidance' {
    $workersUi = Get-Content -LiteralPath (Join-Path $srcRoot 'ui\workers\LiveWorkersScreen.kt') -Raw
    [xml]$stringsDoc = Get-Content -LiteralPath (Join-Path $mainRoot 'res\values-ru\strings.xml') -Raw
    $stringsMap = @{}
    foreach ($node in @($stringsDoc.resources.string)) {
        $stringsMap[[string]$node.name] = [string]$node.InnerText
    }
    $refusalPaths = @(
        'data\bridge\BridgeAuthClassifier.kt',
        'domain\build\RemoteBuildController.kt',
        'domain\workers\WorkerSteeringController.kt',
        'domain\limits\ProviderLimitsController.kt',
        'domain\projects\TicketSteeringModels.kt',
        'ui\home\HomeSteeringController.kt',
        'data\sessions\RemoteSessionsRepository.kt',
        'data\runner\SkillScriptRunnerRepository.kt',
        'domain\sessions\SessionLauncherAndDeckModels.kt',
        'domain\sessions\InteractiveSessionModels.kt',
        'domain\lab\TestLabModels.kt',
        'domain\runner\SkillScriptRunnerModels.kt'
    )
    $refusalTexts = @{}
    foreach ($rel in $refusalPaths) {
        $refusalTexts[$rel] = Expand-PqKotlinText (Get-Content -LiteralPath (Join-Path $srcRoot $rel) -Raw)
    }

    $issues = @(Test-PersonalModeGrantText $workersUi $stringsMap $refusalTexts)
    Assert-That ($issues.Count -eq 0) ("personal-mode grant-text violations: " + ($issues -join '; '))

    $badWorkers = $workersUi + "`nstringResource(R.string.force_kill_high_risk_note)"
    $badStrings = $stringsMap.Clone()
    $badStrings['runner_double_confirm_note'] = 'Требуется разрешение на ПК'
    $badRefusals = @{ 'fake.kt' = 'No grant.' }
    $badIssues = @(Test-PersonalModeGrantText $badWorkers $badStrings $badRefusals)
    Assert-That ($badIssues.Count -ge 3) "negative grant-text fixture must flag injected flaws, got: $($badIssues -join '; ')"
}

$clock.Stop()
Write-Host ("pqshell-android-bridge: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
