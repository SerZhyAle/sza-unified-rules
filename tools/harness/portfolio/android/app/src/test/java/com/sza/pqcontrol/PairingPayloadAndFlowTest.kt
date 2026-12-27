package com.sza.pqcontrol

import com.sza.pqcontrol.data.bridge.BridgeRequestSigner
import com.sza.pqcontrol.data.bridge.InMemoryEcdsaKeyProvider
import com.sza.pqcontrol.data.bridge.PairingParseResult
import com.sza.pqcontrol.data.bridge.PairingPayloadParser
import com.sza.pqcontrol.domain.model.PairingPayload
import com.sza.pqcontrol.ui.pairing.PairingScanFlow
import com.sza.pqcontrol.ui.pairing.QrScannerSeam
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class PairingPayloadAndFlowTest {
    private val validCertFp = "a".repeat(64)
    private val validSpkiFp = "b".repeat(64)
    private val ruText = XmlAppText("values-ru")

    @Test
    fun parsesFullValidPairingUriWithLanAndWan() {
        val exp = 1_800_000_000L
        val uri = "pqshell-pair://v1?host=bridge.example.com&lan=192.168.1.42&port=48443" +
            "&fp=$validCertFp&spki=$validSpkiFp&token=abc_DEF-123&exp=$exp"

        val result = PairingPayloadParser.parseUri(uri, ruText, nowEpochSec = exp - 30)
        assertTrue(result is PairingParseResult.Valid)
        val payload = (result as PairingParseResult.Valid).payload
        assertEquals("bridge.example.com", payload.publicHost)
        assertEquals("192.168.1.42", payload.lanAddress)
        assertEquals(48443, payload.port)
        assertEquals(validCertFp, payload.certSha256Fingerprint)
        assertEquals(validSpkiFp, payload.spkiSha256Fingerprint)
        assertEquals("abc_DEF-123", payload.pairingCode)
        assertEquals(exp, payload.expiresAtEpochSec)
    }

    @Test
    fun parsesPercentEncodedLanOnlyAndWanOnlyUris() {
        val exp = 1_800_000_000L
        val lanOnly = "pqshell-pair://v1?lan=10.0.0.5&port=8443&fp=${validCertFp.uppercase()}&token=one%2Btwo&exp=$exp"
        val lanResult = PairingPayloadParser.parseUri(lanOnly, ruText, nowEpochSec = exp - 1)
        assertTrue(lanResult is PairingParseResult.Valid)
        val lanPayload = (lanResult as PairingParseResult.Valid).payload
        assertEquals("", lanPayload.publicHost)
        assertEquals("10.0.0.5", lanPayload.lanAddress)
        assertEquals("one+two", lanPayload.pairingCode)
        assertEquals(validCertFp, lanPayload.certSha256Fingerprint)

        val wanOnly = "pqshell-pair://v1?host=203.0.113.10&port=9443&fp=$validCertFp&token=xyz&exp=$exp"
        val wanResult = PairingPayloadParser.parseUri(wanOnly, ruText, nowEpochSec = exp)
        assertTrue(wanResult is PairingParseResult.Valid)
        assertEquals("203.0.113.10", (wanResult as PairingParseResult.Valid).payload.publicHost)
    }

    @Test
    fun detectsExpiredAndMalformedPairingUris() {
        val exp = 1_800_000_000L
        val expiredUri = "pqshell-pair://v1?host=203.0.113.10&port=9443&fp=$validCertFp&token=xyz&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(expiredUri, ruText, nowEpochSec = exp + 1) is PairingParseResult.Expired)

        val badScheme = "https://203.0.113.10:9443/?fp=$validCertFp&token=xyz&exp=$exp"
        val badSchemeResult = PairingPayloadParser.parseUri(badScheme, ruText, nowEpochSec = exp - 10)
        assertTrue(badSchemeResult is PairingParseResult.Invalid)
        assertTrue((badSchemeResult as PairingParseResult.Invalid).reason.any { it in '\u0400'..'\u04FF' })

        val privilegedPort = "pqshell-pair://v1?host=203.0.113.10&port=80&fp=$validCertFp&token=xyz&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(privilegedPort, ruText, nowEpochSec = exp - 10) is PairingParseResult.Invalid)

        val highPort = "pqshell-pair://v1?host=203.0.113.10&port=70000&fp=$validCertFp&token=xyz&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(highPort, ruText, nowEpochSec = exp - 10) is PairingParseResult.Invalid)

        val missingFp = "pqshell-pair://v1?host=203.0.113.10&port=9443&token=xyz&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(missingFp, ruText, nowEpochSec = exp - 10) is PairingParseResult.Invalid)

        val missingCode = "pqshell-pair://v1?host=203.0.113.10&port=9443&fp=$validCertFp&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(missingCode, ruText, nowEpochSec = exp - 10) is PairingParseResult.Invalid)

        val noHost = "pqshell-pair://v1?port=9443&fp=$validCertFp&token=xyz&exp=$exp"
        assertTrue(PairingPayloadParser.parseUri(noHost, ruText, nowEpochSec = exp - 10) is PairingParseResult.Invalid)
    }

    @Test
    fun validatesManualPairingInputAndColonSeparatedFingerprint() {
        val colonFp = validCertFp.chunked(2).joinToString(":").uppercase()
        val ok = PairingPayloadParser.validateManualInput(
            publicHost = "203.0.113.10",
            lanAddress = "192.168.0.20",
            portText = "48443",
            certFingerprint = colonFp,
            pairingCode = "manual-code-1",
            appText = ruText,
            nowEpochSec = 1_800_000_000L,
        )
        assertTrue(ok is PairingParseResult.Valid)
        val payload = (ok as PairingParseResult.Valid).payload
        assertEquals(validCertFp, payload.certSha256Fingerprint)
        assertEquals(1_800_000_120L, payload.expiresAtEpochSec)

        val badHost = PairingPayloadParser.validateManualInput(
            publicHost = "https://bad/path",
            lanAddress = "",
            portText = "48443",
            certFingerprint = colonFp,
            pairingCode = "manual-code-1",
            appText = ruText,
        )
        assertTrue(badHost is PairingParseResult.Invalid)
    }

    @Test
    fun clientRefusesLocalSetupVerbsBeforeSigning() {
        val keys = InMemoryEcdsaKeyProvider()
        for (forbidden in listOf("setup", "setup grant", "SETUP   listen", "setup revoke")) {
            try {
                BridgeRequestSigner.signCommand(
                    deviceId = "android-test",
                    verb = forbidden,
                    args = emptyMap(),
                    keyProvider = keys,
                )
                fail("Expected SecurityException for forbidden setup verb: $forbidden")
            } catch (_: SecurityException) {
                // expected
            }
        }
    }

    @Test
    fun scanToPairSubmitsValidScannedUriImmediatelyInOneAct() {
        val exp = 1_800_000_000L
        val validUri = "pqshell-pair://v1?host=bridge.example.com&lan=192.168.1.42&port=47831" +
            "&fp=$validCertFp&spki=$validSpkiFp&token=scan_once-1&exp=$exp"
        val scanner = object : QrScannerSeam {
            override val isAvailable: Boolean = true
            override fun launchScanner(onScanned: (String) -> Unit) {
                onScanned(validUri)
            }
        }
        val scannedValues = mutableListOf<String>()
        val pairedPayloads = mutableListOf<PairingPayload>()
        val errors = mutableListOf<String>()

        val launched = PairingScanFlow.launchAndPair(
            scanner = scanner,
            appText = ruText,
            nowEpochSec = exp - 15,
            onScannedRaw = { scannedValues.add(it) },
            onPairNow = { pairedPayloads.add(it) },
            onError = { errors.add(it) },
        )

        assertTrue(launched)
        assertEquals(listOf(validUri), scannedValues)
        assertTrue(errors.isEmpty())
        assertEquals(1, pairedPayloads.size)
        val payload = pairedPayloads.single()
        assertEquals("bridge.example.com", payload.publicHost)
        assertEquals("192.168.1.42", payload.lanAddress)
        assertEquals(47831, payload.port)
        assertEquals(validCertFp, payload.certSha256Fingerprint)
        assertEquals(validSpkiFp, payload.spkiSha256Fingerprint)
        assertEquals("scan_once-1", payload.pairingCode)
        assertEquals(exp, payload.expiresAtEpochSec)
    }

    @Test
    fun scanToPairRejectsExpiredInvalidAndUnavailableScannerWithoutPairing() {
        val exp = 1_800_000_000L
        val expiredUri = "pqshell-pair://v1?host=203.0.113.10&port=47831&fp=$validCertFp&token=old&exp=$exp"
        val paired = mutableListOf<PairingPayload>()
        val expiredErrors = mutableListOf<String>()

        val expiredScanner = object : QrScannerSeam {
            override val isAvailable: Boolean = true
            override fun launchScanner(onScanned: (String) -> Unit) = onScanned(expiredUri)
        }
        assertTrue(
            PairingScanFlow.launchAndPair(
                scanner = expiredScanner,
                appText = ruText,
                nowEpochSec = exp + 10,
                onPairNow = { paired.add(it) },
                onError = { expiredErrors.add(it) },
            ),
        )
        assertTrue(paired.isEmpty())
        assertEquals(listOf(PairingScanFlow.expiredMessage(ruText)), expiredErrors)

        val invalidErrors = mutableListOf<String>()
        val invalidScanner = object : QrScannerSeam {
            override val isAvailable: Boolean = true
            override fun launchScanner(onScanned: (String) -> Unit) = onScanned("https://wrong.example.com")
        }
        assertTrue(
            PairingScanFlow.launchAndPair(
                scanner = invalidScanner,
                appText = ruText,
                nowEpochSec = exp - 10,
                onPairNow = { paired.add(it) },
                onError = { invalidErrors.add(it) },
            ),
        )
        assertTrue(paired.isEmpty())
        assertEquals(1, invalidErrors.size)
        assertTrue(invalidErrors.single().any { it in '\u0400'..'\u04FF' })

        var unavailableLaunched = false
        val unavailableErrors = mutableListOf<String>()
        val unavailableScanner = object : QrScannerSeam {
            override val isAvailable: Boolean = false
            override fun launchScanner(onScanned: (String) -> Unit) {
                unavailableLaunched = true
            }
        }
        assertFalse(
            PairingScanFlow.launchAndPair(
                scanner = unavailableScanner,
                appText = ruText,
                nowEpochSec = exp - 10,
                onPairNow = { paired.add(it) },
                onError = { unavailableErrors.add(it) },
            ),
        )
        assertFalse(unavailableLaunched)
        assertTrue(paired.isEmpty())
        assertTrue(unavailableErrors.isEmpty())

        val failureErrors = mutableListOf<String>()
        val failingScanner = object : QrScannerSeam {
            override val isAvailable: Boolean = true
            override fun launchScanner(onScanned: (String) -> Unit) = Unit
            override fun launchScanner(onScanned: (String) -> Unit, onError: (String) -> Unit) {
                onError("scanner-unavailable")
            }
        }
        assertTrue(
            PairingScanFlow.launchAndPair(
                scanner = failingScanner,
                appText = ruText,
                nowEpochSec = exp - 10,
                onPairNow = { paired.add(it) },
                onError = { failureErrors.add(it) },
            ),
        )
        assertTrue(paired.isEmpty())
        assertEquals(listOf("scanner-unavailable"), failureErrors)
    }
}
